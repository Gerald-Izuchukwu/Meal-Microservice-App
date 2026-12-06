#!/usr/bin/env bash
# End-to-end test against the deployed app, through CloudFront (UI from S3, /meal-api/v2/* proxied to the ALB). Signs in through Cognito (USER_PASSWORD_AUTH) and sends the
# ID token as the Bearer token, because product and delivery verify Cognito ID tokens (AUTH_MODE=cognito).
#
# Before the first run after `terraform apply`:
#   1. ./seed-aws.sh              menu items in DocumentDB
#   2. ./cognito-seed-users.sh    the Cognito test users cust/agent/admin@test.com in their groups
#   3. ./deploy-ui.sh             the UI build and config.json in the S3 bucket
#      (or run this script with SEED_USERS=1 to do step 2 first; re-running it is safe)
#
# Usage: ./smoke-test-aws.sh                       reads the CloudFront domain, ALB DNS name, user pool and app client from terraform output
#        SEED_USERS=1 ./smoke-test-aws.sh          create/refresh the Cognito test users first
#        GATEWAY=https://xxxx.cloudfront.net ALB=http://alb-dns COGNITO_USER_POOL_ID=... COGNITO_APP_CLIENT_ID=... ./smoke-test-aws.sh
#        TEST_PASSWORD=...                         if the users were seeded with a non-default password
# Passwords and tokens are never printed.
set -euo pipefail
REGION=${REGION:-us-east-1}
HERE=$(cd "$(dirname "$0")" && pwd)
TF_DIR="$HERE/../infra/terraform/infrastructure"
POOL_ID=${COGNITO_USER_POOL_ID:-$(cd "$TF_DIR" && terraform output -raw cognito_user_pool_id)}
CLIENT_ID=${COGNITO_APP_CLIENT_ID:-$(cd "$TF_DIR" && terraform output -raw cognito_app_client_id)}
PW=${TEST_PASSWORD:-Passw0rd123}   # same default as cognito-seed-users.sh
export TEST_PASSWORD="$PW"          # so the seed step below uses the same password
if [ "${SEED_USERS:-0}" = 1 ]; then
  echo "0) seeding Cognito test users"
  "$HERE/cognito-seed-users.sh" "$POOL_ID"
fi
if [ -z "${GATEWAY:-}" ]; then
  GATEWAY="https://$(cd "$TF_DIR" && terraform output -raw cloudfront_domain_name)"
fi
if [ -z "${ALB:-}" ]; then
  ALB="http://$(cd "$TF_DIR" && terraform output -raw alb_dns_name)"
fi
G=$GATEWAY
echo "Gateway (CloudFront): $G"
j() { node -e "let s='';process.stdin.on('data',d=>s+=d).on('end',()=>{const o=JSON.parse(s);console.log($1)})"; }
pass=0; fail=0
ok()  { echo "  PASS $1"; pass=$((pass+1)); }
bad() { echo "  FAIL $1"; fail=$((fail+1)); }
code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }

echo "1) service health through CloudFront -> ALB path rules"
for p in auth food delivery; do
  [ "$(code "$G/meal-api/v2/$p/health")" = 200 ] && ok "$p health" || bad "$p health"
