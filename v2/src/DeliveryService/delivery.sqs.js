const { SQSClient, ReceiveMessageCommand, DeleteMessageCommand } = require("@aws-sdk/client-sqs");
const sqs = new SQSClient({ region: process.env.AWS_REGION });
const QueueUrl = process.env.SQS_DELIVERY_QUEUE_URL;

const consumeDeliveries = (handler) => {
  (async function loop() {
    for (;;) {
      try {
        const r = await sqs.send(new ReceiveMessageCommand({ QueueUrl, MaxNumberOfMessages: 5, WaitTimeSeconds: 20 }));
        for (const m of r.Messages || []) {
          await handler(JSON.parse(m.Body), m.MessageId);
          await sqs.send(new DeleteMessageCommand({ QueueUrl, ReceiptHandle: m.ReceiptHandle }));
        }
      } catch (e) {
        console.error("DELIVERY consumer:", e.message);
        await new Promise(r => setTimeout(r, 2000));
      }
    }
  })();
};

module.exports = { consumeDeliveries };
