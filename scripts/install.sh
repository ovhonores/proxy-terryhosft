#!/usr/bin/env bash
# install.sh — instala proxy-terryhosft localmente y prepara el servidor Oracle.
set -euo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
CONFIG_DIR="${PROXY_TERRYHOSFT_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/proxy-terryhosft}"
LOCAL_BIN_DIR="${LOCAL_BIN_DIR:-$HOME/.local/bin}"
SSH_HOST="${SSH_HOST:-oracle}"

bold() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

command -v ssh >/dev/null 2>&1 || die "falta ssh"
command -v scp >/dev/null 2>&1 || die "falta scp"
command -v jq  >/dev/null 2>&1 || die "falta jq"

mkdir -p "$CONFIG_DIR" "$CONFIG_DIR/logs" "$CONFIG_DIR/run" "$LOCAL_BIN_DIR"
chmod 700 "$CONFIG_DIR"

bold "Instalando scripts en ${CONFIG_DIR}"
install -m 0755 "$REPO_DIR/server/proxy-terryhosft-server" "$CONFIG_DIR/proxy-terryhosft-server"
install -m 0755 "$REPO_DIR/client/proxy-terryhosft-client" "$CONFIG_DIR/proxy-terryhosft-client"
install -m 0755 "$REPO_DIR/bin/proxy-terryhosft"            "$LOCAL_BIN_DIR/proxy-terryhosft"

if [[ ! -f "$CONFIG_DIR/config.env" ]]; then
  cat > "$CONFIG_DIR/config.env" <<EOF
# proxy-terryhosft — configuración local
SSH_HOST=${SSH_HOST}
BASE_DOMAIN=terryhosft.com
DNS_PROVIDER=hostinger

# Pool exclusivo de puertos (evita 3000..8000 y puertos comunes)
LOCAL_PORT_MIN=19300
LOCAL_PORT_MAX=19399
LOCAL_CONTROL_MIN=19400
LOCAL_CONTROL_MAX=19499
EOF
  chmod 600 "$CONFIG_DIR/config.env"
fi

if [[ ! -s "$CONFIG_DIR/token" && -s "$HOME/.config/go-proxy/token" ]]; then
  install -m 0600 "$HOME/.config/go-proxy/token" "$CONFIG_DIR/token"
fi
[[ -s "$HOME/.config/proxy-terryhosft/token" || -s "$CONFIG_DIR/token" ]] || \
  warn "No encontré token en ~/.config/go-proxy/token; el cliente fallará hasta definirlo en ${CONFIG_DIR}/token"

# Binario tunnel-client (ya existía instalado por el setup anterior).
if [[ ! -x "$LOCAL_BIN_DIR/tunnel-client" ]]; then
  for cand in \
    "$HOME/go/tunnel/dist/tunnel-client" \
    "$REPO_DIR/dist/tunnel-client" \
    "$HOME/.local/bin/tunnel-client"; do
    if [[ -x "$cand" ]]; then
      install -m 0755 "$cand" "$LOCAL_BIN_DIR/tunnel-client"
      break
    fi
  done
fi
[[ -x "$LOCAL_BIN_DIR/tunnel-client" ]] || warn "No encontré el binario tunnel-client; instálalo en ${LOCAL_BIN_DIR}/tunnel-client"

if ! printf '%s' ":$PATH:" | grep -q ":$LOCAL_BIN_DIR:"; then
  warn "${LOCAL_BIN_DIR} no está en PATH. Añade: export PATH=\"\$HOME/.local/bin:\$PATH\""
fi

bold "Preparando servidor '${SSH_HOST}'..."
if ssh -o ConnectTimeout=10 "$SSH_HOST" 'true' 2>/dev/null; then
  "$LOCAL_BIN_DIR/proxy-terryhosft" list >/dev/null || {
    warn "No se pudo inicializar el servidor; revisa la conexión SSH."
  }
  okmsg="Servidor preparado y estado inicializado."
  printf '  \033[32m✔\033[0m %s\n' "$okmsg"
else
  warn "No pude conectar por SSH a '${SSH_HOST}'. Los scripts locales quedaron instalados."
fi

echo
echo "Listo. Uso:"
echo "  proxy-terryhosft          # menú interactivo"
echo "  proxy-terryhosft list     # tabla de proxies"
echo "  proxy-terryhosft create <subdominio> [puerto_local] [hostinger|cloudflare]"
