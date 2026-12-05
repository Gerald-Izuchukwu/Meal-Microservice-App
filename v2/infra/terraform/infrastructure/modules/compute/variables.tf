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

variable "nginx_sg_id" {
  type = string
}

variable "target_group_arn" {
  type = string
}

variable "public_subnet_ids" {
  type = list(string)
}

variable "ecs_task_role_arn" {
  type = string
}
variable "ui_sg_id" {
  type = string
}

# Cognito app client the UI signs in with (written into the UI container's /config.json)
variable "cognito_client_id" {
  type = string
}
