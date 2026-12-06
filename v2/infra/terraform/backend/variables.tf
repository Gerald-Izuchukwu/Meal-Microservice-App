variable "aws_region" {
  description = "The AWS region to deploy resources in"
  type        = string
  default     = "us-east-1"
}
variable "budget_email" {
  description = "Email address that receives the monthly budget alerts"
  type        = string
}
