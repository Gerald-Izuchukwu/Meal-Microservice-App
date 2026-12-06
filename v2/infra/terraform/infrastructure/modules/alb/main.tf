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

# ── Target groups: one per public service. The ALB routes by path straight to the tasks (no gateway). ──
# The order service has no target group: it only consumes from SQS and is never reachable from outside.
# The UI has no target group either: it is a static site on S3 + CloudFront (modules/static_site).
locals {
  services = {
    auth     = { port = var.auth_port, health = "/meal-api/v2/auth/health" }
    product  = { port = var.product_port, health = "/meal-api/v2/food/health" }
    delivery = { port = var.delivery_port, health = "/meal-api/v2/delivery/health" }
  }

  # Same prefixes the nginx gateway used (location /meal-api/v2/<x>/), forwarded unchanged: the services
  # mount their routers on these full paths. Anything else gets the default action: a fixed 404.
  path_rules = {
    auth     = { priority = 10, path = "/meal-api/v2/auth/*" }
    product  = { priority = 20, path = "/meal-api/v2/food/*" }
    delivery = { priority = 30, path = "/meal-api/v2/delivery/*" }
  }
}

resource "aws_lb_target_group" "service" {
  for_each             = local.services
  name                 = "meal-app-${each.key}-tg"
  port                 = each.value.port
  protocol             = "HTTP"
  vpc_id               = var.vpc_id
  target_type          = "ip"
  deregistration_delay = 30

  health_check {
    healthy_threshold   = 3
    unhealthy_threshold = 3
    timeout             = 5
    interval            = 30
    path                = each.value.health
    matcher             = "200-299"
  }
}

# http only use this block
# Idle timeout stays at the 60 s ALB default: buy-food waits up to 25 s for the order reply.
resource "aws_lb_listener" "MealAppALBListenerHTTP" {
  load_balancer_arn = aws_lb.MealAppALB.arn
  port              = 80
  protocol          = "HTTP"

  # Only /meal-api/v2/{auth,food,delivery}/* is served (rules below). CloudFront sends the ALB nothing else,
  # so anything that reaches the default action is a direct hit on the ALB or an unknown path.
  default_action {
    type = "fixed-response"
    fixed_response {
      content_type = "text/plain"
      message_body = "Not found"
      status_code  = "404"
    }
  }
}

resource "aws_lb_listener_rule" "api" {
  for_each     = local.path_rules
  listener_arn = aws_lb_listener.MealAppALBListenerHTTP.arn
  priority     = each.value.priority

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.service[each.key].arn
  }

  condition {
    path_pattern {
      values = [each.value.path]
    }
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
#         target_group_arn = aws_lb_target_group.service["ui"].arn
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