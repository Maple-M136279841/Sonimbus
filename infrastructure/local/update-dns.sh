#!/usr/bin/env bash
# Keeps an A record in Porkbun pointing at this machine's private LAN IP
# (a home-made dynamic DNS), so the local gateway is reachable by name from a
# phone on the same hotspot.
#
# - Reads PORKBUN_API_KEY / PORKBUN_SECRET_KEY / DNS_DOMAIN / DNS_SUBDOMAIN
#   from infrastructure/local/.env. Never prints secrets.
# - Only publishes private addresses (10/8, 172.16/12, 192.168/16).
# - Only calls the write API when the record differs from the current IP.
#
# Usage:
#   update-dns.sh            update the record if needed
#   update-dns.sh --dry-run  show what would change, change nothing
set -euo pipefail

DRY_RUN=0
[ "${1:-}" = "--dry-run" ] && DRY_RUN=1

HERE="$(cd "$(dirname "$0")" && pwd)"
ENV_FILE="${ENV_FILE:-$HERE/.env}"
[ -r "$ENV_FILE" ] || { echo "No se puede leer $ENV_FILE" >&2; exit 1; }

# Load only the variables we need, without executing anything in the file.
get() { grep -E "^$1=" "$ENV_FILE" | tail -n1 | cut -d= -f2- || true; }
PORKBUN_API_KEY="$(get PORKBUN_API_KEY)"
PORKBUN_SECRET_KEY="$(get PORKBUN_SECRET_KEY)"
DOMAIN="$(get DNS_DOMAIN)"
SUB="$(get DNS_SUBDOMAIN)"
[ -n "$PORKBUN_API_KEY" ] && [ -n "$PORKBUN_SECRET_KEY" ] || { echo "Faltan las claves de Porkbun en el .env" >&2; exit 1; }
[ -n "$DOMAIN" ] && [ -n "$SUB" ] || { echo "Faltan DNS_DOMAIN y DNS_SUBDOMAIN en el .env" >&2; exit 1; }
# Reject anything that is not a plain hostname label before it reaches a URL.
[[ "$DOMAIN" =~ ^[A-Za-z0-9.-]+$ && "$SUB" =~ ^[A-Za-z0-9-]+$ ]] || { echo "Dominio o subdominio con caracteres no válidos" >&2; exit 1; }

# IP the machine uses to reach the outside world (the active network).
IP="$(ip -4 route get 1.1.1.1 2>/dev/null | sed -nE 's/.* src ([0-9.]+).*/\1/p' | head -n1)"
[ -n "$IP" ] || { echo "Sin red: no hay ruta por defecto" >&2; exit 0; }

case "$IP" in
  10.*|192.168.*) ;;
  172.1[6-9].*|172.2[0-9].*|172.3[01].*) ;;
  *) echo "IP $IP no es privada; no se publica" >&2; exit 0 ;;
esac

# Keep LiveKit's advertised media IP in step with the active network. Runs even
# when DNS is already correct (e.g. the record was updated before the container
# existed). Recreates only the livekit container, and only if it is running.
sync_livekit() {
  [ "$DRY_RUN" = 1 ] && return 0
  local current
  current="$(get LOCAL_LIVEKIT_NODE_IP)"
  [ "$current" = "$IP" ] && return 0
  if grep -q '^LOCAL_LIVEKIT_NODE_IP=' "$ENV_FILE"; then
    sed -i "s/^LOCAL_LIVEKIT_NODE_IP=.*/LOCAL_LIVEKIT_NODE_IP=$IP/" "$ENV_FILE"
  else
    printf 'LOCAL_LIVEKIT_NODE_IP=%s\n' "$IP" >> "$ENV_FILE"
  fi
  echo "LiveKit: NODE_IP ${current:-<sin valor>} -> $IP"
  if command -v docker >/dev/null 2>&1 && docker ps --format '{{.Names}}' | grep -q '^sonimbus-local-livekit-1$'; then
    docker compose --env-file "$ENV_FILE" -f "$HERE/../compose.local.yaml" --profile voice \
      up -d --no-deps --force-recreate livekit >/dev/null 2>&1 && echo "LiveKit recreado" || echo "No se pudo recrear LiveKit" >&2
  fi
}

# Authenticated Porkbun call; credentials travel on stdin, not in process args.
api() { # api <path> [extra-json-fields]
  PB_K="$PORKBUN_API_KEY" PB_S="$PORKBUN_SECRET_KEY" EXTRA="${2:-{\}}" python3 -I -c '
import json, os
b = json.loads(os.environ["EXTRA"])
b.update(apikey=os.environ["PB_K"], secretapikey=os.environ["PB_S"])
print(json.dumps(b))' | curl -fsS --max-time 20 -X POST "https://api.porkbun.com/api/json/v3/$1" --data @-
}
field() { python3 -I -c "import sys,json;d=json.load(sys.stdin);print($1)"; }

resp="$(api "dns/retrieveByNameType/$DOMAIN/A/$SUB")"
[ "$(printf '%s' "$resp" | field 'd.get("status")')" = "SUCCESS" ] || {
  echo "Porkbun: $(printf '%s' "$resp" | field 'd.get("message")')" >&2; exit 1; }
CURRENT="$(printf '%s' "$resp" | field '(d.get("records") or [{}])[0].get("content","")')"

NAME="$SUB.$DOMAIN"
if [ "$CURRENT" = "$IP" ]; then
  echo "$NAME ya apunta a $IP; nada que hacer"; sync_livekit; exit 0
fi

if [ "$DRY_RUN" = 1 ]; then
  echo "[simulación] $NAME: ${CURRENT:-<sin registro>} -> $IP (TTL 600)"; exit 0
fi

if [ -n "$CURRENT" ]; then
  out="$(api "dns/editByNameType/$DOMAIN/A/$SUB" "{\"content\":\"$IP\",\"ttl\":\"600\"}")"
else
  out="$(api "dns/create/$DOMAIN" "{\"name\":\"$SUB\",\"type\":\"A\",\"content\":\"$IP\",\"ttl\":\"600\"}")"
fi
[ "$(printf '%s' "$out" | field 'd.get("status")')" = "SUCCESS" ] || {
  echo "Porkbun: $(printf '%s' "$out" | field 'd.get("message")')" >&2; exit 1; }
echo "$NAME: ${CURRENT:-<sin registro>} -> $IP"
sync_livekit