done
echo "2) UI from S3 through CloudFront"
[ "$(code "$G/")" = 200 ] && ok "UI /" || bad "UI / (deployed? run ./deploy-ui.sh)"
[ "$(code "$G/some/client/route")" = 200 ] && ok "client-side route -> index.html (SPA fallback)" || bad "client-side route should serve index.html"
[ "$(code "http${G#https}/")" = 301 ] && ok "HTTP redirects to HTTPS" || bad "HTTP should redirect to HTTPS"
CFG_ID=$(curl -fsS "$G/config.json" | j 'o.cognitoClientId||""' 2>/dev/null || true)
[ "$CFG_ID" = "$CLIENT_ID" ] && ok "/config.json carries the Cognito app client" || bad "/config.json has no (or the wrong) cognitoClientId"
echo "3) nothing else is routed to an API"
isapi() { ! curl -s "$1" | grep -qi '<html'; }
isapi "$G/meal-api/v1/auth/health" && bad "v1 path reaches an API" || ok "v1 path not routed to an API (served the UI page)"
[ "$(code "$G/meal-api/v2/order/health")" = 404 ] && ok "order service not public (ALB default 404)" || bad "order service is reachable from outside"
[ "$(code "$ALB/")" = 404 ] && ok "ALB / -> 404 (the ALB serves only /meal-api/v2/*)" || bad "ALB / should be 404"
# A 403/404 from the API must reach the client as is, not be replaced by the UI page
[ "$(code "$G/meal-api/v2/auth/me")" = 401 ] && ok "API status codes pass through CloudFront unchanged" || bad "API error replaced by CloudFront"

# Cognito sign-in. Prints only the ID token (captured into a variable, never echoed). Fails if none comes back.
login() {
  local t
  t=$(aws cognito-idp initiate-auth --region "$REGION" --client-id "$CLIENT_ID" --auth-flow USER_PASSWORD_AUTH \
        --auth-parameters "USERNAME=$1,PASSWORD=$2" --query AuthenticationResult.IdToken --output text 2>/dev/null) || return 1
  [ -n "$t" ] && [ "$t" != None ] || return 1
  printf %s "$t"
}
echo "4) Cognito logins and role checks"
CUST=$(login cust@test.com "$PW")   && ok "customer login (Cognito)" || { bad "customer login (seeded? try SEED_USERS=1)"; exit 1; }
AGENT=$(login agent@test.com "$PW") && ok "agent login (Cognito)"    || { bad "agent login (seeded? try SEED_USERS=1)"; exit 1; }
ADMIN=$(login admin@test.com "$PW") && ok "admin login (Cognito)"    || { bad "admin login (seeded? try SEED_USERS=1)"; exit 1; }
# Wrong password: Cognito must refuse with NotAuthorizedException (the error text is checked, not printed).
if err=$(aws cognito-idp initiate-auth --region "$REGION" --client-id "$CLIENT_ID" --auth-flow USER_PASSWORD_AUTH \
           --auth-parameters "USERNAME=cust@test.com,PASSWORD=wrong-Passw0rd" --output text 2>&1 >/dev/null); then
  bad "wrong password was accepted"
else
  grep -q NotAuthorizedException <<<"$err" && ok "wrong password -> NotAuthorizedException" || bad "wrong password failed for another reason"
fi
# Profiles: /me reads the caller's DocumentDB profile (seed-aws.sh creates them for the three test emails).
ME=$(curl -fsS "$G/meal-api/v2/auth/me" -H "Authorization: Bearer $CUST" | j 'o.user.email' 2>/dev/null || true)
[ "$ME" = cust@test.com ] && ok "/me returns the customer's profile" || bad "/me returned '$ME' (profiles seeded? run seed-aws.sh)"
AGENT_ID=$(curl -fsS "$G/meal-api/v2/auth/me" -H "Authorization: Bearer $AGENT" | j 'o.user._id' 2>/dev/null || true)
if [ -n "$AGENT_ID" ]; then
  [ "$(code "$G/meal-api/v2/auth/$AGENT_ID" -H "Authorization: Bearer $CUST")" = 403 ] && ok "customer cannot read the agent's /:id (403)" || bad "customer reading the agent's /:id should be 403"
  [ "$(code "$G/meal-api/v2/auth/$AGENT_ID" -H "Authorization: Bearer $ADMIN")" = 200 ] && ok "admin can read any /:id (200)" || bad "admin reading /:id should be 200"
else
  bad "could not read the agent's id from /me"
fi
[ "$(code "$G/meal-api/v2/auth/me")" = 401 ] && ok "/me without a token -> 401" || bad "/me without a token should be 401"
IDS=$(curl -fsS "$G/meal-api/v2/food/get-food" | j 'JSON.stringify(Object.values(o.food[0]).flatMap(g=>Object.values(g)).slice(0,2).map(f=>f._id))')
[ "$IDS" != "[]" ] && [ "$IDS" != "[null,null]" ] && ok "menu has items $IDS" || { bad "menu empty (seed?)"; exit 1; }
buy() { code -X POST "$G/meal-api/v2/food/buy-food" -H 'Content-Type: application/json' -d "{\"ids\":$IDS}" "$@"; }
[ "$(buy -H "Authorization: Bearer $AGENT")" = 403 ] && ok "agent cannot order (403)" || bad "agent order should be 403"
[ "$(buy -H "Authorization: Bearer $ADMIN")" = 403 ] && ok "admin cannot order (403)" || bad "admin order should be 403"
[ "$(code "$G/meal-api/v2/delivery/getPendingOrder" -H "Authorization: Bearer $CUST")" = 403 ] && ok "customer cannot see delivery queue (403)" || bad "customer delivery queue should be 403"
[ "$(buy)" = 401 ] && ok "no token -> 401" || bad "no token should be 401"
[ "$(buy -H "Authorization: Bearer not-a-jwt")" = 401 ] && ok "garbage token -> 401" || bad "garbage token should be 401"
# Real ID token with its signature altered: shape is valid, signature is not.
TAMPERED="${CUST%?}AA"   # last signature char replaced: always differs from the real token
[ "$(buy -H "Authorization: Bearer $TAMPERED")" = 401 ] && ok "tampered token -> 401" || bad "tampered token should be 401"

echo "5) 4 concurrent orders (SQS request/reply with correlation IDs)"
for i in 1 2 3 4; do
  ( curl -sS -o /tmp/buy$i.json -w "%{http_code}" -X POST "$G/meal-api/v2/food/buy-food" \
      -H "Authorization: Bearer $CUST" -H 'Content-Type: application/json' -d "{\"ids\":$IDS}" > /tmp/buy$i.code ) &
done; wait
IDSEEN=""
for i in 1 2 3 4; do
  c=$(cat /tmp/buy$i.code); oid=$(node -e "try{const o=JSON.parse(require('fs').readFileSync('/tmp/buy$i.json'));console.log(o.data&&o.data._id||'')}catch(e){console.log('')}")
  echo "  order $i -> HTTP $c id=$oid"
  IDSEEN="$IDSEEN $oid"
done
uniq=$(echo $IDSEEN | tr ' ' '\n' | grep -v '^$' | sort -u | wc -l | tr -d ' ')
[ "$uniq" = 4 ] && ok "4 distinct order ids" || bad "expected 4 distinct order ids, got $uniq (202 = reply timed out)"

echo "6) agent sees pending deliveries"
sleep 3
n=$(curl -fsS "$G/meal-api/v2/delivery/getPendingOrder" -H "Authorization: Bearer $AGENT" | j 'o.count')
[ "$n" -ge 4 ] && ok "pending deliveries: $n" || bad "pending deliveries: $n (expected >= 4)"

echo; echo "Result: $pass passed, $fail failed"
echo "Queue depth / DLQs:  aws sqs list-queues --region $REGION   (DLQs should be 0 messages)"
[ "$fail" = 0 ]
