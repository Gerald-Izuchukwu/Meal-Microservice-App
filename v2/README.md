# Meal App v2

> Paths in this file are relative to `v2/`.

---

## 1. Overview

v2 is the cloud-native version of the meal ordering app ("Chop Chop"). It runs on AWS and is built on demand with Terraform. You apply the stack, use it, and destroy it when you are done. The plan creates 178 resources.

The app has four Node.js services: `user-auth`, `product`, `order` and `delivery`. The UI is a React single-page app.

---

## 2. Architecture

![v2 architecture](docs/meal-app-v2-architecture-dark.gif)

- **Entry point:** CloudFront is the only public entry point (HTTPS). It serves the UI from a private S3 bucket through Origin Access Control. It sends `/meal-api/v2/*` to an Application Load Balancer. The browser sees one origin, so the API needs no CORS.
- **Routing:** the ALB routes `/meal-api/v2/auth/*`, `/meal-api/v2/food/*` and `/meal-api/v2/delivery/*` to one target group each. Every other path gets a fixed 404.
- **Compute:** ECS on Fargate, ARM64 (Graviton), one task per service. The order service has no public route. It only reads the `ORDER` queue. Services find each other through the Cloud Map namespace `mealapp.local`.
- **Data:** Amazon DocumentDB (MongoDB-compatible), one `db.t3.medium` instance, TLS on.
- **Messaging:** Amazon SQS. Four queues (`USER`, `PRODUCT`, `ORDER`, `DELIVERY`), each with a dead-letter queue. Order and delivery handlers are idempotent.
- **Identity:** an Amazon Cognito user pool with the groups `user`, `admin` and `delivery-agent`. A post-confirmation Lambda adds each new sign-up to `user` and writes a profile to DocumentDB.
- **Config and secrets:** SSM Parameter Store under `/meal-app/<service>/<NAME>`. Secrets are `SecureString` parameters. ECS injects them into the containers.
- **Monitoring:** CloudWatch Logs for every service and the Lambda, plus ECS Container Insights.
- **Images:** Amazon ECR, tag `v2`. The ECR repositories are not part of this stack.

---

## 3. Prerequisites

- An AWS account on a paid plan. DocumentDB is not available on free-plan accounts; the apply fails with FreeTierRestrictionError. A test session costs a few cents to a few dollars if you tear the stack down afterwards.
- AWS CLI v2, with credentials configured.
- Terraform 1.10 or later (below 2.0).
- Docker with buildx, able to build `linux/arm64` images.
- Node.js 20 and npm.
- curl.
- Four ECR repositories in `us-east-1`: `meal_api_authservice`, `meal_api_productservice`, `meal_api_orderservice` and `meal_api_deliveryservice`.

The ECS task definitions in `infra/terraform/infrastructure/modules/compute/json_data/*.json` contain the AWS account ID of the image registry. Set it to your own account ID.

---

## 4. Deploy

**1. Create the state bucket and the budget alert.** This is done once. The bucket is `meal-app-v2-terraform-state`.

```bash
cd infra/terraform/backend
cp tfvars.example terraform.tfvars      # set aws_region and budget_email
terraform init
terraform apply
```

**2. Download the DocumentDB CA bundle** into each service folder. The Dockerfiles copy it into the image.

```bash
for s in UserAuthService ProductService OrderService DeliveryService; do
  curl -fsSL -o src/$s/global-bundle.pem https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem
done
```

**3. Build and push the ARM64 images.**

```bash
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
REGISTRY="$ACCOUNT_ID.dkr.ecr.us-east-1.amazonaws.com"
: "${REGISTRY:?REGISTRY is empty}"
aws ecr get-login-password --region us-east-1 | docker login --username AWS --password-stdin "$REGISTRY"

build_push() {   # <context> <repo>
  docker build --platform linux/arm64 -t "$REGISTRY/$2:v2" "$1" && docker push "$REGISTRY/$2:v2"
}
build_push src/UserAuthService meal_api_authservice
build_push src/ProductService  meal_api_productservice
build_push src/OrderService    meal_api_orderservice
build_push src/DeliveryService meal_api_deliveryservice
```

**4. Build the post-confirmation Lambda.** The plan stops with "Lambda dependencies missing" if you skip this.

```bash
./infra/terraform/infrastructure/modules/cognito/lambda/post-confirmation/build.sh
```

**5. Apply the stack.** Copy `tfvars.example` to `terraform.tfvars` and fill it in. For `doc_db_password`, use a hex string such as the output of `openssl rand -hex 20`. DocumentDB rejects `/`, `@`, `"` and spaces.

```bash
cd infra/terraform/infrastructure
cp tfvars.example terraform.tfvars
terraform init
terraform plan            # do not use -out: plan files hold secrets in plain text
terraform apply
```

Wait until every ECS service shows 1/1 running. Then run these scripts from the same folder:

```bash
../../../scripts/deploy-ui.sh            # build the UI and upload it to S3 + CloudFront
../../../scripts/seed-aws.sh             # load the menu and the test profiles into DocumentDB
../../../scripts/cognito-seed-users.sh   # create the Cognito test users
../../../scripts/smoke-test-aws.sh       # check the API through CloudFront
terraform output -raw app_url            # open this URL in the browser
```

---

## 5. Tear down

```bash
cd infra/terraform/infrastructure
../../../scripts/destroy.sh
```

Type `destroy` when asked. The script scales the services to 0, runs `terraform destroy` and lists anything left over. Every list it prints should be empty.

The state bucket, the budget alert and the ECR repositories stay. They are not part of the main stack.
