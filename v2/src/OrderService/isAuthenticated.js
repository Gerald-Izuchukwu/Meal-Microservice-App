// Legacy HS256 verification (the order service is only reached over SQS on AWS; its HTTP routes are not routed).
// Missing header, missing Bearer token, or an invalid/expired token -> 401, same text as the other services.
const jwt = require('jsonwebtoken')
const secret = process.env.JWT_ACCESS_TOKEN_SECRET
const NOT_AUTHENTICATED = "You are not authenticated to access this route, please log in"

async function isAuthenticated(req, res, next){
    const authHeader = req.headers["authorization"]
    const token = typeof authHeader === 'string' ? authHeader.split(" ")[1] : undefined
    if (!token) {
        return res.status(401).send(NOT_AUTHENTICATED)
    }
    jwt.verify(token, secret, (err, user)=>{
        if (err){
            console.log(`token rejected: ${err.name}`) // never log the token itself
            return res.status(401).send(NOT_AUTHENTICATED)
        }
        req.user = user
        next()
    })
}

module.exports = isAuthenticated
