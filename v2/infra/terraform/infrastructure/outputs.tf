output "queue_urls" {
  value = module.sqs.queue_urls
}

output "queue_arns" {
  value = module.sqs.queue_arns
}

output "cognito_user_pool_id" { value = module.cognito.user_pool_id }
output "cognito_app_client_id" { value = module.cognito.app_client_id }
output "cognito_issuer" { value = module.cognito.issuer }

output "alb_dns_name" { value = module.alb.alb_dns_name }
