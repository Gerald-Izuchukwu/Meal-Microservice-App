const { SQSClient, SendMessageCommand, ReceiveMessageCommand, DeleteMessageCommand } = require("@aws-sdk/client-sqs");
const sqs = new SQSClient({ region: process.env.AWS_REGION });
const ORDER = process.env.SQS_ORDER_QUEUE_URL;
const PRODUCT = process.env.SQS_PRODUCT_QUEUE_URL;
const DELIVERY = process.env.SQS_DELIVERY_QUEUE_URL;

const send = (QueueUrl, body) => sqs.send(new SendMessageCommand({ QueueUrl, MessageBody: JSON.stringify(body) }));
const sendToProduct = (body) => send(PRODUCT, body);
const sendToDelivery = (body) => send(DELIVERY, body);

// handler throws -> message is NOT deleted -> reappears after visibility timeout -> DLQ after 5 tries
const startOrderConsumer = (handler) => {
  (async function loop() {
    for (;;) {
      try {
        const r = await sqs.send(new ReceiveMessageCommand({ QueueUrl: ORDER, MaxNumberOfMessages: 5, WaitTimeSeconds: 20 }));
        for (const m of r.Messages || []) {
          await handler(JSON.parse(m.Body), m.MessageId);
          await sqs.send(new DeleteMessageCommand({ QueueUrl: ORDER, ReceiptHandle: m.ReceiptHandle }));
        }
      } catch (e) {
        console.error("ORDER consumer:", e.message);
        await new Promise(r => setTimeout(r, 2000));
      }
    }
  })();
};

module.exports = { sendToProduct, sendToDelivery, startOrderConsumer };
