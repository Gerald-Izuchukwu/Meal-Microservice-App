output "alb_dns_name" { value = aws_lb.MealAppALB.dns_name }
output "alb_zone_id" { value = aws_lb.MealAppALB.zone_id }

# Target group ARNs by service (auth, product, delivery, ui). depends_on makes every ECS service that uses
# these wait until the listener and its rules exist: ECS refuses a target group that is not attached to a load balancer.
output "target_group_arns" {
  value      = { for k, tg in aws_lb_target_group.service : k => tg.arn }
  depends_on = [aws_lb_listener.MealAppALBListenerHTTP, aws_lb_listener_rule.api]
}
