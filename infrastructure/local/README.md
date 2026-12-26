# Entorno local con Docker (sin Vagrant)

[`compose.local.yaml`](../compose.local.yaml) levanta Sonimbus completo en un equipo con Docker Engine y el plugin Compose (Ubuntu probado). Compila Auth, Core, Files y Reports desde este checkout y genera solo todos los certificados, claves JWT y credenciales entre servicios. No requiere `sudo`, `/etc`, imágenes de GHCR ni la VM.

La VM de Vagrant sigue funcionando igual; este entorno usa su propio proyecto de Compose (`sonimbus-local`) y sus propios volúmenes.

## Requisitos

- Docker Engine 26 o posterior y Docker Compose 2.26 o posterior (`docker compose version`).
- Unos 4 GB de RAM libres y unos 10 GB de disco para imágenes y compilación.
- Para ScyllaDB en Linux, si arranca con errores de AIO:

  ```bash
  echo 'fs.aio-max-nr = 1048576' | sudo tee /etc/sysctl.d/60-scylladb.conf
  sudo sysctl --load /etc/sysctl.d/60-scylladb.conf
  ```

## Arranque

Desde la raíz del repositorio:

```bash
docker compose -f infrastructure/compose.local.yaml up -d --build --wait
```

La primera vez compila las cuatro imágenes (varios minutos). Después:

| Qué | Dónde |
|---|---|
| Gateway (Auth, Core, Files, Reports) | `https://localhost:8443` |
| CA de desarrollo para los clientes | `infrastructure/local/out/sonimbus-local-ca.crt` |
| Mailpit (códigos de registro) | `http://localhost:8025` |
| Consola de MinIO | `http://localhost:9001` |
| Administración de RabbitMQ | `http://localhost:15672` |
| PostgreSQL / Redis / ScyllaDB | `127.0.0.1:5432` / `6379` / `9042` |

Comprobación rápida:

```bash
curl --cacert infrastructure/local/out/sonimbus-local-ca.crt https://localhost:8443/health
```

Voz con LiveKit (opcional): agrega `--profile voice` al comando.

## Clientes

- Escritorio: `SONIMBUS_AUTH_URL`, `SONIMBUS_CORE_URL` y `SONIMBUS_REPORTS_URL` con `https://localhost:8443`, e importa la CA en el almacén de confianza de Java (`keytool -importcert -alias sonimbus-local -file infrastructure/local/out/sonimbus-local-ca.crt -cacerts`).
- Móvil en un teléfono de la misma red: agrega la IP LAN con `LOCAL_GATEWAY_HOSTS` (ver [`.env.example`](.env.example)), publica el gateway en `0.0.0.0` y vuelve a emitir el certificado del gateway.

## Qué hace cada pieza

- `local-init` (imagen `alpine/openssl`) ejecuta [`init-secrets.sh`](init-secrets.sh) y escribe en el volumen `local_secrets`: CA, certificados internos (`auth-upstream`, `auth-gateway`, `core-upstream`, `files-upstream`) y del gateway, clave Ed25519 y JWKS de Auth, secretos HMAC y las credenciales `svc_…` entre servicios con sus SHA-256. Es idempotente: reiniciar no rota nada.
- Auth arranca con el login y la recuperación de contraseña habilitados; Google sigue apagado hasta configurar credenciales OAuth.
- Las redes y las IP fijas son las del Compose de la expo. Nginx es el único puente entre las redes privadas. La red `auth_gateway` es interna y solo la comparten Nginx y Auth: reemplaza la regla nftables de la VM.

## Configuración

Todos los valores tienen un predeterminado de desarrollo. Para cambiarlos, copia [`.env.example`](.env.example) como `infrastructure/local/.env` y agrega `--env-file infrastructure/local/.env` a cada comando. Los puertos se publican solo en `127.0.0.1`; no reutilices estos valores fuera de tu equipo.

## Acceso desde la red local con dominio propio (opcional)

Sirve para probar el APK y el escritorio desde otro dispositivo de la misma red, con un certificado de confianza pública y sin instalar la CA. Necesita un dominio en Porkbun con el acceso por API activado y una clave limitada a ese dominio con los permisos `read` y `dns`.

1. Genera las contraseñas sin mostrarlas y completa las claves manuales:

   ```bash
   infrastructure/local/generate-env.sh
   ```

   Agrega a `.env`: `PORKBUN_API_KEY`, `PORKBUN_SECRET_KEY`, `DNS_DOMAIN`, `DNS_SUBDOMAIN`, `LETSENCRYPT_EMAIL` y `LOCAL_GATEWAY_BIND=0.0.0.0`. El script no sobrescribe valores existentes. Las contraseñas de las bases solo cambian recreando los volúmenes (`down -v`).

2. Mantén el registro A apuntando a la IP privada del equipo. `install-dns-timer.sh` instala un temporizador de systemd de usuario que lo revisa cada minuto con `update-dns.sh` y solo publica direcciones privadas. También actualiza `LOCAL_LIVEKIT_NODE_IP` y recrea LiveKit cuando cambia la red. Se quita con `--remove`.

3. Emite el certificado con el desafío DNS-01 (usa `lego` en Docker). Ensaya primero:

   ```bash
   infrastructure/local/issue-cert.sh staging
   infrastructure/local/issue-cert.sh production
   docker compose --env-file infrastructure/local/.env -f infrastructure/compose.local.yaml restart nginx
   ```

   `renew` solo renueva si quedan menos de 30 días y reinicia Nginx, y `revert` vuelve al certificado de desarrollo. `install-cert-renew-timer.sh` instala un temporizador de systemd de usuario que ejecuta `renew` una vez al día (`--remove` lo quita); si el equipo estaba apagado, la comprobación se hace al volver a iniciar sesión. Los certificados quedan en `infrastructure/local/certs/`, ignorado por Git.

4. Voz para otros dispositivos: agrega `--profile voice`, `LOCAL_LIVEKIT_URL=wss://<dominio>:7443` y abre en el firewall `7443/tcp`, `7881/tcp` y `30000:30200/udp`. Nginx publica la señalización segura en el puerto 7443.

5. Google: crea un cliente OAuth web en Google Cloud con la redirección `https://<dominio>:8443/api/v1/auth/google/callback`, completa `LOCAL_AUTH_GOOGLE_CLIENT_ID` y `LOCAL_AUTH_GOOGLE_CLIENT_SECRET` en `.env` y pon `LOCAL_AUTH_GOOGLE_ENABLED=true`.

Las subredes del stack son 172.31.250.0 a 172.31.254.0 para no chocar con las del Compose de la VM. Los archivos de `nginx/` son copias de los de `gateway/nginx/tls/` con esas IP.

## Operación

```bash
# Estado y registros
docker compose -f infrastructure/compose.local.yaml ps
docker compose -f infrastructure/compose.local.yaml logs -f auth core

# Recompilar un servicio después de cambiar su código
docker compose -f infrastructure/compose.local.yaml up -d --build core

# Detener (conserva datos y secretos)
docker compose -f infrastructure/compose.local.yaml down

# Empezar de cero: borra datos, claves y certificados
docker compose -f infrastructure/compose.local.yaml down -v
```
