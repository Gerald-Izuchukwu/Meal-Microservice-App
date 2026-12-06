# Meal App v2: working manual

> Paths in this file are relative to `v2/` unless they start with `v2/`. `v1/` is never touched by v2 work.

---

## 1. Overview and status

v2 is the cloud-native rewrite of the meal ordering app ("Chop Chop"). It runs on AWS and is built **on demand** with Terraform: apply it, test it, screenshot it, destroy it.

- **Compute:** ECS on Fargate, **ARM64** (Graviton). Four services: `user-auth`, `product`, `order`, `delivery`.
- **UI:** a static site. The React build is in a private S3 bucket that only CloudFront can read (Origin Access Control).
- **Data:** Amazon DocumentDB (Mongo-compatible), one `db.t3.medium` instance, TLS on.
- **Messaging:** SQS. Four queues (`USER`, `PRODUCT`, `ORDER`, `DELIVERY`), each with a dead-letter queue.
- **Config and secrets:** SSM Parameter Store only (`/meal-app/<service>/<NAME>`), injected as ECS `secrets`.
- **Ingress:** **CloudFront is the single public entry point** (HTTPS, default `*.cloudfront.net` certificate). It serves the UI from S3 and proxies `/meal-api/v2/*` to an Application Load Balancer, so the browser sees one origin and the API needs no CORS. The ALB does **path routing**, one target group per public API service, and answers everything else with a fixed 404. There is no nginx on AWS.
- **Service discovery:** Cloud Map private DNS namespace `mealapp.local`.
- **Identity:** Amazon Cognito user pool, groups `user`, `admin` and `delivery-agent`, and a **post-confirmation Lambda** that adds new sign-ups to `user` and writes a profile record to DocumentDB.
- **Images:** ECR, tag `v2`. The repos are not managed by this stack.

### Status

| Item | State |
|---|---|
| Services with SQS instead of HTTP calls (product → order → delivery), idempotent order/delivery handlers | works locally |
| Local stack `docker-compose.local.yml` + `smoke-test.sh` + `local-test/idempotency-test.sh` | works locally (tested 2026-12-06) |
| Auth/product/delivery `AUTH_MODE=legacy` (HS256), auth `/me` + `/:id` owner-or-admin check | works locally |
| Monthly budget alert (USD 5; email at 80% actual, 100% forecast) | defined in `infra/terraform/backend`, applied with the backend root |
| Auth/product/delivery `AUTH_MODE=cognito` (Cognito ID tokens) | written (needs AWS to test) |
| Secret SSM parameters (`MONGO_DB_PASSWORD` and the other secrets) as `SecureString` | written |
| UI sign-up / login through Cognito | written (falls back to legacy login when no client ID is set) |
| Terraform remote state bucket (`infra/terraform/backend`) | applied |
| Terraform version pinned: `required_version = ">= 1.10, < 2.0"` in both roots | done |
| Terraform main stack (`infra/terraform/infrastructure`) | written |
| Cognito user pool + post-confirmation Lambda | written |
| UI on S3 + CloudFront (OAC); CloudFront proxies `/meal-api/v2/*` to the ALB and is the single public entry point | written (`modules/static_site`) |
| ALB serves only `/meal-api/v2/{auth,food,delivery}/*` (one target group each); default action: fixed 404 | written |
| ARM64 images pushed to ECR with tag `v2` | done |
| `seed-aws.sh`, `cognito-seed-users.sh`, `deploy-ui.sh`, `smoke-test-aws.sh`, `destroy.sh` | written |
| End-to-end test on AWS | not yet run |

---

## 2. Architecture

```mermaid
flowchart LR
    user([Browser])

    subgraph AWS["AWS us-east-1"]
        cognito["Cognito user pool<br/>groups: user, admin, delivery-agent"]
        cf["CloudFront<br/>HTTPS, *.cloudfront.net"]
        s3[("S3 meal-app-ui-&lt;account&gt;<br/>private, OAC")]

        subgraph VPC["VPC 10.0.0.0/16"]
            subgraph Public["Public subnets x2"]
                alb["ALB meal-app-alb<br/>HTTP :80"]
                nat["NAT gateway + EIP"]
            end

            subgraph Private["Private subnets x2 (ECS Fargate ARM64)"]
                auth["user-auth :9602"]
                product["product :9601<br/>exactly 1 task"]
                order["order :9600<br/>queue only, no route"]
                delivery["delivery :9603"]
                lambda["post-confirmation Lambda"]
            end

            subgraph DB["DB subnets x2"]
                docdb[("DocumentDB<br/>meal-app-cluster")]
            end
        end

        subgraph SQS["SQS (each queue has a DLQ)"]
            qorder["meal-app-order-queue"]
            qproduct["meal-app-product-queue"]
            qdelivery["meal-app-delivery-queue"]
            quser["meal-app-user-queue"]
            dlq["meal-app-*-dlq"]
        end

        ssm["SSM Parameter Store<br/>/meal-app/*"]
        cloudmap["Cloud Map<br/>mealapp.local"]
        ecr["ECR repos, tag v2"]
        cw["CloudWatch Logs<br/>/ecs/meal-app/*"]
    end

    user -->|HTTPS| cf
    cf -->|"default: UI files (OAC)"| s3
    cf -->|"/meal-api/v2/* over HTTP"| alb
    user -->|SignUp / InitiateAuth| cognito
    alb -->|"/meal-api/v2/auth/* (10)"| auth
    alb -->|"/meal-api/v2/food/* (20)"| product
    alb -->|"/meal-api/v2/delivery/* (30)"| delivery
    alb -.->|"anything else"| nf404["fixed 404"]

    product -->|send order| qorder
    qorder --> order
    order -->|reply + correlationId| qproduct
    qproduct --> product
    order -->|forward order| qdelivery
    qdelivery --> delivery
    auth <--> quser
    qorder -.->|after maxReceiveCount| dlq
    qdelivery -.-> dlq

    cognito -->|post confirmation| lambda
    lambda --> docdb
    lambda --> ssm
    auth & product & order & delivery --> docdb

    ssm -.->|ECS secrets| auth & product & order & delivery
    ecr -.->|image pull via NAT| Private
    Private -.-> cw
    Private -.-> cloudmap
    Private -->|egress| nat
```

