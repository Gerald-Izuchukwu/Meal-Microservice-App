#!/usr/bin/env bash
# Installs the Lambda's dependencies and the DocumentDB CA bundle next to index.js.
# Run once before `terraform plan/apply` (node_modules and the .pem are gitignored).
set -euo pipefail
cd "$(dirname "$0")"
npm ci --omit=dev
curl -fsSL -o global-bundle.pem https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem
echo "ready: $(ls node_modules | wc -l) packages, $(wc -c < global-bundle.pem) byte CA bundle"
