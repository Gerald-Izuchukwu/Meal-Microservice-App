# Chop Chop v2 UI

React + Vite single-page app, served by nginx in its own container (ECS service `ui`).

Local dev:   cp .env.example .env.local && npm install && npm run dev   (http://localhost:3002, proxies /meal-api to the gateway)
Docker:      docker build --platform linux/arm64 -t meal_api_uiservice .
AWS:         same-origin: the ALB serves the UI on / and routes /meal-api/v2/{auth,food,delivery}/* straight to the
             services by path (no gateway on AWS), so no CORS config is needed. Locally an nginx gateway does the same routing.

Auth is still register -> verify -> /saveuser until Cognito lands. Order history shows orders placed in this browser
session because the order-history routes are not exposed through the ALB yet.
