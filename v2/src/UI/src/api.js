// Same-origin by default: on AWS the ALB serves the UI and routes /meal-api/v2/* to the services by path
// (locally the nginx gateway in docker-compose does the same).
const BASE = import.meta.env.VITE_API_BASE_URL || "";

export function getToken()    { return sessionStorage.getItem("v2_token") || null; }
export function storeToken(t) { sessionStorage.setItem("v2_token", t); }
export function clearToken()  { sessionStorage.removeItem("v2_token"); sessionStorage.removeItem("v2_refresh"); }
export function getRefreshToken()   { return sessionStorage.getItem("v2_refresh") || null; }
export function storeRefreshToken(t) { sessionStorage.setItem("v2_refresh", t); }
export function getUser()     { try { return JSON.parse(sessionStorage.getItem("v2_user")); } catch { return null; } }
export function storeUser(u)  { sessionStorage.setItem("v2_user", JSON.stringify(u)); }
export function clearUser()   { sessionStorage.removeItem("v2_user"); }

// orders placed in this browser session (the order-history API is not exposed yet)
export function getLocalOrders() { try { return JSON.parse(sessionStorage.getItem("v2_orders")) || []; } catch { return []; } }
export function addLocalOrder(o) { sessionStorage.setItem("v2_orders", JSON.stringify([o, ...getLocalOrders()])); }
export function clearLocalOrders() { sessionStorage.removeItem("v2_orders"); }

function authHeader(token) { return token ? { Authorization: `Bearer ${token}` } : {}; }

// ─── Auth mode ────────────────────────────────────────────────────────────────
// Read once at startup from /config.json (written by the container's entrypoint from env vars).
// Missing, empty, not JSON, or no cognitoClientId -> "legacy" (the old /auth/login flow).
let authConfig = { mode: "legacy" };
export async function loadAuthConfig() {
  try {
    const res = await fetch("/config.json", { cache: "no-store" });
    if (res.ok) {
      const cfg = await res.json();
      const clientId = typeof cfg?.cognitoClientId === "string" ? cfg.cognitoClientId.trim() : "";
      if (clientId) authConfig = { mode: "cognito", clientId, region: (cfg.cognitoRegion || "us-east-1").trim() };
    }
  } catch { /* no usable config: stay in legacy mode */ }
  return authConfig;
}
export const isCognito = () => authConfig.mode === "cognito";

// ─── Cognito (public API over fetch, no SDK) ──────────────────────────────────
const SAME_MESSAGE = "Invalid email or password";   // never reveal whether the email exists
const COGNITO_MESSAGES = { NotAuthorizedException: SAME_MESSAGE, UserNotFoundException: SAME_MESSAGE };
export class CognitoError extends Error {
  constructor(code, message) { super(message); this.code = code; }
}

async function cognito(operation, params) {
  const res = await fetch(`https://cognito-idp.${authConfig.region}.amazonaws.com/`, {
    method: "POST",
    headers: { "Content-Type": "application/x-amz-json-1.1", "X-Amz-Target": `AWSCognitoIdentityProviderService.${operation}` },
    body: JSON.stringify({ ClientId: authConfig.clientId, ...params }),
  });
  let data = {};
  try { data = await res.json(); } catch { /* empty body */ }
  if (!res.ok) {
    const code = String(data.__type || "").split("#").pop() || `HTTP ${res.status}`;   // "...#NotAuthorizedException" -> "NotAuthorizedException"
    throw new CognitoError(code, COGNITO_MESSAGES[code] || data.message || data.Message || code);
  }
  return data;
}

// Display only: the payload is NOT verified here (the services verify the signature).
function decodeJwtPayload(token) {
  const b64 = token.split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
  const bytes = Uint8Array.from(atob(b64 + "===".slice((b64.length + 3) % 4)), c => c.charCodeAt(0));
  return JSON.parse(new TextDecoder().decode(bytes));
}
// Same precedence as the services: admin, then delivery-agent, then user.
export function roleFromGroups(groups) {
  if (!Array.isArray(groups)) return undefined;
  if (groups.includes("admin")) return "admin";
  if (groups.includes("delivery-agent")) return "delivery-agent";
  if (groups.includes("user")) return "user";
  return undefined;
}
export function userFromIdToken(idToken) {
  const p = decodeJwtPayload(idToken);
  return { email: p.email, name: p.name || (p.email || "").split("@")[0], role: roleFromGroups(p["cognito:groups"]) };
}

export const cognitoSignUp = ({ name, email, password }) => cognito("SignUp", {
  Username: email, Password: password,
  UserAttributes: [{ Name: "name", Value: name }, { Name: "email", Value: email }],
});
export const cognitoConfirmSignUp = (email, code) => cognito("ConfirmSignUp", { Username: email, ConfirmationCode: code });
export const cognitoResendCode    = (email)       => cognito("ResendConfirmationCode", { Username: email });

