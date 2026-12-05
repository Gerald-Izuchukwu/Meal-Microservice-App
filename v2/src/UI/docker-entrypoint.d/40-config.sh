#!/bin/sh
# Writes the UI's runtime config from env vars. The nginx image runs every executable
# /docker-entrypoint.d/*.sh (as root) before starting nginx.
#   COGNITO_CLIENT_ID set   -> {"cognitoClientId": ..., "cognitoRegion": ...}  (UI uses Cognito)
#   COGNITO_CLIENT_ID empty -> {}                                              (UI uses the legacy /auth/login flow)
set -eu
OUT=/usr/share/nginx/html/config.json
CLIENT_ID="${COGNITO_CLIENT_ID:-}"
REGION="${COGNITO_REGION:-us-east-1}"

if [ -z "$CLIENT_ID" ]; then
  echo '{}' > "$OUT"
  echo "40-config.sh: no COGNITO_CLIENT_ID, wrote {} (legacy auth)"
  exit 0
fi

# Values go into JSON unescaped, so only allow the characters these IDs can contain.
case "$CLIENT_ID" in *[!A-Za-z0-9]*) echo "40-config.sh: COGNITO_CLIENT_ID has invalid characters" >&2; exit 1 ;; esac
case "$REGION"    in *[!a-z0-9-]*|"") echo "40-config.sh: COGNITO_REGION is invalid" >&2; exit 1 ;; esac

printf '{"cognitoClientId":"%s","cognitoRegion":"%s"}\n' "$CLIENT_ID" "$REGION" > "$OUT"
echo "40-config.sh: wrote $OUT (Cognito auth, region $REGION)"
