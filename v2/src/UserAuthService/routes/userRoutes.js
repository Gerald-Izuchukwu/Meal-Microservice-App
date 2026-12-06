const express = require('express')
const router = express.Router()
const {
    register, saveUser, callSaveUser, 
    login, resetPassword, updatePassword, 
    getUserByID, signOut, getMe,
} = require('../controllers/UserContrl')
const {isAuthenticated, isSelfOrAdmin} = require('../isAuthenticated')

router.route('/register').post(register)
router.route('/saveuser').post(saveUser).get(callSaveUser)
router.route('/login').post(login)
router.route('/resetpassword').post(resetPassword)
router.route('/logout').delete(signOut)
router.route('/me').get(isAuthenticated, getMe)   // before /:id so "me" is not read as an id
router.route('/:id').get(isAuthenticated, isSelfOrAdmin, getUserByID).put(isAuthenticated, isSelfOrAdmin, updatePassword)



module.exports = router