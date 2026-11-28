resource "aws_lb" "MealAppALB" {
  name                       = "meal-app-alb"
  internal                   = false
  load_balancer_type         = "application"
  subnets                    = var.public_subnet_ids
  security_groups            = [var.alb_sg_id]
  enable_deletion_protection = false
  drop_invalid_header_fields = true

  access_logs {
    bucket  = aws_s3_bucket.alb_logs.bucket
    prefix  = "meal-app-alb-logs"
    enabled = true
  }
}

resource "aws_lb_target_group" "MealAppALBTargetGroup" {
  name                 = "meal-app-alb-tg"
  port                 = 80
  protocol             = "HTTP"
  vpc_id               = var.vpc_id
  target_type          = "ip"
  deregistration_delay = 30

  health_check {
    healthy_threshold   = 3
    unhealthy_threshold = 3
    timeout             = 5
    interval            = 30
    path                = "/health"
    matcher             = "200-299"
  }
}
# http only use this block
resource "aws_lb_listener" "MealAppALBListenerHTTP" {
  load_balancer_arn = aws_lb.MealAppALB.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.MealAppALBTargetGroup.arn
  }
}

# for https and http use the below and delete the above block
# resource "aws_lb_listener" "MealAppALBListener" {
#     load_balancer_arn = aws_lb.MealAppALB.arn
#     port              = 443
#     protocol          = "HTTPS"
#     ssl_policy        = "ELBSecurityPolicy-2016-08"
#     certificate_arn   = var.certificate_arn


#     default_action {
#         type = "forward"
#         target_group_arn = aws_lb_target_group.MealAppALBTargetGroup.arn
#     }
# }

# resource "aws_lb_listener" "MealAppALBListenerHTTP" {
#     load_balancer_arn = aws_lb.MealAppALB.arn
#     port              = 80
#     protocol          = "HTTP"

#     default_action {
#         type = "redirect"
#         redirect {
#             port        = "443"
#             protocol    = "HTTPS"
#             status_code = "HTTP_301"
#         }
#     }
# }

resource "aws_s3_bucket" "alb_logs" {
  bucket        = "meal-app-alb-logs-${var.aws_account_id}"
  force_destroy = true
}

resource "aws_s3_bucket_policy" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { AWS = "arn:aws:iam::127311923021:root" }
      Action    = "s3:PutObject"
      Resource  = "${aws_s3_bucket.alb_logs.arn}/meal-app-alb-logs/AWSLogs/${var.aws_account_id}/*"
    }]
  })
}