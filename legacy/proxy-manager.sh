#!/bin/bash
# proxy-manager.sh
# Uso: sudo ./proxy-manager.sh add <subdominio> <puerto_backend> [puerto_escucha]
#      sudo ./proxy-manager.sh remove <subdominio>
#      sudo ./proxy-manager.sh list
#      sudo ./proxy-manager.sh reload
#      sudo ./proxy-manager.sh            (menú interactivo)

set -euo pipefail

# ========== Colores y símbolos ==========
if [ -t 1 ]; then
    C_RESET='\033[0m'
    C_BOLD='\033[1m'
    C_DIM='\033[2m'
    C_RED='\033[31m'
    C_GREEN='\033[32m'
    C_YELLOW='\033[33m'
    C_BLUE='\033[34m'
    C_CYAN='\033[36m'
    C_MAGENTA='\033[35m'
    SYM_OK="✔"
    SYM_ERR="✖"
    SYM_WARN="⚠"
    SYM_ARROW="→"
    SYM_INFO="ℹ"
else
    C_RESET=''; C_BOLD=''; C_DIM=''; C_RED=''; C_GREEN=''
    C_YELLOW=''; C_BLUE=''; C_CYAN=''; C_MAGENTA=''
    SYM_OK="[OK]"; SYM_ERR="[ERR]"; SYM_WARN="[WARN]"
    SYM_ARROW="->"; SYM_INFO="[i]"
fi

# ========== Funciones de log ==========
log_header() {
    echo -e "\n${C_BOLD}${C_CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${C_RESET}"
    echo -e "${C_BOLD}${C_CYAN}  $*${C_RESET}"
    echo -e "${C_BOLD}${C_CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${C_RESET}\n"
}

log_step() {
    echo -e "${C_BOLD}${C_BLUE}${SYM_ARROW}${C_RESET} ${C_BOLD}$*${C_RESET}"
}

log_ok() {
    echo -e "  ${C_GREEN}${SYM_OK}${C_RESET} $*"
}

log_warn() {
    echo -e "  ${C_YELLOW}${SYM_WARN}${C_RESET} $*"
}

log_err() {
    echo -e "  ${C_RED}${SYM_ERR}${C_RESET} $*"
}

log_info() {
    echo -e "  ${C_DIM}${SYM_INFO} $*${C_RESET}"
}

