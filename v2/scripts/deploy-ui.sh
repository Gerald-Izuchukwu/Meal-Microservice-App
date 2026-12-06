#!/usr/bin/env bash
# Builds the React UI, writes config.json, uploads both to the UI bucket and invalidates CloudFront.
# Run after `terraform apply` (and again after every UI change). Used by v2/workflows/deploy-ui.yml too.
#
# Values come from env vars when set, otherwise from `terraform output` in infra/terraform/infrastructure:
#   UI_BUCKET              (output ui_bucket_name)
#   CF_DISTRIBUTION_ID     (output cloudfront_distribution_id)
#   COGNITO_CLIENT_ID      (output cognito_app_client_id; it is also in SSM at /meal-app/auth/COGNITO_APP_CLIENT_ID)
#   COGNITO_REGION         (default: REGION, us-east-1)
# SKIP_BUILD=1 uploads an existing src/UI/dist.
set -euo pipefail
REGION=${REGION:-us-east-1}
HERE=$(cd "$(dirname "$0")" && pwd)
V2="$HERE/.."
TF_DIR="$V2/infra/terraform/infrastructure"
UI_DIR="$V2/src/UI"
tfout() { (cd "$TF_DIR" && terraform output -raw "$1"); }

UI_BUCKET=${UI_BUCKET:-$(tfout ui_bucket_name)}
CF_DISTRIBUTION_ID=${CF_DISTRIBUTION_ID:-$(tfout cloudfront_distribution_id)}
COGNITO_CLIENT_ID=${COGNITO_CLIENT_ID:-$(tfout cognito_app_client_id)}
COGNITO_REGION=${COGNITO_REGION:-$REGION}
export COGNITO_CLIENT_ID COGNITO_REGION

echo "1) build ($UI_DIR)"
if [ "${SKIP_BUILD:-0}" != 1 ]; then
  # Empty VITE_API_BASE_URL = same origin: CloudFront proxies /meal-api/v2/* to the ALB.
  (cd "$UI_DIR" && npm ci && VITE_API_BASE_URL="" npm run build)
fi
[ -f "$UI_DIR/dist/index.html" ] || { echo "no $UI_DIR/dist/index.html: build first" >&2; exit 1; }

echo "2) config.json (runtime config, not in the JS bundle)"
"$HERE/write-ui-config.sh" "$UI_DIR/dist/config.json"

echo "3) upload to s3://$UI_BUCKET"
# Hashed assets: cache for a year. No --delete, so a browser still holding the previous index.html can
# load its old assets until it refreshes.
aws s3 sync "$UI_DIR/dist" "s3://$UI_BUCKET" --region "$REGION" \
  --exclude index.html --exclude config.json \
  --cache-control "public, max-age=31536000, immutable"
# index.html and config.json: always revalidate, so a deploy or a new client ID shows up at once.
aws s3 cp "$UI_DIR/dist/index.html"  "s3://$UI_BUCKET/index.html"  --region "$REGION" --cache-control "no-cache" --content-type "text/html; charset=utf-8"
aws s3 cp "$UI_DIR/dist/config.json" "s3://$UI_BUCKET/config.json" --region "$REGION" --cache-control "no-store" --content-type "application/json"

echo "4) CloudFront invalidation (/*)"
INV=$(aws cloudfront create-invalidation --distribution-id "$CF_DISTRIBUTION_ID" --paths "/*" --query Invalidation.Id --output text)
echo "  invalidation $INV started; wait with: aws cloudfront wait invalidation-completed --distribution-id $CF_DISTRIBUTION_ID --id $INV"
echo "Done. App: https://$(cd "$TF_DIR" && terraform output -raw cloudfront_domain_name 2>/dev/null || echo '<cloudfront domain>')"
