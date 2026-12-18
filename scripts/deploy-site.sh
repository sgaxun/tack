#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/../site"
npm run check
npm run build
wrangler pages deploy dist --project-name=tack --branch=main
