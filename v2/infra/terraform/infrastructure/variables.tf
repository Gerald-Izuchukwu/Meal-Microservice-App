variable "aws_region" {}
variable "gmail_user" {}
variable "gmail_pass" { sensitive = true }
variable "jwt_refresh_token" { sensitive = true }
variable "jwt_access_token_secret" { sensitive = true }
variable "doc_db_password" { sensitive = true }

variable "cluster_master_username" {}
variable "cluster_port" {}
variable "ecs_task_execution_role_arn" {}
variable "mongo_db_password" { sensitive = true }
variable "db_post_message" {}
variable "auth_port" {
  default = 9602
}
variable "auth_db_name" {
  default = "auth_db"
}
variable "auth_host" {}
variable "product_port" {
  default = 9601
}
variable "product_db_name" {
  default = "product_db"
}
variable "product_host" {}
variable "order_port" {
  default = 9600
}
variable "order_host" {}
variable "order_db_name" {
  default = "order_db"
}
variable "delivery_port" {
  default = 9603
}
variable "delivery_db_name" {
  default = "delivery_db"
}
variable "delivery_host" {}
variable "nginx_port" {}
variable "certificate_arn" {}
variable "alb_access_logs_bucket" {}
variable "aws_account_id" {}