const User = require('../models/UserModel')
const jwt = require('jsonwebtoken')
const bcrypt = require('bcryptjs')
const { sendUser, receiveUsers, deleteUser } = require('../auth.sqs')
const access_secret = process.env.JWT_ACCESS_TOKEN_SECRET
const refresh_secret = process.env.JWT_REFRESH_TOKEN
const { listIdentities, checkVerifiedEmail} = require('../utils/aws')
const axios = require('axios').default
const {registerServiceWithAWS, resetPasswordWithAWS,registerServiceWithNodeMailer, resetPasswordWithNodemailer, } = require('../services/authService.js')
const authHost = process.env.AUTH_SERVICE_HOST || 'localhost';
const PORT = process.env.PORT || 9602;
const client = require('prom-client')
const clientRegister = client.register;
const collectDefaultMetrics = client.collectDefaultMetrics;
collectDefaultMetrics()

// escapes every regex metacharacter so user input is matched literally
const escapeRegex = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
const EMAIL_RE = /^[^\s@]+@[^\s@]+\.[^\s@]+$/
const SELF_SIGNUP_ROLES = ['user', 'delivery-agent'] // never "admin": admins are made by an admin, not by sign-up

const register = async(req, res)=>{
    try { 
        const body = req.body || {}
        const name = typeof body.name === 'string' ? body.name.trim() : ''
        const email = typeof body.email === 'string' ? body.email.trim().toLowerCase() : ''
        const password = body.password
        const role = SELF_SIGNUP_ROLES.includes(body.role) ? body.role : 'user'
        if (!name) return res.status(400).send('Please enter your name')
        if (!EMAIL_RE.test(email)) return res.status(400).send('Please enter a valid email address')
        if (typeof password !== 'string' || password.length < 8) {
            return res.status(400).send('Password must be at least 8 characters')
        }

        const userExists = await User.findOne({email})
        if(userExists){
            console.log('This user exists');
            return res.status(400).send('This email is already registered, please log in')
        }
        // hash now: the plain-text password must never reach the USER queue
        const user = {
            name, email, password: await bcrypt.hash(password, 10), role
        }

        const result = await registerServiceWithAWS(user)
        console.log(`register: SES step ${result && result.success ? 'succeeded' : 'failed'}`)
        if(!result.success){
            return res.status(400).send('There was an error in creating this user')
        }
        // ONE send to the USER queue (the old code sent twice). saveuser persists it once the email is verified
        await sendUser(user)
        console.log('Sent user to USER queue')
        if(result.emailVerificationRequired){
            return res.status(200).send('A confirmation link has been sent to your email')
        }
        return res.status(200).send('You can now login ')
    }catch(error){
        console.log(error);
        return res.status(500).send('Internal server Error '+ error)
    }
}

// GET /saveuser - just calls POST /saveuser internally and forwards the response
const callSaveUser = async (req, res) => {
  try {
    const result = await axios.post(
      `http://${authHost}:${PORT}/meal-api/v2/auth/saveuser`
    );
    return res.status(result.status).json(result.data);
  } catch (error) {
    const status = error.response?.status || 500;
    const data   = error.response?.data   || { error: error.message };
    return res.status(status).json(data);
  }
};

// POST /saveuser - reads pending users from SQS, saves the verified ones, deletes only after a successful save.
// Unverified messages are left alone: they become visible again after the visibility timeout.
const saveUser = async (req, res) => {
  try {
    const msgs = await receiveUsers({ max: 10, wait: 5, visibility: 30 });
    if (!msgs.length) return res.status(404).json({ msg: "No user in queue" });

    const identities = await listIdentities();
    let saved = 0;
    for (const { receiptHandle, user } of msgs) {
      const { email } = user;
      const isVerified = identities.includes(email) && await checkVerifiedEmail(email);
      if (!isVerified) continue;
      try {
        await User.createFromQueued(user); // password is already a hash: stored as is, not hashed again
      } catch (e) {
        // duplicate = already saved by an earlier delivery of the same message
        if (!(e.code === 11000 || /already exists|duplicate/i.test(e.message))) throw e;
      }
      await deleteUser(receiptHandle);
      saved++;
      console.log(`User saved: ${email}`);
    }
    if (!saved) return res.status(400).json({ msg: "User not verified" });
    return res.status(201).json({ msg: `${saved} user(s) saved` });
  } catch (error) {
    console.error(error);
    return res.status(500).json({ error: "Internal server error: " + error.message });
  }
};

