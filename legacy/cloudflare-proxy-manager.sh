#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${ENV_FILE:-${SCRIPT_DIR}/.env}"

if [ -f "$ENV_FILE" ]; then
    set -a
    source "$ENV_FILE"
    set +a
fi

command -v jq >/dev/null 2>&1 || { echo "[ERR] jq es requerido"; exit 1; }

CLOUDFLARE_API_TOKEN="${CLOUDFLARE_API_TOKEN:-}"
[ -n "$CLOUDFLARE_API_TOKEN" ] || { echo "[ERR] CLOUDFLARE_API_TOKEN no definido"; exit 1; }

NGINX_CONF_DIR="${NGINX_CONF_DIR:-/etc/nginx/sites-available}"
NGINX_ENABLED_DIR="${NGINX_ENABLED_DIR:-/etc/nginx/sites-enabled}"
BASE_DOMAIN="${BASE_DOMAIN:-terryhpsft.com}"
SSL_CERT="${SSL_CERT:-/etc/letsencrypt/live/${BASE_DOMAIN}/fullchain.pem}"
SSL_KEY="${SSL_KEY:-/etc/letsencrypt/live/${BASE_DOMAIN}/privkey.pem}"
PUBLIC_IP="${PUBLIC_IP:-}"
CF_API="${CLOUDFLARE_API_BASE_URL:-https://api.cloudflare.com/client/v4}"

usage() {
    echo "Uso: $0 add <subdominio> <puerto_backend> [puerto_escucha]"
    exit 1
}

fail() {
    echo "[ERR] $*"
    exit 1
}

is_valid_ipv4() {
    local ip="$1"
    local regex='^([0-9]{1,3}\.){3}[0-9]{1,3}$'
    [[ "$ip" =~ $regex ]] || return 1
    local IFS='.'
    local -a octets=($ip)
    for oct in "${octets[@]}"; do
        (( oct >= 0 && oct <= 255 )) || return 1
    done
    return 0
}

resolve_public_ip() {
    if [ -n "$PUBLIC_IP" ]; then
        is_valid_ipv4 "$PUBLIC_IP" || fail "PUBLIC_IP='${PUBLIC_IP}' no es una IPv4 válida"
        echo "$PUBLIC_IP"
        return 0
    fi
    local detected
    detected=$(curl -s -4 ifconfig.me || curl -s -4 icanhazip.com || true)
    is_valid_ipv4 "$detected" || fail "No se pudo detectar una IP pública válida"
    echo "$detected"
}

cf_get() {
    curl -s -X GET "$1" \
        -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
        -H "Content-Type: application/json"
}

[ "${1:-}" = "add" ] || usage
[ $# -ge 3 ] || usage

sub="$2"
backend_port="$3"
listen_port="${4:-443}"

[[ "$sub" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || fail "Subdominio inválido: ${sub}"
[[ "$backend_port" =~ ^[0-9]+$ ]] || fail "Puerto backend inválido"
(( backend_port >= 1 && backend_port <= 65535 )) || fail "Puerto backend fuera de rango"
[[ "$listen_port" =~ ^[0-9]+$ ]] || fail "Puerto de escucha inválido"

fqdn="${sub}.${BASE_DOMAIN}"
conf_file="${NGINX_CONF_DIR}/${fqdn}.conf"
enabled_file="${NGINX_ENABLED_DIR}/${fqdn}.conf"

[ ! -e "$conf_file" ] || fail "Ya existe configuración Nginx para ${fqdn}"
[ ! -e "$enabled_file" ] || fail "Ya existe un site activo para ${fqdn}"

ip=$(resolve_public_ip)

zone_response=$(cf_get "${CF_API}/zones?name=${BASE_DOMAIN}&per_page=1")
zone_id=$(echo "$zone_response" | jq -r '.result[0].id // empty')
[ -n "$zone_id" ] || fail "Cloudflare no encontró la zona ${BASE_DOMAIN}"

existing_response=$(cf_get "${CF_API}/zones/${zone_id}/dns_records?name=${fqdn}&type=A&per_page=100")
existing_count=$(echo "$existing_response" | jq -r '.result | length')
[ "$existing_count" = "0" ] || fail "Ya existe un registro A para ${fqdn}"

record_id=""
completed=0
rollback() {
    [ "$completed" -eq 1 ] && return 0
    if [ -n "$record_id" ]; then
        curl -s -X DELETE "${CF_API}/zones/${zone_id}/dns_records/${record_id}" \
            -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" >/dev/null 2>&1 || true
    fi
    rm -f "$conf_file" "$enabled_file"
}
trap rollback EXIT

create_response=$(curl -s -w "\n%{http_code}" -X POST \
    "${CF_API}/zones/${zone_id}/dns_records" \
    -H "Authorization: Bearer ${CLOUDFLARE_API_TOKEN}" \
    -H "Content-Type: application/json" \
    -d "{\"type\":\"A\",\"name\":\"${fqdn}\",\"content\":\"${ip}\",\"ttl\":14400,\"proxied\":false}")

http_code=$(echo "$create_response" | tail -n1)
body=$(echo "$create_response" | sed '$d')
[ "$http_code" -ge 200 ] && [ "$http_code" -lt 300 ] || fail "Error al crear DNS en Cloudflare (HTTP ${http_code}): ${body}"
record_id=$(echo "$body" | jq -r '.result.id // empty')
[ -n "$record_id" ] || fail "Cloudflare no devolvió el id del registro: ${body}"

mkdir -p "$NGINX_CONF_DIR" "$NGINX_ENABLED_DIR"
cat > "$conf_file" <<EOF
server {
    listen ${listen_port} ssl;
    server_name ${fqdn};

    ssl_certificate     ${SSL_CERT};
    ssl_certificate_key ${SSL_KEY};

    location / {
        proxy_pass http://127.0.0.1:${backend_port};
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
    }
}
EOF

ln -sf "$conf_file" "$enabled_file"
nginx -t || fail "Configuración de Nginx inválida"
systemctl reload nginx || fail "No se pudo recargar Nginx"

completed=1

echo "[OK] ${fqdn} listo"
echo "SUBDOMAIN_RESULT_JSON={\"ok\":true,\"provider\":\"cloudflare\",\"fqdn\":\"${fqdn}\",\"backendPort\":${backend_port},\"listenPort\":${listen_port},\"ip\":\"${ip}\",\"dnsRecordId\":\"${record_id}\"}"
