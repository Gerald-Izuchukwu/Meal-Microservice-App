#!/usr/bin/env bash
# Creates the three test users in Cognito with permanent passwords and puts them in their groups.
# Run after `terraform apply` of the cognito module. Needs the user pool id: pass it or read it from terraform output.
# Usage: ./cognito-seed-users.sh [user-pool-id]
set -euo pipefail
REGION=${REGION:-us-east-1}
POOL=${1:-$(cd "$(dirname "$0")/../infra/terraform/infrastructure" && terraform output -raw cognito_user_pool_id)}
PW=${TEST_PASSWORD:-Passw0rd123}   # Cognito policy: >= 10 chars, upper, lower, number

mk() { # email name group
  aws cognito-idp admin-create-user --user-pool-id "$POOL" --username "$1" --region "$REGION" \
    --user-attributes Name=email,Value="$1" Name=email_verified,Value=true Name=name,Value="$2" \
    --message-action SUPPRESS >/dev/null 2>&1 || echo "  $1 exists, continuing"
  aws cognito-idp admin-set-user-password --user-pool-id "$POOL" --username "$1" --password "$PW" --permanent --region "$REGION"
  aws cognito-idp admin-add-user-to-group --user-pool-id "$POOL" --username "$1" --group-name "$3" --region "$REGION"
  echo "  $1 -> $3"
}
mk cust@test.com  Cust  user
mk agent@test.com Agent delivery-agent
mk admin@test.com Admin admin
echo "Done. All three use the same password: TEST_PASSWORD if set, otherwise the default in this script (not printed)."
echo "Note: these are created by an admin, so the post-confirmation Lambda does not run for them (no DocumentDB profile record)."
