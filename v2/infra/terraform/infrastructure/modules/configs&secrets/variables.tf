# general
variable "doc_db_password" { sensitive = true }
variable "jwt_access_token_secret" { sensitive = true }
variable "jwt_refresh_token" { sensitive = true }
variable "mongo_db_username" {}
variable "mongo_db_host" {}
variable "mongo_db_password" { sensitive = true }
variable "db_post_message" {}

#auth
variable "auth_port" {}
variable "gmail_pass" { sensitive = true }
variable "aws_region" {}
variable "gmail_user" {}
variable "auth_db_name" {}
variable "auth_host" {}

# product
variable "product_port" {}
variable "product_db_name" {}
variable "product_host" {}

# order
variable "order_port" {}
variable "order_host" {}
variable "order_db_name" {}

# delivery
variable "delivery_port" {}
variable "delivery_db_name" {}
variable "delivery_host" {}

variable "sqs_queue_urls" {
  type = map(string)
}

# cognito (product + delivery verify Cognito ID tokens)
variable "cognito_user_pool_id" {
  type = string
}
variable "cognito_app_client_id" {
  type = string
}
