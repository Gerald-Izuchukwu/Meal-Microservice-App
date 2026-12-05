// Same-origin by default: the ALB serves the UI and routes /meal-api/* to the nginx gateway.
const BASE = import.meta.env.VITE_API_BASE_URL || "";

export function getToken()    { return sessionStorage.getItem("v2_token") || null; }
export function storeToken(t) { sessionStorage.setItem("v2_token", t); }
export function clearToken()  { sessionStorage.removeItem("v2_token"); }
export function getUser()     { try { return JSON.parse(sessionStorage.getItem("v2_user")); } catch { return null; } }
export function storeUser(u)  { sessionStorage.setItem("v2_user", JSON.stringify(u)); }
export function clearUser()   { sessionStorage.removeItem("v2_user"); }

// orders placed in this browser session (the order-history API is not exposed yet)
export function getLocalOrders() { try { return JSON.parse(sessionStorage.getItem("v2_orders")) || []; } catch { return []; } }
export function addLocalOrder(o) { sessionStorage.setItem("v2_orders", JSON.stringify([o, ...getLocalOrders()])); }
export function clearLocalOrders() { sessionStorage.removeItem("v2_orders"); }

function authHeader(token) { return token ? { Authorization: `Bearer ${token}` } : {}; }

// Session expiry: App registers a callback; request() calls it when a token-authenticated call returns 401.
export const SESSION_EXPIRED_MSG = "Session expired, please log in again";
let onSessionExpired = null;
export function setSessionExpiredHandler(fn) { onSessionExpired = fn; }

async function request(method, path, body, token, { skipSessionExpiry = false } = {}) {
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