const login = async(req, res)=>{
    try {
        const {password} = req.body || {}
        const input = typeof (req.body || {}).email === 'string' ? req.body.email.trim() : ''
        // Exact match first; otherwise a case-insensitive match on the whole value. The input is regex-escaped
        // and anchored, so "a.*@x.com" only matches the literal text "a.*@x.com". No collation (DocumentDB).
        const user = input && (await User.findOne({email: input}) ||
            await User.findOne({email: {$regex: `^${escapeRegex(input)}$`, $options: 'i'}}))
        if(!user){
            console.log('user does not exist');
            return res.status(401).send('Invalid email or password')
        }//this function is just for test, for production, detlete this function and just leave check for incorect pasword
        const passwordMatch = await bcrypt.compare(String(password), user.password)
        if(!passwordMatch){
            console.log('Password doesnt match');
            return res.status(401).send('Invalid email or password')
        }else{
            const payload = {
                email: user.email, name:user.name, role: user.role   // the stored email, exactly as in the database
            }
            const access_token = jwt.sign(payload, access_secret, {expiresIn: '10m'})
            const refresh_token = jwt.sign({email: user.email}, refresh_secret, {expiresIn: '1d'})
            res.cookie('jwt', refresh_token, { 
                httpOnly: true, 
                sameSite: 'None', secure: true, 
                maxAge: 24 * 60 * 60 * 1000 
                }
            )
            res.status(200).json({access_token, payload})
            // return res.redirect(200, 'http://localhost:9601/meal-api/v2/food/home-page') // for local development
        }
        
    } catch (error) {
        console.log(error);
        return res.status(500).send('Internal server Error '+ error)
    }
}

// GET /me: the signed-in user's profile. Looked up by the token's email, or by the Cognito sub that the
// post-confirmation Lambda stores as cognitoSub. The password hash is never returned.
const getMe = async(req, res)=>{
    try {
        const {email, sub} = req.user
        const filters = []
        if (email) filters.push({email})
        if (sub) filters.push({cognitoSub: sub})
        if (!filters.length) return res.status(401).send('Token has no email or sub')
        const user = await User.findOne({$or: filters}).select('-password').lean()
        if(!user){
            return res.status(404).send('No profile found for this account')
        }
        return res.status(200).json({user})
    } catch (error) {
        console.log(error);
        return res.status(500).send('Internal server Error')
    }
}

const getUserByID = async(req, res)=>{
    try {
        const id = req.params.id
        const user = await User.findById(id).select('-password')
        if(!user){
            console.log('No user found');
            return res.status(404).send('No user found')
        }
        return res.status(200).json({user})
    } catch (error) {
        if (error.name === 'CastError') return res.status(400).send(`Invalid ${error.path}`) // malformed id/value -> 400, not 500
        console.log(error);
        return res.status(500).send('Internal server Error '+ error)
    }
}

// change password route
const updatePassword = async(req, res)=>{
    try {
        const id = req.params.id
        const {oldPassword, newPassword, retypeNewPassword} = req.body
        const user = await User.findOne({_id: id})
        if(!(oldPassword) || !(newPassword) || !(retypeNewPassword)){
            return res.status(400).send('Please enter your new password')
        }
        if(!user){
            console.log('user not found')
            return res.status(404).send('No user found')
        }
        const isMatch = await bcrypt.compare(String(oldPassword), user.password);
        if (!isMatch) {
            return res.status(400).send("Incorrect old password");
        }
        if(!(newPassword === retypeNewPassword)){
            return res.status(400).send('Passwords do not match')
        }

        const hashedPassword = await bcrypt.hash(String(newPassword), 10)
        const updatedUser = await User.findOneAndUpdate({_id: id}, {password: hashedPassword }, {
            new:true,
            runValidators: true
        },)

            const {password, ...safeUser} = updatedUser.toObject() // never return the hash
            return res.status(200).json({"password updated": safeUser})

    } catch (error) {
        if (error.name === 'CastError') return res.status(400).send(`Invalid ${error.path}`) // malformed id/value -> 400, not 500
        console.log(error);
        return res.status(500).send('Internal server Error '+ error)
    }

}
// reset Password -forgotten password
const resetPassword = async(req, res)=>{
    try {
        const raw = (req.body || {}).email
        if (typeof raw !== 'string' || !raw.trim()) {
            return res.status(400).send('Please enter your email')
        }
        const email = raw.trim().toLowerCase()
        // Same answer whether or not the account exists, so the route cannot be used to find registered emails.
        const SAME_ANSWER = 'If an account exists for this email, a reset link has been sent.'
        const user = await User.findOne({email})
        if(!user){
            console.log('resetpassword: no account for the requested email') // server-side only
            return res.status(200).send(SAME_ANSWER)
        }
        try {
            await resetPasswordWithAWS(user)
            // await resetPasswordWithNodemailer(user)
            console.log('resetpassword: reset email sent')
        } catch (err) {
            console.error('resetpassword: sending the reset email failed:', err && (err.message || err.code || err)) // logged, not returned
        }
        return res.status(200).send(SAME_ANSWER)

    } catch (err) {
        console.error('resetpassword failed:', err && err.message);
        return res.status(500).send('Internal server Error')
    }



}
// signout route
const signOut = (req, res) => {
    if (req.session) {
      req.session.destroy(err => {
        if (err) {
          res.status(400).send('Unable to log out')
        } else {
          res.send('Logout successful')
        }
      });
    } else {
      res.end()
    }
}
module.exports = {
    getMe,
    register, saveUser, callSaveUser, 
    login, getUserByID, resetPassword, 
    updatePassword, signOut,
}

