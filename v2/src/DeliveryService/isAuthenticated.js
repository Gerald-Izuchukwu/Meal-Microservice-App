// Auth middleware.
//   AUTH_MODE=cognito (default): verify Cognito ID tokens (RS256, keys from the user pool's JWKS).
//   AUTH_MODE=legacy: verify the old auth service's HS256 JWTs (local docker stack only).
// Cognito mode fails closed: missing config stops the service at startup; it never falls back to legacy.
const AUTH_MODE = (process.env.AUTH_MODE || 'cognito').toLowerCase()
const NOT_AUTHENTICATED = "You are not authenticated to access this route, please log in"

if (!['cognito', 'legacy'].includes(AUTH_MODE)) {
    throw new Error(`Invalid AUTH_MODE "${process.env.AUTH_MODE}": use "cognito" or "legacy"`)
}

// Cognito groups -> app role (highest privilege wins)
function roleFromGroups(groups) {
    if (!Array.isArray(groups)) return undefined
    if (groups.includes('admin')) return 'admin'
    if (groups.includes('delivery-agent')) return 'delivery-agent'
    if (groups.includes('user')) return 'user'
    return undefined
}

let verifyToken // (token) => Promise<user>, rejects when the token is invalid or expired

if (AUTH_MODE === 'legacy') {
    const jwt = require('jsonwebtoken')
    const secret = process.env.JWT_ACCESS_TOKEN_SECRET
    verifyToken = (token) => new Promise((resolve, reject) =>
        jwt.verify(token, secret, (err, user) => (err ? reject(err) : resolve(user))))
} else {
    const userPoolId = process.env.COGNITO_USER_POOL_ID
    const clientId = process.env.COGNITO_APP_CLIENT_ID
    if (!userPoolId || !clientId) {
        throw new Error('AUTH_MODE=cognito requires COGNITO_USER_POOL_ID and COGNITO_APP_CLIENT_ID; refusing to start')
    }
    const { CognitoJwtVerifier } = require('aws-jwt-verify')
    const verifier = CognitoJwtVerifier.create({ userPoolId, tokenUse: 'id', clientId })
    // Prefetch the signing keys; if this fails the verifier fetches them on the first request instead.
    verifier.hydrate().catch((err) => console.error('Cognito JWKS prefetch failed:', err.message))
    verifyToken = async (token) => {
        const payload = await verifier.verify(token)
        return { email: payload.email, name: payload.name, sub: payload.sub, role: roleFromGroups(payload['cognito:groups']) }
    }
}

// Missing, invalid or expired token -> 401 (was 400/500 before; now matches ProductService)
async function isAuthenticated(req, res, next){
    const authHeader = req.headers["authorization"]
    const token = authHeader && authHeader.split(" ")[1]
    if (!token) {
        return res.status(401).send(NOT_AUTHENTICATED)
    }

    let user
    try {
        user = await verifyToken(token)
    } catch (err) {
        console.log(`token rejected (${AUTH_MODE}): ${err.name}`) // never log the token itself
        return res.status(401).send(NOT_AUTHENTICATED)
    }
    req.user = user
    next()
}

// Wrong role -> 403 (was 400)
async function isAdmin(req, res, next){
    if(!(req.user.role==='admin')){
        return res.status(403).send("You are not authorized to access this route")
    }else{
        next()
    }
}

async function isAgent(req, res, next){
    if(!(req.user.role==='delivery-agent')){
        return res.status(403).send("You are not authorized to access this route")
    }else{
        next()
    }
}

module.exports = {isAuthenticated, isAdmin, isAgent}
