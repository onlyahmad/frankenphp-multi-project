#!/bin/bash
# =============================================================
# generate.sh - Auto-generate Caddyfile & podman-compose.yml
#               dari projects.conf
# =============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="${SCRIPT_DIR}/projects.conf"
CADDYFILE="${SCRIPT_DIR}/Caddyfile"
COMPOSEFILE="${SCRIPT_DIR}/podman-compose.yml"
DOCKERCOMPOSEFILE="${SCRIPT_DIR}/docker-compose.yml"

# Warna output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# ---- Validasi ----
if [[ ! -f "$CONFIG_FILE" ]]; then
    echo -e "${RED}ERROR: projects.conf tidak ditemukan!${NC}"
    exit 1
fi

# Bootstrap .env (secrets are injected via ${VAR} in the compose files)
if [[ ! -f "${SCRIPT_DIR}/.env" && -f "${SCRIPT_DIR}/.env.example" ]]; then
    cp "${SCRIPT_DIR}/.env.example" "${SCRIPT_DIR}/.env"
    chmod 600 "${SCRIPT_DIR}/.env"
    echo -e "${YELLOW}WARNING: .env dibuat dari .env.example - ganti password sebelum start!${NC}"
fi

# Muat .env supaya generate.sh bisa memakai variabel yang sama dengan compose
if [[ -f "${SCRIPT_DIR}/.env" ]]; then
    set -a
    # shellcheck disable=SC1090,SC1091
    source "${SCRIPT_DIR}/.env"
    set +a
fi
DASHBOARD_AUTH="${DASHBOARD_AUTH:-}"

# Parse projects.conf (skip komentar dan baris kosong)
declare -a NAMES=()
declare -a PORTS=()
declare -a PATHS=()
declare -a AUTH_USERS=()
declare -a AUTH_PASSES=()

