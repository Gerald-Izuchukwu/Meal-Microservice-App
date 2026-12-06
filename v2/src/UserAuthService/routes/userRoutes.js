const express = require('express')
const router = express.Router()
const {
    register, saveUser, callSaveUser, 
    login, resetPassword, updatePassword, 
    getUserByID, signOut, getMe,
} = require('../controllers/UserContrl')
const {isAuthenticated, isSelfOrAdmin, legacyOnly} = require('../isAuthenticated')

// legacy flow only: 404 (as an unknown route) unless AUTH_MODE=legacy. In Cognito mode the UI never calls these.
router.route('/register').post(legacyOnly, register)
router.route('/saveuser').post(legacyOnly, saveUser).get(legacyOnly, callSaveUser)
router.route('/login').post(legacyOnly, login)
router.route('/resetpassword').post(legacyOnly, resetPassword)
router.route('/logout').delete(signOut)
router.route('/me').get(isAuthenticated, getMe)   // before /:id so "me" is not read as an id
router.route('/:id').get(isAuthenticated, isSelfOrAdmin, getUserByID).put(isAuthenticated, isSelfOrAdmin, updatePassword)



module.exports = router