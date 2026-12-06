const mongoose = require('mongoose')
const bcrypt = require('bcryptjs')
const moniker = require('moniker')
const { generateUsername } = require("unique-username-generator");


const UserSchema = new mongoose.Schema({
    name: {
        type: String,
        required: true,
        unique: false,

    },
    role:{
        type:String,
        required: true,
        enum:['admin', 'user', 'delivery-agent'],
        default: 'user'
    },

    uniqueUser: {
        type: String,
        required: false,
        default: generateUniqueUser()
    },
    email: {
        type:String,
        unique: true,
        required: true
    },
    password:{
        type: String,
        required: true
    }
}, {
    timestamps: true
})
  



UserSchema.pre('save', async function () {
  if (!this.isModified('password')) return; // guard from callback version
  if (this.$locals.passwordIsHash) return;  // already hashed by register (queue path): hash exactly once
  const salt = await bcrypt.genSalt(10);
  this.password = await bcrypt.hash(this.password, salt);
});

// A bcrypt hash: $2a$/$2b$/$2y$, cost, 53 chars of salt + hash
const BCRYPT_HASH = /^\$2[aby]\$\d{2}\$[./A-Za-z0-9]{53}$/
// Creates a user whose password is already a bcrypt hash (register hashes before queueing).
// A plain password (e.g. a message queued before this change) still goes through the hook as usual.
UserSchema.statics.createFromQueued = function (data) {
  const doc = new this(data)
  if (typeof data.password === 'string' && BCRYPT_HASH.test(data.password)) doc.$locals.passwordIsHash = true
  return doc.save()
}

function generateUniqueUser(){
    const userName = generateUsername('-', 3)
    return userName
}

const User = mongoose.model('User', UserSchema)
module.exports = User