**nginx is not part of the AWS deployment.** On AWS the ALB does the path routing straight to the target groups. nginx is used only by the local docker-compose stack (`local-test/gateway.local.conf`). The `Nginx/` folder (`Nginx/Dockerfile`, `Nginx/nginx-gateway.conf`) holds the old ECS gateway config, which uses Cloud Map names such as `auth.mealapp.local:9602`. Nothing in Terraform deploys it.

The order service has **no target group and no ALB rule**. It only consumes the `ORDER` queue. Its security group accepts traffic from the product SG only.

**The UI is a static site on S3 + CloudFront** (`modules/static_site`). There is no `ui` ECS service, target group, security group or Cloud Map entry. CloudFront has two origins: the private S3 bucket (default behavior, read through Origin Access Control) and the ALB (behavior `/meal-api/v2/*`, HTTP to the origin, all methods, no caching, every viewer header except `Host`, all query strings, no cookies, because the UI sends Cognito ID tokens in the `Authorization` header). A CloudFront Function on the S3 behavior serves `/index.html` for any path without a file extension, so client-side routes survive a refresh. It is not done with CloudFront custom error responses, because those apply to the whole distribution and would replace the API's own 403/404 replies with the UI page. The build and its `config.json` are uploaded by `scripts/deploy-ui.sh` ([section 5](#5-build-and-push-images-arm64)), not by Terraform.

---

## 3. Prerequisites

| Tool | Version you can verify in the repo | Notes |
|---|---|---|
| Terraform | `required_version = ">= 1.10, < 2.0"` in both roots (1.10+ for S3 native locking). Written and tested with 1.17.1 | Providers: `hashicorp/aws ~> 6.0` in both roots (locks: 6.62.0 root, 6.74.0 backend), `hashicorp/archive ~> 2.0` (lock 2.8.1) |
| AWS CLI | v2 (the scripts use `aws ecs wait`, `aws logs tail`, `aws cognito-idp initiate-auth`) | This machine has 2.39.5 |
| Docker + buildx | needs `--platform linux/arm64` support | This machine has buildx 0.38.1 |
| Node.js | 20 (`node:20-alpine` images, Lambda `nodejs20.x`) | The scripts also call `node -e` for JSON handling. Any recent Node works for that |
| npm | for `build.sh` (`npm ci --omit=dev`) | |
| curl | for `build.sh` and the smoke tests | |

You also need an AWS account with credentials configured, and the S3 state bucket `meal-app-v2-terraform-state`. It is created by `infra/terraform/backend` and used by `infrastructure/backend.tf` with `use_lockfile = true`.

Every Dockerfile under `src/<Service>/` runs `COPY global-bundle.pem`. That file is gitignored, so download it into each service folder before building:

```bash
for s in UserAuthService ProductService OrderService DeliveryService; do
  curl -fsSL -o src/$s/global-bundle.pem https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem
done
```

---

## 4. Local stack

The local stack is Mongo 7, ElasticMQ (SQS-compatible, same 4 queues + DLQs as Terraform), the four services, the UI, and an nginx gateway with the same routing as the ALB. Product and delivery run with `AUTH_MODE: legacy` here, so tokens come from the local auth service, not Cognito.

```bash
cd v2
cp .env.local.example .env          # optional: only needed for SES (register/saveuser). Never commit .env
docker compose -f docker-compose.local.yml up --build -d
./smoke-test.sh                     # GATEWAY defaults to http://localhost:8084
```

Ports:

| What | URL / port |
|---|---|
| Gateway (UI + API) | http://localhost:8084 |
| ElasticMQ SQS API | 9324 |
| ElasticMQ web UI (queue depths, DLQs) | http://localhost:9325 |
| Mongo | 27017 |
| order / product / auth / delivery | 9600 / 9601 / 9602 / 9603 |

What `smoke-test.sh` does, and the expected result:
1. Health checks for auth, product (`/food/health`) and delivery through the gateway.
2. Wipes and imports the menu (`node seeder.js -d`, then `-i`, run inside the `product` container).
3. Creates 3 users (`cust@test.com`, `agent@test.com`, `admin@test.com`) directly in Mongo, which bypasses SES.
4. Logs in through `/meal-api/v2/auth/login`.
5. Sends 4 concurrent `buy-food` orders.
6. Lists the agent's pending deliveries.