// Stores the ID token as the session token (sent as Bearer) and the refresh token next to it.
export async function cognitoLogin(email, password) {
  const r = await cognito("InitiateAuth", { AuthFlow: "USER_PASSWORD_AUTH", AuthParameters: { USERNAME: email, PASSWORD: password } });
  const a = r.AuthenticationResult;
  if (!a?.IdToken) throw new CognitoError(r.ChallengeName || "NoToken",
    r.ChallengeName ? `This account needs an extra sign-in step (${r.ChallengeName}) that the app does not support yet.` : "Sign-in failed: no token returned.");
  const user = userFromIdToken(a.IdToken);
  storeToken(a.IdToken);
  if (a.RefreshToken) storeRefreshToken(a.RefreshToken);
  storeUser(user);
  return { token: a.IdToken, user };
}

// One refresh at a time: parallel 401s share the same promise. Resolves to the new ID token or null.
let onTokenRefreshed = null;
export function setTokenRefreshedHandler(fn) { onTokenRefreshed = fn; }
let refreshing = null;
function refreshIdToken() {
  const refreshToken = getRefreshToken();
  if (!refreshToken) return Promise.resolve(null);
  if (!refreshing) {
    refreshing = cognito("InitiateAuth", { AuthFlow: "REFRESH_TOKEN_AUTH", AuthParameters: { REFRESH_TOKEN: refreshToken } })
      .then(r => {
        const idToken = r.AuthenticationResult?.IdToken;
        if (!idToken) return null;
        const user = userFromIdToken(idToken);
        storeToken(idToken); storeUser(user);
        if (onTokenRefreshed) onTokenRefreshed(idToken, user);
        return idToken;
      })
      .catch(() => null)
      .finally(() => { refreshing = null; });
  }
  return refreshing;
}

// Session expiry: App registers a callback; request() calls it when a token-authenticated call returns 401
// (in Cognito mode only after one refresh-and-retry has failed).
export const SESSION_EXPIRED_MSG = "Session expired, please log in again";
let onSessionExpired = null;
export function setSessionExpiredHandler(fn) { onSessionExpired = fn; }

async function request(method, path, body, token, { skipSessionExpiry = false, retried = false } = {}) {
  const res = await fetch(`${BASE}${path}`, {
    method,
    headers: { "Content-Type": "application/json", ...authHeader(token) },
    ...(body ? { body: JSON.stringify(body) } : {}),
  });
  const text = await res.text();
  let data = {};
  try { data = text ? JSON.parse(text) : {}; } catch { data = { message: text }; }   // some routes reply with plain text
  // Only a call that sent a token can mean "session expired". Login sends none (and opts out), so a wrong password keeps its own error.
  if (res.status === 401 && token && !skipSessionExpiry) {
    // Cognito: the ID token may just have expired (30 min). Refresh once and replay the request.
    // Safe to replay: a 401 comes from the auth middleware, before the route did anything.
    if (isCognito() && !retried) {
      const fresh = await refreshIdToken();
      if (fresh) return request(method, path, body, fresh, { skipSessionExpiry, retried: true });
    }
    clearToken(); clearUser(); clearLocalOrders();
    if (onSessionExpired) onSessionExpired(SESSION_EXPIRED_MSG);
    throw new Error(SESSION_EXPIRED_MSG);
  }
  if (!res.ok) throw new Error(data.message || data.msg || data.error || `Error ${res.status}`);
  if (Array.isArray(data)) return data;
  return { ...data, __status: res.status };
}

// AUTH
export const register       = (body)  => request("POST",   "/meal-api/v2/auth/register", body);
export const callSaveUser   = ()      => request("GET",    "/meal-api/v2/auth/saveuser");
export const saveUser       = ()      => request("POST",   "/meal-api/v2/auth/saveuser");
export const login          = (body)  => request("POST",   "/meal-api/v2/auth/login", body, null, { skipSessionExpiry: true });
export const resetPassword  = (body)  => request("POST",   "/meal-api/v2/auth/resetpassword", body);
// logging out with an expired token should just log out, not show "session expired"
export const logoutApi      = (token) => request("DELETE", "/meal-api/v2/auth/logout", null, token, { skipSessionExpiry: true });

// FOOD
export const getFood = async () => {
  const d = await request("GET", "/meal-api/v2/food/get-food");
  const groups = Array.isArray(d.food) ? d.food[0] : (d.food || {});
  return Object.entries(groups).flatMap(([type, items]) =>
    Object.values(items || {}).map(f => ({ ...f, type: f.type || type })));
};
export const getFoodByType  = (type)  => request("GET",  `/meal-api/v2/food/get-food-type?type=${encodeURIComponent(type)}`);
export const addToCart      = (body, token) => request("POST", "/meal-api/v2/food/add-to-cart", body, token);
export const addFood        = (body, token) => request("POST", "/meal-api/v2/food/add-food", body, token);
// 200 {data: order}  -> order created and confirmed by the order service
// 202 {msg}          -> order accepted, reply not back within 25s (still processing)
export const buyFood        = (body, token) => request("POST", "/meal-api/v2/food/buy-food", body, token);

// DELIVERY (agents)
export const getDeliveryQueue = (token)     => request("GET",  "/meal-api/v2/delivery/getPendingOrder", null, token);
export const acceptOrder      = (id, token) => request("PUT",  `/meal-api/v2/delivery/acceptOrder/${id}`, null, token);
export const deliveryComplete = (id, token) => request("POST", `/meal-api/v2/delivery/deliveryComplete/${id}`, null, token);
