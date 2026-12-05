// Cognito post-confirmation trigger: after a user confirms their email,
//  1) add them to the "user" group (the only role a self-signup can ever get)
//  2) write a profile record to DocumentDB (users collection) keyed by email, with their Cognito sub.
// AWS SDK v3 (ssm, cognito-idp) is provided by the nodejs20.x runtime; only `mongodb` is bundled.
const path = require('path');
const { SSMClient, GetParametersCommand } = require('@aws-sdk/client-ssm');
const { CognitoIdentityProviderClient, AdminAddUserToGroupCommand } = require('@aws-sdk/client-cognito-identity-provider');
const { MongoClient } = require('mongodb');

const ssm = new SSMClient({});
const cognito = new CognitoIdentityProviderClient({});
const PREFIX = process.env.SSM_PREFIX || '/meal-app/auth';
const NAMES = ['MONGO_DB_USERNAME', 'MONGO_DB_PASSWORD', 'MONGO_DB_HOST', 'MONGO_DB_NAME', 'DB_POST_MESSAGE'];

let cached; // reused across warm invocations so we only pay the connect cost on cold start

async function getDb() {
  if (cached) return cached;
  const res = await ssm.send(new GetParametersCommand({ Names: NAMES.map((n) => `${PREFIX}/${n}`), WithDecryption: true }));
  const p = Object.fromEntries(res.Parameters.map((x) => [x.Name.split('/').pop(), x.Value]));
  const missing = NAMES.filter((n) => !(n in p));
  if (missing.length) throw new Error(`Missing SSM parameters: ${missing.join(', ')}`);

  const uri = `mongodb://${encodeURIComponent(p.MONGO_DB_USERNAME)}:${encodeURIComponent(p.MONGO_DB_PASSWORD)}@${p.MONGO_DB_HOST}:27017/${p.MONGO_DB_NAME}?${p.DB_POST_MESSAGE}`;
  const tls = p.DB_POST_MESSAGE.includes('tls=true') ? { tls: true, tlsCAFile: path.join(__dirname, 'global-bundle.pem') } : {};
  const client = new MongoClient(uri, { retryWrites: false, serverSelectionTimeoutMS: 3000, ...tls });
  await client.connect();
  cached = client.db(p.MONGO_DB_NAME);
  return cached;
}

exports.handler = async (event) => {
  // Also fires after "forgot password" confirmations: only act on real sign-up confirmations.
  if (event.triggerSource !== 'PostConfirmation_ConfirmSignUp') return event;

  const attrs = event.request.userAttributes;
  const email = attrs.email;
  const sub = attrs.sub;
  const name = attrs.name || email.split('@')[0];

  // 1) group (idempotent)
  await cognito.send(new AdminAddUserToGroupCommand({ UserPoolId: event.userPoolId, Username: event.userName, GroupName: 'user' }));

  // 2) profile record (idempotent upsert; no password is ever stored: Cognito owns credentials)
  const now = new Date();
  const db = await getDb();
  await db.collection('users').updateOne(
    { email },
    { $setOnInsert: { email, name, role: 'user', uniqueUser: `user-${sub.slice(0, 8)}`, cognitoSub: sub, createdAt: now }, $set: { updatedAt: now } },
    { upsert: true }
  );

  console.log(JSON.stringify({ msg: 'user provisioned', sub, group: 'user' })); // no email/password in logs
  return event;
};
