#!/usr/bin/env bash
# End-to-end test against the deployed ALB. Run after seed-aws.sh.
# Usage: ./smoke-test-aws.sh            (finds the ALB itself)
#        GATEWAY=http://some-dns ./smoke-test-aws.sh
set -euo pipefail
REGION=${REGION:-us-east-1}
if [ -z "${GATEWAY:-}" ]; then
  DNS=$(aws elbv2 describe-load-balancers --names meal-app-alb --region "$REGION" --query 'LoadBalancers[0].DNSName' --output text)
  GATEWAY="http://$DNS"
fi
G=$GATEWAY
echo "Gateway: $G"
j() { node -e "let s='';process.stdin.on('data',d=>s+=d).on('end',()=>{const o=JSON.parse(s);console.log($1)})"; }
pass=0; fail=0
ok()  { echo "  PASS $1"; pass=$((pass+1)); }
bad() { echo "  FAIL $1"; fail=$((fail+1)); }
code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }

echo "1) health through ALB -> nginx -> services"
[ "$(code "$G/health")" = 200 ] && ok "gateway /health" || bad "gateway /health"
for p in auth food delivery; do
  [ "$(code "$G/meal-api/v2/$p/health")" = 200 ] && ok "$p health" || bad "$p health"
done
echo "2) UI served at /"
[ "$(code "$G/")" = 200 ] && ok "UI /" || bad "UI /"
echo "3) old v1 paths and the order service are NOT routed to an API (they fall through to the UI's HTML page)"
isapi() { curl -s "$1" | grep -qi '<html'; }
isapi "$G/meal-api/v1/auth/health" && ok "v1 path not routed to an API" || bad "v1 path still reaches an API"
isapi "$G/meal-api/v2/order/health" && ok "order service not public" || bad "order service is reachable from outside"

login() { curl -fsS -X POST "$G/meal-api/v2/auth/login" -H 'Content-Type: application/json' -d "{\"email\":\"$1\",\"password\":\"Passw0rd!\"}" | j 'o.access_token'; }
echo "4) logins and role checks"
CUST=$(login cust@test.com) && ok "customer login" || { bad "customer login"; exit 1; }
AGENT=$(login agent@test.com) && ok "agent login" || { bad "agent login"; exit 1; }
[ "$(code -X POST "$G/meal-api/v2/auth/login" -H 'Content-Type: application/json' -d '{"email":"cust@test.com","password":"wrong"}')" = 401 ] && ok "wrong password -> 401" || bad "wrong password should be 401"
IDS=$(curl -fsS "$G/meal-api/v2/food/get-food" | j 'JSON.stringify(Object.values(o.food[0]).flatMap(g=>Object.values(g)).slice(0,2).map(f=>f._id))')
[ "$IDS" != "[]" ] && [ "$IDS" != "[null,null]" ] && ok "menu has items $IDS" || { bad "menu empty (seed?)"; exit 1; }
[ "$(code -X POST "$G/meal-api/v2/food/buy-food" -H "Authorization: Bearer $AGENT" -H 'Content-Type: application/json' -d "{\"ids\":$IDS}")" = 403 ] && ok "agent cannot order (403)" || bad "agent order should be 403"
[ "$(code -X POST "$G/meal-api/v2/food/buy-food" -H 'Content-Type: application/json' -d "{\"ids\":$IDS}")" = 401 ] && ok "no token -> 401" || bad "no token should be 401"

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
