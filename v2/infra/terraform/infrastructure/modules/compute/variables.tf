variable "ecs_task_execution_role_arn" {
  type = string
}
variable "vpc_id" {
  type = string
}

variable "private_subnet_ids" {
  type = list(string)
}

variable "auth_sg_id" {
  type = string
}

variable "product_sg_id" {
  type = string
}

variable "order_sg_id" {
  type = string
}

variable "delivery_sg_id" {
  type = string
}

variable "ecs_task_role_arn" {
  type = string
}
# ALB target group ARN per public service: auth, product, delivery (order has none)
variable "target_group_arns" {
  type = map(string)
}
