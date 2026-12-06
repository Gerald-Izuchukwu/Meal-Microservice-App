#!/usr/bin/env bash
# Tear everything down and verify nothing billable is left. Run from v2/infra/terraform/infrastructure.
# ECR repos and the Terraform state bucket are NOT managed by this stack, so they survive.
set -uo pipefail
REGION=${REGION:-us-east-1}
CLUSTER=meal-app-ecs-cluster

read -r -p "Destroy ALL v2 infrastructure in $REGION? Type 'destroy' to continue: " a
[ "$a" = destroy ] || { echo aborted; exit 1; }

echo "1) scale services to 0 (clean task shutdown, avoids Cloud Map deregistration hangs)"
for s in user-auth product order delivery; do
  aws ecs update-service --cluster "$CLUSTER" --service "$s" --desired-count 0 --region "$REGION" >/dev/null && echo "  $s -> 0" || echo "  $s: could not scale (error above; continuing)"
done
sleep 30

echo "2) terraform destroy"
echo "  (press Ctrl+C only ONCE; a second Ctrl+C leaves the state lock behind)"
terraform destroy -auto-approve 2>&1 | tee destroy.txt

echo "3) verify nothing billable is left"
echo "  NAT gateways (not deleted):"
aws ec2 describe-nat-gateways --region "$REGION" --filter Name=state,Values=available,pending \
  --query 'NatGateways[].[NatGatewayId,VpcId]' --output text
echo "  Elastic IPs:"
aws ec2 describe-addresses --region "$REGION" --query 'Addresses[].[PublicIp,AssociationId]' --output text
echo "  CloudFront distributions (Meal App):"
aws cloudfront list-distributions --query "DistributionList.Items[?starts_with(Comment, 'Meal App')].[Id,DomainName,Status]" --output text
echo "  UI bucket:"
aws s3api list-buckets --query "Buckets[?starts_with(Name, 'meal-app-ui-')].Name" --output text
echo "  Load balancers:"
aws elbv2 describe-load-balancers --region "$REGION" --query 'LoadBalancers[].LoadBalancerName' --output text
echo "  DocumentDB clusters:"
aws docdb describe-db-clusters --region "$REGION" --query 'DBClusters[].DBClusterIdentifier' --output text
echo "  ECS clusters:"
aws ecs list-clusters --region "$REGION" --query 'clusterArns' --output text
echo "  SQS queues:"
aws sqs list-queues --region "$REGION" --query 'QueueUrls' --output text 2>/dev/null || true
echo "  CloudWatch log groups /ecs/meal-app:"
aws logs describe-log-groups --log-group-name-prefix /ecs/meal-app --region "$REGION" --query 'logGroups[].logGroupName' --output text
echo
echo "Every list above should be empty. Anything printed is still costing money (or about to)."