while IFS=: read -r name port path auth_user auth_pass; do
    # Skip komentar dan baris kosong
    [[ -z "$name" || "$name" =~ ^[[:space:]]*# ]] && continue
    # Trim whitespace
    name=$(echo "$name" | xargs)
    port=$(echo "$port" | xargs)
    path=$(echo "$path" | xargs)
    auth_user=$(echo "${auth_user:-}" | xargs)
    auth_pass=$(echo "${auth_pass:-}" | xargs)

    # Validasi
    if [[ -z "$name" || -z "$port" || -z "$path" ]]; then
        echo -e "${RED}ERROR: Format salah pada baris: ${name}:${port}:${path}${NC}"
        echo "Format yang benar: NAMA:PORT:PATH"
        exit 1
    fi

    if ! [[ "$port" =~ ^[0-9]+$ ]]; then
        echo -e "${RED}ERROR: Port '${port}' bukan angka valid untuk project '${name}'${NC}"
        exit 1
    fi

    if [[ ! -d "${SCRIPT_DIR}/html/${path}/public" ]]; then
        echo -e "${YELLOW}WARNING: Directory html/${path}/public tidak ditemukan untuk project '${name}'. Membuat direktori...${NC}"
        mkdir -p "${SCRIPT_DIR}/html/${path}/public"
    fi

    NAMES+=("$name")
    PORTS+=("$port")
    PATHS+=("$path")
    AUTH_USERS+=("$auth_user")
    AUTH_PASSES+=("$auth_pass")
done < "$CONFIG_FILE"

if [[ ${#NAMES[@]} -eq 0 ]]; then
    echo -e "${RED}ERROR: Tidak ada project yang dikonfigurasi di projects.conf${NC}"
    exit 1
fi

# Cek duplikat port
declare -A PORT_MAP=()
for i in "${!PORTS[@]}"; do
    if [[ -n "${PORT_MAP[${PORTS[$i]}]:-}" ]]; then
        echo -e "${RED}ERROR: Port ${PORTS[$i]} digunakan oleh '${PORT_MAP[${PORTS[$i]}]}' dan '${NAMES[$i]}'${NC}"
        exit 1
    fi
    PORT_MAP[${PORTS[$i]}]="${NAMES[$i]}"
done

echo -e "${CYAN}=========================================${NC}"
echo -e "${CYAN} FrankenPHP Multi-Project Generator${NC}"
echo -e "${CYAN}=========================================${NC}"
echo ""
echo -e "${GREEN}Ditemukan ${#NAMES[@]} project:${NC}"
for i in "${!NAMES[@]}"; do
    echo -e "  ${YELLOW}→${NC} ${NAMES[$i]} (port ${PORTS[$i]}) => html/${PATHS[$i]}"
done
echo ""

# =============================================================
# Generate Caddyfile
# =============================================================
echo -e "${GREEN}Generating Caddyfile...${NC}"

cat > "$CADDYFILE" << 'CADDY_GLOBAL'
{
    frankenphp {
        num_threads 4
    }
    order php_server before file_server
    auto_https off
    admin off
}

CADDY_GLOBAL

for i in "${!NAMES[@]}"; do
    # Check if Octane is installed in composer.json
    USE_OCTANE=""
    COMPOSER_FILE="${SCRIPT_DIR}/html/${PATHS[$i]}/composer.json"
    if [ -f "$COMPOSER_FILE" ] && grep -q '"laravel/octane"' "$COMPOSER_FILE"; then
        USE_OCTANE="yes"
        echo -e "  ${GREEN}✓${NC} Octane terdeteksi pada ${NAMES[$i]}, mode worker diaktifkan."
    fi

    # Docroot: public/ for normal frameworks, project root for apps that keep
    # index.php in the repository root (e.g. CodeIgniter 3).
    HTMLDIR="${SCRIPT_DIR}/html/${PATHS[$i]}"
    DOCROOT="/srv/${NAMES[$i]}/public"
    PUBDIR="${HTMLDIR}/public"
    FRAMEWORK_ROOT=""
    if [[ ! -f "${PUBDIR}/index.php" ]]; then
        DOCROOT="/srv/${NAMES[$i]}"
        PUBDIR="${HTMLDIR}"
        FRAMEWORK_ROOT="yes"
        echo -e "  ${YELLOW}→${NC} ${NAMES[$i]} tidak punya public/index.php, docroot memakai root project."
    fi

    cat >> "$CADDYFILE" << CADDY_SITE_HEADER
# ${NAMES[$i]} -> port ${PORTS[$i]}
http://:${PORTS[$i]} {
    root * ${DOCROOT}
    encode zstd gzip br

    # Optimasi Kecepatan: Caching Static Assets
    @static {
        path *.ico *.css *.js *.gif *.webp *.avif *.jpg *.jpeg *.png *.svg *.woff *.woff2
    }
    header @static Cache-Control "public, max-age=31536000, immutable"

    header {
        X-Frame-Options "DENY"
        Content-Security-Policy "default-src 'self'; img-src 'self' data:; style-src 'self' 'unsafe-inline'; script-src 'self'; object-src 'none'; frame-ancestors 'none'"
        X-Content-Type-Options "nosniff"
        Cache-Control "no-store, no-cache, must-revalidate"
        Pragma "no-cache"
        Referrer-Policy "strict-origin-when-cross-origin"
        Permissions-Policy "geolocation=(), microphone=(), camera=()"
        -X-Powered-By
    }

CADDY_SITE_HEADER

    if [[ "$USE_OCTANE" == "yes" ]]; then
        cat >> "$CADDYFILE" << CADDY_OCTANE
    php_server {
        env OCTANE_ENABLED 1
        worker ${DOCROOT}/index.php
    }
CADDY_OCTANE
    else
        cat >> "$CADDYFILE" << CADDY_NORMAL
    php_server
CADDY_NORMAL
    fi

    cat >> "$CADDYFILE" << CADDY_SITE_MID
    file_server

CADDY_SITE_MID

    # Otorisasi Tersendiri: Basic Auth
    if [[ -n "${AUTH_USERS[$i]}" && -n "${AUTH_PASSES[$i]}" ]]; then
        echo -e "  ${YELLOW}→${NC} Generating hash for auth ${NAMES[$i]}..."
        # Generate bcrypt hash
        HASH=$(python3 -c "import crypt; print(crypt.crypt('${AUTH_PASSES[$i]}', '\$2a\$10\$' + '1234567890123456789012'))" 2>/dev/null || true)
        if [[ -z "$HASH" ]]; then
            HASH=$(podman run --rm docker.io/caddy:alpine caddy hash-password --plaintext "${AUTH_PASSES[$i]}" 2>/dev/null)
        fi
        
        cat >> "$CADDYFILE" << CADDY_AUTH
    basicauth / {
        ${AUTH_USERS[$i]} ${HASH}
    }
CADDY_AUTH
    fi

    # Isolasi project dengan open_basedir di .user.ini
    echo "open_basedir = /srv/${NAMES[$i]}/:/tmp/" > "${PUBDIR}/.user.ini"

    # Use quoted heredoc for the regex part to prevent backslash interpretation
    cat >> "$CADDYFILE" << 'CADDY_SITE_FOOTER'
    @hidden {
        path_regexp hidden ^/(\.|_.*|.*\.(env|git|log|sql|sqlite|json|yml|lock|htaccess|htpasswd|phar)$)
    }
    respond @hidden 404
CADDY_SITE_FOOTER

    # Framework code must not be web-reachable when the docroot is the repo root
    if [[ "$FRAMEWORK_ROOT" == "yes" ]]; then
        cat >> "$CADDYFILE" << 'CADDY_SITE_INTERNAL'
    @internal {
        path /application/* /system/* /user_guide/* /tests/*
    }
    respond @internal 404
CADDY_SITE_INTERNAL
    fi

    echo "}" >> "$CADDYFILE"
    echo "" >> "$CADDYFILE"
done

echo -e "  ${GREEN}✓${NC} Caddyfile berhasil di-generate"

# =============================================================
# Generate Traefik config (static + dynamic routing)
# =============================================================
TRAEFIK_DIR="${SCRIPT_DIR}/traefik"
mkdir -p "$TRAEFIK_DIR"

# Static config is written once; edit it by hand if you need TLS/ACME.
if [[ ! -f "${TRAEFIK_DIR}/traefik.yml" ]]; then
    cat > "${TRAEFIK_DIR}/traefik.yml" << 'TRAEFIK_STATIC'
# Traefik static configuration.
# Routing lives in dynamic.yml (file provider), so the Podman socket is
# never exposed to the proxy container.
global:
  checkNewVersion: false
  sendAnonymousUsage: false

log:
  level: INFO

accessLog: {}

api:
  dashboard: true
  # Dashboard is only reachable through the traefik.localhost router.
  insecure: false

entryPoints:
  web:
    address: ":80"
    http:
      # PHP backends read X_Auth_User as X-Auth-User: drop header aliases that
      # could spoof identity/authorization headers.
      aliasHeadersStrategy: delete
      redirections:
        entryPoint:
          to: websecure
          scheme: https
  websecure:
    address: ":443"
    http:
      aliasHeadersStrategy: delete

providers:
  file:
    filename: /etc/traefik/dynamic.yml
    watch: true
TRAEFIK_STATIC
    echo -e "  ${GREEN}✓${NC} traefik/traefik.yml dibuat (static config)"
fi

echo -e "${GREEN}Generating traefik/dynamic.yml...${NC}"
TLS_CERT="${TRAEFIK_DIR}/certs/server.crt"
TLS_KEY="${TRAEFIK_DIR}/certs/server.key"
{
    echo "# Generated by generate.sh from projects.conf - do not edit manually."
    echo "# Every <project>.localhost proxies to its Caddy site inside frankenphp."
    echo "http:"
    echo "  routers:"
    echo "    dashboard:"
    echo '      rule: Host(`traefik.localhost`)'
    echo "      entryPoints:"
    echo "        - websecure"
    if [[ -n "${DASHBOARD_AUTH}" ]]; then
        echo "      middlewares:"
        echo "        - dashboard-auth"
    else
        echo -e "  ${YELLOW}WARNING: DASHBOARD_AUTH kosong - dashboard tanpa autentikasi!${NC}" >&2
    fi
    echo "      service: api@internal"
    echo "      tls: {}"
    for i in "${!NAMES[@]}"; do
        echo ""
        echo "    ${NAMES[$i]}:"
        printf '      rule: Host(`%s.localhost`)\n' "${NAMES[$i]}"
        echo "      entryPoints:"
        echo "        - websecure"
        echo "      service: ${NAMES[$i]}"
        echo "      tls: {}"
    done
    echo ""
    echo "  services:"
    for i in "${!NAMES[@]}"; do
        echo ""
        echo "    ${NAMES[$i]}:"
        echo "      loadBalancer:"
        echo "        servers:"
        printf '          - url: "http://frankenphp:%s"\n' "${PORTS[$i]}"
    done
    if [[ -n "${DASHBOARD_AUTH}" ]]; then
        echo ""
        echo "  middlewares:"
        echo "    dashboard-auth:"
        echo "      basicAuth:"
        echo "        users:"
        printf '          - "%s"\n' "${DASHBOARD_AUTH}"
    fi
    if [[ -f "${TLS_CERT}" && -f "${TLS_KEY}" ]]; then
        echo ""
        echo "tls:"
        echo "  stores:"
        echo "    default:"
        echo "      defaultCertificate:"
        echo "        certFile: /etc/traefik/certs/server.crt"
        echo "        keyFile: /etc/traefik/certs/server.key"
    else
        echo -e "  ${YELLOW}WARNING: ${TLS_CERT} belum ada - jalankan ./generate-certs.sh (Traefik akan pakai cert internal sementara).${NC}" >&2
    fi
} > "${TRAEFIK_DIR}/dynamic.yml"
echo -e "  ${GREEN}✓${NC} traefik/dynamic.yml berhasil di-generate"

# =============================================================
# Generate podman-compose.yml
# =============================================================
echo -e "${GREEN}Generating podman-compose.yml...${NC}"

# The app does not publish host ports anymore: Traefik is the only entrypoint.
# Internal Caddy listeners per project: ${PORTS[*]}

# Build volumes section
VOLUMES_SECTION=""
for i in "${!NAMES[@]}"; do
    VOLUMES_SECTION+="      - ./html/${PATHS[$i]}:/srv/${NAMES[$i]}:rw,z\n"
done
# Add trailing newline for clean separation
VOLUMES_SECTION+=""

# Build SERVER_NAME
SERVER_NAMES=""
for i in "${!NAMES[@]}"; do
    if [[ -n "$SERVER_NAMES" ]]; then
        SERVER_NAMES+=", "
    fi
    SERVER_NAMES+="http://:${PORTS[$i]}"
done

cat > "$COMPOSEFILE" << COMPOSE_EOF
services:
  app:
    container_name: frankenphp
    image: docker.io/1510520140/franken-php8.2
    # No host ports: only Traefik (service below) is exposed on :80.
    volumes:
      # Project directories (auto-generated)
$(echo -e "$VOLUMES_SECTION")
      # Config files
      - ./.docker/php/php.ini:/usr/local/etc/php/php.ini:ro
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      # Caddy persistent data
      - caddy_data:/data
      - caddy_config:/config
    restart: unless-stopped
    security_opt:
      - no-new-privileges:true
    cap_drop:
      - ALL
    cap_add:
      - CHOWN
      - SETUID
      - SETGID
      - NET_BIND_SERVICE
    networks:
      - backend
      - redis
      - database

    environment:
      SERVER_NAME: "${SERVER_NAMES}"

    depends_on:
      - redis

    deploy:
      resources:
        limits:
          memory: 1g
          cpus: "0.5"

  traefik:
    container_name: traefik-frankenphp
    image: docker.io/library/traefik:v3
    command:
      - --configFile=/etc/traefik/traefik.yml
    ports:
      # Rootless Podman cannot bind <1024 unless
      # net.ipv4.ip_unprivileged_port_start <= 80.
      # Set TRAEFIK_HTTP_PORT=8088 in .env as a temporary fallback.
      - "\${TRAEFIK_HTTP_PORT:-80}:80"     # redirects to HTTPS
      - "\${TRAEFIK_HTTPS_PORT:-443}:443"  # TLS entrypoint
    volumes:
      - ./traefik/traefik.yml:/etc/traefik/traefik.yml:ro,z
      - ./traefik/dynamic.yml:/etc/traefik/dynamic.yml:ro,z
      - ./traefik/certs:/etc/traefik/certs:ro,z
    restart: unless-stopped
    security_opt:
      - no-new-privileges:true
    cap_drop:
      - ALL
    cap_add:
      - NET_BIND_SERVICE
    networks:
      - backend
    deploy:
      resources:
        limits:
          memory: 256m
          cpus: "0.25"

  mysql:
    container_name: mysql-frankenphp
    image: docker.io/library/mysql:8.0.36
    command:
      - --sort_buffer_size=67108864
    environment:
      MYSQL_ROOT_PASSWORD: "\${MYSQL_ROOT_PASSWORD:?set MYSQL_ROOT_PASSWORD in .env}"
      MYSQL_USER: "\${MYSQL_USER:-user}"
      MYSQL_PASSWORD: "\${MYSQL_PASSWORD:?set MYSQL_PASSWORD in .env}"
    # Bind to loopback only; the app reaches MySQL over the database network
    ports:
      - "127.0.0.1:3306:3306"
    volumes:
      - mysql_data:/var/lib/mysql
    restart: unless-stopped
    security_opt:
      - no-new-privileges:true
    networks:
      - database
    deploy:
      resources:
        limits:
          memory: 1g
          cpus: "0.5"

  redis:
    container_name: redis-frankenphp
    image: docker.io/library/redis:latest
    command: >
      redis-server
      --appendonly yes
      --replica-read-only no
      --requirepass \${REDIS_PASSWORD:?set REDIS_PASSWORD in .env}
    # Do not expose internal redis port to host in production
    # ports:
    #   - "127.0.0.1:6377:6379"
    volumes:
      - redis_data:/data
    restart: unless-stopped
    security_opt:
      - no-new-privileges:true
    networks:
      - redis
    deploy:
      resources:
        limits:
          memory: 512m
          cpus: "0.25"

  phpmyadmin:
    container_name: phpmyadmin-frankenphp
    image: docker.io/library/phpmyadmin:latest
    restart: unless-stopped
    security_opt:
      - no-new-privileges:true
    # Exposing phpmyadmin in production can be dangerous, it's mapped to localhost only
    ports:
      - "127.0.0.1:8080:80"
    environment:
      PMA_HOST: mysql
      # No PMA_USER/PMA_PASSWORD on purpose: log in manually instead of
      # auto-login as MySQL root.
      UPLOAD_LIMIT: 500M
    depends_on:
      - mysql
    networks:
      - database

networks:
  backend:
    driver: bridge
  redis:
    driver: bridge
  database:
    driver: bridge

volumes:
  mysql_data:
  redis_data:
  caddy_data:
  caddy_config:
COMPOSE_EOF

cp "$COMPOSEFILE" "$DOCKERCOMPOSEFILE"

echo -e "  ${GREEN}✓${NC} podman-compose.yml berhasil di-generate"
echo -e "  ${GREEN}✓${NC} docker-compose.yml berhasil di-generate"

# =============================================================
# Summary
# =============================================================
echo ""
echo -e "${CYAN}=========================================${NC}"
echo -e "${CYAN} Selesai! Akses project:${NC}"
echo -e "${CYAN}=========================================${NC}"
for i in "${!NAMES[@]}"; do
    echo -e "  ${YELLOW}→${NC} ${NAMES[$i]}: ${GREEN}http://${NAMES[$i]}.localhost${NC}"
done
echo -e "  ${YELLOW}→${NC} Traefik dashboard: ${GREEN}http://traefik.localhost/dashboard/${NC}"
echo -e "  ${YELLOW}→${NC} phpMyAdmin: ${GREEN}http://localhost:8080${NC}"
echo ""
echo -e "${YELLOW}Jalankan salah satu perintah berikut:${NC}"
echo "  podman-compose -f podman-compose.yml up -d --force-recreate"
echo "  docker compose up -d --force-recreate"
echo ""
echo -e "${YELLOW}Catatan:${NC} host *.localhost sudah di-resolve otomatis oleh browser."
echo "Untuk server/akses dari mesin lain, tambahkan entri di /etc/hosts."
echo ""
