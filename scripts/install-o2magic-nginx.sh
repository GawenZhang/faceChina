#!/bin/bash
# Read certificates from /home/ubuntu/ssl, install the site config, reload Nginx.
# Run on the server: sudo bash scripts/install-o2magic-nginx.sh [config-path]
set -euo pipefail

CONF_SRC="${1:-}"
SSL_SRC="/home/ubuntu/ssl"
SSL_DST="/etc/nginx/ssl"
DOMAIN="macy-pan.online"

if [[ "$(id -u)" -ne 0 ]]; then
  echo "请用 sudo 执行。" >&2
  exit 1
fi
if [[ -z "$CONF_SRC" || ! -f "$CONF_SRC" ]]; then
  echo "找不到 Nginx 配置: ${CONF_SRC:-<空>}" >&2
  exit 1
fi
if [[ ! -d "$SSL_SRC" ]]; then
  echo "找不到证书目录: $SSL_SRC" >&2
  exit 1
fi

if ! command -v nginx >/dev/null 2>&1; then
  apt-get update
  apt-get install -y nginx
fi
if ! command -v openssl >/dev/null 2>&1; then
  apt-get update
  apt-get install -y openssl
fi
if ! command -v unzip >/dev/null 2>&1; then
  apt-get update
  apt-get install -y unzip
fi

SCAN="$(mktemp -d /tmp/o2magic-ssl.XXXXXX)"
cleanup() { rm -rf "$SCAN"; }
trap cleanup EXIT

shopt -s nullglob
for archive in "$SSL_SRC"/*.zip "$SSL_SRC"/*/*.zip; do
  [[ -f "$archive" ]] || continue
  unzip -qo "$archive" -d "$SCAN/zip"
done
shopt -u nullglob

is_key() {
  openssl pkey -in "$1" -noout >/dev/null 2>&1 && return 0
  openssl pkey -inform DER -in "$1" -noout >/dev/null 2>&1
}
is_cert() {
  if is_key "$1"; then
    return 1
  fi
  openssl x509 -in "$1" -noout >/dev/null 2>&1 && return 0
  openssl x509 -inform DER -in "$1" -noout >/dev/null 2>&1
}
pem_cert() {
  if openssl x509 -in "$1" -outform PEM >/dev/null 2>&1; then
    openssl x509 -in "$1" -outform PEM
    return
  fi
  openssl x509 -inform DER -in "$1" -outform PEM
}
pubkey_hash() {
  local kind="$1" file="$2"
  if [[ "$kind" == cert ]]; then
    openssl x509 -in "$file" -noout -pubkey 2>/dev/null || openssl x509 -inform DER -in "$file" -noout -pubkey
  else
    openssl pkey -in "$file" -pubout 2>/dev/null || openssl pkey -inform DER -in "$file" -pubout
  fi | openssl md5
}

mapfile -d '' FILES < <(find "$SSL_SRC" "$SCAN" -type f -print0 2>/dev/null || true)
CERTS=()
KEYS=()
for file in "${FILES[@]}"; do
  [[ -n "$file" && -f "$file" ]] || continue
  if is_key "$file"; then
    KEYS+=("$file")
    chmod 600 "$file" 2>/dev/null || true
  elif is_cert "$file"; then
    CERTS+=("$file")
  fi
done

if [[ ${#CERTS[@]} -eq 0 || ${#KEYS[@]} -eq 0 ]]; then
  echo "在 $SSL_SRC 里没有找到成对的证书和私钥。当前文件：" >&2
  find "$SSL_SRC" -type f -printf '  %p\n' >&2
  exit 1
fi

LEAF=""
for file in "${CERTS[@]}"; do
  subject="$(openssl x509 -in "$file" -noout -subject 2>/dev/null || openssl x509 -inform DER -in "$file" -noout -subject 2>/dev/null || true)"
  names="$(openssl x509 -in "$file" -noout -ext subjectAltName 2>/dev/null || true)"
  if [[ "$subject$names" == *"$DOMAIN"* ]]; then
    LEAF="$file"
    break
  fi
done
LEAF="${LEAF:-${CERTS[0]}}"

mkdir -p "$SSL_DST"
CRT="$SSL_DST/$DOMAIN.crt"
pem_cert "$LEAF" > "$CRT"
if [[ "$(grep -c "BEGIN CERTIFICATE" "$LEAF" 2>/dev/null || true)" -ge 2 ]]; then
  awk 'BEGIN{n=0} /BEGIN CERTIFICATE/{n++} n>1 {print}' "$LEAF" >> "$CRT"
fi
seen="$(openssl x509 -in "$CRT" -noout -fingerprint -sha256)"
for file in "${CERTS[@]}"; do
  [[ "$file" == "$LEAF" ]] && continue
  fp="$(openssl x509 -in "$file" -noout -fingerprint -sha256 2>/dev/null || openssl x509 -inform DER -in "$file" -noout -fingerprint -sha256 || true)"
  [[ -n "$fp" && "$seen" == *"$fp"* ]] && continue
  if [[ "$(grep -c "BEGIN CERTIFICATE" "$file" 2>/dev/null || true)" -ge 2 ]]; then
    awk 'BEGIN{n=0} /BEGIN CERTIFICATE/{n++} n>1 {print}' "$file" >> "$CRT"
  else
    pem_cert "$file" >> "$CRT"
  fi
  seen="$seen ${fp:-}"
done
chmod 644 "$CRT"

CERT_HASH="$(pubkey_hash cert "$CRT")"
MATCHED=""
for file in "${KEYS[@]}"; do
  if [[ "$(pubkey_hash key "$file")" == "$CERT_HASH" ]]; then
    MATCHED="$file"
    break
  fi
done
if [[ -z "$MATCHED" ]]; then
  echo "私钥和证书不匹配。" >&2
  exit 1
fi
install -m 600 "$MATCHED" "$SSL_DST/$DOMAIN.key"
echo "证书: $(basename "$LEAF")"
echo "私钥: $(basename "$MATCHED")"

if [[ -d /etc/nginx/sites-available && -d /etc/nginx/sites-enabled ]]; then
  install -m 644 "$CONF_SRC" /etc/nginx/sites-available/$DOMAIN.conf
  ln -sfn /etc/nginx/sites-available/$DOMAIN.conf /etc/nginx/sites-enabled/$DOMAIN.conf
else
  mkdir -p /etc/nginx/conf.d
  install -m 644 "$CONF_SRC" /etc/nginx/conf.d/$DOMAIN.conf
fi

if command -v ufw >/dev/null 2>&1 && ufw status | grep -q "Status: active"; then
  ufw allow 80/tcp
  ufw allow 443/tcp
fi

nginx -t
systemctl enable nginx
systemctl reload nginx || systemctl restart nginx
echo "Nginx 已启用 HTTPS: https://$DOMAIN/"
