output "queue_urls" {
  value = module.sqs.queue_urls
}

output "queue_arns" {
  value = module.sqs.queue_arns
}

output "cognito_user_pool_id" { value = module.cognito.user_pool_id }
output "cognito_app_client_id" { value = module.cognito.app_client_id }
output "cognito_issuer" { value = module.cognito.issuer }

# The ALB serves only /meal-api/v2/{auth,food,delivery}/* (default: 404). Use the CloudFront URL for the app.
output "alb_dns_name" { value = module.alb.alb_dns_name }

# The public entry point: the UI and the API (/meal-api/v2/*) on one HTTPS origin
output "cloudfront_domain_name" { value = module.static_site.cloudfront_domain_name }
output "app_url" { value = "https://${module.static_site.cloudfront_domain_name}" }
# Used by scripts/deploy-ui.sh to upload the build and invalidate the cache
output "ui_bucket_name" { value = module.static_site.ui_bucket_name }
output "cloudfront_distribution_id" { value = module.static_site.cloudfront_distribution_id }
