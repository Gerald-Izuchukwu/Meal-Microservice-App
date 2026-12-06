# Meal Microservice App

A food-ordering app built as four Node.js (Express) microservices: **UserAuth** (port 9602), **Product** (9601), **Order** (9600) and **Delivery** (9603). It also has a small React UI. The repository keeps two versions side by side. `v1/` is the original Docker Compose deployment on a single EC2 instance. `v2/` is the rewrite for AWS managed services, built with Terraform. Each folder has its own README with the full details. This page only points you to the right one.

---

## Which version do I want?

| Version | Where it runs | Stack | Status | Docs |
|---|---|---|---|---|
| **v1** | Docker Compose on a single Ubuntu EC2 instance (`us-east-1`) | MongoDB, RabbitMQ, Amazon SES, nginx with Certbot / Let's Encrypt (also a PM2 deploy path in the CD workflow) | **Frozen**, kept for comparison. No new features. Its GitHub Actions workflows live in `v1/workflows/`, so GitHub no longer runs them. | [v1/README.md](v1/README.md) |
| **v2** | AWS, `us-east-1` | ECS Fargate ARM64, DocumentDB, SQS with dead-letter queues, SSM Parameter Store, ALB path routing, Cloud Map, Cognito with a post-confirmation Lambda. Terraform, applied on demand. | **Under active development.** Works locally; not yet applied on AWS (see [Status](#status)). | [v2/README.md](v2/README.md) |

---

## From v1 to v2

| Component | v1 | v2 |
|---|---|---|
| Hosting | Single EC2 host, one failure domain | ECS Fargate tasks (ARM64) spread over two private subnets, behind an ALB |
| Scaling | Scaling one service means scaling the whole host | Each ECS service has its own task size and `desired_count` (product stays at 1 task for now) |
| Infrastructure | Manual, on one instance | Terraform modules in `v2/infra/terraform`, applied on demand and destroyed after testing |
| Database | MongoDB container (`mongo:latest`), no volume or backups | Amazon DocumentDB (managed, TLS) |
| Messaging | Self-hosted RabbitMQ (`3.9-rc` image): queues `USER`, `ORDER`, `PRODUCT`, `DELIVERY` | Amazon SQS: the same four queues, each with a dead-letter queue |
| buy-food reply | Fixed 2 s wait, no correlation ID | Request and reply over SQS with a `correlationId`; 202 if the reply takes longer than 25 s |
| Order service | Called over internal HTTP by Product, not routed by either gateway | Queue only: no target group and no ALB rule |
| Sign-up and login | SES email-identity verification plus a manual `/saveuser` call; HS256 JWTs from UserAuth | Cognito user pool (sign-up, email codes, groups `user` / `admin` / `delivery-agent`) and a post-confirmation Lambda. Services verify Cognito ID tokens. |
| Auth errors | 400 for auth and role failures; a missing header can give a 500 or no response | 401 for a missing or invalid token, 403 for the wrong role |
| Config and secrets | One `config.env` per service (written from one SSM blob per service by the CD workflow). Mongo root credentials inline in `docker-compose.yaml`. | SSM Parameter Store, one parameter per variable, secrets as `SecureString`, injected as ECS `secrets`. No Secrets Manager. |
| Ingress and TLS | Host nginx with a Certbot / Let's Encrypt certificate for `meal-app.run.place`; container nginx gateway on port 80 | ALB with path rules to one target group per service. No nginx on AWS (nginx is only the local Compose gateway). HTTP listener only for now; HTTPS is a next step. |
| API base path | `/meal-api/v1/...` | `/meal-api/v2/...` |
| Images | Docker Hub `gerald22/meal_api_<service>:1` | ECR `meal_api_<service>:v2`, built for `linux/arm64` |
| CI/CD and ops | GitHub Actions CI/CD over SSH with PM2 (now inactive) | Terraform plus runbook scripts in `v2/scripts/` (seed, Cognito users, smoke test, destroy) |
| Logs | Connection strings, including passwords, printed to the logs | Removed from the logs; CloudWatch Logs under `/ecs/meal-app/*` |

---

## Status

**As of 2026-12-06**

- **Runs locally:** the v2 Docker Compose stack: MongoDB, ElasticMQ (SQS-compatible), the four services, the UI, and an nginx gateway. `v2/smoke-test.sh` and `v2/local-test/idempotency-test.sh` pass.
- **Done on AWS:** the Terraform state bucket is applied, and the ARM64 `v2` images are pushed to ECR.
- **Written, not yet applied on AWS:** the main Terraform stack in `v2/infra/terraform/infrastructure` and the runbook scripts in `v2/scripts/`.
- **Blocker:** the AWS account is restricted (ECS reports "account is currently blocked"), so `terraform apply` and the end-to-end test on AWS are pending.
- **v1:** frozen.

Details and the next command to run are at the top of [v2/README.md](v2/README.md#1-where-i-stopped--how-to-resume).

---

## Repository layout

```text
.
├── README.md                  this file
├── .gitignore                 ignores .DS_Store and v3/
├── v1/                        frozen Docker Compose version
│   ├── UserAuthService/       auth service (9602)
│   ├── ProductService/        product service (9601)
│   ├── OrderService/          order service (9600)
│   ├── DeliveryService/       delivery service (9603)
│   ├── UI/                    React + Vite UI
│   ├── Infrastructure/        Kubernetes manifests (experiment, not the v1 deployment)
│   ├── workflows/             old GitHub Actions ci.yml / cd.yml (inactive)
│   ├── docker-compose.yaml    the v1 stack
│   ├── nginx.conf             container gateway config
│   ├── meal-app.run.place.conf  drafts of the host nginx config
│   ├── liscense               MIT license
│   └── README.md              v1 manual
└── v2/                        AWS version (active)
    ├── src/                   UserAuthService, ProductService, OrderService, DeliveryService, UI
    ├── infra/                 Terraform: backend (state bucket, budget) and infrastructure (main stack)
    ├── scripts/               seed-aws.sh, cognito-seed-users.sh, smoke-test-aws.sh, destroy.sh
    ├── local-test/            ElasticMQ and gateway config for the local stack, idempotency test
    ├── Nginx/                 old ECS gateway config (not deployed; the ALB routes)
    ├── docker-compose.local.yml  local end-to-end stack
    ├── smoke-test.sh          local smoke test
    ├── .env.local.example     optional local env (SES only)
    └── README.md              v2 working manual
```

`v3/` may exist locally, but it is ignored by `.gitignore` and is not part of the repository.

---

## Quick start

- **v1** (frozen, for comparison): follow [v1/README.md → Running it](v1/README.md#6-running-it). Docker Compose with the published `gerald22/meal_api_*:1` images, or the services run with npm.
- **v2 locally:** follow [v2/README.md → Local stack](v2/README.md#5-local-stack). From `v2/`, run `docker compose -f docker-compose.local.yml up --build -d`, then `./smoke-test.sh`.
- **v2 on AWS:** follow [v2/README.md → Runbook in order](v2/README.md#8-runbook-in-order). It covers the budget, build and push, plan, apply, seed, smoke test and destroy.

---

## Related writing

- AWS Community Builder article: TODO (link goes here)

---

## License

MIT. See [`v1/liscense`](v1/liscense). TODO: confirm whether this license also covers `v2/`.
