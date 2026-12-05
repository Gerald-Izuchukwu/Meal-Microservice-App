output "user_pool_id" { value = aws_cognito_user_pool.this.id }
output "user_pool_arn" { value = aws_cognito_user_pool.this.arn }
output "app_client_id" { value = aws_cognito_user_pool_client.web.id }
output "issuer" { value = "https://cognito-idp.${local.region}.amazonaws.com/${aws_cognito_user_pool.this.id}" }
output "post_confirmation_lambda" { value = aws_lambda_function.post_confirmation.function_name }
