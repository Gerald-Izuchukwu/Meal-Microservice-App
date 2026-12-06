#!/usr/bin/env bash
# Idempotency test for the ORDER and DELIVERY SQS handlers (local stack only, no AWS).
# Run from v2/ after: docker compose -f docker-compose.local.yml up --build -d
#
#   A) sends the SAME order message (same correlationId) to the ORDER queue twice
#      -> expect exactly 1 order and exactly 1 delivery record with that correlationId
#   B) calls the delivery handler twice with the same SQS MessageId and no correlationId
#      (what an SQS redelivery looks like) -> expect exactly 1 delivery record
set -euo pipefail
C=(docker compose -f docker-compose.local.yml)
CID="idem-test-$(date +%s)-$RANDOM"
MID="idem-msgid-$(date +%s)-$RANDOM"
pass=0; fail=0
ok()  { echo "  PASS $1"; pass=$((pass+1)); }
bad() { echo "  FAIL $1"; fail=$((fail+1)); }

# count <service> <model path> <correlationId>
count() {
  "${C[@]}" exec -T "$1" node -e "
    const m=require('mongoose');const M=require('$2');
    require('./database/db')().then(async()=>{console.log(await M.countDocuments({correlationId:process.argv[1]}));await m.disconnect()})" "$3" \
    | tail -1
}

echo "A) same ORDER message sent twice (correlationId $CID)"
"${C[@]}" exec -T order node -e "
  const {SQSClient,SendMessageCommand}=require('@aws-sdk/client-sqs');
  const sqs=new SQSClient({region:process.env.AWS_REGION});
  const body=JSON.stringify({dataToSend:{food:[{name:'idem-test-item',price:100}],timestamp:Date.now()},user:'idem@test.com',correlationId:process.argv[1]});
  (async()=>{for(const i of [1,2]){await sqs.send(new SendMessageCommand({QueueUrl:process.env.SQS_ORDER_QUEUE_URL,MessageBody:body}));console.log('  sent copy',i)}})()" "$CID"

# wait until both copies are consumed (first record appears), then give the second copy time to arrive
for _ in $(seq 1 30); do [ "$(count order ./models/OrderModel "$CID")" -ge 1 ] && break; sleep 1; done
sleep 8
o=$(count order ./models/OrderModel "$CID")
d=$(count delivery ./models/Delivery "$CID")
[ "$o" = 1 ] && ok "1 order for the duplicated message" || bad "expected 1 order, found $o"
[ "$d" = 1 ] && ok "1 delivery record for the duplicated message" || bad "expected 1 delivery record, found $d"

echo "B) delivery handler called twice with the same SQS MessageId ($MID), no correlationId"
r=$("${C[@]}" exec -T delivery node -e "
  const m=require('mongoose');const {handleDeliveryMessage}=require('./controllers/DeliveryContrl');
  const order={paymentOnDelivery:false,estimatedDeliveryTime:new Date().toISOString(),assignedTo:'none',delivered:false,address:'idem-test',isCanceled:true};
  require('./database/db')().then(async()=>{
    const a=await handleDeliveryMessage({order},process.argv[1]);
    const b=await handleDeliveryMessage({order},process.argv[1]);
    console.log(a+','+b);await m.disconnect()})" "$MID" | tail -1)
[ "$r" = "true,false" ] && ok "first call created, second treated as already processed" || bad "handler results were '$r' (expected true,false)"
d=$(count delivery ./models/Delivery "$MID")
[ "$d" = 1 ] && ok "1 delivery record for the redelivered MessageId" || bad "expected 1 delivery record, found $d"

echo; echo "Result: $pass passed, $fail failed"
[ "$fail" = 0 ]
