locals {

  # Parameter names stored as SecureString (encrypted with the AWS managed aws/ssm key; no extra IAM needed).
  # Everything else is a plain String.
  secret_names = [
    "MONGO_DB_PASSWORD",
    "JWT_ACCESS_TOKEN_SECRET",
    "JWT_REFRESH_TOKEN",
    "GMAIL_PASS",
  ]

  # ---------------------------------------------------------
  # SHARED PARAMETERS
  # ---------------------------------------------------------

  general_parameters = {
    MONGO_DB_USERNAME = var.mongo_db_username
    MONGO_DB_HOST     = var.mongo_db_host
    MONGO_DB_PASSWORD = var.doc_db_password

    DB_POST_MESSAGE = var.db_post_message

    JWT_ACCESS_TOKEN_SECRET = var.jwt_access_token_secret
    JWT_REFRESH_TOKEN       = var.jwt_refresh_token
    AWS_REGION              = var.aws_region
  }


  # ---------------------------------------------------------
  # AUTH
  # ---------------------------------------------------------

  auth_parameters = merge(
    local.general_parameters,
    {
      PORT              = var.auth_port
      AUTH_SERVICE_HOST = "localhost"
      MONGO_DB_NAME     = var.auth_db_name

      GMAIL_PASS = var.gmail_pass
      GMAIL_USER = var.gmail_user

      SQS_USER_QUEUE_URL = var.sqs_queue_urls["USER"]

      # /me and /:id verify Cognito ID tokens, like product and delivery
      COGNITO_USER_POOL_ID  = var.cognito_user_pool_id
      COGNITO_APP_CLIENT_ID = var.cognito_app_client_id
      AUTH_MODE             = "cognito"
    }
  )


  # ---------------------------------------------------------
  # PRODUCT
  # ---------------------------------------------------------

  product_parameters = merge(
    local.general_parameters,
    {
      PORT                 = var.product_port
      PRODUCT_SERVICE_HOST = var.product_host
      MONGO_DB_NAME        = var.product_db_name

      ORDER_SERVICE_PORT = var.order_port
      ORDER_SERVICE_HOST = var.order_host

      DELIVERY_SERVICE_PORT = var.delivery_port
      DELIVERY_SERVICE_HOST = var.delivery_host

      SQS_ORDER_QUEUE_URL   = var.sqs_queue_urls["ORDER"]   # product sends orders
      SQS_PRODUCT_QUEUE_URL = var.sqs_queue_urls["PRODUCT"] # product receives replies

      COGNITO_USER_POOL_ID  = var.cognito_user_pool_id
      COGNITO_APP_CLIENT_ID = var.cognito_app_client_id
      AUTH_MODE             = "cognito"
    }
  )


  # ---------------------------------------------------------
  # ORDER
  # ---------------------------------------------------------

  order_parameters = merge(
    local.general_parameters,
    {
      PORT               = var.order_port
      ORDER_SERVICE_HOST = var.order_host
      MONGO_DB_NAME      = var.order_db_name

      PRODUCT_SERVICE_PORT = var.product_port
      PRODUCT_SERVICE_HOST = var.product_host

      DELIVERY_SERVICE_PORT = var.delivery_port
      DELIVERY_SERVICE_HOST = var.delivery_host

      SQS_ORDER_QUEUE_URL    = var.sqs_queue_urls["ORDER"]    # order receives
      SQS_PRODUCT_QUEUE_URL  = var.sqs_queue_urls["PRODUCT"]  # order replies
      SQS_DELIVERY_QUEUE_URL = var.sqs_queue_urls["DELIVERY"] # order forwards
    }
  )


  # ---------------------------------------------------------
  # DELIVERY
  # ---------------------------------------------------------

  delivery_parameters = merge(
    local.general_parameters,
    {
      PORT                  = var.delivery_port
      DELIVERY_SERVICE_HOST = var.delivery_host
      MONGO_DB_NAME         = var.delivery_db_name

      ORDER_SERVICE_PORT = var.order_port
      ORDER_SERVICE_HOST = var.order_host

      PRODUCT_SERVICE_PORT   = var.product_port
      PRODUCT_SERVICE_HOST   = var.product_host
      SQS_DELIVERY_QUEUE_URL = var.sqs_queue_urls["DELIVERY"]

      COGNITO_USER_POOL_ID  = var.cognito_user_pool_id
      COGNITO_APP_CLIENT_ID = var.cognito_app_client_id
      AUTH_MODE             = "cognito"
    }
  )
}