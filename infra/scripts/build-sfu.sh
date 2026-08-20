#!/usr/bin/env bash
# Build a static Next export and a Phoenix release for the Caddy + systemd deploy.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
API_HOST="${API_HOST:-chat-api.tone.pp.ua}"
OUT_DIR="${OUT_DIR:-$ROOT/tmp/sfu-dist}"
REV="$(git -C "$ROOT" rev-parse --short HEAD)"

if ! command -v mix >/dev/null; then
  echo "mix is required. Run .agents/setup or activate mise first." >&2
  exit 1
fi

if ! command -v yarn >/dev/null; then
  echo "yarn is required." >&2
  exit 1
fi

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/web" "$OUT_DIR/backend"

echo "==> frontend export (wss://${API_HOST}/socket)"
(
  cd "$ROOT/frontend"
  yarn install --frozen-lockfile
  NEXT_PUBLIC_API_SERVER_URL="wss://${API_HOST}/socket" yarn build
  yarn next export
  cp -a out/. "$OUT_DIR/web/"
)

echo "==> phoenix release"
(
  cd "$ROOT/backend"
  MIX_ENV=prod mix deps.get --only prod
  MIX_ENV=prod mix compile
  MIX_ENV=prod mix release --overwrite --path "$OUT_DIR/backend"
)

if [[ ! -x "$OUT_DIR/backend/bin/server" && -x "$OUT_DIR/backend/bin/free4chat" ]]; then
  printf '%s\n' '#!/bin/sh' 'cd -P -- "$(dirname -- "$0")"' 'PHX_SERVER=true exec ./free4chat start' \
    > "$OUT_DIR/backend/bin/server"
  chmod +x "$OUT_DIR/backend/bin/server"
fi

tar -C "$OUT_DIR/web" -czf "$OUT_DIR/web-${REV}.tgz" .
tar -C "$OUT_DIR/backend" -czf "$OUT_DIR/backend-${REV}.tgz" .

echo "built $OUT_DIR/web-${REV}.tgz"
echo "built $OUT_DIR/backend-${REV}.tgz"
echo "rev=$REV api_host=$API_HOST"