# Spinner mientras se ejecuta un comando (para llamadas a API)
run_with_spinner() {
    local msg="$1"; shift
    local spin='⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏'
    local i=0
    local pid

    if [ ! -t 1 ]; then
        "$@"
        return $?
    fi

    "$@" &
    pid=$!

    while kill -0 "$pid" 2>/dev/null; do
        i=$(( (i + 1) % ${#spin} ))
        printf "\r  ${C_CYAN}%s${C_RESET} %s" "${spin:$i:1}" "$msg"
        sleep 0.1
    done
    wait "$pid"
    local rc=$?
    printf "\r%*s\r" "$((${#msg} + 4))" ""
    return $rc
}

# ========== Carga de .env ==========
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ENV_FILE="${ENV_FILE:-${SCRIPT_DIR}/proxy-manager.env}"

if [ -f "$ENV_FILE" ]; then
    PERMS=$(stat -c "%a" "$ENV_FILE")
    if [ "$PERMS" != "600" ] && [ "$PERMS" != "400" ]; then
        log_warn "${ENV_FILE} tiene permisos ${PERMS}. Se recomienda chmod 600."
    fi
    set -a
    # shellcheck disable=SC1090
    source "$ENV_FILE"
    set +a
else
    log_warn "No se encontró ${ENV_FILE}; se usarán valores por defecto."
fi

# ========== Configuración ==========
NGINX_CONF_DIR="${NGINX_CONF_DIR:-/etc/nginx/sites-available}"
NGINX_ENABLED_DIR="${NGINX_ENABLED_DIR:-/etc/nginx/sites-enabled}"
BASE_DOMAIN="${BASE_DOMAIN:-terryhpsft.com}"
SSL_CERT="${SSL_CERT:-/etc/letsencrypt/live/${BASE_DOMAIN}/fullchain.pem}"
SSL_KEY="${SSL_KEY:-/etc/letsencrypt/live/${BASE_DOMAIN}/privkey.pem}"
HOSTINGER_TOKEN="${HOSTINGER_TOKEN:-}"
PUBLIC_IP="${PUBLIC_IP:-}"

# ========== Funciones auxiliares ==========
check_token() {
    if [ -z "$HOSTINGER_TOKEN" ]; then
        log_err "HOSTINGER_TOKEN no definido (ni en ${ENV_FILE} ni en el entorno)."
        exit 1
    fi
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
        if ! is_valid_ipv4 "$PUBLIC_IP"; then
            log_err "PUBLIC_IP='${PUBLIC_IP}' no es una IPv4 válida."
            exit 1
        fi
        echo "$PUBLIC_IP"
        return 0
    fi
    local detected
    detected=$(curl -s -4 ifconfig.me || curl -s -4 icanhazip.com || true)
    if [ -z "$detected" ] || ! is_valid_ipv4 "$detected"; then
        log_err "No se pudo detectar una IP pública válida. Define PUBLIC_IP en ${ENV_FILE}."
        exit 1
    fi
    echo "$detected"
}

reload_nginx() {
    log_step "Verificando configuración de Nginx"
    if nginx -t 2>&1 | sed 's/^/    /'; then
        log_ok "Configuración válida"
    else
        log_err "Configuración de Nginx inválida; abortando recarga."
        exit 1
    fi

    log_step "Recargando Nginx"
    if run_with_spinner "Recargando..." systemctl reload nginx; then
        log_ok "Nginx recargado correctamente"
    else
        log_err "Fallo al recargar Nginx"
        exit 1
    fi
}

# ========== DNS en Hostinger ==========
get_existing_dns() {
    curl -s -X GET \
        "https://developers.hostinger.com/api/dns/v1/zones/${BASE_DOMAIN}" \
        -H "Authorization: Bearer ${HOSTINGER_TOKEN}"
}

has_existing_a_record() {
    local sub="$1"
    local json="$2"
    if command -v jq &>/dev/null; then
        echo "$json" | jq -e --arg name "$sub" \
            '.[] | select(.name == $name and .type == "A")' &>/dev/null
    else
        echo "$json" | grep -q "\"name\":\"${sub}\".*\"type\":\"A\"" 2>/dev/null || \
        echo "$json" | grep -q "\"name\": \"${sub}\".*\"type\": \"A\"" 2>/dev/null
    fi
}

create_dns_record() {
    local sub="$1"
    local ip="$2"

    log_step "Consultando registros DNS existentes para ${C_BOLD}${sub}.${BASE_DOMAIN}${C_RESET}"
    local existing_json
    existing_json=$(get_existing_dns)

    if echo "$existing_json" | grep -q "Domain not found"; then
        log_err "Hostinger no encuentra la zona DNS de ${BASE_DOMAIN}."
        log_info "Verifica que los nameservers del dominio apunten a Hostinger"
        log_info "y que el token de API tenga permisos de DNS."
        exit 1
    fi

    local overwrite_flag="false"

    if has_existing_a_record "$sub" "$existing_json"; then
        log_warn "Ya existe un registro A para ${sub}.${BASE_DOMAIN}."
        read -p "  ¿Sobrescribir con la nueva IP ${ip}? (s/N) " confirm
        if [[ ! "$confirm" =~ ^[sS]$ ]]; then
            log_info "Operación cancelada; no se modificó el DNS."
            exit 1
        fi
        overwrite_flag="true"
        log_info "Se usará overwrite=true para reemplazar el registro antiguo."
    else
        log_info "No se encontró registro A existente; se creará uno nuevo."
    fi

    log_step "Enviando solicitud a la API de Hostinger"

    local response
    local http_code

    response=$(curl -s -w "\n%{http_code}" -X PUT \
        "https://developers.hostinger.com/api/dns/v1/zones/${BASE_DOMAIN}" \
        -H "Authorization: Bearer ${HOSTINGER_TOKEN}" \
        -H "Content-Type: application/json" \
        -d "{
            \"overwrite\": ${overwrite_flag},
            \"zone\": [
                {
                    \"name\": \"${sub}\",
                    \"type\": \"A\",
                    \"ttl\": 14400,
                    \"records\": [
                        { \"content\": \"${ip}\" }
                    ]
                }
            ]
        }")

    http_code=$(echo "$response" | tail -n1)
    local body=$(echo "$response" | sed '$d')

    if [ "$http_code" -eq 200 ] || [ "$http_code" -eq 201 ]; then
        log_ok "Registro DNS procesado (HTTP ${http_code})"
    else
        log_err "Error al procesar el registro DNS (HTTP ${http_code})"
        echo "$body" | sed 's/^/    /'
        exit 1
    fi
}

# ========== Gestión de Nginx ==========
add_proxy() {
    local sub="$1"
    local backend_port="$2"
    local listen_port="${3:-443}"
    local fqdn="${sub}.${BASE_DOMAIN}"
    local conf_file="${NGINX_CONF_DIR}/${fqdn}.conf"

    log_header "Configurando ${fqdn}"

    check_token

    log_step "Resolviendo IP pública"
    local ip
    ip=$(resolve_public_ip)
    log_ok "IP: ${C_BOLD}${ip}${C_RESET}"

    create_dns_record "$sub" "$ip"

    log_step "Generando configuración de Nginx"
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
    ln -sf "$conf_file" "${NGINX_ENABLED_DIR}/"
    log_ok "Archivo creado: ${C_DIM}${conf_file}${C_RESET}"

    reload_nginx

    echo ""
    echo -e "${C_BOLD}${C_GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${C_RESET}"
    echo -e "${C_BOLD}${C_GREEN}  ${SYM_OK} ${fqdn} listo${C_RESET}"
    echo -e "${C_BOLD}${C_GREEN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${C_RESET}"
    echo -e "  ${C_DIM}Backend:${C_RESET}  http://127.0.0.1:${backend_port}"
    echo -e "  ${C_DIM}Escucha:${C_RESET}  ${listen_port} (ssl)"
    echo -e "  ${C_DIM}DNS:${C_RESET}      ${fqdn} → ${ip}"
    echo -e "  ${C_DIM}Nota:${C_RESET}     el DNS puede tardar unos minutos en propagarse.\n"
}

remove_proxy() {
    local sub="$1"
    local fqdn="${sub}.${BASE_DOMAIN}"

    log_header "Eliminando ${fqdn}"

    log_step "Borrando configuración de Nginx"
    rm -f "${NGINX_ENABLED_DIR}/${fqdn}.conf"
    rm -f "${NGINX_CONF_DIR}/${fqdn}.conf"
    log_ok "Archivos eliminados"

    reload_nginx

    echo ""
    log_info "El registro DNS en Hostinger no se eliminó automáticamente."
    echo ""
}

list_proxies() {
    log_header "Subdominios configurados"

    local found=0
    local pattern="${BASE_DOMAIN}.conf"

    printf "  ${C_BOLD}%-35s %-8s %-22s %-10s${C_RESET}\n" "SUBDOMINIO" "PUERTO" "BACKEND" "DNS"
    printf "  ${C_DIM}%s${C_RESET}\n" "───────────────────────────────────────────────────────────────────────────────"

    for conf in "${NGINX_ENABLED_DIR}"/*."${BASE_DOMAIN}".conf; do
        [ -e "$conf" ] || continue
        found=1

        local fqdn
        fqdn=$(grep -oP 'server_name\s+\K[^;]+' "$conf" | head -n1 | tr -d ' ')
        [ -z "$fqdn" ] && continue

        local listen
        listen=$(grep -oP 'listen\s+\K[0-9]+' "$conf" | head -n1)
        [ -z "$listen" ] && listen="?"

        local backend
        backend=$(grep -oP 'proxy_pass\s+http://\K[^;]+' "$conf" | head -n1)
        [ -z "$backend" ] && backend="?"

        local resolved dns_status
        if command -v dig &>/dev/null; then
            resolved=$(dig +short "$fqdn" A 2>/dev/null | head -n1)
        else
            resolved=$(getent hosts "$fqdn" 2>/dev/null | awk '{print $1}' | head -n1)
        fi
        if [ -n "$resolved" ]; then
            dns_status="${C_GREEN}✔ ${resolved}${C_RESET}"
        else
            dns_status="${C_YELLOW}⚠ sin resolver${C_RESET}"
        fi

        printf "  %-35s %-8s %-22s %b\n" "$fqdn" "$listen" "$backend" "$dns_status"
    done

    if [ "$found" -eq 0 ]; then
        log_info "No hay subdominios configurados todavía."
        log_info "Usa: $0 add <subdominio> <puerto_backend>"
    fi

    echo ""
}

# ========== Menú interactivo ==========
interactive_menu() {
    while true; do
        echo ""
        log_header "Proxy Manager"
        echo -e "  ${C_BOLD}1)${C_RESET} Añadir subdominio"
        echo -e "  ${C_BOLD}2)${C_RESET} Listar subdominios"
        echo -e "  ${C_BOLD}3)${C_RESET} Eliminar subdominio"
        echo -e "  ${C_BOLD}4)${C_RESET} Recargar Nginx"
        echo -e "  ${C_BOLD}5)${C_RESET} Salir"
        echo ""
        read -p "  Opción: " opt

        case "$opt" in
            1)
                read -p "  Subdominio (sin .${BASE_DOMAIN}): " sub
                [ -z "$sub" ] && { log_warn "Subdominio vacío."; continue; }
                read -p "  Puerto backend (ej. 8080): " port
                [ -z "$port" ] && { log_warn "Puerto vacío."; continue; }
                read -p "  Puerto de escucha [443]: " lport
                add_proxy "$sub" "$port" "${lport:-443}"
                ;;
            2)
                list_proxies
                ;;
            3)
                read -p "  Subdominio a eliminar: " sub
                [ -z "$sub" ] && { log_warn "Subdominio vacío."; continue; }
                remove_proxy "$sub"
                ;;
            4)
                log_header "Recargando Nginx"
                reload_nginx
                ;;
            5)
                echo "  Hasta luego."
                exit 0
                ;;
            *)
                log_warn "Opción inválida."
                ;;
        esac
    done
}

# ========== Entrada ==========
if [ $# -eq 0 ]; then
    interactive_menu
fi

case "${1:-}" in
    add)
        [ $# -ge 3 ] || { echo "Uso: $0 add <subdominio> <puerto_backend> [puerto_escucha]"; exit 1; }
        add_proxy "$2" "$3" "${4:-443}"
        ;;
    remove)
        [ $# -eq 2 ] || { echo "Uso: $0 remove <subdominio>"; exit 1; }
        remove_proxy "$2"
        ;;
    list|ls)
        list_proxies
        ;;
    reload)
        log_header "Recargando Nginx"
        reload_nginx
        ;;
    *)
        echo "Uso: $0 {add|remove|list|reload} ..."
        exit 1
        ;;
esac
