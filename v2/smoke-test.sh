#!/usr/bin/env bash
# Phase A smoke test: no SES, no AWS account. Run from v2/ after `docker compose -f docker-compose.local.yml up --build -d`
set -euo pipefail
C="docker compose -f docker-compose.local.yml"
G=${GATEWAY:-http://localhost:8084}
j() { node -e "let s='';process.stdin.on('data',d=>s+=d).on('end',()=>{const o=JSON.parse(s);console.log($1)})"; }

echo "1) health"
for p in auth product delivery; do curl -fsS "$G/meal-api/v2/$( [ $p = product ] && echo food || echo $p )/health" >/dev/null && echo "  $p ok"; done

echo "2) seed menu"
$C exec -T product node seeder.js -d | tail -1
$C exec -T product node seeder.js -i | tail -2

echo "3) create 3 users straight in Mongo (bypasses SES)"
$C exec -T auth node -e "
const mk=async(name,email,role)=>{const U=require('./models/UserModel');try{await U.create({name,email,password:'Passw0rd!',role});console.log('  created',email)}catch(e){console.log('  skip',email,e.message)}};
require('./database/db')().then(async()=>{await mk('Cust','cust@test.com','user');await mk('Agent','agent@test.com','delivery-agent');await mk('Admin','admin@test.com','admin');process.exit(0)})"

login() { curl -fsS -X POST "$G/meal-api/v2/auth/login" -H 'Content-Type: application/json' -d "{\"email\":\"$1\",\"password\":\"Passw0rd!\"}" | j 'o.access_token'; }
CUST=$(login cust@test.com); AGENT=$(login agent@test.com)
echo "4) logins ok"

echo "4b) /me and the /:id ownership check"
code() { curl -s -o /dev/null -w '%{http_code}' "$@"; }
ME=$(curl -fsS "$G/meal-api/v2/auth/me" -H "Authorization: Bearer $CUST" | j 'o.user.email')
[ "$ME" = cust@test.com ] && echo "  /me -> $ME" || { echo "  FAIL /me returned '$ME'"; exit 1; }
AGENT_ID=$(curl -fsS "$G/meal-api/v2/auth/me" -H "Authorization: Bearer $AGENT" | j 'o.user._id')
c=$(code "$G/meal-api/v2/auth/$AGENT_ID" -H "Authorization: Bearer $CUST")
[ "$c" = 403 ] && echo "  customer reading the agent's /:id -> 403" || { echo "  FAIL customer reading the agent's /:id -> $c (expected 403)"; exit 1; }
c=$(code "$G/meal-api/v2/auth/me")
[ "$c" = 401 ] && echo "  /me without a token -> 401" || { echo "  FAIL /me without a token -> $c (expected 401)"; exit 1; }

IDS=$(curl -fsS "$G/meal-api/v2/food/get-food" | j 'JSON.stringify(Object.values(o.food[0]).flatMap(g=>Object.values(g)).slice(0,2).map(f=>f._id))')
echo "5) buy-food with ids $IDS (4 concurrent orders to prove reply matching)"
for i in 1 2 3 4; do
  ( curl -sS -o /tmp/buy$i.json -w "  order $i -> HTTP %{http_code}\n" -X POST "$G/meal-api/v2/food/buy-food" \
      -H "Authorization: Bearer $CUST" -H 'Content-Type: application/json' -d "{\"ids\":$IDS}" ) &
done; wait
for i in 1 2 3 4; do node -e "const o=JSON.parse(require('fs').readFileSync('/tmp/buy$i.json'));console.log('  order $i id',o.data&&o.data._id,'total',o.data&&o.data.totalPrice)"; done

echo "6) delivery records visible to the agent"
sleep 2
curl -fsS "$G/meal-api/v2/delivery/getPendingOrder" -H "Authorization: Bearer $AGENT" | j '"  pending deliveries: "+o.count'
echo "Expect: 4 distinct order ids, pending deliveries: 4. Queue depth + DLQs: http://localhost:9325"
