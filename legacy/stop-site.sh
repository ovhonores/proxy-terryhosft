#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${ENV_FILE:-${SCRIPT_DIR}/.env}"

if [ -f "$ENV_FILE" ]; then
    set -a
    source "$ENV_FILE"
    set +a
fi

NGINX_CONF_DIR="${NGINX_CONF_DIR:-/etc/nginx/sites-available}"
NGINX_ENABLED_DIR="${NGINX_ENABLED_DIR:-/etc/nginx/sites-enabled}"
BASE_DOMAIN="${BASE_DOMAIN:-terryhpsft.com}"

fail() {
    echo "[ERR] $*"
    exit 1
}

usage() {
    echo "Uso: $0 stop <subdominio>"
    exit 1
}

[ "${1:-}" = "stop" ] || usage
[ $# -eq 2 ] || usage

sub="$2"
[[ "$sub" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || fail "Subdominio inválido: ${sub}"

fqdn="${sub}.${BASE_DOMAIN}"
conf_file="${NGINX_CONF_DIR}/${fqdn}.conf"
enabled_file="${NGINX_ENABLED_DIR}/${fqdn}.conf"

if [ ! -e "$enabled_file" ]; then
    echo "SITE_STOP_RESULT_JSON={\"ok\":true,\"fqdn\":\"${fqdn}\",\"alreadyStopped\":true}"
    exit 0
fi

rm -f "$enabled_file"

if ! nginx -t; then
    ln -sf "$conf_file" "$enabled_file"
    fail "Configuración de Nginx inválida tras detener ${fqdn}"
fi

systemctl restart nginx || fail "No se pudo reiniciar Nginx"

echo "[OK] ${fqdn} detenido"
echo "SITE_STOP_RESULT_JSON={\"ok\":true,\"fqdn\":\"${fqdn}\",\"dnsUntouched\":true}"
