#!/usr/bin/env sh
# Writes the UI's runtime config file (the same format src/UI/docker-entrypoint.d/40-config.sh writes in the
# local container). The UI fetches /config.json at startup (src/UI/src/api.js, loadAuthConfig), so the
# Cognito client ID is never baked into the JS bundle.
#   Usage: COGNITO_CLIENT_ID=... [COGNITO_REGION=us-east-1] scripts/write-ui-config.sh <output file>
#   COGNITO_CLIENT_ID set   -> {"cognitoClientId": ..., "cognitoRegion": ...}  (UI uses Cognito)
#   COGNITO_CLIENT_ID empty -> {}                                              (UI uses the legacy flow)
set -eu
OUT=${1:?usage: write-ui-config.sh <output file>}
CLIENT_ID="${COGNITO_CLIENT_ID:-}"
REGION="${COGNITO_REGION:-us-east-1}"

if [ -z "$CLIENT_ID" ]; then
  echo '{}' > "$OUT"
  echo "write-ui-config: no COGNITO_CLIENT_ID, wrote {} (legacy auth)"
  exit 0
fi

# Values go into JSON unescaped, so only allow the characters these IDs can contain.
case "$CLIENT_ID" in *[!A-Za-z0-9]*) echo "write-ui-config: COGNITO_CLIENT_ID has invalid characters" >&2; exit 1 ;; esac
case "$REGION"    in *[!a-z0-9-]*|"") echo "write-ui-config: COGNITO_REGION is invalid" >&2; exit 1 ;; esac

printf '{"cognitoClientId":"%s","cognitoRegion":"%s"}\n' "$CLIENT_ID" "$REGION" > "$OUT"
echo "write-ui-config: wrote $OUT (Cognito auth, region $REGION)"
