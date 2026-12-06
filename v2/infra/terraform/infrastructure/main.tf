locals {
  namespace     = "mealapp.local"
  auth_host     = "auth.${local.namespace}"
  product_host  = "product.${local.namespace}"
  order_host    = "order.${local.namespace}"
  delivery_host = "delivery.${local.namespace}"
}

module "configs_and_secrets" {
  source                  = "./modules/configs&secrets"
  doc_db_password         = var.doc_db_password
  jwt_access_token_secret = var.jwt_access_token_secret
  jwt_refresh_token       = var.jwt_refresh_token
  mongo_db_username       = var.cluster_master_username
  mongo_db_host           = module.documentdb.docdb_cluster_endpoint
  mongo_db_password       = var.doc_db_password
  db_post_message         = var.db_post_message
  auth_port               = var.auth_port
  gmail_pass              = var.gmail_pass
  auth_db_name            = var.auth_db_name
  auth_host               = local.auth_host
  product_port            = var.product_port
  product_db_name         = var.product_db_name
  product_host            = local.product_host
  order_port              = var.order_port
  order_host              = local.order_host
  order_db_name           = var.order_db_name
  delivery_port           = var.delivery_port
  delivery_db_name        = var.delivery_db_name
  delivery_host           = local.delivery_host
  aws_region              = var.aws_region
  gmail_user              = var.gmail_user
  sqs_queue_urls          = module.sqs.queue_urls
  cognito_user_pool_id    = module.cognito.user_pool_id
  cognito_app_client_id   = module.cognito.app_client_id
}

module "cloud_watch" {
  source = "./modules/cloudwatch"
}

module "vpc" {
  source     = "./modules/vpc"
  aws_region = var.aws_region
}

module "security_groups" {
  source        = "./modules/security_groups"
  vpc_id        = module.vpc.vpc_id
  auth_port     = var.auth_port
  product_port  = var.product_port
  order_port    = var.order_port
  delivery_port = var.delivery_port
  docdb_port    = var.cluster_port
}

module "iam" {
  source         = "./modules/iam"
  sqs_queue_arns = values(module.sqs.queue_arns)
}

module "documentdb" {
  source                  = "./modules/documentDB"
  doc_db_password         = var.doc_db_password
  cluster_master_username = var.cluster_master_username
  cluster_port            = var.cluster_port
  doc_db_sg_id            = module.security_groups.docdb_sg_id
  db_subnet_ids           = module.vpc.db_subnet_ids
}

module "cognito" {
  source             = "./modules/cognito"
  vpc_id             = module.vpc.vpc_id
  private_subnet_ids = module.vpc.private_subnet_ids
  docdb_sg_id        = module.security_groups.docdb_sg_id
}

module "sqs" {
  source = "./modules/SQS"
}

module "compute" {
  source                      = "./modules/compute"
  ecs_task_execution_role_arn = module.iam.ecs_task_execution_role_arn
  vpc_id                      = module.vpc.vpc_id
  private_subnet_ids          = module.vpc.private_subnet_ids
  product_sg_id               = module.security_groups.product_sg_id
  order_sg_id                 = module.security_groups.order_sg_id
  delivery_sg_id              = module.security_groups.delivery_sg_id
  auth_sg_id                  = module.security_groups.auth_sg_id
  target_group_arns           = module.alb.target_group_arns
  ecs_task_role_arn           = module.iam.ecs_task_role_arn
}

module "alb" {
  source            = "./modules/alb"
  vpc_id            = module.vpc.vpc_id
  public_subnet_ids = module.vpc.public_subnet_ids
  alb_sg_id         = module.security_groups.alb_sg_id
  certificate_arn   = var.certificate_arn
  aws_account_id    = var.aws_account_id
  auth_port         = var.auth_port
  product_port      = var.product_port
  delivery_port     = var.delivery_port
}

# The UI: private S3 bucket + CloudFront (OAC). CloudFront also proxies /meal-api/v2/* to the ALB,
# so the browser uses one origin. The build is uploaded by scripts/deploy-ui.sh, not by Terraform.
module "static_site" {
  source         = "./modules/static_site"
  aws_account_id = var.aws_account_id
  alb_dns_name   = module.alb.alb_dns_name
}
