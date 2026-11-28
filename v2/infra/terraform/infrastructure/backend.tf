terraform {
  backend "s3" {
    bucket       = "meal-app-v2-terraform-state"
    key          = "envs/prod/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}