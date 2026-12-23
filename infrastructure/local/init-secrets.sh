#!/bin/sh
# Generates every certificate, key and service credential the local stack needs.
# Runs inside the `local-init` container (alpine/openssl) and writes to the
# `local_secrets` volume. Idempotent: existing material is kept, so restarting
# the stack never rotates keys. Delete the volume to start over:
#   docker compose -f infrastructure/compose.local.yaml down -v
set -eu
umask 077

S=/secrets
OUT=/out
GATEWAY_HOSTS="${GATEWAY_HOSTS:-localhost,127.0.0.1}"
AUTH_UID=10001   # Auth, Core and Files images run as 10001
REPORTS_UID=65534 # Reports image runs as nobody

log() { printf '[local-init] %s\n' "$*"; }

mkdir -p "$S/pki/ca" "$S/pki/public" "$S/pki/auth" "$S/pki/nginx" "$S/pki/core" \
  "$S/pki/files" "$S/gateway" "$S/auth" "$S/core" "$S/files" "$S/reports"

# --- Development CA -----------------------------------------------------------
if [ ! -f "$S/pki/ca/key.pem" ]; then
  log "creating development CA"
  openssl req -x509 -newkey rsa:3072 -nodes -days 3650 -sha256 \
    -subj /CN=Sonimbus-Local-Development-CA \
    -addext basicConstraints=critical,CA:TRUE,pathlen:0 \
    -addext keyUsage=critical,keyCertSign,cRLSign \
    -keyout "$S/pki/ca/key.pem" -out "$S/pki/ca/cert.pem" 2>/dev/null
fi
install -m 0444 "$S/pki/ca/cert.pem" "$S/pki/public/ca.crt"
install -m 0444 "$S/pki/ca/cert.pem" "$S/pki/nginx/ca.crt"

# issue <dir> <basename> <owner> <san-list>   san-list: "DNS:a,IP:b"
issue() {
  dir="$1"; base="$2"; owner="$3"; san="$4"
  if [ -f "$dir/$base.crt" ] && [ -f "$dir/$base.san" ] && [ "$(cat "$dir/$base.san")" = "$san" ]; then
    return
  fi
  log "issuing certificate $base ($san)"
  cn="$(printf '%s' "$san" | cut -d, -f1 | cut -d: -f2)"
  printf 'subjectAltName=%s\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n' "$san" > /tmp/leaf.ext
  openssl req -new -newkey rsa:2048 -nodes -subj "/CN=$cn" \
    -keyout "$dir/$base.key" -out /tmp/leaf.csr 2>/dev/null
  # 825 days: the longest validity macOS and iOS accept for a trusted server certificate.
  openssl x509 -req -in /tmp/leaf.csr -CA "$S/pki/ca/cert.pem" -CAkey "$S/pki/ca/key.pem" \
    -set_serial "0x$(openssl rand -hex 16)" -days 825 -sha256 -extfile /tmp/leaf.ext \
    -out "$dir/$base.crt" 2>/dev/null
  printf '%s' "$san" > "$dir/$base.san"
  chown "$owner" "$dir/$base.key"; chmod 0400 "$dir/$base.key"; chmod 0444 "$dir/$base.crt"
}

issue "$S/pki/auth"  auth  "$AUTH_UID:$AUTH_UID" "DNS:auth-upstream"
issue "$S/pki/nginx" nginx "0:0"                 "DNS:auth-gateway"
issue "$S/pki/core"  core  "$AUTH_UID:$AUTH_UID" "DNS:core-upstream"
issue "$S/pki/files" files "$AUTH_UID:$AUTH_UID" "DNS:files-upstream"

gateway_san=""
for host in $(printf '%s' "$GATEWAY_HOSTS" | tr ',' ' '); do
  case "$host" in
    *[!0-9.]*) entry="DNS:$host" ;;
    *) entry="IP:$host" ;;
  esac
  gateway_san="${gateway_san:+$gateway_san,}$entry"
done
# An externally issued certificate (issue-cert.sh) is marked with gateway/external; keep it.
if [ ! -f "$S/gateway/external" ]; then
  issue "$S/gateway" gateway "0:0" "$gateway_san"
fi

