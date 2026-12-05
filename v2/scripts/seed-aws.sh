#!/usr/bin/env bash
# Seeds the menu and 3 test users into DocumentDB using one-off Fargate tasks.
# DocumentDB is private, so the seed runs INSIDE the VPC using the already-deployed service task definitions.
# Run from anywhere after `terraform apply` once all services show 1/1.
set -euo pipefail
REGION=${REGION:-us-east-1}
CLUSTER=${CLUSTER:-meal-app-ecs-cluster}

# run_oneoff <ecs-service> <container-name> <command-json-array>
run_oneoff() {
  local svc=$1 container=$2 cmd=$3
  local td net overrides task_arn task_id code
  td=$(aws ecs describe-services --cluster "$CLUSTER" --services "$svc" --region "$REGION" \
        --query 'services[0].taskDefinition' --output text)
  net=$(aws ecs describe-services --cluster "$CLUSTER" --services "$svc" --region "$REGION" \
        --query 'services[0].networkConfiguration.awsvpcConfiguration.{subnets:subnets,securityGroups:securityGroups,assignPublicIp:assignPublicIp}' --output json)
  overrides=$(node -e 'console.log(JSON.stringify({containerOverrides:[{name:process.argv[1],command:JSON.parse(process.argv[2])}]}))' "$container" "$cmd")
  task_arn=$(aws ecs run-task --cluster "$CLUSTER" --region "$REGION" --launch-type FARGATE \
        --task-definition "$td" --count 1 \
        --network-configuration "{\"awsvpcConfiguration\":$net}" \
        --overrides "$overrides" --query 'tasks[0].taskArn' --output text)
  task_id=${task_arn##*/}
  echo "  task $task_id started, waiting..."
  aws ecs wait tasks-stopped --cluster "$CLUSTER" --tasks "$task_arn" --region "$REGION"
  code=$(aws ecs describe-tasks --cluster "$CLUSTER" --tasks "$task_arn" --region "$REGION" \
        --query 'tasks[0].containers[0].exitCode' --output text)
  sleep 5
  local group
  group=$(aws ecs describe-task-definition --task-definition "$td" --region "$REGION" \
        --query 'taskDefinition.containerDefinitions[0].logConfiguration.options."awslogs-group"' --output text)
  aws logs tail "$group" --log-stream-names "ecs/$container/$task_id" --since 10m --region "$REGION" 2>/dev/null | tail -8 | sed 's/^/    /' || true
  if [ "$code" != "0" ]; then echo "  FAILED (exit code $code)"; exit 1; fi
  echo "  ok"
}

echo "1) wipe + import menu (product image: seeder.js)"
run_oneoff product meal-app_product-service '["node","seeder.js","-d"]'
run_oneoff product meal-app_product-service '["node","seeder.js","-i"]'

echo "2) create test users directly in DocumentDB (bypasses SES)"
USERS_JS=$(cat <<'JS'
const mk=async(name,email,role)=>{const U=require('./models/UserModel');try{await U.create({name,email,password:'Passw0rd!',role});console.log('created',email)}catch(e){console.log('skip',email,e.message)}};
require('./database/db')().then(async()=>{await mk('Cust','cust@test.com','user');await mk('Agent','agent@test.com','delivery-agent');await mk('Admin','admin@test.com','admin');process.exit(0)})
JS
)
CMD=$(node -e 'console.log(JSON.stringify(["node","-e",process.argv[1]]))' "$USERS_JS")
run_oneoff user-auth meal-app_auth-service "$CMD"

echo "Done. Users: cust@test.com / agent@test.com / admin@test.com, password Passw0rd!"
