// Auth middleware (same behaviour as ProductService/DeliveryService).
//   AUTH_MODE=cognito (default): verify Cognito ID tokens (RS256, keys from the user pool's JWKS).
//   AUTH_MODE=legacy: verify this service's own HS256 JWTs from /login (local docker stack only).
// Cognito mode fails closed: missing config stops the service at startup; it never falls back to legacy.
const mongoose = require('mongoose')
const User = require('./models/UserModel')

const AUTH_MODE = (process.env.AUTH_MODE || 'cognito').toLowerCase()
const NOT_AUTHENTICATED = "You are not authenticated to access this route, please log in"
const FORBIDDEN = "You are not authorized to access this route"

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
    verifier.hydrate().catch((err) => console.error('Cognito JWKS prefetch failed:', err.message))
    verifyToken = async (token) => {
        const payload = await verifier.verify(token)
        return { email: payload.email, name: payload.name, sub: payload.sub, role: roleFromGroups(payload['cognito:groups']) }
    }
}

// Missing, invalid or expired token -> 401
async function isAuthenticated(req, res, next) {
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

// /:id routes: only the user that owns the record, or an admin. Anyone else gets 403, whether or not the
// id exists, so the check cannot be used to discover which ids are real.
async function isSelfOrAdmin(req, res, next) {
    if (req.user?.role === 'admin') return next()
    const id = req.params.id
    if (!mongoose.isValidObjectId(id)) return res.status(403).send(FORBIDDEN)
    try {
        const target = await User.findById(id).select('email').lean()
        if (!target || !req.user?.email || String(target.email).toLowerCase() !== String(req.user.email).toLowerCase()) {
            return res.status(403).send(FORBIDDEN)
        }
        next()
    } catch (err) {
        console.log('ownership check failed:', err.name)
        return res.status(500).send('Internal server Error')
    }
}

// Legacy-only routes (/login, /register, /saveuser, /resetpassword) do not exist outside AUTH_MODE=legacy.
// next('router') leaves this router, so Express answers exactly as for an unknown route
// (404 "Cannot <METHOD> <path>"), and the handler is never reached.
function legacyOnly(req, res, next) {
    if (AUTH_MODE !== 'legacy') return next('router')
    next()
}

module.exports = { isAuthenticated, isSelfOrAdmin, legacyOnly, AUTH_MODE }
