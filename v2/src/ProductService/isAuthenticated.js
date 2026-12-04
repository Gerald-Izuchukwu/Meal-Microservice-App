const jwt = require('jsonwebtoken')
const secret = process.env.JWT_ACCESS_TOKEN_SECRET
async function isAuthenticated(req, res, next){
    // creating header to be "Bearer <token>", if its splited using space " ", then it becomes an array of two elem - Bearer and token
    const authHeader = req.headers["authorization"]
    const token = authHeader && authHeader.split(" ")[1]
    if (!token) {
        return res.status(401).send("You are not authenticated to access this route, please log in")
    }

    jwt.verify(token, secret, (err, user)=>{
        if (err){
            console.log(err);
            return res.status(401).send("You are not authenticated to access this route, please log in")
        }else{
            req.user = user
            next()
        }
    } )

}

async function isAdmin(req, res, next){
    if(!(req.user.role==='admin')){
        return res.status(403).send("You are not authorized to access this route")
    }else{
        next()
    }

}

function allowRoles(...roles) {
  return (req, res, next) =>
    roles.includes(req.user?.role)
      ? next()
      : res.status(403).send("Your account type cannot place orders");
}


module.exports = {isAuthenticated, isAdmin, allowRoles}