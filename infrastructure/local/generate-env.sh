#!/usr/bin/env bash
# Generates random development credentials into infrastructure/local/.env.
#
# - Never prints a secret value; it only reports variable names.
# - Never overwrites: a variable that already has a value is left alone.
# - Values are hex, so they are safe inside connection URLs and shell/env files.
#
# Usage (from the repository root):
#   infrastructure/local/generate-env.sh
#
# IMPORTANT: Postgres, RabbitMQ, MinIO and Redis store their passwords in the
# volumes the first time they start. If the stack already ran with the defaults,
# new passwords only take effect after recreating the volumes:
#   docker compose -f infrastructure/compose.local.yaml down -v
set -euo pipefail

ENV_FILE="${ENV_FILE:-$(dirname "$0")/.env}"

# Passwords and secrets generated here (name:bytes of randomness).
GENERATED=(
  LOCAL_POSTGRES_PASSWORD:24
  LOCAL_AUTH_DB_PASSWORD:24
  LOCAL_CORE_DB_PASSWORD:24
  LOCAL_FILES_DB_PASSWORD:24
  LOCAL_REPORTS_DB_PASSWORD:24
  LOCAL_REDIS_PASSWORD:24
  LOCAL_MINIO_PASSWORD:24
  LOCAL_RABBITMQ_ADMIN_PASSWORD:24
  LOCAL_RABBITMQ_AUTH_PASSWORD:24
  LOCAL_RABBITMQ_CORE_PASSWORD:24
  LOCAL_RABBITMQ_FILES_PASSWORD:24
  LOCAL_RABBITMQ_REPORTS_PASSWORD:24
  LOCAL_CORE_SECRET_KEY_BASE:64
  LOCAL_REPORTS_EXPORT_SECRET:32
  LOCAL_LIVEKIT_API_KEY:8
  LOCAL_LIVEKIT_API_SECRET:32
)

# Values only you can provide. Created empty so you just fill them in.
MANUAL=(PORKBUN_API_KEY PORKBUN_SECRET_KEY)

touch "$ENV_FILE"
chmod 600 "$ENV_FILE"

# has_value NAME: true if an uncommented NAME=<non-empty> line exists.
has_value() { grep -Eq "^$1=.+" "$ENV_FILE"; }
# has_line NAME: true if an uncommented NAME= line exists, even if empty.
has_line() { grep -Eq "^$1=" "$ENV_FILE"; }

created=()
kept=()

for entry in "${GENERATED[@]}"; do
  name="${entry%%:*}"; bytes="${entry##*:}"
  if has_value "$name"; then
    kept+=("$name"); continue
  fi
  value="$(openssl rand -hex "$bytes")"
  # Drop any commented or empty placeholder for this name, then append the real line.
  sed -i -E "/^#? ?$name=.*$/d" "$ENV_FILE"
  printf '%s=%s\n' "$name" "$value" >> "$ENV_FILE"
  created+=("$name")
done

for name in "${MANUAL[@]}"; do
  if ! has_line "$name"; then
    printf '%s=\n' "$name" >> "$ENV_FILE"
  fi
done

echo "Archivo: $ENV_FILE (permisos 600)"
echo "Generadas (${#created[@]}): ${created[*]:-ninguna}"
echo "Ya tenían valor, sin cambios (${#kept[@]}): ${kept[*]:-ninguna}"
echo "Rellena a mano: ${MANUAL[*]}"
