variable "public_subnet_ids" {}
variable "alb_sg_id" {}
variable "vpc_id" {}
variable "certificate_arn" {}
variable "aws_account_id" {}
variable "auth_port" {}
variable "product_port" {}
variable "delivery_port" {}
variable "ui_port" { default = 80 }
