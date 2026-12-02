#!/usr/bin/env bash

set -euo pipefail

if [ $# -ne 1 ]; then
    echo "Usage: $0 https://example.com"
    exit 1
fi

URL="${1%/}"
DOMAIN=$(echo "$URL" | awk -F/ '{print $3}' | cut -d: -f1)

GREEN="\033[32m"
YELLOW="\033[33m"
RED="\033[31m"
BLUE="\033[34m"
RESET="\033[0m"

pass() {
    echo -e "${GREEN}[PASS]${RESET} $1"
}

warn() {
    echo -e "${YELLOW}[WARN]${RESET} $1"
}

fail() {
    echo -e "${RED}[FAIL]${RESET} $1"
}

section() {
    echo
    echo -e "${BLUE}=============================="
    echo "$1"
    echo -e "==============================${RESET}"
}

HEADERS=$(curl -ksI "$URL")

echo
echo "Target : $URL"

section "Security Headers"

check_header() {
    local header="$1"

    if echo "$HEADERS" | grep -qi "^$header:"; then
        pass "$header ditemukan"
    else
        fail "$header tidak ditemukan"
    fi
}

check_header "Strict-Transport-Security"
check_header "Content-Security-Policy"
check_header "X-Frame-Options"
check_header "X-Content-Type-Options"
check_header "Referrer-Policy"
check_header "Permissions-Policy"

echo

if echo "$HEADERS" | grep -qi "^Server:"; then
    warn "Server Header diekspos"
else
    pass "Server Header disembunyikan"
fi

if echo "$HEADERS" | grep -qi "^X-Powered-By:"; then
    fail "X-Powered-By masih diekspos"
else
    pass "X-Powered-By disembunyikan"
fi

section "HTTPS"

if echo | openssl s_client \
    -servername "$DOMAIN" \
    -connect "$DOMAIN:443" >/dev/null 2>&1
then
    pass "HTTPS dapat digunakan"
else
    fail "HTTPS gagal"
fi

section "robots.txt"

STATUS=$(curl -ks -o /dev/null -w "%{http_code}" "$URL/robots.txt")

if [ "$STATUS" = "200" ]; then
    pass "robots.txt tersedia"
else
    warn "robots.txt tidak tersedia"
fi

section "security.txt"

STATUS=$(curl -ks -o /dev/null -w "%{http_code}" "$URL/.well-known/security.txt")

if [ "$STATUS" = "200" ]; then
    pass "security.txt tersedia"
else
    warn "security.txt tidak tersedia"
fi

section "HTTP OPTIONS"

ALLOW=$(curl -ks -X OPTIONS -I "$URL" | grep -i Allow || true)

if echo "$ALLOW" | grep -Eiq 'PUT|DELETE|TRACE'; then
    fail "Method sensitif diizinkan"
else
    pass "Tidak ada method sensitif"
fi

section "HTTP Status"

CODE=$(curl -ks -o /dev/null -w "%{http_code}" "$URL")

if [[ "$CODE" =~ ^2 ]]; then
    pass "Website merespon HTTP $CODE"
else
    warn "HTTP Status $CODE"
fi

section "TLS"

echo | openssl s_client \
-servername "$DOMAIN" \
-connect "$DOMAIN:443" 2>/dev/null \
| openssl x509 -noout \
-subject \
-issuer \
-dates

echo
echo "Selesai."
