resource "aws_sqs_queue" "dlq" {
  for_each                  = var.queues
  name                      = "${var.name_prefix}-${lower(each.key)}-dlq"
  message_retention_seconds = 1209600 # 14 days, must be >= the source queue
  sqs_managed_sse_enabled   = true
}

resource "aws_sqs_queue" "main" {
  for_each                   = var.queues
  name                       = "${var.name_prefix}-${lower(each.key)}-queue"
  visibility_timeout_seconds = each.value.visibility_timeout
  message_retention_seconds  = each.value.retention_seconds
  receive_wait_time_seconds  = 20 # long polling by default, fewer empty receives
  sqs_managed_sse_enabled    = true

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq[each.key].arn
    maxReceiveCount     = each.value.max_receive_count
  })
}