Step 4b checks `GET /meal-api/v2/auth/me` (returns `cust@test.com`), a 403 when the customer reads the agent's `/:id`, and a 401 for `/me` without a token.

**Expect: 4 distinct order ids, and `pending deliveries: 4` on a fresh stack** (the number grows if Mongo still holds earlier runs). The DLQs should stay empty (check http://localhost:9325).

Idempotency test (same stack):

```bash
./local-test/idempotency-test.sh
```

It sends the same ORDER message twice and expects exactly 1 order and 1 delivery record. Then it calls the delivery handler twice with the same SQS MessageId and expects 1 record. Expected: `Result: 4 passed, 0 failed`.

**After rebuilding only some services** (`docker compose … up --build -d auth order delivery`), run `docker compose -f docker-compose.local.yml restart gateway`. Otherwise nginx keeps the old container IPs and returns 502.

Teardown:

```bash
docker compose -f docker-compose.local.yml down        # no named volumes are defined, so Mongo data does not survive a down
```

---

## 5. Build and push images (ARM64)

The Fargate tasks are `cpu_architecture = "ARM64"`, so every image must be `linux/arm64`. The task definitions expect these repos and tags in `us-east-1`:

| Build context | ECR repo:tag | Container name |
|---|---|---|
| `src/UserAuthService` | `meal_api_authservice:v2` | `meal-app_auth-service` |
| `src/ProductService` | `meal_api_productservice:v2` | `meal-app_product-service` |
| `src/OrderService` | `meal_api_orderservice:v2` | `meal-app_order-service` |
| `src/DeliveryService` | `meal_api_deliveryservice:v2` | `meal-app_delivery-service` |

The account ID is hardcoded in `infra/terraform/infrastructure/modules/compute/json_data/*.json`. If you deploy to a different account, change it there. The UI is not an image any more (see **Deploy the UI** below); `src/UI/Dockerfile` and `nginx.conf` are kept only for the local Compose stack.

```bash
cd v2
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
REGISTRY="$ACCOUNT_ID.dkr.ecr.us-east-1.amazonaws.com"
: "${REGISTRY:?REGISTRY is empty}"     # stop here if the account lookup failed

# ECR login: the token is valid for 12 hours. Log in again after that.
aws ecr get-login-password --region us-east-1 | docker login --username AWS --password-stdin "$REGISTRY"

build_push() {   # <context> <repo>
  docker build --platform linux/arm64 -t "$REGISTRY/$2:v2" "$1" && docker push "$REGISTRY/$2:v2"
}
build_push src/UserAuthService meal_api_authservice
build_push src/ProductService  meal_api_productservice
build_push src/OrderService    meal_api_orderservice
build_push src/DeliveryService meal_api_deliveryservice
```

Check the architecture:

```bash
docker image inspect --format '{{.Os}}/{{.Architecture}}' "$REGISTRY/meal_api_authservice:v2"   # local: expect linux/arm64
docker buildx imagetools inspect "$REGISTRY/meal_api_authservice:v2"                            # in ECR: look for Platform: linux/arm64
```

### Deploy the UI (S3 + CloudFront)

After `terraform apply`, and again after every UI change:

```bash
cd v2
./scripts/deploy-ui.sh
```

It reads the bucket, the distribution ID and the Cognito app client ID from `terraform output` (or from `UI_BUCKET`, `CF_DISTRIBUTION_ID`, `COGNITO_CLIENT_ID` if set) and then:

1. builds `src/UI` with `VITE_API_BASE_URL=""` (same origin: CloudFront proxies the API);
2. writes `dist/config.json` with `scripts/write-ui-config.sh` (`{"cognitoClientId": …, "cognitoRegion": …}`, the same file the local container writes at start). The UI still fetches `/config.json` at startup, so the client ID is never baked into the JS bundle;
3. uploads with `aws s3 sync` (hashed assets cached for a year; `index.html` `no-cache`, `config.json` `no-store`);
4. creates a CloudFront invalidation for `/*`.

`workflows/deploy-ui.yml` runs the same steps in GitHub Actions (OIDC role in `secrets.AWS_DEPLOY_ROLE_ARN`). GitHub only runs workflows from the repository root's `.github/workflows/`, so it does nothing until it is copied there. The old `meal_api_uiservice` ECR repo is no longer used; it is not managed by Terraform, so delete it by hand if you want.

**zsh pitfalls**
- **No word-splitting:** zsh does not split an unquoted `$VAR` on spaces the way bash does. `C="docker compose -f docker-compose.local.yml"; $C up` works in bash but fails in zsh ("command not found"). Run the repo scripts as scripts (they have a `#!/usr/bin/env bash` shebang) and do not paste their bodies into zsh. In zsh, use a function or an array (`C=(docker compose -f docker-compose.local.yml); $C up`).
- **Empty `REGISTRY`:** if `REGISTRY` is unset (new terminal, or a typo), the tag becomes `/meal_api_authservice:v2` or `meal_api_authservice:v2`. That gives "invalid reference format", or a push attempt to Docker Hub. The `: "${REGISTRY:?}"` guard above stops early.

---

## 6. Terraform

Two roots:
- `infra/terraform/backend`: the S3 state bucket `meal-app-v2-terraform-state` (versioned, encrypted, public access blocked). Apply it once and keep it.
- `infra/terraform/infrastructure`: everything else. State key `envs/prod/terraform.tfstate`, with S3 native locking (`use_lockfile = true`).

### Variables

Copy the example to `terraform.tfvars` (gitignored) and fill it in: `cp tfvars.example terraform.tfvars`. Note that the example file is `tfvars.example`, not `terraform.tfvars.example`.

Variables declared in `variables.tf` (names only):

| Required (no default) | With default |
|---|---|
| `gmail_user`, `gmail_pass`, `jwt_refresh_token`, `jwt_access_token_secret`, `doc_db_password`, `cluster_master_username`, `aws_account_id` | `aws_region` (us-east-1), `cluster_port` (27017), `db_post_message` (DocumentDB TLS query string), `auth_port`/`product_port`/`order_port`/`delivery_port` (9602/9601/9600/9603), `auth_db_name`/`product_db_name`/`order_db_name`/`delivery_db_name`, `certificate_arn` ("") |

The backend root has its own `infra/terraform/backend/tfvars.example` (`aws_region`, `budget_email`). Copy it to `terraform.tfvars` in that folder.

`tfvars.example` lists only variables that `variables.tf` declares. `db_post_message` and `certificate_arn` have defaults, so you can leave them out (the default `db_post_message` is the correct DocumentDB TLS string).

### DocumentDB password rule

DocumentDB rejects master passwords that contain `/`, `@`, `"` or spaces ("MasterUserPassword is not a valid password"). The services also put the password into the Mongo URI **without URL-encoding** (`src/*/database/db.js`), so other special characters break the connection too. Use a hex string:

```bash
openssl rand -hex 20      # paste into doc_db_password in terraform.tfvars. Do not echo it anywhere else
```

### Build the Lambda before planning

The post-confirmation Lambda needs `node_modules/mongodb` and `global-bundle.pem` next to `index.js`. A precondition on `aws_lambda_function.post_confirmation` fails the plan with "Lambda dependencies missing" if they are missing.

```bash
./infra/terraform/infrastructure/modules/cognito/lambda/post-confirmation/build.sh
```

### Plan and apply

```bash
cd infra/terraform/infrastructure
terraform init
terraform plan            # read it on screen. Never use -out: plan files contain secrets in plain text
terraform apply           # review the plan again, then type yes
```

**Never save plan files** (`-out=…`, `*.plan`, `tfplan`, or `terraform plan > plan.txt`). They contain secret values in plain text. `.gitignore` covers them, but do not create them in the first place.

### Outputs

```bash
terraform output cognito_user_pool_id
terraform output cognito_app_client_id
terraform output cognito_issuer
terraform output queue_urls
terraform output -raw app_url           # https://<id>.cloudfront.net: open this in the browser (UI + API)
terraform output -raw alb_dns_name      # the ALB itself: /meal-api/v2/* only, everything else is 404
```

---

## 7. Runbook in order

1. **Budget alert.** Defined in the backend Terraform (`aws_budgets_budget.monthly` in `infra/terraform/backend`): USD 5 monthly, email to `budget_email` at 80% of actual and 100% of forecasted spend. It is applied with the backend root (`cd infra/terraform/backend && terraform plan && terraform apply`, with `budget_email` set in `backend/terraform.tfvars`). It lives with the state bucket, so `destroy.sh` never removes it.
2. **Images.** The four `:v2` ARM64 service images are pushed to ECR. Rebuild and push only after code changes ([section 5](#5-build-and-push-images-arm64)).
3. **Lambda build:** `./infra/terraform/infrastructure/modules/cognito/lambda/post-confirmation/build.sh`
4. **Plan:** `cd infra/terraform/infrastructure && terraform init && terraform plan`
5. **Apply:** `terraform apply`. Then wait until every ECS service shows 1/1 running and every ALB target group is healthy. Then **deploy the UI:** `../../../scripts/deploy-ui.sh` (the CloudFront distribution takes a few minutes to deploy on first apply).
6. **Seed the menu:** `../../../scripts/seed-aws.sh`. It runs one-off Fargate tasks inside the VPC: `seeder.js -d`, then `-i`, then it creates the legacy test users in DocumentDB.
7. **Seed Cognito users:** `../../../scripts/cognito-seed-users.sh`. This creates `cust@test.com` (user), `agent@test.com` (delivery-agent) and `admin@test.com` (admin) with a permanent password: `TEST_PASSWORD` if set, otherwise the script default. Admin-created users do **not** trigger the post-confirmation Lambda.
8. **Smoke test:** `../../../scripts/smoke-test-aws.sh`. It goes through CloudFront and reads the CloudFront domain, ALB DNS name, pool ID and client ID from `terraform output`. It also checks that the ALB answers 404 outside `/meal-api/v2/*` and that API status codes pass through CloudFront unchanged. Shortcut: `SEED_USERS=1 ../../../scripts/smoke-test-aws.sh` runs step 7 first. Expected: `Result: N passed, 0 failed`.
9. **Browser click-through:** open `$(terraform output -raw app_url)`. Sign up (an email code arrives from Cognito's default sender), confirm, log in, browse the menu, and order as the customer. Log in as the agent and see the pending delivery. Check that a self-signup lands in the `user` group, and that a profile appears in the `users` collection of `auth_db`.
10. **Failure tests:**
    - Stop the delivery service: `aws ecs update-service --cluster meal-app-ecs-cluster --service delivery --desired-count 0 --region us-east-1`. Place an order. The order still succeeds, because product → order → reply does not depend on delivery. Messages pile up in `meal-app-delivery-queue`. Scale it back to 1 and watch it drain.
    - DLQs: `aws sqs get-queue-attributes --queue-url <dlq url> --attribute-names ApproximateNumberOfMessages`. They should be 0 in normal runs. A handler that keeps throwing moves a message to its DLQ after `maxReceiveCount`: 5 for product, order and delivery, 20 for user.
11. **Screenshots to capture:**
    - ECS cluster `meal-app-ecs-cluster`: all 4 services 1/1
    - ALB `meal-app-alb`: listener rules (default: fixed 404) and the 3 target groups healthy
    - CloudFront distribution: the two origins and the `/meal-api/v2/*` behavior
    - SQS: the 4 queues and 4 DLQs, with message counts
    - CloudWatch: `/ecs/meal-app/order-service` log lines while orders flow
    - UI loaded through the CloudFront domain
    - DocumentDB `meal-app-cluster` and its instance
    - Cloud Map namespace `mealapp.local` with its registered services
12. **Destroy:** `cd infra/terraform/infrastructure && ../../../scripts/destroy.sh`. Type `destroy` when asked. The script scales services to 0, runs `terraform destroy` (output saved to `destroy.txt`, which is gitignored), and lists the leftovers.
13. **Leftovers check:** every list `destroy.sh` prints (NAT gateways, Elastic IPs, load balancers, DocumentDB clusters, ECS clusters, SQS queues, `/ecs/meal-app` log groups) must be empty, and so must the CloudFront and UI bucket lists. ECR repos and the state bucket survive by design. Also check the Lambda log group `/aws/lambda/meal-app-post-confirmation` (Terraform-managed, so it should be gone) and the ALB logs bucket `meal-app-alb-logs-<account id>` (`force_destroy = true`).

### Cost (approximate, from list prices; check the AWS Pricing Calculator)

| Item | ≈ $/hour |
|---|---|
| NAT gateway (+ its public IPv4) | 0.050 |
| ALB (base + light LCU use + 2 public IPv4) | 0.040 |
| DocumentDB `db.t3.medium` (storage/IO extra, small) | 0.080 |
| Fargate ARM64: 4 tasks × 0.5 vCPU / 1 GB | 0.080 |
| CloudFront + S3 for the UI (test traffic is inside the always-free tier) | ~0 |
| CloudWatch Logs, Container Insights, SQS, Cloud Map, SSM, Lambda | ~0.01–0.02 |
| **Total** | **≈ $0.27/hour → ≈ $6.50/day if left running** |

Approximate, from us-east-1 on-demand list prices; check the AWS Pricing Calculator. Data transfer is not included.

---

## 8. API and routing

### ALB listener `:80` rules (`modules/alb/main.tf`)

| Priority | Path pattern | Target group | Port | Health check path |
|---|---|---|---|---|
| 10 | `/meal-api/v2/auth/*` | `meal-app-auth-tg` | 9602 | `/meal-api/v2/auth/health` |
| 20 | `/meal-api/v2/food/*` | `meal-app-product-tg` | 9601 | `/meal-api/v2/food/health` |
| 30 | `/meal-api/v2/delivery/*` | `meal-app-delivery-tg` | 9603 | `/meal-api/v2/delivery/health` |
| default | everything else | none: fixed response **404** `Not found` | | |

Target groups are `target_type = "ip"`, healthy on HTTP 200–299, with 30 s deregistration delay. Paths are forwarded unchanged. The ALB has no HTTPS listener: TLS ends at CloudFront, and CloudFront reaches the ALB over HTTP. The HTTPS + redirect block in `alb/main.tf` stays commented out.

### CloudFront behaviors (`modules/static_site/main.tf`)

| Path pattern | Origin | Methods | Caching | Forwarded |
|---|---|---|---|---|
| `/meal-api/v2/*` | ALB (HTTP only) | all | none (`Managed-CachingDisabled`) | all headers except `Host`, all query strings, no cookies |
| default | S3 bucket (OAC) | GET, HEAD, OPTIONS | `Managed-CachingOptimized`, honouring the per-file `Cache-Control` set by `deploy-ui.sh` | extension-less paths rewritten to `/index.html` |

Viewers on HTTP are redirected to HTTPS on both behaviors. `/meal-api/v2/order/*` reaches the ALB and gets its default 404 (the order service has no rule).

### Routes

"Auth" means a valid Bearer token. On AWS this is a Cognito **ID token** (product and delivery); locally it is a legacy HS256 token. Roles come from Cognito groups: highest privilege wins, `admin` > `delivery-agent` > `user`.

**Product** (`/meal-api/v2/food`, `src/ProductService/routes/foodRoutes.js`)

| Method | Path | Auth | Role |
|---|---|---|---|
| GET | `/health` | none | – |
| GET | `/get-food` | none | – |
| GET | `/get-food-type` | none | – |
| GET | `/discountedFoods` | none | – |
| POST | `/buy-food` | yes | `user` |
| POST | `/add-to-cart` | yes | `user` |
| POST | `/add-food` | yes | `admin` |
| GET | `/:id` | yes | any |
| PUT / DELETE | `/:id` | yes | `admin` |

**Delivery** (`/meal-api/v2/delivery`, `src/DeliveryService/routes/index.js`)

| Method | Path | Auth | Role |
|---|---|---|---|
| GET | `/health` | none | – |
| GET | `/getPendingOrder` | yes | `delivery-agent`. Per delivery: `_id`, `Address`, `EstimatedDeliveryTime`, `PaymentOnDelivery`, `Delivered`, `DeliveredBy`, and `Order.totalPrice`/`isAssigned`/`assignedTo` only (no customer email, no food items) |
| PUT | `/acceptOrder/:id` | yes | `delivery-agent`. **409** "Order already assigned" if another agent has it; the same agent again gets 200. Unknown id: **404** |
| POST | `/deliveryComplete/:id` | yes | `delivery-agent` (the assigned one). Returns the same limited fields as `/getPendingOrder`. Unknown id: **404** |
| POST | `/saveOrder` | yes | any |

**User-auth** (`/meal-api/v2/auth`, `src/UserAuthService/routes/userRoutes.js`). `/me` and `/:id` use the same `AUTH_MODE` middleware as product and delivery (Cognito on AWS, legacy locally). `/register`, `/saveuser`, `/login` and `/resetpassword` are the legacy flow: they exist **only when `AUTH_MODE=legacy`** (the local stack). In any other mode (Cognito on AWS) they answer exactly like an unknown route (404 `Cannot <METHOD> <path>`), via the `legacyOnly` middleware. The UI only calls them in legacy mode, and the post-confirmation Lambda never calls the auth service.

| Method | Path | Auth | Notes |
|---|---|---|---|
| GET | `/health` | none | |
| POST | `/register` | none (legacy only) | 400 unless `name` is non-empty, `email` is valid (trimmed, lower-cased) and `password` has 8+ characters. `role` may be `user` or `delivery-agent`; anything else, including `admin`, becomes `user`. The password is bcrypt-hashed **before** the user goes to the USER queue, then SES verification starts |
| GET / POST | `/saveuser` | none (legacy only) | reads the USER queue and saves verified users; the queued hash is stored as is (hashed exactly once) |
| POST | `/login` | none (legacy only) | returns a legacy HS256 `access_token`. The email is trimmed and matched case-insensitively (exact match first, then an escaped, anchored regex, so `a.*@x.com` only matches that literal text). The token carries the stored email exactly as in the database |
| POST | `/resetpassword` | none (legacy only) | always 200 "If an account exists for this email, a reset link has been sent." (400 without an email). The mail is sent only for a known account; unknown emails and send failures are logged server-side only |
| DELETE | `/logout` | none | |
| GET | `/me` | yes | the caller's profile from the `users` collection, found by token email (or Cognito `sub` → `cognitoSub`). 404 if no profile. Password hash never returned |
| GET / PUT | `/:id` | yes | the same user (email compared case-insensitively) or `admin`, else **403** (also for unknown ids). Get user / update password. Admin with an unknown id: **404** "No user found" |

**Order** (`/meal-api/v2/order`): `/health`, `/myOrders`, `/myOrders/:id`, `/receivedOrder/:id`, `/getPendingOrder` exist in code with the legacy `isAuthenticated` (HS256; a missing header, missing Bearer token or invalid/expired token gives **401**), but **are not routed by the ALB**. A missing order, or another user's order, gives **404** "No order found". On AWS the order service is reachable only through the `ORDER` queue.

---

## 9. Design notes

**SQS request/reply (buy-food).** `buyFood` creates a `correlationId` (`crypto.randomUUID()`) and registers a waiter **before** sending to `meal-app-order-queue`. The order service saves the order, forwards `{order}` to the DELIVERY queue, and replies `{data, correlationId}` on the PRODUCT queue. Product's reply consumer resolves the matching waiter. If no reply arrives in **25 s**, the API returns **202** `{"msg": "Order received, still processing"}`. The 25 s fits inside the 60 s ALB idle timeout (and the local nginx `proxy_read_timeout 60s`).

**Why product must stay at one task.** The waiters live in an in-memory `Map` inside one process, and every product task reads the same shared PRODUCT queue. With two tasks, task B can receive and delete a reply meant for task A. Task A then times out with 202. The fix is per-task reply queues (see next steps). Until then, keep `desired_count = 1` for `product`.

**Consumers.** All loops long-poll (`WaitTimeSeconds: 20`, and the queues default `receive_wait_time_seconds = 20`). A message is deleted **only after the handler succeeds**. If the handler throws, the message reappears after the visibility timeout, and goes to the DLQ after `maxReceiveCount`. Delivery is **at-least-once**, so the handlers are idempotent. The key is the message's `correlationId`, or the SQS `MessageId` when there is none. It is stored as `correlationId` on the Order and Delivery documents, which have a unique sparse index on it. A duplicate insert (Mongo error 11000) is treated as already processed: no new document is created and the message is deleted. On a duplicate, the order handler re-sends the delivery message and the reply for the existing order, so a crash between "saved" and "sent" still completes. That is safe because delivery dedups on the same key. Tested by `local-test/idempotency-test.sh`.

**AUTH_MODE** (product and delivery `isAuthenticated.js`):
- `cognito` (the default; set in SSM on AWS): verifies Cognito **ID tokens** with `aws-jwt-verify` (`tokenUse: 'id'`, client ID checked).
- `legacy` (local compose only): verifies HS256 tokens with `JWT_ACCESS_TOKEN_SECRET`.
- Any other value throws at startup.
- **Fail-closed:** in `cognito` mode, a missing `COGNITO_USER_POOL_ID` or `COGNITO_APP_CLIENT_ID` stops the service at startup. It never falls back to legacy.

**ID token as Bearer.** The UI and `smoke-test-aws.sh` send `AuthenticationResult.IdToken`, not the access token, because the ID token carries `email`, `name` and `cognito:groups`. The UI refreshes it with `REFRESH_TOKEN_AUTH`. Token lifetimes: ID/access 30 min, refresh 7 days.

**Status codes.** A missing, malformed, expired or tampered token gives **401** in every service, the order service included. A valid token with the wrong role gives **403**. A missing record gives **404**: `GET /auth/:id`, `PUT /auth/:id` ("No user found"), `GET` and `DELETE /food/:id` ("No <type> found"), `GET`/`PUT`/`DELETE /order/myOrders/:id` ("No order found", also for another user's order), and `PUT /delivery/acceptOrder/:id` / `POST /delivery/deliveryComplete/:id` ("No order found or order might have been deleted"). A malformed id gives **400** "Invalid _id". A missing `?type=` on any `/food` route that needs it, `DELETE /food/:id` included, gives **400** "Please provide a valid food type". Tokens are never logged; only the error name is. New Dish items are saved with `type: "Dish"`.

**The user service after Cognito.** Cognito owns sign-in: credentials, sign-up, email verification and groups. The user service exposes `GET /meal-api/v2/auth/me` for the caller's own profile, and limits `GET` and `PUT /meal-api/v2/auth/:id` to the owner or an admin (403 otherwise). Self-signups can only ever get `user`; admins add other groups. The post-confirmation Lambda writes the profile (`email`, `name`, `role: user`, `cognitoSub`, no password) to the `users` collection in `auth_db`, which is the same collection the user service's `User` model uses. The user-auth service still runs and is still routed. It provides health, the legacy register → USER queue → `/saveuser` → login flow (for the local stack and the UI's legacy mode), and the user profile records, readable through `GET /me` (and `GET /:id` for the owner or an admin). The auth service now has `AUTH_MODE`, `COGNITO_USER_POOL_ID` and `COGNITO_APP_CLIENT_ID` in SSM like product and delivery. Cognito-seeded test users have no Lambda-created profile, so on AWS `/me` relies on the profiles `seed-aws.sh` creates for the same emails.

**Cognito client.** `USER_PASSWORD_AUTH` (no SRP library in the UI), no client secret, `prevent_user_existence_errors = ENABLED` (same response for unknown email and wrong password), token revocation on. Emails go through `COGNITO_DEFAULT`, limited to about 50 per day.

---

## 10. Security notes

- **SSM Parameter Store only, no Secrets Manager.** The `configs&secrets` module writes `/meal-app/{auth,product,order,delivery}/<NAME>`. `MONGO_DB_PASSWORD` and the other secrets (the names in `local.secret_names`) are `SecureString` parameters, encrypted with the AWS managed `aws/ssm` key. Everything else is `String`. ECS injects them as container `secrets`. The task execution role has `AmazonSSMReadOnlyAccess` (includes `ssm:GetParameters` on all paths). No `kms:Decrypt` grant is needed, because the `aws/ssm` key policy allows any principal in the account to decrypt through SSM. If you ever switch to a customer-managed KMS key (`key_id`), add `kms:Decrypt` on that key to the execution role and the Lambda role. The Lambda can read only its 5 DB parameters, and it reads them with `WithDecryption: true`.
- **Never commit:** `terraform.tfvars` / `*.tfvars`, plan files (`*.plan`, `tfplan`, `plan.txt`, `apply*.txt`, `destroy.txt`), `*.tfstate`, `.terraform/`, `*.pem` (including `global-bundle.pem`), `.env`, and the Lambda `node_modules/` and `post-confirmation.zip`. All of these are in `v2/.gitignore`.
- `v2/plan.txt` currently exists on disk and is ignored. Do not commit it; delete it when you no longer need it.
- **Pending follow-up:** purge old plan files from git history (`git filter-repo`). See next steps.
- IAM is shared: all tasks use one task role with SES + SQS on all queues. Scoping per service is a noted future change (`modules/iam/main.tf`).

---

## 11. Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Fargate: invalid CPU or memory value ("512 CPU, 512 memory") | 0.5 vCPU (512) needs 1024–4096 MB memory | Use a valid pair. The service tasks use `cpu = 512`, `memory = 1024` |
| DocumentDB: "MasterUserPassword is not a valid password" | Password contains `/`, `@`, `"` or a space | Use `openssl rand -hex 20` ([section 6](#documentdb-password-rule)) |
| "Error acquiring the state lock" after Ctrl+C | An interrupted run (often a second Ctrl+C) left the S3 lock file behind | Make sure no other terraform run is active, then `terraform force-unlock <LOCK_ID>` (the ID is in the error message). Press Ctrl+C only once |
| ECR push: "authorization token has expired" | The ECR login token lasts 12 hours | Run the `aws ecr get-login-password … \| docker login …` step again |
| Task stops with "exec format error" | Image built for amd64, task runs on ARM64 | Rebuild with `docker build --platform linux/arm64`, push, and check with `docker buildx imagetools inspect` |
| `smoke-test-aws.sh` fails at "customer login (seeded? …)" | Cognito test users not created | `scripts/cognito-seed-users.sh`, or `SEED_USERS=1 scripts/smoke-test-aws.sh` |
| `smoke-test-aws.sh` fails at "menu empty (seed?)" | Menu not seeded in DocumentDB | `scripts/seed-aws.sh` |
| `terraform plan`: "Lambda dependencies missing" | `build.sh` not run | Run `modules/cognito/lambda/post-confirmation/build.sh` |
| `buy-food` returns 202 | No order reply within 25 s: the order service is down or slow, or more than one product task is running | Check the order-service logs. Keep product at 1 task |
| Product/delivery task exits at start: "AUTH_MODE=cognito requires …" | Cognito SSM parameters missing | Re-apply Terraform. Check `/meal-app/product/COGNITO_*` and `/meal-app/delivery/COGNITO_*` |
| On AWS the UI shows the legacy login instead of Cognito | `/config.json` is missing or has no `cognitoClientId` | Run `scripts/deploy-ui.sh`; check `curl https://<cloudfront domain>/config.json` |
| The browser still shows the old UI after a deploy | The CloudFront invalidation has not finished | `aws cloudfront wait invalidation-completed --distribution-id … --id …` (`deploy-ui.sh` prints the command) |
| `docker build` fails on `COPY global-bundle.pem` | The CA bundle is gitignored | Download it into each `src/<Service>/` ([section 3](#3-prerequisites)) |

---

## 12. Known issues and next steps

### Known limitations

- `POST /meal-api/v2/auth/resetpassword` answers more slowly for a known email (it makes the SES call), and `POST /meal-api/v2/auth/login` timing differs between known and unknown users. Both only affect the legacy flow, which is disabled outside `AUTH_MODE=legacy`.

### Next steps


- [x] Move the UI to **S3 + CloudFront** and drop the `ui` ECS service, target group and Cloud Map entry
- [ ] TODO: custom domain for CloudFront (ACM certificate in us-east-1 + Route 53 alias). No domain is defined in this repo yet, so the app uses the default `*.cloudfront.net` name and certificate
- [ ] Allow only CloudFront to reach the ALB (security group from the `com.amazonaws.global.cloudfront.origin-facing` prefix list, or a secret origin header); today the ALB still accepts `/meal-api/v2/*` from anywhere
- [ ] Copy `workflows/deploy-ui.yml` to the repository root's `.github/workflows/` and create the OIDC deploy role
- [ ] User service: migrate SES from **aws-sdk v2 to v3** (`src/UserAuthService/utils/aws.js` uses `aws-sdk` ^2)
- [ ] Uniform login timing in the legacy `/login` (an unknown email returns faster than a wrong password)
- [ ] **Per-task reply queues** for the product service, so it can scale past 1 task
- [x] Make the order and delivery SQS handlers idempotent (at-least-once delivery)
- [x] Raise container memory limits: auth, product, order and delivery containers now use 1024 MB (the task size). Container `cpu` is still 256 inside 512-CPU tasks
- [ ] Remove the legacy login code (`AUTH_MODE=legacy`, user-auth `/login`, `/register`, `/saveuser`) once local testing uses Cognito
- [x] Protect the `GET/PUT /meal-api/v2/auth/:id` routes (owner or admin, else 403) and add `GET /me`
- [ ] Delete branch `fix/v2-local-test` (local and `origin`)
- [ ] purge old plan files from git history (git filter-repo)
- [ ] Cognito module: replace the deprecated `data.aws_region.current.name` with `.region` (AWS provider v6 warning)
- [x] Export `alb_dns_name` as a root output
- [x] Clean `tfvars.example` (removed the undeclared keys)
- [x] Pin the Terraform version and the AWS provider major version
- [x] Monthly budget alert in Terraform (`infra/terraform/backend`)
- [ ] Upgrade the service images to Node 22: the AWS SDK v3 warns that releases after early January 2027 require Node >= 22
- [x] Store the secret SSM parameters as `SecureString`
- [ ] HTTPS listener on the ALB with an ACM certificate (block already sketched in `alb/main.tf`). Optional now: viewers already get HTTPS from CloudFront; this would only encrypt the CloudFront → ALB hop
- [ ] Scope IAM per service

---
