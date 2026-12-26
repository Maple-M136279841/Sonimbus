#!/usr/bin/env bash
# Issues a Let's Encrypt certificate for the gateway name (DNS-01 through the
# Porkbun API, using the lego client in Docker) and installs it in the gateway.
# Phones and Java then trust the gateway without importing any CA.
#
#   issue-cert.sh staging      rehearsal; the result is NOT trusted by devices
#   issue-cert.sh production   real certificate (Let's Encrypt rate limits apply)
#   issue-cert.sh renew        renew the production certificate only if < 30 days remain, then restart Nginx
#   issue-cert.sh revert       go back to the self-signed development certificate
#
# Reads PORKBUN_API_KEY, PORKBUN_SECRET_KEY, DNS_DOMAIN, DNS_SUBDOMAIN and
# LETSENCRYPT_EMAIL from infrastructure/local/.env. Never prints secrets.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ENV_FILE="${ENV_FILE:-$HERE/.env}"
VOLUME="${SECRETS_VOLUME:-sonimbus-local_local_secrets}"
MODE="${1:-}"

get() { grep -E "^$1=" "$ENV_FILE" | tail -n1 | cut -d= -f2- || true; }
KEY="$(get PORKBUN_API_KEY)"; SECRET="$(get PORKBUN_SECRET_KEY)"
DOMAIN="$(get DNS_DOMAIN)"; SUB="$(get DNS_SUBDOMAIN)"; EMAIL="$(get LETSENCRYPT_EMAIL)"
NAME="$SUB.$DOMAIN"

case "$MODE" in
  revert)
    docker run --rm -v "$VOLUME:/secrets" alpine:3 \
      sh -c 'rm -f /secrets/gateway/external /secrets/gateway/gateway.crt /secrets/gateway/gateway.key /secrets/gateway/gateway.san'
    echo "Certificado externo retirado. Ejecuta 'docker compose ... up -d' para regenerar el de desarrollo."
    exit 0 ;;
  staging)    SERVER="https://acme-staging-v02.api.letsencrypt.org/directory"; DIR="$HERE/certs/staging"; ACTION=run ;;
  production) SERVER="https://acme-v02.api.letsencrypt.org/directory";         DIR="$HERE/certs/production"; ACTION=run ;;
  renew)      SERVER="https://acme-v02.api.letsencrypt.org/directory";         DIR="$HERE/certs/production"; ACTION=run ;;
  *) echo "Uso: $0 staging|production|renew|revert" >&2; exit 2 ;;
esac

[ -n "$KEY" ] && [ -n "$SECRET" ] || { echo "Faltan las claves de Porkbun en el .env" >&2; exit 1; }
[ -n "$DOMAIN" ] && [ -n "$SUB" ] || { echo "Faltan DNS_DOMAIN y DNS_SUBDOMAIN en el .env" >&2; exit 1; }
[ -n "$EMAIL" ] || { echo "Agrega LETSENCRYPT_EMAIL=<tu correo> al .env (Let's Encrypt lo pide para avisos de caducidad)" >&2; exit 1; }
[[ "$NAME" =~ ^[A-Za-z0-9.-]+$ ]] || { echo "Nombre no válido" >&2; exit 1; }
docker volume inspect "$VOLUME" >/dev/null 2>&1 || { echo "No existe el volumen $VOLUME: levanta el stack primero" >&2; exit 1; }

if [ "$MODE" = renew ]; then
  CURRENT_CRT="$DIR/certificates/$NAME.crt"
  [ -s "$CURRENT_CRT" ] || { echo "No hay certificado de producción que renovar: ejecuta '$0 production' primero." >&2; exit 0; }
  # 2592000 s = 30 days: Let's Encrypt certificates last 90 days.
  if openssl x509 -checkend 2592000 -noout -in "$CURRENT_CRT" >/dev/null; then
    echo "El certificado vence $(openssl x509 -enddate -noout -in "$CURRENT_CRT" | cut -d= -f2); faltan más de 30 días, no se renueva."
    exit 0
  fi
  echo "Quedan menos de 30 días: renovando."
fi

mkdir -p "$DIR"; chmod 700 "$HERE/certs" "$DIR"

# lego 5: options go after the subcommand, and `run` also renews when a
# certificate for the name already exists in --path.
lego() {
  PORKBUN_API_KEY="$KEY" PORKBUN_SECRET_API_KEY="$SECRET" \
  docker run --rm --user "$(id -u):$(id -g)" \
    -e PORKBUN_API_KEY -e PORKBUN_SECRET_API_KEY \
    -v "$DIR:/data" goacme/lego:latest \
    run --path /data --accept-tos --email "$EMAIL" --server "$SERVER" --dns porkbun \
    --dns.resolvers 1.1.1.1:53 --renew-days 30 --domains "$NAME"
}

lego

CRT="$DIR/certificates/$NAME.crt"; PKEY="$DIR/certificates/$NAME.key"
[ -s "$CRT" ] && [ -s "$PKEY" ] || { echo "lego no dejó el certificado en $DIR/certificates" >&2; exit 1; }

# Install into the secrets volume the gateway already mounts. The `external`
# marker tells init-secrets.sh not to replace it with the self-signed one.
docker run --rm -v "$VOLUME:/secrets" -v "$DIR/certificates:/in:ro" alpine:3 sh -c "
  set -e
  cp /in/$NAME.crt /secrets/gateway/gateway.crt
  cp /in/$NAME.key /secrets/gateway/gateway.key
  chown 0:0 /secrets/gateway/gateway.crt /secrets/gateway/gateway.key
  chmod 0444 /secrets/gateway/gateway.crt; chmod 0400 /secrets/gateway/gateway.key
  printf '%s' '$MODE' > /secrets/gateway/external"

echo "Certificado ($MODE) instalado para $NAME."
if docker ps --format '{{.Names}}' | grep -q '^sonimbus-local-nginx-1$'; then
  docker restart sonimbus-local-nginx-1 >/dev/null && echo "Nginx reiniciado con el certificado nuevo."
else
  echo "Nginx no está en marcha: el certificado se usará la próxima vez que levantes el stack."
fi
