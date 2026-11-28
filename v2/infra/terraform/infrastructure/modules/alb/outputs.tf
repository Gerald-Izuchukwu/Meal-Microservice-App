output "alb_dns_name" { value = aws_lb.MealAppALB.dns_name }
output "alb_zone_id" { value = aws_lb.MealAppALB.zone_id }
output "target_group_arn" { value = aws_lb_target_group.MealAppALBTargetGroup.arn }