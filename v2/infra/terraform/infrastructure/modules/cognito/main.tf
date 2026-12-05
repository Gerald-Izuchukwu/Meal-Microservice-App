data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  region     = data.aws_region.current.name
  lambda_dir = "${path.module}/lambda/post-confirmation"
  # only the parameters the Lambda needs, not the JWT secrets that live in the same SSM path
  ssm_param_names = ["MONGO_DB_USERNAME", "MONGO_DB_PASSWORD", "MONGO_DB_HOST", "MONGO_DB_NAME", "DB_POST_MESSAGE"]
  groups          = ["user", "admin", "delivery-agent"]
}

# ── User pool ───────────────────────────────────────────────────────────────
resource "aws_cognito_user_pool" "this" {
  name                     = "${var.name_prefix}-users"
  username_attributes      = ["email"]
  auto_verified_attributes = ["email"]
  mfa_configuration        = "OFF"
  deletion_protection      = "INACTIVE" # so terraform destroy works

  password_policy {
    minimum_length    = 10
    require_lowercase = true
    require_uppercase = true
    require_numbers   = true
    require_symbols   = false
  }

  account_recovery_setting {
    recovery_mechanism {
      name     = "verified_email"
      priority = 1
    }
  }

  # Cognito's built-in sender: no SES setup needed (limited to ~50 emails/day, fine for this project)
  email_configuration {
    email_sending_account = "COGNITO_DEFAULT"
  }

  lambda_config {
    post_confirmation = aws_lambda_function.post_confirmation.arn
  }

  tags = { Project = "meal-app" }
}

# Roles are Cognito groups. Users cannot choose their own group: only admins (or this Lambda) can add users to one.
resource "aws_cognito_user_group" "roles" {
  for_each     = toset(local.groups)
  name         = each.value
  user_pool_id = aws_cognito_user_pool.this.id
  description  = "Meal app role: ${each.value}"
}

resource "aws_cognito_user_pool_client" "web" {
  name         = "${var.name_prefix}-web"
  user_pool_id = aws_cognito_user_pool.this.id

  generate_secret = false # browser client cannot keep a secret

  # USER_PASSWORD_AUTH keeps the UI simple (no SRP library). Use SRP in a production app.
  explicit_auth_flows = ["ALLOW_USER_PASSWORD_AUTH", "ALLOW_REFRESH_TOKEN_AUTH"]

  # Same response for wrong password and unknown email: closes the user-enumeration leak we fixed in the old auth service
  prevent_user_existence_errors = "ENABLED"
  enable_token_revocation       = true

  access_token_validity  = 30
  id_token_validity      = 30
  refresh_token_validity = 7
  token_validity_units {
    access_token  = "minutes"
    id_token      = "minutes"
    refresh_token = "days"
  }

  read_attributes  = ["email", "email_verified", "name"]
  write_attributes = ["email", "name"]
}

# ── Post-confirmation Lambda ────────────────────────────────────────────────
resource "aws_security_group" "lambda" {
  name        = "${var.name_prefix}-post-confirmation-sg"
  description = "Post-confirmation Lambda: outbound only"
  vpc_id      = var.vpc_id
  tags        = { Name = "Meal App post-confirmation Lambda SG" }
}

resource "aws_vpc_security_group_egress_rule" "lambda_all" {
  security_group_id = aws_security_group.lambda.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

# DocumentDB accepts the Lambda on 27017
resource "aws_vpc_security_group_ingress_rule" "docdb_from_lambda" {
  security_group_id            = var.docdb_sg_id
  referenced_security_group_id = aws_security_group.lambda.id
  from_port                    = var.docdb_port
  to_port                      = var.docdb_port
  ip_protocol                  = "tcp"
}

resource "aws_iam_role" "lambda" {
  name = "${var.name_prefix}-post-confirmation-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

# logs + the network interfaces a VPC Lambda needs
resource "aws_iam_role_policy_attachment" "lambda_vpc" {
  role       = aws_iam_role.lambda.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole"
}

resource "aws_iam_role_policy" "lambda" {
  name = "${var.name_prefix}-post-confirmation-policy"
  role = aws_iam_role.lambda.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "ReadOnlyTheDbParameters"
        Effect = "Allow"
        Action = ["ssm:GetParameter", "ssm:GetParameters"]
        Resource = [for n in local.ssm_param_names :
        "arn:aws:ssm:${local.region}:${local.account_id}:parameter${var.ssm_prefix}/${n}"]
      },
      {
        # Scoped to user pools in this account/region instead of this exact pool, because the pool
        # references the Lambda (lambda_config) and naming the pool here would create a dependency cycle.
        Sid      = "AddNewUsersToTheUserGroup"
        Effect   = "Allow"
        Action   = ["cognito-idp:AdminAddUserToGroup"]
        Resource = "arn:aws:cognito-idp:${local.region}:${local.account_id}:userpool/*"
      }
    ]
  })
}

resource "aws_cloudwatch_log_group" "lambda" {
  name              = "/aws/lambda/${var.name_prefix}-post-confirmation"
  retention_in_days = 7
}

data "archive_file" "lambda" {
  type        = "zip"
  source_dir  = local.lambda_dir
  output_path = "${path.module}/post-confirmation.zip"
  excludes    = ["build.sh", "package-lock.json"]
}

resource "aws_lambda_function" "post_confirmation" {
  function_name    = "${var.name_prefix}-post-confirmation"
  role             = aws_iam_role.lambda.arn
  runtime          = "nodejs20.x"
  architectures    = ["arm64"]
  handler          = "index.handler"
  timeout          = 5 # Cognito waits at most 5 seconds for a trigger
  memory_size      = 256
  filename         = data.archive_file.lambda.output_path
  source_code_hash = data.archive_file.lambda.output_base64sha256

  vpc_config {
    subnet_ids         = var.private_subnet_ids
    security_group_ids = [aws_security_group.lambda.id]
  }

  environment {
    variables = { SSM_PREFIX = var.ssm_prefix }
  }

  depends_on = [aws_cloudwatch_log_group.lambda, aws_iam_role_policy_attachment.lambda_vpc]

  lifecycle {
    precondition {
      condition     = fileexists("${local.lambda_dir}/node_modules/mongodb/package.json") && fileexists("${local.lambda_dir}/global-bundle.pem")
      error_message = "Lambda dependencies missing. Run modules/cognito/lambda/post-confirmation/build.sh first."
    }
  }
}

resource "aws_lambda_permission" "cognito" {
  statement_id  = "AllowCognitoInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.post_confirmation.function_name
  principal     = "cognito-idp.amazonaws.com"
  source_arn    = aws_cognito_user_pool.this.arn
}