# --- Auth JWT signing key (Ed25519) and public JWKS ----------------------------
if [ ! -f "$S/auth/jwt-private.pem" ]; then
  log "creating JWT signing key"
  openssl genpkey -algorithm ED25519 -out "$S/auth/jwt-private.pem"
  x="$(openssl pkey -in "$S/auth/jwt-private.pem" -pubout -outform DER | tail -c 32 |
    base64 | tr '+/' '-_' | tr -d '=\n')"
  printf '{"keys":[{"kty":"OKP","crv":"Ed25519","use":"sig","alg":"EdDSA","kid":"%s","x":"%s"}]}\n' \
    "${AUTH_JWT_KID:-local-dev-1}" "$x" > "$S/auth/jwt-public-jwks.json"
fi
chown "$AUTH_UID:$AUTH_UID" "$S/auth/jwt-private.pem"; chmod 0400 "$S/auth/jwt-private.pem"
chmod 0444 "$S/auth/jwt-public-jwks.json"

# --- Auth HMAC secrets ---------------------------------------------------------
if [ ! -f "$S/auth/auth.env" ]; then
  log "creating Auth secrets"
  {
    printf 'AUTH_REGISTRATION_CODE_HMAC_SECRET=%s\n' "$(openssl rand -hex 32)"
    printf 'AUTH_RECIPIENT_HMAC_SECRET=%s\n' "$(openssl rand -hex 32)"
    printf 'AUTH_PASSWORD_RESET_HMAC_SECRET=%s\n' "$(openssl rand -hex 32)"
    printf 'AUTH_CONTACT_EMAIL_HMAC_SECRET=%s\n' "$(openssl rand -hex 32)"
  } > "$S/auth/auth.env"
fi
chown "$AUTH_UID:$AUTH_UID" "$S/auth/auth.env"; chmod 0400 "$S/auth/auth.env"

# --- Service-to-service bearer credentials -------------------------------------
# token <path> <owner>: svc_ + 43 base64url chars, the format every service validates.
token() {
  if [ ! -f "$1" ]; then
    printf 'svc_%s\n' "$(openssl rand 32 | base64 | tr '+/' '-_' | tr -d '=\n')" > "$1"
  fi
  chown "$2" "$1"; chmod 0400 "$1"
}
digest() { tr -d '\n' < "$1" | sha256sum | cut -d' ' -f1; }

token "$S/core/auth.token"      "$AUTH_UID:$AUTH_UID"       # Core -> Auth session checks
token "$S/core/files.token"     "$AUTH_UID:$AUTH_UID"       # Core -> Files attachments
token "$S/files/auth.token"     "$AUTH_UID:$AUTH_UID"       # Files -> Auth session checks
token "$S/files/core.token"     "$AUTH_UID:$AUTH_UID"       # Files -> Core channel access
token "$S/reports/auth.token"   "$REPORTS_UID:$REPORTS_UID" # Reports -> Auth
token "$S/reports/core.token"   "$REPORTS_UID:$REPORTS_UID" # Reports -> Core group access

# Receivers only keep SHA-256 digests of the credentials they accept.
digest "$S/files/core.token"   > "$S/core/files.sha256"
digest "$S/reports/core.token" > "$S/core/reports.sha256"
digest "$S/core/files.token"   > "$S/files/core.sha256"
chmod 0444 "$S/core/files.sha256" "$S/core/reports.sha256" "$S/files/core.sha256"

cat > "$S/auth/internal-credentials.json" <<JSON
{
  "core":    {"enabled": true, "permissions": ["sessions:check"], "active_sha256": "$(digest "$S/core/auth.token")", "previous": null},
  "files":   {"enabled": true, "permissions": ["sessions:check"], "active_sha256": "$(digest "$S/files/auth.token")", "previous": null},
  "reports": {"enabled": true, "permissions": ["sessions:check"], "active_sha256": "$(digest "$S/reports/auth.token")", "previous": null}
}
JSON
chown "$AUTH_UID:$AUTH_UID" "$S/auth/internal-credentials.json"
chmod 0400 "$S/auth/internal-credentials.json"

chmod 0755 "$S" "$S"/* "$S"/pki/*
chmod 0700 "$S/pki/ca"

# --- Public CA for clients on the host ------------------------------------------
if [ -d "$OUT" ]; then
  cp "$S/pki/public/ca.crt" "$OUT/sonimbus-local-ca.crt"
  chmod 0644 "$OUT/sonimbus-local-ca.crt"
fi

log "ready"
