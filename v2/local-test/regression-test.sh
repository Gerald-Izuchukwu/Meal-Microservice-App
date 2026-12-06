#!/usr/bin/env bash
# Regression test for the product and order fixes (local stack only, no AWS).
# Run from v2/ after: docker compose -f docker-compose.local.yml up --build -d
#
# Product (through the gateway :8084): add-to-cart, add-food (Drinks / Drink alias, validation),
#   missing ?type= on get-food-type, discountedFoods, GET /:id and PUT /:id.
# Order (directly on :9600, not routed by the gateway): getPendingOrder only shows the caller's orders,
#   a non-owner cannot mark an order received, updateOrder ignores fields other than address/isCanceled,
#   401 for a missing or bad token.
# Auth: register hardening (role, validation, hashed password on the queue, login after the queue path),
#   same resetpassword answer for known and unknown emails, legacy routes 404 in Cognito mode.
# Delivery: acceptOrder 409 for a second agent, pending deliveries without customer email or food.
# Not found -> 404; Dish items saved with type "Dish".
# Login matches the email case-insensitively (escaped, anchored regex); the UI's delivery mapping runs on real data.
set -euo pipefail
C=(docker compose -f docker-compose.local.yml)
G=${GATEWAY:-http://localhost:8084}
O=${ORDER_URL:-http://localhost:9600}
PW='Passw0rd!'                    # local test users only (same as smoke-test.sh)
TAG="regtest-$(date +%s)-$RANDOM"
pass=0; fail=0
ok()  { echo "  PASS $1"; pass=$((pass+1)); }
bad() { echo "  FAIL $1"; fail=$((fail+1)); }
j()   { node -e "let s='';process.stdin.on('data',d=>s+=d).on('end',()=>{let o;try{o=JSON.parse(s)}catch(e){o={}};let v;try{v=($1)}catch(e){v=''};console.log(v===undefined?'':v)})"; }
code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
# req <method> <url> <token|-> [json body]  -> prints "<status> <body>" (body on one line)
req() {
  local m=$1 u=$2 t=$3 b=${4:-}; local args=(-s -X "$m" "$u" -w '\n%{http_code}')
  [ "$t" != - ] && args+=(-H "Authorization: Bearer $t")
  [ -n "$b" ] && args+=(-H 'Content-Type: application/json' -d "$b")
  local out; out=$(curl "${args[@]}"); printf '%s %s' "${out##*$'\n'}" "${out%$'\n'*}" | tr '\n' ' '
}
expect() { # <label> <expected status> <"status body">
  local got=${3%% *}; [ "$got" = "$2" ] && ok "$1 -> $2" || bad "$1 -> $got (expected $2): ${3#* }"
}

echo "0) test users straight in Mongo (legacy login)"
"${C[@]}" exec -T auth node -e "
const mk=async(name,email,role)=>{const U=require('./models/UserModel');if(await U.findOne({email}))return;await U.create({name,email,password:process.argv[1],role})};
require('./database/db')().then(async()=>{await mk('Cust','cust@test.com','user');await mk('Cust2','cust2@test.com','user');await mk('Admin','admin@test.com','admin');await mk('Agent','agent@test.com','delivery-agent');await mk('Agent2','agent2@test.com','delivery-agent');process.exit(0)})" "$PW" >/dev/null
login() { curl -fsS -X POST "$G/meal-api/v2/auth/login" -H 'Content-Type: application/json' -d "{\"email\":\"$1\",\"password\":\"$PW\"}" | j 'o.access_token'; }
CUST=$(login cust@test.com); CUST2=$(login cust2@test.com); ADMIN=$(login admin@test.com)
AGENT=$(login agent@test.com); AGENT2=$(login agent2@test.com)
[ -n "$CUST" ] && [ -n "$CUST2" ] && [ -n "$ADMIN" ] && [ -n "$AGENT" ] && [ -n "$AGENT2" ] && ok "logins" || { bad "logins"; exit 1; }
IDS=$(curl -fsS "$G/meal-api/v2/food/get-food" | j 'JSON.stringify(Object.values(o.food[0]).flatMap(g=>Object.values(g)).slice(0,2).map(f=>f._id))')
[ "$IDS" != "[]" ] || { bad "menu is empty (run smoke-test.sh first to seed it)"; exit 1; }

echo "1) add-to-cart"
expect "add-to-cart with ids"                 200 "$(req POST "$G/meal-api/v2/food/add-to-cart" "$CUST" "{\"ids\":$IDS}")"
expect "add-to-cart again, same user"         200 "$(req POST "$G/meal-api/v2/food/add-to-cart" "$CUST" "{\"ids\":$IDS}")"
expect "add-to-cart without ids"              400 "$(req POST "$G/meal-api/v2/food/add-to-cart" "$CUST" '{}')"
expect "add-to-cart with empty ids"           400 "$(req POST "$G/meal-api/v2/food/add-to-cart" "$CUST" '{"ids":[]}')"
expect "add-to-cart with ids not an array"    400 "$(req POST "$G/meal-api/v2/food/add-to-cart" "$CUST" '{"ids":"abc"}')"

echo "2) add-food: Drinks and the Drink alias"
for t in Drinks Drink; do
  r=$(req POST "$G/meal-api/v2/food/add-food" "$ADMIN" "{\"name\":\"$TAG-$t\",\"price\":500,\"type\":\"$t\"}")
  expect "add-food type $t" 201 "$r"
  id=$(printf '%s' "${r#* }" | j 'o.food._id'); st=$(printf '%s' "${r#* }" | j 'o.food.type')
  [ "$st" = Drinks ] && ok "type $t saved as Drinks" || bad "type $t saved as '$st'"
  rb=$(curl -s "$G/meal-api/v2/food/$id?type=Drinks" -H "Authorization: Bearer $CUST" | j 'o.food.type')
  [ "$rb" = Drinks ] && ok "type $t reads back as Drinks" || bad "type $t read back as '$rb'"
  curl -s -o /dev/null -X DELETE "$G/meal-api/v2/food/$id?type=Drinks" -H "Authorization: Bearer $ADMIN"   # clean up
done

echo "3) add-food validation"
expect "add-food missing price"               400 "$(req POST "$G/meal-api/v2/food/add-food" "$ADMIN" "{\"name\":\"$TAG-x\",\"type\":\"Drinks\"}")"
expect "add-food negative price"              400 "$(req POST "$G/meal-api/v2/food/add-food" "$ADMIN" "{\"name\":\"$TAG-x\",\"type\":\"Drinks\",\"price\":-1}")"
expect "add-food non-numeric price"           400 "$(req POST "$G/meal-api/v2/food/add-food" "$ADMIN" "{\"name\":\"$TAG-x\",\"type\":\"Drinks\",\"price\":\"abc\"}")"
expect "add-food missing name"                400 "$(req POST "$G/meal-api/v2/food/add-food" "$ADMIN" '{"type":"Drinks","price":1}')"
expect "add-food Dish without description"    400 "$(req POST "$G/meal-api/v2/food/add-food" "$ADMIN" "{\"name\":\"$TAG-dish\",\"type\":\"Dish\",\"price\":1}")"
expect "add-food missing body"                400 "$(req POST "$G/meal-api/v2/food/add-food" "$ADMIN")"

echo "4) missing ?type="
expect "get-food-type without type"           400 "$(req GET "$G/meal-api/v2/food/get-food-type" -)"
expect "discountedFoods without type"         400 "$(req GET "$G/meal-api/v2/food/discountedFoods" -)"
FID=$(printf '%s' "$IDS" | j 'o[0]')
expect "GET /food/:id without type"           400 "$(req GET "$G/meal-api/v2/food/$FID" "$CUST")"
expect "PUT /food/:id without type"           400 "$(req PUT "$G/meal-api/v2/food/$FID" "$ADMIN" '{"discount":false}')"

echo "5) order service authorization (direct on :9600)"
buy() { curl -fsS -X POST "$G/meal-api/v2/food/buy-food" -H "Authorization: Bearer $1" -H 'Content-Type: application/json' -d "{\"ids\":$IDS}" | j 'o.data._id'; }
A=$(buy "$CUST"); B=$(buy "$CUST2")
[ -n "$A" ] && [ -n "$B" ] && ok "one order each for cust and cust2" || { bad "could not place the test orders"; exit 1; }
users=$(curl -fsS "$O/meal-api/v2/order/getPendingOrder" -H "Authorization: Bearer $CUST2" | j '[...new Set(o.pendingOrder.map(x=>x.user))].join(",")')
[ "$users" = cust2@test.com ] && ok "cust2 sees only own pending orders" || bad "cust2 pending orders belong to: '$users'"
seen=$(curl -fsS "$O/meal-api/v2/order/getPendingOrder" -H "Authorization: Bearer $ADMIN" | A="$A" node -e "let s='';process.stdin.on('data',d=>s+=d).on('end',()=>console.log(JSON.parse(s).pendingOrder.some(x=>x._id===process.env.A)?'yes':'no'))")
[ "$seen" = yes ] && ok "admin sees other users' pending orders" || bad "admin did not see cust's pending order"
r=$(req POST "$O/meal-api/v2/order/receivedOrder/$A" "$CUST2")
expect "non-owner marks cust's order received" 404 "$r"
[ "$(printf '%s' "${r#* }" | j 'o.message')" = "Order not found" ] && ok "non-owner gets 'Order not found'" || bad "non-owner body: ${r#* }"
expect "missing order id marked received"     404 "$(req POST "$O/meal-api/v2/order/receivedOrder/000000000000000000000000" "$CUST2")"
dl=$(curl -fsS "$O/meal-api/v2/order/myOrders/$A" -H "Authorization: Bearer $CUST" | j 'o.order.delivered')
[ "$dl" = false ] && ok "cust's order still not delivered" || bad "cust's order delivered=$dl after a non-owner call"
old=$(curl -fsS "$O/meal-api/v2/order/myOrders/$A" -H "Authorization: Bearer $CUST" | j 'o.order.totalPrice')
r=$(req PUT "$O/meal-api/v2/order/myOrders/$A" "$CUST" "{\"totalPrice\":1,\"user\":\"evil@test.com\",\"delivered\":true,\"address\":\"$TAG street\"}")
expect "updateOrder with address + forbidden fields" 201 "$r"
now=$(curl -fsS "$O/meal-api/v2/order/myOrders/$A" -H "Authorization: Bearer $CUST" | j '[o.order.totalPrice,o.order.user,o.order.delivered,o.order.address].join("|")')
[ "$now" = "$old|cust@test.com|false|$TAG street" ] && ok "totalPrice, user, delivered ignored; address updated" || bad "after update: $now (totalPrice was $old)"
expect "updateOrder with only forbidden fields" 400 "$(req PUT "$O/meal-api/v2/order/myOrders/$A" "$CUST" '{"totalPrice":1}')"
expect "owner marks own order received"       200 "$(req POST "$O/meal-api/v2/order/receivedOrder/$A" "$CUST")"

NONE=000000000000000000000000
echo "6) legacy register hardening"
expect "register short password"              400 "$(req POST "$G/meal-api/v2/auth/register" - '{"name":"X","email":"short@test.com","password":"abc"}')"
expect "register bad email"                   400 "$(req POST "$G/meal-api/v2/auth/register" - '{"name":"X","email":"not-an-email","password":"longenough1"}')"
expect "register missing name"                400 "$(req POST "$G/meal-api/v2/auth/register" - '{"email":"x@test.com","password":"longenough1"}')"
expect "register missing body"                400 "$(req POST "$G/meal-api/v2/auth/register" -)"
# Queue path without SES: the register and saveuser handlers run in the auth container with the two SES
# helpers stubbed (SES needs a real AWS account). The USER queue, Mongo, the model hook and bcrypt are real.
QEMAIL="$TAG@Test.com"; QPW="Queue-Passw0rd-$RANDOM"
qres=$("${C[@]}" exec -T auth node -e "
const EMAIL=process.argv[1].toLowerCase(), PW=process.argv[2];
const stub=(rel,exp)=>{const f=require.resolve(rel);require.cache[f]={id:f,filename:f,loaded:true,exports:exp}};
stub('./services/authService.js',{registerServiceWithAWS:async()=>({success:true,emailVerificationRequired:true})});
stub('./utils/aws.js',{ses:{},listIdentities:async()=>[EMAIL],checkVerifiedEmail:async()=>true});
const m=require('mongoose');const bcrypt=require('bcryptjs');const U=require('./models/UserModel');
const {register,saveUser}=require('./controllers/UserContrl');
const {SQSClient,ReceiveMessageCommand,ChangeMessageVisibilityCommand}=require('@aws-sdk/client-sqs');
const call=(fn,req)=>new Promise(r=>{const res={c:200,status(c){this.c=c;return this},send(b){r({status:this.c,body:b})},json(b){r({status:this.c,body:b})}};fn(req,res)});
require('./database/db')().then(async()=>{
  const out={};
  out.register=(await call(register,{body:{name:'Queue User',email:process.argv[1],password:PW,role:'admin'}})).status;
  const sqs=new SQSClient({region:process.env.AWS_REGION});const Q=process.env.SQS_USER_QUEUE_URL;
  const r=await sqs.send(new ReceiveMessageCommand({QueueUrl:Q,MaxNumberOfMessages:10,WaitTimeSeconds:2,VisibilityTimeout:5}));
  const mine=(r.Messages||[]).find(x=>JSON.parse(x.Body).user.email===EMAIL);
  const qp=mine?JSON.parse(mine.Body).user.password:'';
  out.queued=!!mine; out.queuedPlain=qp===PW; out.queuedHash=/^\\\$2[aby]\\\$/.test(qp); out.queuedRole=mine?JSON.parse(mine.Body).user.role:'';
  for(const x of r.Messages||[]) await sqs.send(new ChangeMessageVisibilityCommand({QueueUrl:Q,ReceiptHandle:x.ReceiptHandle,VisibilityTimeout:0}));
  out.save=(await call(saveUser,{})).status;
  const u=await U.findOne({email:EMAIL}).lean();
  out.role=u&&u.role; out.onceHashed=!!u&&await bcrypt.compare(PW,u.password);
  console.log(JSON.stringify(out));await m.disconnect();process.exit(0)})" "$QEMAIL" "$QPW" | tail -1)
[ "$(printf '%s' "$qres" | j 'o.register')" = 200 ] && ok "queue path: register -> 200" || bad "queue path register: $qres"
[ "$(printf '%s' "$qres" | j 'o.queued&&!o.queuedPlain&&o.queuedHash')" = true ] && ok "queued password is a bcrypt hash, not plain text" || bad "queued password check: $qres"
[ "$(printf '%s' "$qres" | j 'o.queuedRole')" = user ] && ok "role admin in register is queued as user" || bad "queued role: $qres"
[ "$(printf '%s' "$qres" | j 'o.save')" = 201 ] && ok "queue path: saveuser -> 201" || bad "queue path saveuser: $qres"
[ "$(printf '%s' "$qres" | j 'o.role')" = user ] && ok "saved role is user (admin ignored)" || bad "saved role: $qres"
[ "$(printf '%s' "$qres" | j 'o.onceHashed')" = true ] && ok "stored hash matches the original password (hashed once)" || bad "stored hash: $qres"
r=$(req POST "$G/meal-api/v2/auth/login" - "{\"email\":\"$(printf '%s' "$QEMAIL" | tr 'A-Z' 'a-z')\",\"password\":\"$QPW\"}")
expect "queue-registered user logs in with the original password" 200 "$r"
[ "$(printf '%s' "${r#* }" | j 'o.payload.role')" = user ] && ok "login payload role is user" || bad "login payload role: $(printf '%s' "${r#* }" | j 'o.payload.role')"
LB=$(printf '{"email":"cust@test.com","password":"%s"}' "$PW")
expect "smoke-style User.create user still logs in (hashed once)" 200 "$(req POST "$G/meal-api/v2/auth/login" - "$LB")"

echo "7) resetpassword: same answer for known and unknown emails"
k=$(req POST "$G/meal-api/v2/auth/resetpassword" - '{"email":"cust@test.com"}')
u=$(req POST "$G/meal-api/v2/auth/resetpassword" - "{\"email\":\"nobody-$TAG@test.com\"}")
[ "${k%% *}" = 200 ] && [ "$k" = "$u" ] && ok "known and unknown email: same 200 and body" || bad "known: $k | unknown: $u"
expect "resetpassword without email"          400 "$(req POST "$G/meal-api/v2/auth/resetpassword" - '{}')"

echo "8) order service: 401 for a missing or bad token"
for path in "GET myOrders" "GET myOrders/$NONE" "PUT myOrders/$NONE" "DELETE myOrders/$NONE" "DELETE myOrders" "POST receivedOrder/$NONE" "GET getPendingOrder"; do
  m=${path%% *}; u=${path#* }
  expect "$m /order/$u no token"   401 "$(req "$m" "$O/meal-api/v2/order/$u" -)"
  expect "$m /order/$u bad token"  401 "$(req "$m" "$O/meal-api/v2/order/$u" not-a-jwt)"
done
expect "order route with 'Bearer' and no token" 401 "$(curl -s -o /dev/null -w '%{http_code} -' "$O/meal-api/v2/order/myOrders" -H 'Authorization: Bearer')"

echo "9) delivery: acceptOrder 409 for a second agent, pending list without customer data"
buy "$CUST" >/dev/null; sleep 3
DQ=$(curl -fsS "$G/meal-api/v2/delivery/getPendingOrder" -H "Authorization: Bearer $AGENT")
DID=$(printf '%s' "$DQ" | j '(o.pendingOrder.filter(x=>!x.Order.isAssigned).at(-1)||{})._id')
[ -n "$DID" ] && ok "found an unassigned delivery" || { bad "no unassigned delivery: $DQ"; exit 1; }
expect "agent accepts"                        200 "$(req PUT "$G/meal-api/v2/delivery/acceptOrder/$DID" "$AGENT")"
expect "same agent accepts again"             200 "$(req PUT "$G/meal-api/v2/delivery/acceptOrder/$DID" "$AGENT")"
# the UI's own mapping (src/UI/src/deliveryQueue.js) against the real response
um=$(curl -fsS "$G/meal-api/v2/delivery/getPendingOrder" -H "Authorization: Bearer $AGENT" | node "$(dirname "$0")/ui-delivery-mapping.mjs" agent@test.com) && ok "UI delivery mapping on the real getPendingOrder response" || bad "UI delivery mapping"
printf '%s\n' "$um" | grep FAIL || true
r=$(req PUT "$G/meal-api/v2/delivery/acceptOrder/$DID" "$AGENT2")
expect "second agent accepts"                 409 "$r"
[ "${r#* }" = "Order already assigned " ] || [ "${r#* }" = "Order already assigned" ] && ok "409 body 'Order already assigned'" || bad "409 body: ${r#* }"
DQ=$(curl -fsS "$G/meal-api/v2/delivery/getPendingOrder" -H "Authorization: Bearer $AGENT")
leak=$(printf '%s' "$DQ" | j 'o.pendingOrder.some(x=>x.Order&&(("user" in x.Order)||("food" in x.Order)))||JSON.stringify(o).includes("cust")')
[ "$leak" = false ] && ok "pending deliveries have no customer email and no food items" || bad "pending deliveries still expose customer data"
keys=$(printf '%s' "$DQ" | j 'Object.keys(o.pendingOrder[0]).sort().join(",")+"|"+Object.keys(o.pendingOrder[0].Order).sort().join(",")')
[ "$keys" = "Address,Delivered,DeliveredBy,EstimatedDeliveryTime,Order,PaymentOnDelivery,_id|assignedTo,isAssigned,totalPrice" ] && ok "pending delivery fields are exactly the allowed ones" || bad "pending delivery fields: $keys"
r=$(req POST "$G/meal-api/v2/delivery/deliveryComplete/$DID" "$AGENT")
expect "assigned agent completes the delivery" 200 "$r"
[ "$(printf '%s' "${r#* }" | j '("user" in o.completedOrder.Order)||("food" in o.completedOrder.Order)')" = false ] && ok "deliveryComplete response has no customer email or food items" || bad "deliveryComplete response exposes customer data"
[ "$(curl -s -X POST "$G/meal-api/v2/delivery/saveOrder" -H "Authorization: Bearer $CUST" | j 'o.msg')" = "Delivery Service is Listening for Orders to be saved" ] && ok "saveOrder message typo fixed" || bad "saveOrder message"

echo "10) not found -> 404"
expect "GET /auth/:id unknown (admin)"        404 "$(req GET "$G/meal-api/v2/auth/$NONE" "$ADMIN")"
r=$(req PUT "$G/meal-api/v2/auth/$NONE" "$ADMIN" '{"oldPassword":"a","newPassword":"b","retypeNewPassword":"b"}')
expect "PUT /auth/:id unknown (admin)"        404 "$r"
[ "${r#* }" = "No user found " ] || [ "${r#* }" = "No user found" ] && ok "PUT /auth/:id unknown says 'No user found'" || bad "PUT /auth/:id body: ${r#* }"
expect "GET /food/:id unknown"                404 "$(req GET "$G/meal-api/v2/food/$NONE?type=Soup" "$CUST")"
expect "DELETE /food/:id unknown"             404 "$(req DELETE "$G/meal-api/v2/food/$NONE?type=Soup" "$ADMIN")"
B2=$(buy "$CUST2")
for m in GET PUT DELETE; do
  expect "$m /order/myOrders/:id missing"     404 "$(req "$m" "$O/meal-api/v2/order/myOrders/$NONE" "$CUST" '{"address":"x"}')"
  expect "$m /order/myOrders/:id other user"  404 "$(req "$m" "$O/meal-api/v2/order/myOrders/$B2" "$CUST" '{"address":"x"}')"
done

echo "11) Dish items saved with type Dish"
r=$(req POST "$G/meal-api/v2/food/add-food" "$ADMIN" "{\"name\":\"$TAG-dish\",\"description\":\"$TAG dish\",\"price\":1500,\"type\":\"Dish\"}")
expect "add-food Dish"                        201 "$r"
DISH=$(printf '%s' "${r#* }" | j 'o.food._id')
[ "$(curl -s "$G/meal-api/v2/food/$DISH?type=Dish" -H "Authorization: Bearer $CUST" | j 'o.food.type')" = Dish ] && ok "Dish reads back with type Dish" || bad "Dish type on read-back"
curl -s -o /dev/null -X DELETE "$G/meal-api/v2/food/$DISH?type=Dish" -H "Authorization: Bearer $ADMIN"

echo "12) login email case and regex input"
CAPS="Caps.User-$TAG@Test.COM"; VICT="vXctim$TAG@x.com"
"${C[@]}" exec -T auth node -e "
const U=require('./models/UserModel');
require('./database/db')().then(async()=>{await U.create({name:'Caps',email:process.argv[1],password:process.argv[3],role:'user'});await U.create({name:'Victim',email:process.argv[2],password:process.argv[3],role:'user'});process.exit(0)})" "$CAPS" "$VICT" "$PW" >/dev/null
lcase=$(printf '%s' "$CAPS" | tr 'A-Z' 'a-z'); ucase=$(printf '%s' "$CAPS" | tr 'a-z' 'A-Z')
for e in "$CAPS" "$lcase" "$ucase" "  $lcase  "; do
  r=$(req POST "$G/meal-api/v2/auth/login" - "$(printf '{"email":"%s","password":"%s"}' "$e" "$PW")")
  expect "login as '$e'" 200 "$r"
  te=$(printf '%s' "${r#* }" | j 'JSON.parse(Buffer.from(o.access_token.split(".")[1],"base64url")).email')
  [ "$te" = "$CAPS" ] && ok "token email is the stored value" || bad "token email '$te' (stored '$CAPS')"
done
for e in "v.ctim$TAG@x.com" "v.*@x.com" ".*" "^vXctim$TAG@x.com" "VXCTIM$TAG@X.COM.*"; do
  expect "login as regex-looking '$e' does not match the victim" 401 "$(req POST "$G/meal-api/v2/auth/login" - "$(printf '{"email":"%s","password":"%s"}' "$e" "$PW")")"
done
expect "login with an operator object as email" 401 "$(req POST "$G/meal-api/v2/auth/login" - "$(printf '{"email":{"$ne":null},"password":"%s"}' "$PW")")"
expect "login victim with its real email still works" 200 "$(req POST "$G/meal-api/v2/auth/login" - "$(printf '{"email":"%s","password":"%s"}' "$VICT" "$PW")")"

echo "13) delivery unknown vs malformed id; DELETE /food/:id without type"
expect "acceptOrder unknown id"               404 "$(req PUT "$G/meal-api/v2/delivery/acceptOrder/$NONE" "$AGENT")"
expect "acceptOrder malformed id"             400 "$(req PUT "$G/meal-api/v2/delivery/acceptOrder/not-an-id" "$AGENT")"
expect "deliveryComplete unknown id"          404 "$(req POST "$G/meal-api/v2/delivery/deliveryComplete/$NONE" "$AGENT")"
r=$(req POST "$G/meal-api/v2/delivery/deliveryComplete/not-an-id" "$AGENT")
expect "deliveryComplete malformed id"        400 "$r"
[ "${r#* }" = "Invalid _id" ] && ok "malformed id body 'Invalid _id'" || bad "malformed id body: ${r#* }"
r=$(req DELETE "$G/meal-api/v2/food/$NONE" "$ADMIN")
expect "DELETE /food/:id without type"        400 "$r"
[ "${r#* }" = "Please provide a valid food type" ] && ok "DELETE without type says 'Please provide a valid food type'" || bad "DELETE without type body: ${r#* }"

echo "14) legacy routes: work in legacy mode, 404 in Cognito mode"
nc() { printf '%s' "${1#* }" | grep -q '^<!DOCTYPE html>.*Cannot ' && echo unknown || echo handled; }
[ "$(nc "$(req POST "$G/meal-api/v2/auth/login" - "{\"email\":\"cust@test.com\",\"password\":\"$PW\"}")")" = handled ] && ok "legacy: POST /login reaches the handler" || bad "legacy: POST /login"
[ "$(nc "$(req POST "$G/meal-api/v2/auth/register" - '{}')")" = handled ] && ok "legacy: POST /register reaches the handler" || bad "legacy: POST /register"
[ "$(nc "$(req POST "$G/meal-api/v2/auth/saveuser" -)")" = handled ] && ok "legacy: POST /saveuser reaches the handler" || bad "legacy: POST /saveuser"
[ "$(nc "$(req GET "$G/meal-api/v2/auth/saveuser" -)")" = handled ] && ok "legacy: GET /saveuser reaches the handler" || bad "legacy: GET /saveuser"
[ "$(nc "$(req POST "$G/meal-api/v2/auth/resetpassword" - '{"email":"nobody@test.com"}')")" = handled ] && ok "legacy: POST /resetpassword reaches the handler" || bad "legacy: POST /resetpassword"
# One extra auth container in Cognito mode (dummy pool/client ids, not secrets), on a spare host port.
CN=v2-auth-cognito-test; CA=http://localhost:9612/meal-api/v2/auth
docker rm -f "$CN" >/dev/null 2>&1 || true
trap 'docker rm -f "$CN" >/dev/null 2>&1 || true' EXIT
"${C[@]}" run -d --rm --no-deps --name "$CN" -p 9612:9602 -e AUTH_MODE=cognito \
  -e COGNITO_USER_POOL_ID=us-east-1_dummy0000 -e COGNITO_APP_CLIENT_ID=dummyclient0000 auth >/dev/null
for _ in $(seq 1 30); do [ "$(code "$CA/health")" = 200 ] && break; sleep 1; done
expect "cognito: GET /health"                 200 "$(req GET "$CA/health" -)"
expect "cognito: GET /me without a token"     401 "$(req GET "$CA/me" -)"
for path in "POST login" "POST register" "POST saveuser" "GET saveuser" "POST resetpassword"; do
  m=${path%% *}; u=${path#* }; r=$(req "$m" "$CA/$u" - '{"email":"cust@test.com","password":"x"}')
  [ "${r%% *}" = 404 ] && [ "$(nc "$r")" = unknown ] && ok "cognito: $m /$u -> 404 unknown route" || bad "cognito: $m /$u -> ${r:0:80}"
done
docker rm -f "$CN" >/dev/null 2>&1 || true

echo; echo "Result: $pass passed, $fail failed"
[ "$fail" = 0 ]
