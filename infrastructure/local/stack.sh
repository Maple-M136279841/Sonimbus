#!/usr/bin/env bash
# Everyday control of the local Docker stack, so you do not have to remember
# the --env-file and --profile options.
#
#   stack.sh up [--build] [servicio...]   levanta (y espera a que estén sanos)
#   stack.sh down                         detiene y quita contenedores; conserva datos
#   stack.sh stop | start                 pausa rápida / reanuda
#   stack.sh restart [servicio...]        reinicia
#   stack.sh status                       estado de cada servicio
#   stack.sh logs [servicio]              registros en vivo (Ctrl+C para salir)
#   stack.sh health                       prueba el gateway y la voz
#   stack.sh clean                        BORRA datos, cuentas y secretos (pide confirmar)
#
# LOCAL_VOICE=0 stack.sh up   levanta sin LiveKit.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
ENV_FILE="$HERE/.env"
COMPOSE_FILE="$ROOT/infrastructure/compose.local.yaml"

[ -r "$ENV_FILE" ] || { echo "Falta $ENV_FILE. Ejecuta infrastructure/local/generate-env.sh primero." >&2; exit 1; }
docker info >/dev/null 2>&1 || { echo "Docker no responde: ¿está iniciado y tu usuario pertenece al grupo docker?" >&2; exit 1; }

compose() {
  local profile=()
  [ "${LOCAL_VOICE:-1}" = "1" ] && profile=(--profile voice)
  docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" "${profile[@]}" "$@"
}

# Reads a non-secret value from .env.
get() { grep -E "^$1=" "$ENV_FILE" | tail -n1 | cut -d= -f2- || true; }

cmd="${1:-}"; [ $# -gt 0 ] && shift

case "$cmd" in
  up)
    compose up -d --wait "$@"
    echo; "$0" health || true ;;
  down)
    compose down
    echo "Detenido. Los datos y los secretos se conservan. Para volver: stack.sh up" ;;
  stop)    compose stop "$@" ;;
  start)   compose start "$@" ;;
  restart) compose restart "$@" ;;
  status)  compose ps --format 'table {{.Service}}\t{{.Status}}\t{{.Ports}}' | grep -v ' Exited ' || true ;;
  logs)    compose logs -f --tail 100 "$@" ;;
  health)
    host="$(get DNS_SUBDOMAIN).$(get DNS_DOMAIN)"
    if [ "$host" = "." ]; then host="localhost"; fi
    echo -n "Gateway https://$host:8443/health -> "
    if out="$(curl -sS --max-time 8 "https://$host:8443/health" 2>/dev/null)"; then
      echo "$out"
    elif out="$(curl -sS --max-time 8 --cacert "$HERE/out/sonimbus-local-ca.crt" https://localhost:8443/health 2>/dev/null)"; then
      echo "$out (solo por localhost con la CA local; revisa el DNS o el certificado de $host)"
    else
      echo "SIN RESPUESTA"; exit 1
    fi
    if [ "${LOCAL_VOICE:-1}" = "1" ]; then
      code="$(curl -sS --max-time 8 -o /dev/null -w '%{http_code}' "https://$host:7443/" 2>/dev/null || echo 000)"
      echo "Voz (wss) https://$host:7443/ -> HTTP $code"
    fi ;;
  clean)
    echo "ADVERTENCIA: esto borra bases de datos, cuentas, archivos, certificados internos y claves JWT."
    read -r -p "Escribe 'borrar' para continuar: " answer
    [ "$answer" = "borrar" ] || { echo "Cancelado."; exit 1; }
    compose down -v
    echo "Borrado. stack.sh up vuelve a crear todo desde cero." ;;
  *)
    sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
    [ -z "$cmd" ] || exit 2 ;;
esac
