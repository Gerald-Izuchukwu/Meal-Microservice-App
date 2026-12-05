variable "aws_region" {
  default = "us-east-1"
}
variable "gmail_user" {}
variable "gmail_pass" { sensitive = true }
variable "jwt_refresh_token" { sensitive = true }
variable "jwt_access_token_secret" { sensitive = true }
variable "doc_db_password" { sensitive = true }

variable "cluster_master_username" {}
variable "cluster_port" {
  default = 27017
}
variable "db_post_message" {
  default = "tls=true&replicaSet=rs0&readPreference=secondaryPreferred&retryWrites=false&tlsCAFile=/app/certs/global-bundle.pem"
}
variable "auth_port" {
  default = 9602
}
variable "auth_db_name" {
  default = "auth_db"
}
variable "product_port" {
  default = 9601
}
variable "product_db_name" {
  default = "product_db"
}
variable "order_port" {
  default = 9600
}
variable "order_db_name" {
  default = "order_db"
}
variable "delivery_port" {
  default = 9603
}
variable "delivery_db_name" {
  default = "delivery_db"
}
variable "nginx_port" {
  default = 80
}

variable "aws_account_id" {
  type = string
}

variable "certificate_arn" {
  type    = string
  default = ""
}
