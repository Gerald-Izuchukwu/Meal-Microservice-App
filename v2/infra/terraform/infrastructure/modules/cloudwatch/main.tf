# modules/cloudwatch/main.tf
resource "aws_cloudwatch_log_group" "ecs" {
  for_each          = var.log_groups
  name              = each.value
  retention_in_days = 7

  tags = {
    Project = "meal-app"
    Service = each.key
  }
}

