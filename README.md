# proxy-terryhosft

Túnel inverso tipo ngrok, multi-subdominio y dinámico para `*.terryhosft.com`, administrado desde tu PC con `ssh oracle` / `scp oracle`.

## Qué se analizó del setup existente

- **Cliente local**: `~/.local/bin/run-go-proxy-client` abría un túnel SSH
  `127.0.0.1:17000 -> 127.0.0.1:7000` y ejecutaba `~/.local/bin/tunnel-client`
  con `-subdomain amazonia -local 3000`.
- **Código fuente del túnel**: `/home/terry/go/tunnel` (Go + `hashicorp/yamux`).
  El servidor (`cmd/server`) ya soporta varios subdominios por proceso: enruta
  por el header `Host` hacia un registro `subdominio -> sesión`; el cliente
  publica un puerto local mediante un `Handshake` JSON con token + subdominio.
- **Servidor Oracle**:
  - Binario: `/usr/local/bin/tunnel-server` (servicio `go-proxy.service` activo).
  - Control: `127.0.0.1:7000`; HTTP interno para Nginx: `127.0.0.1:19007`.
  - Token compartido: `/etc/tunnel-server/tunnel.env`.
  - Nginx: `/etc/nginx/sites-available/amazonia.terryhosft.com.conf` apunta a
    `127.0.0.1:19007`. Certificado wildcard `*.terryhosft.com` ya emitido.
  - DNS: zona en Hostinger con registro comodín `*.terryhosft.com -> 157.137.194.226`.
  - Scripts previos: `~/cerbot-sudomanis/proxy-manager.sh`,
    `cloudflare-proxy-manager.sh`, `proxy-manager.env` (tokens), `stop-site.sh`.
    Se copiaron como referencia (sin secretos) en `legacy/`.

Validado en ejecución: `go-proxy.service` activo, conexión establecida en
`127.0.0.1:7000`, Nginx sirviendo `amazonia.terryhosft.com`, DNS/cert wildcard
operativos.

## Diseño nuevo

Un solo manager local: `proxy-terryhosft`. Cada proxy creado tiene:

| Recurso | Rango / ubicación |
| --- | --- |
| Puerto HTTP interno del proxy en el VPS | `19100-19199` (solo `127.0.0.1`) |
| Puerto de control del túnel en el VPS | `19200-19299` (solo `127.0.0.1`) |
| Puerto para tu app local | `19300-19399` (se valida libre en tu PC) |
| Puerto local de forwarding SSH | `19400-19499` (se valida libre en tu PC) |
| Sitio Nginx | `/etc/nginx/sites-available/<subdominio>.terryhosft.com.conf` |
| Servicio systemd | `proxyterry-<subdominio>.service` |

Los rangos se pueden cambiar en `~/.config/proxy-terryhosft/config.env` (local)
y `~/proxy-terryhosft/server.env` (servidor). Se evitan puertos comunes como
`3000..8000`.

Flujo de un proxy nuevo:

1. El manager lista los subdominios existentes en el proveedor DNS
   (`hostinger` por defecto, `cloudflare` también implementado) y permite
   escoger uno o escribir uno nuevo.
2. Pide el puerto local; si lo dejas vacío asigna uno libre del pool.
3. Por SSH ejecuta el script del servidor, que:
   - valida y reserva puertos libres en el VPS,
   - crea el registro DNS A (Hostinger API o Cloudflare API),
   - crea el sitio Nginx con TLS wildcard y WebSocket,
   - crea y arranca `proxyterry-<sub>.service` con su propio `tunnel-server`.
4. En local guarda el estado y levanta `proxy-terryhosft-client`
   (SSH `-L` hacia el puerto de control + `tunnel-client`).
5. Verifica si tu app local está escuchando en el puerto indicado. Si no,
   te indica: *"Inicia tu aplicación local en el puerto X para verla en
   https://subdominio.terryhosft.com"*.

La tabla muestra: IP del servidor, subdominio, puerto local, puerto(s) del
servidor, estado del proxy (conectado / sin cliente / detenido / servicio
caído) y estado de la app local (corriendo / detenida).

## Instalación

```bash
cd /home/terry/proxyTerryhosft
./scripts/install.sh
```

Instala:

- `~/.local/bin/proxy-terryhosft`
- `~/.config/proxy-terryhosft/config.env`
- `~/.config/proxy-terryhosft/token` (copiado de `~/.config/go-proxy/token`)
- `~/.config/proxy-terryhosft/proxy-terryhosft-server`
- `~/.config/proxy-terryhosft/proxy-terryhosft-client`

Y en `oracle` deja `~/proxy-terryhosft/` con `proxy-terryhosft-server`,
`server.env` (credenciales DNS tomadas de `~/cerbot-sudomanis/proxy-manager.env`)
y `state.json`. Los proxies heredados (como `amazonia -> 127.0.0.1:19007`) se
importan automáticamente.

## Uso

```bash
proxy-terryhosft
```

Menú interactivo:

1. Crear nuevo proxy (lista DNS y permite subdominio nuevo)
2. Parar proxy
3. Iniciar proxy
4. Modificar puerto local
5. Eliminar proxy
6. Refrescar

También hay comandos no interactivos:

```bash
proxy-terryhosft list
proxy-terryhosft create demo
proxy-terryhosft create demo 19350 hostinger
proxy-terryhosft stop demo
proxy-terryhosft start demo
proxy-terryhosft set-port demo 19355
proxy-terryhosft delete demo
```

## Estructura

```
proxyTerryhosft/
├── bin/proxy-terryhosft              # manager local (tabla + menú + SSH/SCP)
├── server/proxy-terryhosft-server    # script del VPS (Nginx, systemd, DNS, puertos)
├── client/proxy-terryhosft-client    # wrapper local ssh -L + tunnel-client
├── scripts/install.sh                # instalador
├── legacy/                           # scripts originales copiados como referencia
└── README.md
```

## Seguridad

- Los tokens viven únicamente en `~/.config/proxy-terryhosft/` (modo 600),
  `~/proxy-terryhosft/server.env` y `/etc/tunnel-server/tunnel.env`; no se
  versionan en git.
- El puerto de control del túnel sigue escuchando solo en `127.0.0.1` del VPS
  y se alcanza por SSH; no hay que abrir puertos nuevos en Oracle.
- El script remoto usa `sudo -n` (el usuario `ubuntu` tiene NOPASSWD en este
  servidor) para Nginx/systemd.

## Notas

- `amazonia.terryhosft.com` se muestra como proxy heredado (HTTP `19007`,
  control `7000`). Parar/iniciar deshabilita o rehabilita su sitio Nginx.
- Los registros DNS creados no se borran al eliminar un proxy (se informa).
- Logs del cliente local: `~/.config/proxy-terryhosft/logs/<subdominio>.log`.
- Logs del servidor: `ssh oracle 'sudo journalctl -u proxyterry-<subdominio> -f'`.
