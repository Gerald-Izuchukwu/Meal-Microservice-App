# Food-Ecommerce CRUD APP - Version 1.0

This is a simple Food-Ecommerce CRUD app built with microservice architecture. It includes User Authentication (UserAuth MS), Product Management (Product MS), Order Management (Order MS) and a Delivery Agent service (Delivery MS), plus a small React UI.

> **Status: frozen.** v1 is kept for comparison only. Development continues in [v2](../v2), which runs on AWS ECS Fargate with Terraform, SQS, DocumentDB and Cognito. Don't add features here.

Everything below was checked against the files in `v1/`. 

---

## Contents
1. [Overview](#1-overview)
2. [Status](#2-status)
3. [Architecture](#3-architecture)
4. [Tech stack](#4-tech-stack)
5. [Configuration](#5-configuration)
6. [Running it](#6-running-it)
7. [API routes](#7-api-routes)
8. [Message flow](#8-message-flow)
9. [CI/CD](#9-cicd)
10. [Deployment](#10-deployment)
11. [Known limitations](#11-known-limitations)
12. [Troubleshooting](#12-troubleshooting)

---

## 1. Overview

Four Node.js (Express) microservices, each with its own MongoDB database, talking over HTTP and RabbitMQ:

| Service | Folder | Port | Base path |
|---|---|---|---|
| UserAuth | `UserAuthService/` | 9602 | `/meal-api/v1/auth/` |
| Product | `ProductService/` | 9601 | `/meal-api/v1/food/` |
| Order | `OrderService/` | 9600 | `/meal-api/v1/order/` |
| Delivery | `DeliveryService/` | 9603 | `/meal-api/v1/delivery/` |
| UI (React + Vite) | `UI/` | 3001 (dev server) | calls the APIs above |

**What v1 is:** a Docker Compose stack (`docker-compose.yaml`) on a single Ubuntu EC2 instance in `us-east-1`. A host nginx with a Let's Encrypt certificate from Certbot served the domain `meal-app.run.place`. The CD workflow also has a second, non-container deploy path: it pulls the code and runs each service with **PM2**. See [Deployment](#10-deployment). 

## 2. Status

- v1 is **frozen**: no new features, kept for comparison.
- New work happens in [`../v2`](../v2). Section 11 shows how v2 addresses each v1 limitation.
- The GitHub Actions workflows were moved out of `.github/workflows/` into `v1/workflows/` (commit `bd3ee45`), so **GitHub no longer runs them**.

## 3. Architecture

```mermaid
flowchart LR
    U[User / Browser / UI] -->|HTTPS 443| NX

    subgraph EC2["Ubuntu EC2 (us-east-1), single host"]
        NX["nginx on the host<br/>Certbot / Let's Encrypt SSL<br/>meal-app.run.place"]
        AUTH["UserAuth :9602"]
        PROD["Product :9601"]
        ORD["Order :9600<br/>(not exposed)"]
        DEL["Delivery :9603"]
        MQ[("RabbitMQ :5672<br/>mgmt :15672")]
        DB[("MongoDB :27017")]
    end

    SES["Amazon SES<br/>(email verification, reset mail)"]

    NX -->|/auth/| AUTH
    NX -->|/products/| PROD
    NX -->|/delivery/| DEL
    NX -.->|/rabbitmq/ private IPs only| MQ

    PROD -->|HTTP POST /placeOrder| ORD
    PROD -->|HTTP GET /myOrders...| ORD
    ORD -->|HTTP POST /saveOrder| DEL

    AUTH <-->|USER queue| MQ
    PROD <-->|ORDER / PRODUCT queues| MQ
    ORD <-->|ORDER / PRODUCT / DELIVERY| MQ
    DEL <-->|DELIVERY queue| MQ

    AUTH --> DB
    PROD --> DB
    ORD --> DB
    DEL --> DB
    AUTH --> SES
```

**HTTP through the gateway (public).** The host nginx (`meal-app.run.place.conf`) rewrites short public paths to the internal ones:

| Public path | Goes to |
|---|---|
| `/auth/` | `127.0.0.1:9602/meal-api/v1/auth/` |
| `/products/` | `127.0.0.1:9601/meal-api/v1/food/` |
| `/delivery/` | `127.0.0.1:9603/meal-api/v1/delivery/` |
| `/health` | answered by nginx itself (`200 OK`) |
| `/rabbitmq/` | RabbitMQ management UI, private IP ranges only |
| anything else | `404` |

The container gateway in `docker-compose.yaml` (`nginx.conf`, port **80**) uses the full paths instead: `/meal-api/v1/auth/`, `/meal-api/v1/food/` and `/meal-api/v1/delivery/`. `/` returns `Gateway OK`. Neither gateway routes to the order service.

**HTTP between services (internal):**
- **Product to Order:** `POST /meal-api/v1/order/placeOrder` (part of buy-food), plus the proxied order-history routes (`/myOrders`, `/myOrders/:id`, `/getPendingOrder`, `/receivedOrder/:id`).
- **Order to Delivery:** `POST /meal-api/v1/delivery/saveOrder`.

**RabbitMQ:** user sign-up (`USER` queue) and the order flow between product, order and delivery (`ORDER`, `PRODUCT` and `DELIVERY` queues). See [Message flow](#8-message-flow).

## 4. Tech stack

| Component | Technology | Role |
|---|---|---|
| Services | Node.js, Express, Mongoose | REST APIs. The Dockerfiles use `node:20-alpine`; CI uses Node 18. |
| Auth | `jsonwebtoken`, `bcryptjs` | HS256 access token (10 min) and refresh token (1 day), issued by UserAuth and verified by every service with the shared secret |
| Database | MongoDB (`mongo:latest`), one database per service | Users, foods (7 collections), orders, deliveries |
| Admin UI for Mongo | `mongo-express` (port 8081 in the root compose file) | Inspecting data locally |
| Messaging | RabbitMQ `3.9-rc-management` with `amqplib` | Queues `USER`, `ORDER`, `PRODUCT`, `DELIVERY` |
| Email | Amazon SES (`aws-sdk` v2); Nodemailer with Gmail as an alternative | Email-identity verification at sign-up, password-reset mail |
| Gateway | nginx | Path routing; TLS on the host |
| TLS | Certbot / Let's Encrypt | Certificate for `meal-app.run.place` |
| Process manager | PM2 | Used by the CD workflow to run each service on the host |
| Containers | Docker, Docker Compose | Images `gerald22/meal_api_<service>:1` |
| CI/CD | GitHub Actions, `dorny/paths-filter`, `appleboy/ssh-action`, Trivy (commented out) | Change detection, lint, test, SSH deploy |
| Metrics | `prom-client` (UserAuth only) | Default Node metrics are collected. 
| UI | React 18 and Vite | Sign-up, login and menu screens |
| Kubernetes (experiment) | Manifests in `Infrastructure/K8_scripts/` | Deployments, ConfigMap, RabbitMQ, MongoDB and an nginx Ingress. Not the v1 deployment. |

## 5. Configuration

Config and secrets come from **one `config.env` file per service**. `docker-compose.yaml` loads it with `env_file: ./<Service>/config.env`, and the services also call `dotenv`. These files are git-ignored. Each folder has a `config.env.example` to copy from.

- **Docker Compose:** you create the `config.env` files on the host by hand.
- **The CD workflow (`cd.yml`):** it writes each `config.env` from **one SSM SecureString parameter per service**: `/meal-app/auth/config.env`, `/meal-app/product/config.env`, `/meal-app/order/config.env` and `/meal-app/delivery/config.env`. The whole file is stored as a single value. The EC2 instance used an IAM instance profile to read it (commit `e25ea23`).
- **Also needed:**
  - `rabbitmq.conf` in `v1/` (git-ignored), mounted into the RabbitMQ container. It sets `default_user`, `default_pass`, `listeners.tcp.default`, `management.listener.port` and `loopback_users`.
  - The MongoDB admin user and password, which are set inline in `docker-compose.yaml` (`MONGO_INITDB_ROOT_USERNAME` and `MONGO_INITDB_ROOT_PASSWORD`, values not repeated here). `MONGO_DB_USERNAME` and `MONGO_DB_PASSWORD` in every `config.env` must match them.

### Variables the code actually reads

| Service | Variables (from `process.env` in the code) |
|---|---|
| UserAuth | `PORT`, `MONGO_DB_USERNAME`, `MONGO_DB_PASSWORD`, `MONGO_DB_HOST`, `RABBITMQ_DEFAULT_USER`, `RABBITMQ_DEFAULT_PASS`, `RABBITMQ_DEFAULT_HOST`, `RABBITMQ_DEFAULT_PORT`, `JWT_ACCESS_TOKEN_SECRET`, `JWT_REFRESH_TOKEN`, `region` (lower case: the SES region), `GMAIL_USER`, `GMAIL_PASS`, `AUTH_SERVICE_HOST` |
| Product | `PORT`, `MONGO_DB_USERNAME`, `MONGO_DB_PASSWORD`, `MONGO_DB_HOST`, `RABBITMQ_DEFAULT_USER`, `RABBITMQ_DEFAULT_PASS`, `RABBITMQ_DEFAULT_HOST`, `RABBITMQ_DEFAULT_PORT`, `JWT_ACCESS_TOKEN_SECRET`, `ORDER_SERVICE_HOST`, `ORDER_SERVICE_PORT` |
| Order | `PORT`, `MONGO_DB_USERNAME`, `MONGO_DB_PASSWORD`, `MONGO_DB_HOST`, `RABBITMQ_DEFAULT_USER`, `RABBITMQ_DEFAULT_PASS`, `RABBITMQ_DEFAULT_HOST`, `RABBITMQ_DEFAULT_PORT`, `JWT_ACCESS_TOKEN_SECRET`, `DELIVERY_SERVICE_HOST`, `DELIVERY_SERVICE_PORT` |
| Delivery | `PORT`, `MONGO_DB_USERNAME`, `MONGO_DB_PASSWORD`, `MONGO_DB_HOST`, `RABBITMQ_DEFAULT_USER`, `RABBITMQ_DEFAULT_PASS`, `RABBITMQ_DEFAULT_HOST`, `RABBITMQ_DEFAULT_PORT`, `JWT_ACCESS_TOKEN_SECRET`, `ORDER_SERVICE_HOST`, `ORDER_SERVICE_PORT` |
| UI | `VITE_API_BASE_URL` (in `UI/.env.local`, baked in at build time) |

Notes:
- **Building the connection URLs:**
  - Every service builds its Mongo URL as `mongodb://MONGO_DB_USERNAME:MONGO_DB_PASSWORD@MONGO_DB_HOST:27017/...`.
  - Each service's RabbitMQ URL comes from the four `RABBITMQ_DEFAULT_*` variables.
  - `MONGO_URI`, `MONGO_URI_DEV` and `RABBITMQ_CONNECTION_STRING` are still in the examples or in fallbacks, but the active code paths don't use them.
- **`MONGO_DB_HOST`** is required but missing from all four `config.env.example` files. Set it to `mongodb` under Compose, or `localhost` when running with `npm`.
- **JWT secret:** the old README called it `JWTSECRET`. The code now reads `JWT_ACCESS_TOKEN_SECRET`.
- **SES credentials:** the explicit settings in `utils/aws.js` (`AWS_AccessKeyID`, `AWS_SecretAccessKey`, `AWS_Region`) are commented out. SES uses the AWS SDK's default credential chain: on EC2 that's the instance profile, locally the standard `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` variables. The region comes from `region`.
- **Gmail:** `GMAIL_PASS` and `GMAIL_USER` are optional and only used by the Nodemailer path, if you don't want to use Amazon SES. The code calls `registerServiceWithAWS`; Nodemailer is commented out in `register`.
- **Extra variables in the examples:** the `config.env.example` files also list `*_SERVICE_HOST` and `*_SERVICE_PORT` for every service. Only the ones in the table are read.

## 6. Running it

### Prerequisites
- Docker with the Compose plugin, for the container stack.
- Node.js and npm, to run services directly. The Dockerfiles use Node 20; CI uses Node 18.
- An AWS account with SES, for real sign-up emails. SES in sandbox mode only sends to verified addresses

### Option A: Docker Compose (the v1 setup)

1. Clone the repository:
    ```bash
    git clone https://github.com/Gerald-Izuchukwu/Meal-Microservice-App.git
    cd Meal-Microservice-App/v1
    ```
2. Create the config files from the examples. Add `MONGO_DB_HOST=mongodb` and `RABBITMQ_DEFAULT_HOST=rabbitmq` (the Compose service names):
    ```bash
    for s in UserAuthService ProductService OrderService DeliveryService; do cp $s/config.env.example $s/config.env; done
    # then edit each config.env, and create v1/rabbitmq.conf (see Configuration)
    ```
3. Start everything. The images `gerald22/meal_api_*:1` are pulled from Docker Hub; Compose doesn't build them.
    ```bash
    docker compose up -d
    docker compose ps   # wait for the four services to show "healthy"
    ```
    The `seeder` service runs `node seeder.js -i` once after Mongo is healthy and then exits.

Ports on the host:

| Port | What |
|---|---|
| 80 | nginx gateway |
| 9600–9603 | services |
| 27017 | MongoDB |
| 8081 | mongo-express |
| 5672 / 15672 | RabbitMQ / management UI |

### Option B: run the services with npm (no service containers)

1. Install dependencies in each service:
    ```bash
    cd v1/UserAuthService && npm install
    cd ../ProductService  && npm install
    cd ../OrderService    && npm install
    cd ../DeliveryService && npm install
    ```
2. Start your MongoDB and RabbitMQ containers:
    ```bash
    docker run -it --rm --name rabbitmq -p 5672:5672 -p 15672:15672 -e RABBITMQ_SERVER_ADDITIONAL_ERL_ARGS='-rabbit loopback_users []' rabbitmq:3.9-rc-management

    docker run -p 27017:27017 --name mongodb-container -d mongo:latest
    ```
    The services always connect with a username and password. Against this unauthenticated `mongo` container, sign-in will probably fail. You may need `-e MONGO_INITDB_ROOT_USERNAME=... -e MONGO_INITDB_ROOT_PASSWORD=...` matching your `config.env`
3. Create `config.env` in each service folder (see [Configuration](#5-configuration)), with `MONGO_DB_HOST=localhost` and `RABBITMQ_DEFAULT_HOST=localhost`.
4. Start the services. They can be started with node or nodemon; in each service folder, run:
    ```bash
    npm run start
    # OR
    npm run dev
    ```
5. UI (optional):
    ```bash
    cd v1/UI && cp .env.example .env.local && npm install && npm run dev   # http://localhost:3001
    ```
    `UI/.env.example` points `VITE_API_BASE_URL` at the gateway on `http://localhost:80`, so the copied file works as is. The services' CORS settings only allow `http://localhost:3000`, `3001` and `3002`.

### Health checks
```bash
# each service directly
curl -f http://localhost:9602/meal-api/v1/auth/health
curl -f http://localhost:9601/meal-api/v1/food/health
curl -f http://localhost:9600/meal-api/v1/order/health
curl -f http://localhost:9603/meal-api/v1/delivery/health

# through the Compose gateway (no order route)
curl http://localhost/                                   # "Gateway OK"
curl -f http://localhost/meal-api/v1/auth/health

# production (host nginx)
curl -f https://meal-app.run.place/health                # answered by nginx itself
curl -f https://meal-app.run.place/auth/health           # -> UserAuth /meal-api/v1/auth/health
```

### Seeding the menu
`ProductService/seeder.js` loads `seeder.json`. `-i` imports the data and `-d` deletes everything in the food collections.
```bash
docker compose run --rm seeder                          # import (same as the automatic run)
docker compose run --rm seeder node seeder.js -d        # wipe
cd v1/ProductService && npm run seed                    # import from the host (sets MONGO_DB_HOST=localhost)
```

### Tests
Every service's `npm test` only prints `No tests yet`. No lint scripts are defined.

### Stop and clean up
```bash
docker compose down            # stops and removes the containers
docker compose down --rmi all  # also removes the pulled images
```
The `mongodb` service has **no volume**, so `docker compose down` deletes all data. Run the seeder again afterwards.

Each service folder also has its own `docker-compose.yml` (Mongo, mongo-express, RabbitMQ and that one service) for working on a single service. Their image tags and ports differ from the root file.

## 7. API routes

"Auth" means the route requires `Authorization: Bearer <access_token>` (`isAuthenticated`). "Role" is checked by `isAdmin` (`admin`) or `isAgent` (`delivery-agent`). In v1, authentication and role failures return **400**, not 401 or 403.

### UserAuth: `/meal-api/v1/auth`
| Method | Path | Auth | Role | What it does |
|---|---|---|---|---|
| GET | `/health` | no | – | Health |
| POST | `/register` | no | – | Starts SES email verification and puts the user on the `USER` queue. The body takes `name`, `email`, `password` and `role`. |
| GET | `/saveuser` | no | – | Peeks at the next queued user and reports whether they're verified. Saves nothing. |
| POST | `/saveuser` | no | – | Takes one queued user. It saves them if their email is verified in SES, otherwise puts them back on the queue. |
| POST | `/login` | no | – | Returns `access_token` and `payload` (`email`, `name`, `role`) |
| POST | `/resetpassword` | no | – | Sends a reset email |
| DELETE | `/logout` | no | – | Logs out |
| GET | `/:id` | no | – | Gets a user by id |
| PUT | `/:id` | no | – | Updates the password (old and new password in the body) |

### Product: `/meal-api/v1/food`
| Method | Path | Auth | Role | What it does |
|---|---|---|---|---|
| GET | `/health` | no | – | Health |
| GET | `/get-food` | no | – | Whole menu, grouped by type |
| GET | `/get-food-type?type=` | no | – | Foods of one type |
| GET | `/discountedFoods?type=` | no | – | Discounted foods of one type |
| POST | `/buy-food` | yes | any | Places an order for the `ids` in the body (see [Message flow](#8-message-flow)) |
| POST | `/add-to-cart` | no middleware | – | Saves a cart. It reads `req.user`, but no auth middleware sets it. |
| POST | `/add-food` | yes | admin | Creates a food item |
| GET | `/:id?type=` | yes | any | One food item |
| PUT | `/:id?type=` | yes | admin | Updates a food item |
| DELETE | `/:id?type=` | yes | admin | Deletes a food item |
| GET | `/myOrders` | yes | any | Proxy to Order `GET /myOrders` |
| GET | `/myOrders/:id` | yes | any | Proxy to Order `GET /myOrders/:id` |
| GET | `/getPendingOrder` | yes | any | Proxy to Order `GET /getPendingOrder`. The URL has no `http://`, so it fails (see Troubleshooting). |
| POST | `/receivedOrder/:id` | yes | any | Proxy to Order `/receivedOrder/:id`. It sends a GET, but the order route is POST. |

### Order: `/meal-api/v1/order` (not routed by either gateway)
| Method | Path | Auth | Role | What it does |
|---|---|---|---|---|
| GET | `/health` | no | – | Health |
| POST | `/placeOrder` | no middleware | – | Called by Product during buy-food. It consumes the `ORDER` queue, then forwards to Delivery. |
| GET | `/myOrders` | yes | any | The user's orders |
| DELETE | `/myOrders` | yes | any | Deletes all the user's orders |
| GET | `/myOrders/:id` | yes | any | One order |
| PUT | `/myOrders/:id` | yes | any | Updates an order |
| DELETE | `/myOrders/:id` | yes | any | Deletes an order |
| POST | `/receivedOrder/:id` | yes | any | Marks an order as received |
| GET | `/getPendingOrder` | yes | any | Pending orders |

### Delivery: `/meal-api/v1/delivery`
| Method | Path | Auth | Role | What it does |
|---|---|---|---|---|
| GET | `/health` | no | – | Health |
| GET | `/getPendingOrder` | yes | delivery-agent | Deliveries not yet delivered or cancelled. A second handler for this path in `routes/index.js` is never reached. |
| PUT | `/acceptOrder/:id` | yes | delivery-agent | Assigns the delivery to the calling agent |
| POST | `/deliveryComplete/:id` | yes | delivery-agent | Marks it delivered. Only the agent it's assigned to can do this. |
| POST | `/saveOrder` | yes | any | Returns a "listening" message only. The real save happens in the `DELIVERY` queue consumer. |

## 8. Message flow

All four queues are plain RabbitMQ queues, created with `assertQueue` on the default exchange.

| Queue | Published by | Consumed by | Payload |
|---|---|---|---|
| `USER` | UserAuth `POST /register` | UserAuth `GET /saveuser` (peek, then nack) and `POST /saveuser` (`channel.get`, then ack or nack) | `{ user }` |
| `ORDER` | Product `POST /buy-food` | Order `POST /placeOrder` (consumer opened per request) | `{ dataToSend: { food, timestamp } }` |
| `PRODUCT` | Order, after saving the order | Product `POST /buy-food` (consumer opened per request) | `{ data: <saved order> }` |
| `DELIVERY` | Order `POST /placeOrder` | Delivery `startDeliveryConsumer()` (long-running, started in `app.js`) | `{ order }` |

### Sign-up
1. `POST /auth/register` asks SES to verify the email address (`verifyEmailIdentity`) and publishes the user to `USER`.
2. The user clicks the SES verification link.
3. `POST /auth/saveuser` takes one message from `USER`:
   - **Verified in SES:** the user is saved to MongoDB and the message is acked.
   - **Not verified:** the message is put back on the queue (nack and requeue), and the endpoint returns `400 User not verified`.

### Order (buy-food), step by step
```mermaid
sequenceDiagram
    participant C as Client
    participant P as Product
    participant MQ as RabbitMQ
    participant O as Order
    participant D as Delivery
    C->>P: POST /meal-api/v1/food/buy-food {ids} + Bearer
    P->>P: load foods from the 7 food collections
    P->>MQ: ORDER {food, timestamp}
    P-)O: HTTP POST /placeOrder {user: email} (fire and forget)
    O->>MQ: consume ORDER
    O->>O: total price, ETA = timestamp + 1h45m, save Order
    O->>MQ: PRODUCT {data: saved order}
    O->>MQ: DELIVERY {order}
    O-)D: HTTP POST /saveOrder (acknowledgement only)
    MQ->>D: DELIVERY consumer saves a Delivery document
    P->>MQ: consume PRODUCT
    P-->>C: after a fixed 2 s wait, the first PRODUCT message received
```

Caveats, from reading the code:
- **No correlation ID.** Product returns whatever `PRODUCT` message arrives first within 2 seconds, so concurrent buyers can receive each other's orders. If the reply is slower than 2 s, the response is empty.
- **Possible empty delivery.** Order publishes to `DELIVERY` right after it *registers* its `ORDER` consumer, not after the consumer has run. `orderArray[0]` can therefore be `undefined`.
- **`placeOrder` never sends an HTTP response** on success.

## 9. CI/CD

The workflow files are `v1/workflows/ci.yml` and `v1/workflows/cd.yml`. They're **inactive where they are**: GitHub only runs `.github/workflows/`. Their path filters (`UserAuthService/**` and so on) and the CD paths also date from before the move into `v1/`.

### `ci.yml`
- **Triggers:** `push` and `pull_request` to `main`. `concurrency: ci-<ref>` cancels older runs.
- **Job 1, `detect-changes`:** `dorny/paths-filter@v3` sets outputs `auth`, `product`, `delivery` and `order` when files under that service's folder change. Only changed services go through the later jobs.
- **Job 2, `lint`:** a matrix over the four services, with unchanged ones skipped. Node 18, `npm ci`, then `npm run lint --if-present`. There are no lint scripts, so this does nothing.
- **Job 3, `trivy-scan`: commented out.** When enabled, it ran `aquasecurity/trivy-action` against each changed folder:
  - a vulnerability scan (`fs`) failing on `CRITICAL,HIGH` with `ignore-unfixed: true`
  - a secret scan (`scanners: secret`)

  The June 2026 commits fixing HIGH and CRITICAL npm issues "from trivy scan" show that it ran at some point.
- **Job 4, `test`:** the same matrix, with `npm test --if-present`, which prints "No tests yet".
- **Job 5, `call-cd`:** runs after `detect-changes`, `lint` and `test`, and only on a push to `main`. It calls `./.github/workflows/cd.yml` with `deploy_auth`, `deploy_product`, `deploy_delivery` and `deploy_order`, using `secrets: inherit`.

### `cd.yml`
- **Trigger:** `workflow_call` only, from CI.
- **One job per service,** each run only if its input is `true`. Each job uses `appleboy/ssh-action@v1.0.3` with the secrets `EC2_HOST`, `EC2_USER` and `EC2_SSH_KEY`, and runs these steps on the instance:
  1. `git pull origin main` in `/home/ubuntu/Meal-Microservice-App`, or `git clone` it the first time.
  2. `aws ssm get-parameter --name /meal-app/<svc>/config.env --with-decryption --region us-east-1`, written to `<Service>/config.env`.
  3. `npm ci --omit=dev`.
  4. `pm2 restart <name>`, or `pm2 start app.js --name <name>` the first time, then `pm2 save`. The PM2 names are `auth-service`, `product-service`, `delivery-service` and `order-service`.
- **Job `verify`:** always runs. It fails unless `https://meal-app.run.place/health` returns 200. nginx answers that path itself, so it proves nginx is up, not the services.

## 10. Deployment

**Host:** one Ubuntu EC2 instance in `us-east-1`. The repo lives at `/home/ubuntu/Meal-Microservice-App`. The instance profile gives access to SSM (and SES).

**Ingress and TLS:**
- The host nginx serves `meal-app.run.place` on ports 80 and 443. Port 80 serves `/.well-known/acme-challenge/` from `/var/www/certbot` for Certbot renewals, and redirects everything else to HTTPS (308).
- Certificates live at `/etc/letsencrypt/live/meal-app.run.place/`. The HTTPS block adds HSTS and other security headers and sets `client_max_body_size 20M`.
- **`v1/meal-app.run.place.conf` holds several drafts** of this server config, separated by underscore lines, with a stray CI snippet at the end. It isn't a file nginx can load as it stands. Which block is live on the server, and where it sits there (e.g. `/etc/nginx/sites-available/`)

**Services:** either run as containers from `docker-compose.yaml`, publishing 9600–9603 on the host, or as PM2 processes started by `cd.yml`. Both bind the same ports, so only one can run at a time.

### Ops notes
```bash
# Containers
cd /home/ubuntu/Meal-Microservice-App/v1          
docker compose ps
docker compose logs -f product-service
docker compose restart product-service
docker compose pull && docker compose up -d          # redeploy after pushing new :1 images

# PM2 (CD path)
pm2 ls
pm2 logs auth-service
pm2 restart auth-service


sudo nginx -t && sudo systemctl reload nginx
sudo certbot renew --dry-run
```
To redeploy one service through CD: push a change under that service's folder to `main`. This would only work again once the workflows are back in `.github/workflows/` and the paths are updated for `v1/`.

## 11. Known limitations

| Limitation in v1 | How v2 addresses it |
|---|---|
| Single EC2 host, one failure domain: if the instance dies, everything does | ECS Fargate tasks spread over two private subnets, behind an ALB |
| Scaling one service means scaling the whole host | Each ECS service has its own task size and `desired_count` |
| RabbitMQ is self-hosted: patching, credentials and the management UI are yours to run (`3.9-rc` image) | Amazon SQS, with a dead-letter queue per queue |
| SES credentials and sender verification to manage. Sign-up depends on SES email-identity verification and a manual `/saveuser` call. | Cognito user pool handles sign-up, email codes and groups. The services verify Cognito ID tokens. |
| Secrets live in local `config.env` files or one big SSM blob per service. Mongo root credentials are inline in `docker-compose.yaml`. | One SSM parameter per variable, read through the ECS task role |
| Mongo and RabbitMQ connection strings, including passwords, are printed to the logs (`database/db.js`, `DeliveryContrl.js`) | Removed from v2 logs |
| Mongo has no volume or backups | Amazon DocumentDB (managed, TLS) |
| buy-food uses a fixed 2 s wait with no correlation ID | Request and reply over SQS with a `correlationId`; 202 if the reply takes longer than 25 s |
| Auth failures return 400. A missing `Authorization` header gives a 500 (Order, Delivery) or no response at all (Product). | 401 for a missing or invalid token, 403 for the wrong role |
| Workflows are inactive; there's no image build, no tests and no Trivy | v2 is built with Terraform, plus ARM64 images and runbook scripts in `v2/scripts/` |
| Manual infrastructure on one instance | Terraform modules in `v2/infra/terraform` |

## 12. Troubleshooting

Only problems with evidence in the code or the git history are listed.

| Symptom | Cause | Fix |
|---|---|---|
| A container never becomes `healthy`, and nginx (which waits for all four) never starts | `node:20-alpine` has no `curl`, but the health checks use `curl` | `RUN apk add --no-cache curl` is now in every Dockerfile (commit `1bcea66`) |
| A service can't connect to MongoDB | Older code hard-coded the host `mongodb` or used `MONGO_URI_DEV`. The current code needs `MONGO_DB_HOST`, which the examples don't list. | Set `MONGO_DB_HOST=mongodb` under Compose, `localhost` on the host (commits `11b546a` and `177101e`) |
| `npm run seed` can't reach Mongo from the host | The seeder uses `MONGO_DB_HOST`, which is `mongodb` inside Compose | The `seed` script sets `MONGO_DB_HOST=localhost` (commit `177101e`) |
| `POST /saveuser` returns `400 User not verified` | The email address hasn't been verified in SES yet. The message is put back on `USER`. | Click the SES verification link, then call `POST /saveuser` again |
| `POST /saveuser` returns `404 No user in queue` | Nothing is on `USER`: the user was already saved, or `register` didn't publish | Register again, or check the queue in the RabbitMQ UI on port 15672 |
| The browser blocks API calls from the UI (CORS) | Each service only allows the origins `http://localhost:3000`, `3001` and `3002` | Run the UI on port 3001 (the Vite default here), or add the origin in each `app.js` (commits `44bf6ae`, `439dd73`, `4706c02`, `0d995c1`) |
| A protected route called without a token returns 500 (Order, Delivery), or hangs with no response (Product) | `isAuthenticated` calls `.split(" ")` on a missing header. Order and Delivery catch the error and return 500. Product has no `try`, and Express 4 does not catch errors from `async` middleware, so the request gets no reply and the unhandled rejection can stop the Node process (Compose `restart: always` brings it back). | Send `Authorization: Bearer <token>`. Fixed in v2. |
| Product `GET /getPendingOrder` always errors | The axios URL is missing `http://` | Call the order service directly; v1 is frozen |
| CD `verify` passes while a service is down | `/health` is answered by nginx itself | Check `https://meal-app.run.place/auth/health` and the others |
| Pushing to `main` deploys nothing | The workflows are in `v1/workflows/`, not `.github/workflows/` (commit `bd3ee45`) | Expected: v1 is frozen |
| All data is gone after `docker compose down` | The `mongodb` service has no volume | Run the seeder again; register the users again |
| `/rabbitmq/` returns 403 in production | nginx only allows private IP ranges (plus an admin IP) to reach it | Use an SSH tunnel to port 15672 |
| Trivy flags HIGH or CRITICAL npm vulnerabilities | Old versions of `body-parser`, `path-to-regexp`, `form-data`, `nodemailer` and others | Fixed by upgrading those packages (commits `0725940`, `0bda6a0`, `ad2e388`) |

---

## License
MIT. See [`liscense`](liscense).
