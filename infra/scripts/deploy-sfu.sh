#!/usr/bin/env bash
# Deploy a previously built SFU bundle to a host that already runs Caddy.
# Does not touch ports 4002, 5002, or 3080.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
REV="$(git -C "$ROOT" rev-parse --short HEAD)"
DIST="${DIST:-$ROOT/tmp/sfu-dist}"
REMOTE_USER="${REMOTE_USER:?set REMOTE_USER}"
REMOTE_HOST="${REMOTE_HOST:?set REMOTE_HOST}"
REMOTE_PORT="${REMOTE_PORT:-22}"
SSH_KEY="${SSH_KEY:-}"
APP_ROOT="${APP_ROOT:-/opt/free4chat-sfu}"
WWW_ROOT="${WWW_ROOT:-/var/www/free4chat-sfu}"
WEB_HOST="${WEB_HOST:-chat.tone.pp.ua}"
API_HOST="${API_HOST:-chat-api.tone.pp.ua}"
BACKEND_PORT="${BACKEND_PORT:-4010}"

WEB_TGZ="${WEB_TGZ:-$DIST/web-${REV}.tgz}"
BACKEND_TGZ="${BACKEND_TGZ:-$DIST/backend-${REV}.tgz}"

if [[ ! -f "$WEB_TGZ" || ! -f "$BACKEND_TGZ" ]]; then
  echo "missing artifacts. run infra/scripts/build-sfu.sh first." >&2
  echo "looked for $WEB_TGZ and $BACKEND_TGZ" >&2
  exit 1
fi

ssh_opts=(-o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=10 -p "$REMOTE_PORT")
scp_opts=(-o BatchMode=yes -o IdentitiesOnly=yes -P "$REMOTE_PORT")
if [[ -n "$SSH_KEY" ]]; then
  ssh_opts+=(-i "$SSH_KEY")
  scp_opts+=(-i "$SSH_KEY")
fi

remote() {
  ssh "${ssh_opts[@]}" "${REMOTE_USER}@${REMOTE_HOST}" "$@"
}

echo "==> upload artifacts"
remote "mkdir -p /tmp/free4chat-sfu-upload"
scp "${scp_opts[@]}" "$WEB_TGZ" "$BACKEND_TGZ" \
  "${REMOTE_USER}@${REMOTE_HOST}:/tmp/free4chat-sfu-upload/"
scp "${scp_opts[@]}" \
  "$ROOT/infra/scripts/caddy-sfu.caddy" \
  "$ROOT/infra/scripts/free4chat-sfu.service" \
  "$ROOT/infra/scripts/env.sfu.example" \
  "${REMOTE_USER}@${REMOTE_HOST}:/tmp/free4chat-sfu-upload/"

echo "==> install on remote"
remote "WEB_TGZ=/tmp/free4chat-sfu-upload/$(basename "$WEB_TGZ") \
BACKEND_TGZ=/tmp/free4chat-sfu-upload/$(basename "$BACKEND_TGZ") \
APP_ROOT='$APP_ROOT' WWW_ROOT='$WWW_ROOT' REV='$REV' \
WEB_HOST='$WEB_HOST' API_HOST='$API_HOST' BACKEND_PORT='$BACKEND_PORT' \
bash -s" <<'REMOTE'
set -euo pipefail

mkdir -p "$APP_ROOT/releases" "$WWW_ROOT/releases" /etc/caddy/sites-enabled

web_rel="$WWW_ROOT/releases/web-$REV"
backend_rel="$APP_ROOT/releases/rel-$REV"
rm -rf "$web_rel" "$backend_rel"
mkdir -p "$web_rel" "$backend_rel"
tar -xzf "$WEB_TGZ" -C "$web_rel"
tar -xzf "$BACKEND_TGZ" -C "$backend_rel"
chmod -R a+rX "$web_rel"

if [[ -L "$WWW_ROOT/current" ]]; then
  ln -sfn "$(readlink -f "$WWW_ROOT/current")" "$WWW_ROOT/previous"
fi
if [[ -L "$APP_ROOT/current" ]]; then
  ln -sfn "$(readlink -f "$APP_ROOT/current")" "$APP_ROOT/previous"
fi
ln -sfn "$web_rel" "$WWW_ROOT/current"
ln -sfn "$backend_rel" "$APP_ROOT/current"

if [[ ! -x "$APP_ROOT/current/bin/server" && -x "$APP_ROOT/current/bin/free4chat" ]]; then
  printf '%s\n' '#!/bin/sh' 'cd -P -- "$(dirname -- "$0")"' 'PHX_SERVER=true exec ./free4chat start' \
    > "$APP_ROOT/current/bin/server"
  chmod +x "$APP_ROOT/current/bin/server"
fi

if [[ ! -f "$APP_ROOT/sfu.env" ]]; then
  install -m 600 /tmp/free4chat-sfu-upload/env.sfu.example "$APP_ROOT/sfu.env"
  echo "created $APP_ROOT/sfu.env — fill secrets before the service can stay up" >&2
fi

install -m 644 /tmp/free4chat-sfu-upload/caddy-sfu.caddy /etc/caddy/sites-enabled/free4chat-sfu.caddy
# Caddy runs as user caddy; 0600 site files fail to import.
chmod 644 /etc/caddy/sites-enabled/free4chat-sfu.caddy
caddy validate --config /etc/caddy/Caddyfile
systemctl reload caddy

install -m 644 /tmp/free4chat-sfu-upload/free4chat-sfu.service /etc/systemd/system/free4chat-sfu.service
systemctl daemon-reload
systemctl enable free4chat-sfu.service
systemctl restart free4chat-sfu.service
sleep 2
systemctl is-active free4chat-sfu.service
curl -fsS --max-time 5 "http://127.0.0.1:${BACKEND_PORT}/api/healthcheck"
echo
echo "deployed rev=$REV"
echo "web=https://${WEB_HOST}"
echo "api=https://${API_HOST}/api/healthcheck"
REMOTE
