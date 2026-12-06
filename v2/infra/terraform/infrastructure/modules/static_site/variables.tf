variable "aws_account_id" {
  type        = string
  description = "Account ID, used to make the UI bucket name globally unique"
}

variable "alb_dns_name" {
  type        = string
  description = "DNS name of the ALB. CloudFront proxies /meal-api/v2/* to it over HTTP"
}

variable "price_class" {
  type        = string
  default     = "PriceClass_100"
  description = "CloudFront price class. PriceClass_100 = North America and Europe edges only (cheapest)"
}
