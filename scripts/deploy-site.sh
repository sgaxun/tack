#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/../site"
export CLOUDFLARE_ACCOUNT_ID="${CLOUDFLARE_ACCOUNT_ID:-b2a7b4a4ab234e1eb69dbfd2831f13cf}"
npm run check
npm run build
wrangler pages deploy dist --project-name=tack --branch=main
