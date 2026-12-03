const { SQSClient, SendMessageCommand, ReceiveMessageCommand, DeleteMessageCommand } = require("@aws-sdk/client-sqs");
const sqs = new SQSClient({ region: process.env.AWS_REGION });
const ORDER = process.env.SQS_ORDER_QUEUE_URL;
const PRODUCT = process.env.SQS_PRODUCT_QUEUE_URL;

const sendOrder = (payload) =>
  sqs.send(new SendMessageCommand({ QueueUrl: ORDER, MessageBody: JSON.stringify(payload) }));

// long-poll loop: replies from the order service arrive on the PRODUCT queue
const startReplyConsumer = (onReply) => {
  (async function loop() {
    for (;;) {
      try {
        const r = await sqs.send(new ReceiveMessageCommand({ QueueUrl: PRODUCT, MaxNumberOfMessages: 10, WaitTimeSeconds: 20 }));
        for (const m of r.Messages || []) {
          onReply(JSON.parse(m.Body));
          await sqs.send(new DeleteMessageCommand({ QueueUrl: PRODUCT, ReceiptHandle: m.ReceiptHandle }));
        }
      } catch (e) {
        console.error("PRODUCT reply consumer:", e.message);
        await new Promise(r => setTimeout(r, 2000));
      }
    }
  })();
};

module.exports = { sendOrder, startReplyConsumer };
