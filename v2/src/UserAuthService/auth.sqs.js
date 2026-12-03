const { SQSClient, SendMessageCommand, ReceiveMessageCommand, DeleteMessageCommand } = require("@aws-sdk/client-sqs");
const sqs = new SQSClient({ region: process.env.AWS_REGION });
const QueueUrl = process.env.SQS_USER_QUEUE_URL;

const sendUser = (user) =>
  sqs.send(new SendMessageCommand({ QueueUrl, MessageBody: JSON.stringify({ user }) }));

const receiveUsers = async ({ max = 10, wait = 5, visibility = 30 } = {}) => {
  const r = await sqs.send(new ReceiveMessageCommand({
    QueueUrl, MaxNumberOfMessages: max, WaitTimeSeconds: wait, VisibilityTimeout: visibility,
  }));
  return (r.Messages || []).map(m => ({ receiptHandle: m.ReceiptHandle, user: JSON.parse(m.Body).user }));
};

const deleteUser = (ReceiptHandle) =>
  sqs.send(new DeleteMessageCommand({ QueueUrl, ReceiptHandle }));

module.exports = { sendUser, receiveUsers, deleteUser };
