const AWS = require('aws-sdk')

const ses = new AWS.SES({region: process.env.AWS_REGION})

const listIdentities = () =>{
    AWS.config.getCredentials(function(err){
        if(err){
            console.log(err.stack)
        }

    })
    return new Promise((resolve, reject)=>{
        ses.listIdentities((err, data)=>{
            if(err){
                console.log(err)
                reject(err)
            }
            resolve(data.Identities)
        })
    })

}

// checks if the email Address identity status is verified or not verified on SES
const checkVerifiedEmail = (emailAddress)=>{
    return new Promise((resolve, reject)=>{
        const params = {
            Identities : [emailAddress]
        }
        ses.getIdentityVerificationAttributes(params, (err, data)=>{
            if(err){
                console.log(err)
                reject(err)
            }
            const verificationAttributes = data.VerificationAttributes[emailAddress]
            if(verificationAttributes.VerificationStatus === 'Success'){
                resolve(true)
            }else{
                resolve(false)
            }
        })
    })
}

module.exports = {ses, listIdentities, checkVerifiedEmail}