#!/bin/bash
# ═══════════════════════════════════════════════════════════
# MTunnel License Server - Auto Install
# Chạy: sudo bash install.sh
# hoặc: bash <(curl -s https://raw.githubusercontent.com/USER/REPO/main/install.sh)
# ═══════════════════════════════════════════════════════════

set -e

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

log()   { echo -e "${GREEN}[✅]${NC} $1"; }
warn()  { echo -e "${YELLOW}[⚠️]${NC} $1"; }
error() { echo -e "${RED}[❌]${NC} $1"; exit 1; }
info()  { echo -e "${CYAN}[ℹ️]${NC} $1"; }

INSTALL_DIR="/opt/mtunnel"
TOKEN_FILE="$INSTALL_DIR/.token"
CONFIG_FILE="$INSTALL_DIR/.config"

[ "$EUID" -ne 0 ] && error "Vui long chay voi sudo: sudo bash install.sh"

clear
echo ""
echo -e "${BOLD}═══════════════════════════════════════════${NC}"
echo -e "${BOLD}   MTunnel License Server - Auto Install   ${NC}"
echo -e "${BOLD}═══════════════════════════════════════════${NC}"
echo ""

# ── 0. Preflight: nhan dien kien truc CPU + distro/version ──
# Muc dich: (1) log lai de de doi chieu khi debug giua nhieu VPS khac nhau,
# (2) chuan bi dung build-toolchain cho kien truc it pho bien (ARM) truoc
# khi pip phai tu build cac goi Python co phan native (Rust/C).
ARCH=$(uname -m)
if [ -f /etc/os-release ]; then
    . /etc/os-release
    OS_NAME="${NAME:-unknown}"
    OS_VERSION="${VERSION_ID:-unknown}"
else
    OS_NAME="unknown"
    OS_VERSION="unknown"
fi
PY3_VERSION=$(python3 --version 2>/dev/null | awk '{print $2}' || echo "khong-tim-thay")

info "Kien truc CPU     : $ARCH"
info "He dieu hanh       : $OS_NAME $OS_VERSION"
info "Python3 mac dinh    : $PY3_VERSION"

case "$ARCH" in
    x86_64|amd64)
        ARCH_FAMILY="x86_64"
        ;;
    aarch64|arm64)
        ARCH_FAMILY="arm64"
        ;;
    armv7l|armhf)
        ARCH_FAMILY="arm32"
        warn "Kien truc ARM 32-bit ($ARCH) — PyPI thuong KHONG co wheel dung san"
        warn "cho cryptography/pyOpenSSL tren kien truc nay, pip se phai tu bien dich"
        warn "tu source (can Rust + C toolchain, co the mat vai phut va can >=512MB RAM)."
        ;;
    *)
        ARCH_FAMILY="unknown"
        warn "Kien truc CPU '$ARCH' chua duoc test truoc — script se van chay tiep"
        warn "nhung neu buoc cai dependencies loi, day co the la nguyen nhan."
        ;;
esac

# cryptography (dependency cua certbot) dung Rust cho phan loi tu ban 3.4+.
# Tren x86_64, PyPI hau nhu luon co san wheel (.whl) dung san -> cai tuc thi,
# khong can Rust/C toolchain. Tren ARM (dac biet arm64 kernel/glibc it pho
# bien, hoac arm32), co the KHONG co wheel dung san cho dung phien ban Python
# dang chay -> pip roi vao "building wheel from source", luc do neu VPS
# thieu Rust compiler/libssl-dev/libffi-dev se fail voi loi kho hieu ("can't
# find Rust compiler", "Failed building wheel for cryptography"...). Cai san
# build-toolchain o day de neu co roi vao truong hop phai build tu source,
# no van chay duoc thay vi fail giua chung.
if [ "$ARCH_FAMILY" != "x86_64" ]; then
    log "Kien truc khong phai x86_64 — cai san build-toolchain (Rust + C headers)"
    log "de phong truong hop pip phai tu bien dich cryptography/pyOpenSSL tu source..."
    apt update -qq
    apt install -y build-essential libssl-dev libffi-dev python3-dev pkg-config > /dev/null 2>&1
    if ! command -v cargo > /dev/null 2>&1; then
        apt install -y cargo > /dev/null 2>&1 || true
    fi
    if command -v cargo > /dev/null 2>&1; then
        log "Build-toolchain (gcc, Rust/cargo, libssl-dev, libffi-dev) da san sang"
    else
        warn "Khong cai duoc Rust/cargo qua apt. Neu buoc cai certbot ben duoi that"
        warn "bai voi loi lien quan 'cryptography'/'Rust', can cai Rust thu cong:"
        warn "  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh"
    fi
fi

echo ""

# ── Nhập thông tin cài đặt ──────────────────────────────────
echo -e "${YELLOW}${BOLD}Luu y quan trong ve domain:${NC}"
echo -e "${YELLOW}Neu VPS nay dang dung chung lam may chu VPN (Psiphon/V2Ray...)${NC}"
echo -e "${YELLOW}va domain VPN chinh dang bat Cloudflare Proxy (may cam) de an IP,${NC}"
echo -e "${YELLOW}HAY DUNG 1 SUBDOMAIN RIENG cho license server nay (vd: lic5.domain.com)${NC}"
echo -e "${YELLOW}va dat subdomain do DNS only (may xam) tren Cloudflare — neu khong,${NC}"
echo -e "${YELLOW}TLS pin se khong on dinh (xem chi tiet o cuoi script).${NC}"
echo ""
printf "${CYAN}Nhap domain${NC} [vd: lic5.example.com]: "
read DOMAIN
printf "${CYAN}Nhap package name${NC} [vd: com.example.app]: "
read PACKAGE

[ -z "$DOMAIN"  ] && error "Domain khong duoc de trong"
[ -z "$PACKAGE" ] && error "Package name khong duoc de trong"

# Tu dong kiem tra domain co ve dang Proxied qua Cloudflare khong, bang
# cach so sanh IP DNS tra ve voi IP that cua VPS nay. Day chi la goi y
# (khong chinh xac 100% do co the co NAT/nhieu IP...), khong chan cai dat.
echo ""
info "Kiem tra DNS cua $DOMAIN..."
RESOLVED_IP=$(dig +short "$DOMAIN" 2>/dev/null | tail -1)
MY_IP=$(curl -s -4 https://ifconfig.me 2>/dev/null || curl -s -4 https://icanhazip.com 2>/dev/null)
if [ -n "$RESOLVED_IP" ] && [ -n "$MY_IP" ]; then
    if [ "$RESOLVED_IP" != "$MY_IP" ]; then
        warn "Domain $DOMAIN dang tro toi IP $RESOLVED_IP, KHAC voi IP that cua VPS nay ($MY_IP)."
        warn "Day la dau hieu domain dang BAT Cloudflare Proxy (may cam) — TLS pin"
        warn "se KHONG on dinh (xem huong dan 'mtunnel-tlspin' sau khi cai xong)."
        printf "${YELLOW}Van tiep tuc cai dat voi domain nay?${NC} (y/N): "
        read CONTINUE_ANYWAY
        if [ "$CONTINUE_ANYWAY" != "y" ] && [ "$CONTINUE_ANYWAY" != "Y" ]; then
            error "Da huy. Tao subdomain rieng (DNS only) roi chay lai script."
        fi
    else
        log "Domain $DOMAIN tro dung IP VPS nay ($MY_IP) — dang DNS only, TLS pin se on dinh."
    fi
else
    warn "Khong kiem tra duoc DNS tu dong (thieu 'dig' hoac khong lay duoc IP) — bo qua buoc nay."
fi
echo ""

echo ""
info "Token se duoc thiet lap sau khi cai dat xong"
echo ""

# ── Chon phuong thuc lay chung chi SSL ──────────────────────
echo -e "${CYAN}${BOLD}--- Chung chi SSL ---${NC}"
echo "  1) Let's Encrypt tu dong qua Cloudflare DNS-01 (certbot, can Cloudflare API Token)"
echo "  2) Tu dan chung chi co san (vd: Cloudflare Origin CA certificate)"
echo ""
printf "${CYAN}Chon${NC} (1/2) [1]: "
read SSL_METHOD
SSL_METHOD=${SSL_METHOD:-1}
[ "$SSL_METHOD" != "1" ] && [ "$SSL_METHOD" != "2" ] && error "Lua chon khong hop le"
echo ""

EMAIL=""
CF_TOKEN=""
CERT_PEM=""
KEY_PEM=""

if [ "$SSL_METHOD" = "1" ]; then
    printf "${CYAN}Nhap email${NC} [cho SSL cert]: "
    read EMAIL
    [ -z "$EMAIL" ] && error "Email khong duoc de trong"
    echo ""

    # DNS-01 challenge duoc dung thay vi HTTP-01 vi khong can port 80,
    # tranh xung dot voi cac service khac (vd psiphond) da chiem port 80/443.
    echo -e "${CYAN}${BOLD}--- Cloudflare API Token (de xin SSL, khong can port 80) ---${NC}"
    echo -e "${YELLOW}Tao tai: https://dash.cloudflare.com/profile/api-tokens${NC}"
    echo -e "${YELLOW}Dung template 'Edit zone DNS', gioi han vao đúng zone cua domain ban dung${NC}"
    echo ""
    printf "${CYAN}Cloudflare API Token${NC} (an khi go): "
    read -s CF_TOKEN
    echo ""
    [ -z "$CF_TOKEN" ] && error "Can Cloudflare API Token de xin SSL qua DNS-01 (khong the dung port 80/443)"

    # Chan som token dang "cfat_..." (Account API Token — tao o muc
    # "Manage Account > Account API Tokens"). Loai token nay CHUA tuong
    # thich voi thu vien cloudflare-python ma certbot-dns-cloudflare dung,
    # se luon bao "Authentication error 10000" du quyen/zone cau hinh dung.
    # Certbot can "User API Token" tao o "My Profile > API Tokens".
    case "$CF_TOKEN" in
        cfat_*)
            error "Token nay la 'Account API Token' (tien to cfat_) — KHONG tuong thich voi certbot.
Vao https://dash.cloudflare.com/profile/api-tokens (muc 'Ma thong bao API nguoi dung',
KHONG phai 'Manage Account > Account API Tokens') de tao User API Token voi quyen
Zone:DNS:Edit + Zone:Zone:Read, gioi han vao dung zone cua domain, roi chay lai script."
            ;;
    esac
    echo ""
else
    echo -e "${CYAN}${BOLD}--- Chung chi SSL co san (vd: Cloudflare Origin CA) ---${NC}"
    echo -e "${YELLOW}Tao tai: Cloudflare dashboard > SSL/TLS > Origin Server > Create Certificate${NC}"
    echo -e "${YELLOW}Luu y: Origin CA cert CHI duoc Cloudflare edge tin cay, khong duoc trinh${NC}"
    echo -e "${YELLOW}duyet/OS tin cay mac dinh. App Android ket noi thang toi VPS se can tu${NC}"
    echo -e "${YELLOW}pin chung chi nay (hoac root CA cua no) trong network_security_config.${NC}"
    echo ""

    read_pem_until_blank_line() {
        # Doc nhieu dong, tu dung lai khi gap MOT DONG TRONG (bam Enter
        # them 1 lan sau khi dan). Bo qua dong trong o DAU (phong khi
        # nguoi dung lo bam Enter truoc khi dan). Cach nay khong phu
        # thuoc vao dinh dang PEM cu the (RSA/EC/PKCS8...) hay cach
        # terminal xu ly dong cuoi, nen chac chan hon nhieu so voi do
        # tim chuoi "-----END...-----".
        local content="" line
        while IFS= read -r line; do
            if [ -z "$line" ]; then
                [ -n "$content" ] && break
                continue
            fi
            content+="$line"$'\n'
        done
        printf '%s' "$content"
    }

    echo -e "${CYAN}Buoc 1/2 — Dan noi dung Origin Certificate (PEM):${NC}"
    echo -e "${YELLOW}Dan toan bo (ca dong BEGIN va END), roi bam Enter THEM 1 LAN NUA${NC}"
    echo -e "${YELLOW}(de lai 1 dong trong) — script se tu nhan biet va chuyen tiep.${NC}"
    echo ""
    CERT_PEM=$(read_pem_until_blank_line)
    [ -z "$CERT_PEM" ] && error "Chua nhan duoc noi dung Certificate nao — chay lai script va dan lai"
    echo -e "${GREEN}Da nhan Certificate (${NC}$(echo "$CERT_PEM" | wc -l)${GREEN} dong).${NC}"
    echo ""

    echo -e "${CYAN}Buoc 2/2 — Dan noi dung Private Key (PEM):${NC}"
    echo -e "${YELLOW}Dan toan bo (ca dong BEGIN va END), roi bam Enter THEM 1 LAN NUA${NC}"
    echo -e "${YELLOW}(de lai 1 dong trong) — script se tu nhan biet va chuyen tiep.${NC}"
    echo ""
    KEY_PEM=$(read_pem_until_blank_line)
    [ -z "$KEY_PEM" ] && error "Chua nhan duoc noi dung Private Key nao — chay lai script va dan lai"
    echo -e "${GREEN}Da nhan Private Key (${NC}$(echo "$KEY_PEM" | wc -l)${GREEN} dong).${NC}"
    echo ""

    echo "$CERT_PEM" | grep -q "BEGIN CERTIFICATE" || error "Noi dung Certificate khong hop le (thieu dong BEGIN CERTIFICATE) — chay lai script va dan lai"
    echo "$KEY_PEM" | grep -qE "BEGIN (RSA |EC )?PRIVATE KEY" || error "Noi dung Private Key khong hop le (thieu dong BEGIN ... PRIVATE KEY) — chay lai script va dan lai"
fi

# ── Nhập cấu hình GitHub cho /api/config (tùy chọn) ─────────
echo -e "${CYAN}${BOLD}--- Dong bo file config tu GitHub (tuy chon) ---${NC}"
echo -e "${YELLOW}Dung cho endpoint /api/config. Bo trong neu chua dung, co the thiet lap sau${NC}"
echo -e "${YELLOW}bang cach tao thu cong 2 file .github_repo va .github_token trong $INSTALL_DIR${NC}"
echo ""
printf "${CYAN}GitHub owner${NC} [vd: caothemanh]: "
read GH_OWNER
printf "${CYAN}GitHub repo${NC} [vd: mtunnel-config]: "
read GH_REPO
printf "${CYAN}Branch${NC} [main]: "
read GH_BRANCH
GH_BRANCH=${GH_BRANCH:-main}
printf "${CYAN}Duong dan file trong repo${NC} [vd: config.enc]: "
read GH_PATH
printf "${CYAN}GitHub Personal Access Token (PAT, an khi go)${NC}: "
read -s GH_TOKEN
echo ""
echo ""

# ── 1. Cài packages ─────────────────────────────────────────
log "Cai dat dependencies..."
apt update -qq
apt install -y python3-pip python3-venv nginx curl > /dev/null 2>&1
pip3 install flask gunicorn gevent cryptography flask-limiter -q
log "Dependencies da cai xong"

# Mot so VPS (container/image toi gian) khong tao san /var/log/nginx du
# da apt install nginx — nginx se bao loi "could not open error log file"
# ngay ca khi config dung 100%. Tao lai cho chac, khong anh huong gi neu
# thu muc da ton tai.
mkdir -p /var/log/nginx
touch /var/log/nginx/error.log /var/log/nginx/access.log
chown -R www-data:adm /var/log/nginx
log "Da dam bao thu muc log nginx ton tai"

# ── 1b. Cai certbot + plugin Cloudflare qua pip venv rieng ──
# KHONG dung apt (certbot / python3-certbot-dns-cloudflare) vi ban apt cua
# Ubuntu qua cu doi voi Cloudflare API Token:
#   - Ubuntu 20.04 (focal): certbot-dns-cloudflare 0.39.0 — khong biet
#     "dns_cloudflare_api_token" ton tai, chi hieu Global API Key cu
#     (dns_cloudflare_email + dns_cloudflare_api_key) -> loi
#     "Missing properties ... dns_cloudflare_email/dns_cloudflare_api_key"
#     du file .ini da dung dinh dang Token 100%.
#   - Can cloudflare python module >= 2.3.1 de Token hoat dong; pip venv
#     luon lay ban moi nhat nen tranh han loai loi nay.
# Chi can khi dung phuong thuc 1 (Let's Encrypt DNS-01); phuong thuc 2
# (tu dan chung chi) khong dung certbot nen bo qua buoc nay.
if [ "$SSL_METHOD" = "1" ]; then
    log "Cai certbot + Cloudflare plugin (pip venv, ho tro API Token)..."
    CERTBOT_VENV="/opt/certbot-venv"
    python3 -m venv "$CERTBOT_VENV"
    "$CERTBOT_VENV/bin/pip" install -q --upgrade pip

    # QUAN TRONG — cai TAT CA trong 1 lenh pip duy nhat, kem PIN CUNG version,
    # thay vi cai certbot roi pip install/force-reinstall pyOpenSSL rieng sau
    # do (cach "va" cu). Ly do:
    #   - pip luon lay ban MOI NHAT cho package khong pin. pyOpenSSL >= 24.x
    #     da xoa attribute "OpenSSL.crypto.X509Extension" ma acme/certbot
    #     (Python 3.8) van con reference luc import -> crash ngay voi
    #     "AttributeError: module 'OpenSSL.crypto' has no attribute
    #     'X509Extension'" — xay ra o MOI lan cai moi neu khong pin, khong
    #     phai loi may/VPS rieng le.
    #   - Cai roi force-reinstall sau (2 lenh pip rieng) van co the bi pip
    #     resolver ghi de lai trong nhung lan pip nang cap ve sau; gop chung
    #     1 lenh giup pip resolve dong bo ca 4 goi ngay tu dau, on dinh hon.
    #   - Version duoi da test thuc te hoat dong on tren Python 3.8:
    #     certbot 2.7.4 + certbot-dns-cloudflare 2.7.4 + cryptography 41.0.7
    #     + pyOpenSSL 23.2.0.
    if ! "$CERTBOT_VENV/bin/pip" install -q \
        "certbot==2.7.4" \
        "certbot-dns-cloudflare==2.7.4" \
        "cryptography==41.0.7" \
        "pyOpenSSL==23.2.0" > /tmp/certbot-install.log 2>&1; then
        error "Cai certbot that bai. Chi tiet: cat /tmp/certbot-install.log"
    fi
    ln -sf "$CERTBOT_VENV/bin/certbot" /usr/local/bin/certbot
    hash -r

    # Self-test ngay sau khi cai — neu certbot khong import duoc (vi du PyPI
    # sau nay đổi version mac dinh cua 1 dependency ke, hoac VPS thieu thu
    # vien he thong nao do), FAIL NGAY tai day voi thong bao ro rang, thay vi
    # de loi lo dien ra ngau nhien nhieu buoc sau luc xin cert that (certonly)
    # — luc do rat kho doan dung nguyen nhan tu thong bao loi chung chung.
    if ! CERTBOT_VERSION=$("$CERTBOT_VENV/bin/certbot" --version 2>/tmp/certbot-selftest.log); then
        error "Certbot cai xong nhung khong chay duoc (self-test that bai). Chi tiet: cat /tmp/certbot-selftest.log
Day thuong la loi xung dot version giua pyOpenSSL/cryptography/certbot trong venv $CERTBOT_VENV.
Thu xoa venv va cai lai: rm -rf $CERTBOT_VENV roi chay lai script nay."
    fi
    log "Certbot (venv, ho tro Cloudflare API Token) da cai xong va self-test OK: $CERTBOT_VERSION"
fi

# ── 2. Tạo thư mục ──────────────────────────────────────────
mkdir -p "$INSTALL_DIR"

# ── 3. Lưu config ───────────────────────────────────────────
cat > "$CONFIG_FILE" << CFGEOF
DOMAIN=$DOMAIN
PACKAGE=$PACKAGE
CFGEOF
chmod 600 "$CONFIG_FILE"
log "Config da luu"

# ── 3b. Lưu cấu hình GitHub (nếu người dùng đã nhập) ────────
if [ -n "$GH_OWNER" ] && [ -n "$GH_REPO" ] && [ -n "$GH_PATH" ] && [ -n "$GH_TOKEN" ]; then
    cat > "$INSTALL_DIR/.github_repo" << GHEOF
OWNER=$GH_OWNER
REPO=$GH_REPO
BRANCH=$GH_BRANCH
PATH=$GH_PATH
GHEOF
    chmod 600 "$INSTALL_DIR/.github_repo"

    echo "$GH_TOKEN" > "$INSTALL_DIR/.github_token"
    chmod 600 "$INSTALL_DIR/.github_token"

    log "Da luu cau hinh GitHub (owner=$GH_OWNER repo=$GH_REPO branch=$GH_BRANCH)"
else
    warn "Bo qua cau hinh GitHub — /api/config se tra loi 500 (config_unavailable)"
    warn "cho toi khi ban tao thu cong:"
    warn "  $INSTALL_DIR/.github_repo   (OWNER=... / REPO=... / BRANCH=... / PATH=...)"
    warn "  $INSTALL_DIR/.github_token  (Personal Access Token)"
fi

# ── 4. Download server.py từ GitHub ────────────────────────
log "Download server.py..."
GITHUB_RAW="https://raw.githubusercontent.com/caothemanh/mtunnel-license-server-main/main"
curl -fsSL "$GITHUB_RAW/server.py" -o "$INSTALL_DIR/server.py"
log "server.py da tai xong"

# ── 5. Tạo mtunnel-menu.sh (menu quản lý tổng hợp) ──────────
# Gõ "mtunnel-token" se mo menu nay (khong hoi thang token moi nhu truoc) —
# gom tat ca lenh quan ly (doi token, xem pubkey, TLS pin, health, log,
# restart, signing key export/import) vao 1 cho duy nhat, de nho hon.
log "Tao script quan ly tong hop..."
curl -fsSL "$GITHUB_RAW/mtunnel-menu.sh" -o "$INSTALL_DIR/mtunnel-menu.sh"

chmod +x "$INSTALL_DIR/mtunnel-menu.sh"
ln -sf "$INSTALL_DIR/mtunnel-menu.sh" /usr/local/bin/mtunnel-token
log "Menu quan ly tong hop da tao — go 'mtunnel-token' de mo (doi token/pubkey/TLS pin/health/log/restart/signing-key/signing-hash/attestation-whitelist)"

# ── 6. Systemd service ──────────────────────────────────────
log "Tao systemd service..."
cat > /etc/systemd/system/mtunnel-license.service << SVCEOF
[Unit]
Description=MTunnel License Server
After=network.target

[Service]
User=www-data
WorkingDirectory=$INSTALL_DIR
ExecStart=/usr/local/bin/gunicorn -w 1 -k gevent --worker-connections 100 -b 127.0.0.1:5000 server:app
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
SVCEOF

chown -R www-data:www-data "$INSTALL_DIR"
systemctl daemon-reload
systemctl enable mtunnel-license
systemctl start mtunnel-license
log "Service da khoi dong"

# ── 6b. Tạo script hiển thị Server Public Key (Ed25519) ─────
# LUU Y: script nay CHI in ra key dung de verify CHU KY /api/config
# (Ed25519, tach biet hoan toan voi chung chi TLS). KHONG dung gia tri
# nay lam TLS pin — xem muc "TLS_PINNED_PUBKEY_SHA256" duoc in rieng
# o buoc 8d ben duoi, do 2 loai key nay khac nhau hoan toan va tron
# ten voi nhau la nguyen nhan gay loi config khong tai duoc ve truoc day.
cat > "$INSTALL_DIR/print_pubkey.py" << 'PYEOF'
#!/usr/bin/env python3
import base64, sys

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from cryptography.hazmat.primitives import serialization

SIGNING_KEY_FILE = "/opt/mtunnel/.signing_key"

try:
    with open(SIGNING_KEY_FILE, "rb") as f:
        raw = f.read()
except FileNotFoundError:
    print("ERROR: chua tim thay signing key, service co the chua khoi dong xong", file=sys.stderr)
    sys.exit(1)

key = Ed25519PrivateKey.from_private_bytes(raw)
pub_raw = key.public_key().public_bytes(
    encoding=serialization.Encoding.Raw,
    format=serialization.PublicFormat.Raw
)

# Chi 1 gia tri duy nhat - dung de verify CHU KY config, KHONG lien quan TLS
print(f"SERVER_PUBLIC_KEY_B64={base64.b64encode(pub_raw).decode()}")
print("(Gia tri nay dung cho SERVER_PUBLIC_KEYS_B64[] ben Android, de verify chu ky /api/config.")
print(" KHONG dung cho TLS pin — chay 'mtunnel-tlspin' de lay TLS pin rieng.)")
PYEOF
chmod +x "$INSTALL_DIR/print_pubkey.py"
ln -sf "$INSTALL_DIR/print_pubkey.py" /usr/local/bin/mtunnel-pubkey
log "Script hien thi signing pubkey da tao — lenh: mtunnel-pubkey"

# ── 6c. Doi signing key duoc tao (server tao luc khoi dong) ─
log "Doi service tao signing key..."
for i in $(seq 1 10); do
    [ -f "$INSTALL_DIR/.signing_key" ] && break
    sleep 1
done

if [ -f "$INSTALL_DIR/.signing_key" ]; then
    PUBKEY_OUT=$(python3 "$INSTALL_DIR/print_pubkey.py" 2>/dev/null || true)
    SERVER_PUBLIC_KEY_B64=$(echo "$PUBKEY_OUT" | grep '^SERVER_PUBLIC_KEY_B64=' | cut -d= -f2-)
else
    warn "Khong thay signing key sau 10s — kiem tra: journalctl -u mtunnel-license -e"
    SERVER_PUBLIC_KEY_B64="(chua co - chay 'mtunnel-pubkey' sau)"
fi

# ── 6d. Hoi rieng ve Cloudflare Proxy — anh huong TRUC TIEP toi TLS
#        pin (khac hoan toan voi signing key o tren). Neu domain bat
#        Proxy (orange cloud), client se bat tay TLS voi CHUNG CHI CUA
#        CLOUDFLARE (vd Google Trust Services), khong phai chung chi
#        cua VPS nay — nen KHONG THE tinh pin cuc bo tren may nay duoc,
#        phai lay tu ben ngoai sau khi cai xong.
CF_PROXIED="n"
if [ "$SSL_METHOD" = "1" ]; then
    echo ""
    echo -e "${CYAN}${BOLD}--- Cloudflare Proxy status cho domain nay ---${NC}"
    echo -e "${YELLOW}Vao Cloudflare Dashboard > DNS, xem dong ban ghi cua domain nay${NC}"
    echo -e "${YELLOW}(hoac ban ghi wildcard *.domain neu khong co dong rieng):${NC}"
    echo -e "${YELLOW}  - May xam (DNS only)  -> chon 'k'${NC}"
    echo -e "${YELLOW}  - May cam (Proxied)   -> chon 'c'${NC}"
    printf "${CYAN}Domain nay dang Proxied (cam) tren Cloudflare?${NC} (c/k) [k]: "
    read CF_PROXIED_ANS
    if [ "$CF_PROXIED_ANS" = "c" ] || [ "$CF_PROXIED_ANS" = "C" ]; then
        CF_PROXIED="y"
        warn "Domain Proxied — TLS pin PHAI lay tu ben ngoai sau khi cai xong (xem huong dan cuoi script)."
        warn "Cert client thay se la cert cua Cloudflare (dung chung cho ca zone), co the doi theo chu ky renew cua Cloudflare."
    fi
fi

# ── 7a. Do cong SSL (port 80/443 co the da bi service khac nhu ────
#        psiphond chiem dung tren ca 2 port, nen dung DNS-01 challenge
#        thay vi HTTP-01 — khong can port 80 nua)
is_port_free() {
    # Tra ve 0 (true) neu khong co process nao dang LISTEN tren port $1
    ! ss -Htln "( sport = :$1 )" 2>/dev/null | grep -q .
}

if is_port_free 443; then
    SSL_PORT=443
    log "Port 443 dang trong, se dung port mac dinh 443 cho HTTPS"
else
    warn "Port 443 dang bi service khac chiem dung (vd VPN/psiphond) — se dung port thay the"
    SSL_PORT=8443
    while ! is_port_free "$SSL_PORT"; do
        warn "Port $SSL_PORT cung dang bi chiem, thu port ke tiep..."
        SSL_PORT=$((SSL_PORT + 1))
    done
    log "Se dung port $SSL_PORT cho HTTPS thay vi 443"
fi

# Luu SSL_PORT vao .config de cac lenh quan ly sau nay (mtunnel-token menu)
# doc lai duoc — luc ghi CONFIG_FILE lan dau (buoc 3) chua biet port nay.
echo "SSL_PORT=$SSL_PORT" >> "$CONFIG_FILE"

# ── 7b/8a. Lay chung chi SSL theo phuong thuc da chon ────────
if [ "$SSL_METHOD" = "1" ]; then
    # Luu Cloudflare credentials cho certbot dns plugin
    mkdir -p /root/.secrets/certbot
    cat > /root/.secrets/certbot/cloudflare.ini << CFEOF
dns_cloudflare_api_token = $CF_TOKEN
CFEOF
    chmod 600 /root/.secrets/certbot/cloudflare.ini

    # Xin chung chi SSL qua DNS-01 (khong can port 80/443). Vi psiphond
    # dang chiem dung ca port 80 va co the ca 443, HTTP-01 challenge
    # (can port 80 mo) khong the dung duoc. DNS-01 challenge xac thuc
    # qua ban ghi TXT tren Cloudflare, hoan toan khong dung den port
    # 80/443 cua may chu, nen tranh duoc xung dot nay.
    log "Xin SSL certificate cho $DOMAIN (DNS-01 qua Cloudflare)..."
    if ! certbot certonly --dns-cloudflare \
        --dns-cloudflare-credentials /root/.secrets/certbot/cloudflare.ini \
        --dns-cloudflare-propagation-seconds 30 \
        -d "$DOMAIN" --email "$EMAIL" --agree-tos --non-interactive > /tmp/certbot.log 2>&1; then
        error "Cap SSL that bai. Chi tiet: cat /tmp/certbot.log (thuong do Cloudflare API Token sai quyen, hoac domain $DOMAIN khong nam trong zone Cloudflare cua token nay)"
    fi
    log "SSL da cap xong"

    CERT_PATH="/etc/letsencrypt/live/$DOMAIN/fullchain.pem"
    KEY_PATH="/etc/letsencrypt/live/$DOMAIN/privkey.pem"
else
    # Luu chung chi + private key nguoi dung da dan (vd Cloudflare Origin CA)
    log "Luu chung chi SSL da dan..."
    mkdir -p /etc/ssl/mtunnel
    printf '%s' "$CERT_PEM" > /etc/ssl/mtunnel/fullchain.pem
    printf '%s' "$KEY_PEM"  > /etc/ssl/mtunnel/privkey.pem
    chmod 644 /etc/ssl/mtunnel/fullchain.pem
    chmod 600 /etc/ssl/mtunnel/privkey.pem

    if ! openssl x509 -in /etc/ssl/mtunnel/fullchain.pem -noout > /tmp/cert-check.log 2>&1; then
        error "Chung chi khong hop le. Chi tiet: cat /tmp/cert-check.log"
    fi
    if ! openssl pkey -in /etc/ssl/mtunnel/privkey.pem -noout > /tmp/key-check.log 2>&1; then
        error "Private key khong hop le. Chi tiet: cat /tmp/key-check.log"
    fi

    CERT_PUBKEY_HASH=$(openssl x509 -in /etc/ssl/mtunnel/fullchain.pem -noout -pubkey 2>/dev/null | openssl pkey -pubin -outform DER 2>/dev/null | sha256sum)
    KEY_PUBKEY_HASH=$(openssl pkey -in /etc/ssl/mtunnel/privkey.pem -pubout -outform DER 2>/dev/null | sha256sum)
    if [ "$CERT_PUBKEY_HASH" != "$KEY_PUBKEY_HASH" ]; then
        error "Chung chi va Private Key KHONG khop nhau (public key khac nhau) — kiem tra lai da dan dung cap chua"
    fi

    CERT_EXPIRY=$(openssl x509 -in /etc/ssl/mtunnel/fullchain.pem -noout -enddate | cut -d= -f2)
    log "Chung chi hop le, khop voi private key. Het han: $CERT_EXPIRY"

    CERT_PATH="/etc/ssl/mtunnel/fullchain.pem"
    KEY_PATH="/etc/ssl/mtunnel/privkey.pem"
fi

# ── 8b. Cau hinh Nginx — chi 1 server block HTTPS tren SSL_PORT ─
# Khong tao block "listen 80" vi port 80 dang bi service khac (vd
# psiphond) chiem, nginx se khong the bind duoc port do.
log "Cau hinh Nginx..."
if [ "$SSL_METHOD" = "1" ]; then
    SSL_EXTRA_CONF="    include /etc/letsencrypt/options-ssl-nginx.conf;
    ssl_dhparam /etc/letsencrypt/ssl-dhparams.pem;"
else
    SSL_EXTRA_CONF="    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_ciphers HIGH:!aNULL:!MD5;
    ssl_prefer_server_ciphers on;"
fi

cat > /etc/nginx/sites-available/mtunnel << NGXEOF
server {
    listen $SSL_PORT ssl;
    listen [::]:$SSL_PORT ssl;
    server_name $DOMAIN;

    ssl_certificate     $CERT_PATH;
    ssl_certificate_key $KEY_PATH;
$SSL_EXTRA_CONF

    location /api/events {
        proxy_pass            http://127.0.0.1:5000;
        proxy_set_header      Host \$host;
        proxy_set_header      X-Real-IP \$remote_addr;
        proxy_buffering       off;
        proxy_cache           off;
        proxy_read_timeout    3600s;
        proxy_send_timeout    3600s;
        keepalive_timeout     3600s;
        chunked_transfer_encoding on;
        gzip                  off;
    }

    location /api/ {
        proxy_pass       http://127.0.0.1:5000;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
    }

    location /health {
        proxy_pass http://127.0.0.1:5000;
    }
}
NGXEOF

ln -sf /etc/nginx/sites-available/mtunnel /etc/nginx/sites-enabled/mtunnel
rm -f /etc/nginx/sites-enabled/default

if command -v ufw > /dev/null 2>&1 && ufw status | grep -q "Status: active"; then
    ufw allow "$SSL_PORT"/tcp > /dev/null 2>&1
    log "Da mo port $SSL_PORT tren ufw"
fi

# Certbot cai qua pip venv o buoc 1b CHI co plugin certbot-dns-cloudflare,
# KHONG co plugin certbot-nginx (--nginx). Nen certbot khong tu sinh ra
# /etc/letsencrypt/options-ssl-nginx.conf va ssl-dhparams.pem nhu khi cai
# qua apt/snap ban dan co plugin nginx di kem. Config nginx o tren lai
# "include" 2 file nay khi SSL_METHOD=1 -> tu tao neu chua co, tranh loi
# "failed (2: No such file or directory)" luc nginx -t.
if [ "$SSL_METHOD" = "1" ]; then
    if [ ! -f /etc/letsencrypt/options-ssl-nginx.conf ]; then
        log "Tao /etc/letsencrypt/options-ssl-nginx.conf (certbot venv khong tu sinh vi thieu plugin nginx)..."
        mkdir -p /etc/letsencrypt
        cat > /etc/letsencrypt/options-ssl-nginx.conf << 'SSLOPTEOF'
ssl_session_cache shared:le_nginx_SSL:10m;
ssl_session_timeout 1440m;
ssl_session_tickets off;

ssl_protocols TLSv1.2 TLSv1.3;
ssl_prefer_server_ciphers off;

ssl_ciphers "ECDHE-ECDSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES256-GCM-SHA384:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-CHACHA20-POLY1305:ECDHE-RSA-CHACHA20-POLY1305:DHE-RSA-AES128-GCM-SHA256:DHE-RSA-AES256-GCM-SHA384";
SSLOPTEOF
    fi
    if [ ! -f /etc/letsencrypt/ssl-dhparams.pem ]; then
        log "Tao /etc/letsencrypt/ssl-dhparams.pem (co the mat 1-3 phut)..."
        openssl dhparam -out /etc/letsencrypt/ssl-dhparams.pem 2048 > /dev/null 2>&1
    fi
fi

if ! nginx -t > /tmp/nginx-test.log 2>&1; then
    error "Nginx config loi. Chi tiet: $(cat /tmp/nginx-test.log)"
fi

# Dung "restart" thay vi "reload" vi nginx co the dang o trang thai
# inactive/chua tung chay (vd do port 80 mac dinh bi chiem tu truoc),
# "reload" se khong lam gi neu service dang khong active.
systemctl restart nginx
if ! systemctl is-active --quiet nginx; then
    error "Nginx khong khoi dong duoc. Kiem tra: journalctl -xeu nginx --no-pager | tail -30"
fi
log "Nginx da chay HTTPS tren port $SSL_PORT"

# ── 8d. Tao lenh mtunnel-tlspin — TACH BIET hoan toan voi mtunnel-pubkey ──
# mtunnel-pubkey  = Ed25519 signing key (verify chu ky /api/config)
# mtunnel-tlspin  = pubkey hash cua CHUNG CHI TLS (dung de pin HTTPS)
# Day la 2 khai niem khac nhau — tron 2 cai nay la nguyen nhan pho bien
# nhat khien app khong tai duoc config du server hoat dong binh thuong.
cat > "$INSTALL_DIR/print_tlspin.sh" << TLSPINEOF
#!/bin/bash
DOMAIN="$DOMAIN"
SSL_PORT="$SSL_PORT"
SSL_METHOD="$SSL_METHOD"
CF_PROXIED="$CF_PROXIED"
CERT_PATH="$CERT_PATH"

if [ "\$CF_PROXIED" = "y" ]; then
    echo "Domain nay dang Proxied qua Cloudflare — KHONG THE tinh TLS pin"
    echo "chinh xac tu chinh VPS nay (client thay cert cua Cloudflare, khac"
    echo "voi cert goc tren VPS)."
    echo ""
    echo "Chay lenh sau tu MOT MAY KHAC (dien thoai 4G, laptop ca nhan —"
    echo "KHONG phai tu VPS nay, de tranh NAT hairpin cho ket qua sai):"
    echo ""
    echo "  openssl s_client -connect \$DOMAIN:\$SSL_PORT </dev/null 2>/dev/null \\"
    echo "    | openssl x509 -pubkey -noout \\"
    echo "    | openssl pkey -pubin -outform der \\"
    echo "    | openssl dgst -sha256 -binary \\"
    echo "    | base64"
    echo ""
    echo "Ket qua la TLS_PINNED_PUBKEY_SHA256 — dan vao PINNED_PUBKEYS_SHA256[]"
    echo "ben Android voi tien to 'sha256//'. LUU Y: vi cert nay do Cloudflare"
    echo "quan ly (co the dung chung cho nhieu domain trong cung zone va tu"
    echo "doi khi Cloudflare renew), can chay lai lenh nay dinh ky de kiem tra"
    echo "pin con dung khong, dac biet neu app bao loi tai config dot ngot."
else
    echo "Domain KHONG proxy (DNS only) — tinh truc tiep tu chung chi cuc bo:"
    echo ""
    PIN=\$(openssl x509 -in "\$CERT_PATH" -noout -pubkey 2>/dev/null \\
        | openssl pkey -pubin -outform der 2>/dev/null \\
        | openssl dgst -sha256 -binary \\
        | base64)
    echo "TLS_PINNED_PUBKEY_SHA256 = sha256//\$PIN"
    echo ""
    echo "Dan gia tri tren vao PINNED_PUBKEYS_SHA256[] ben Android."
fi
TLSPINEOF
chmod +x "$INSTALL_DIR/print_tlspin.sh"
ln -sf "$INSTALL_DIR/print_tlspin.sh" /usr/local/bin/mtunnel-tlspin
log "Script tinh TLS pin da tao — lenh: mtunnel-tlspin"

# ── 8c. Auto-renew (chi ap dung cho phuong thuc 1 — Let's Encrypt):
#        certbot renew se tu dung lai dns-cloudflare plugin (da luu
#        trong renewal config). Chi can dam bao nginx reload sau renew.
#        Phuong thuc 2 (tu dan chung chi) khong can renew tu dong —
#        chung chi Origin CA thuong co han rat dai (vd 15 nam).
if [ "$SSL_METHOD" = "1" ]; then
    if [ -f /etc/letsencrypt/renewal/$DOMAIN.conf ] && ! grep -q "renew_hook" /etc/letsencrypt/renewal/$DOMAIN.conf; then
        echo "renew_hook = systemctl reload nginx" >> /etc/letsencrypt/renewal/$DOMAIN.conf
    fi

    # Vi certbot gio nam trong pip venv (khong phai apt), goi apt khong tu
    # tao san cron/systemd timer de renew nhu binh thuong -> tu tao rieng.
    log "Tao systemd timer tu-gia-han SSL..."
    cat > /etc/systemd/system/certbot-renew.service << RENEWSVCEOF
[Unit]
Description=Certbot renew (mtunnel, pip venv)

[Service]
Type=oneshot
ExecStart=$CERTBOT_VENV/bin/certbot renew --quiet
RENEWSVCEOF

    cat > /etc/systemd/system/certbot-renew.timer << RENEWTIMEREOF
[Unit]
Description=Chay certbot renew 2 lan/ngay (mtunnel)

[Timer]
OnCalendar=*-*-* 00,12:00:00
RandomizedDelaySec=3600
Persistent=true

[Install]
WantedBy=timers.target
RENEWTIMEREOF

    systemctl daemon-reload
    systemctl enable --now certbot-renew.timer
    log "Timer tu-gia-han da bat: systemctl list-timers certbot-renew.timer"
fi

# ── 9. Thiết lập token lần đầu ───────────────────────────────
echo ""
echo -e "${YELLOW}${BOLD}═══════════════════════════════════════════${NC}"
echo -e "${YELLOW}${BOLD}   Buoc cuoi: Thiet lap Token              ${NC}"
echo -e "${YELLOW}${BOLD}═══════════════════════════════════════════${NC}"
echo -e "${CYAN}Huong dan lay token:${NC}"
echo "  1. Build release APK (cung keystore)"
echo "  2. Chay app tren thiet bi"
echo "  3. Token hien trong AlertDialog luc khoi dong"
echo "  4. Copy token roi paste vao day"
echo ""
read -p "Nhap token (Enter de bo qua, thiet lap sau bang 'mtunnel-token'): " NEW_TOKEN
if [ -n "$NEW_TOKEN" ]; then
    echo "$NEW_TOKEN" > "$TOKEN_FILE"
    chmod 600 "$TOKEN_FILE"
    chown www-data:www-data "$TOKEN_FILE" 2>/dev/null || true
    systemctl restart mtunnel-license 2>/dev/null || true
    log "Token da thiet lap: ${NEW_TOKEN:0:8}...${NEW_TOKEN: -4}"
else
    warn "Bo qua — /api/verify va /api/config se tra loi 'server_not_configured' cho toi khi chay 'mtunnel-token' de thiet lap."
fi

# ── Hoàn tất ────────────────────────────────────────────────
echo ""
echo -e "${GREEN}${BOLD}═══════════════════════════════════════════${NC}"
echo -e "${GREEN}${BOLD}   Cai dat hoan tat!                       ${NC}"
echo -e "${GREEN}${BOLD}═══════════════════════════════════════════${NC}"
echo ""
echo -e "  🌐 Verify URL : ${BOLD}https://$DOMAIN:$SSL_PORT/api/verify${NC}"
echo -e "  ⚙️  Config URL : ${BOLD}https://$DOMAIN:$SSL_PORT/api/config${NC}"
echo -e "  📡 SSE URL    : ${BOLD}https://$DOMAIN:$SSL_PORT/api/events${NC}"
echo -e "  📦 Package    : ${BOLD}$PACKAGE${NC}"
echo ""
echo -e "${YELLOW}${BOLD}[1/2] Ed25519 signing key — de verify CHU KY /api/config:${NC}"
echo -e "  SERVER_PUBLIC_KEY_B64 : ${BOLD}$SERVER_PUBLIC_KEY_B64${NC}"
echo -e "  (dan vao SERVER_PUBLIC_KEYS_B64[] ben Android)"
echo ""
echo -e "${YELLOW}${BOLD}[2/2] TLS certificate pin — DE RIENG, KHAC HOAN TOAN voi key o tren:${NC}"
if [ "$CF_PROXIED" = "y" ]; then
    echo -e "  Domain dang Proxied qua Cloudflare — KHONG tinh duoc tai day."
    echo -e "  Chay lenh ${BOLD}mtunnel-tlspin${NC} de xem huong dan lay pin tu ben ngoai."
else
    TLSPIN_NOW=$("$INSTALL_DIR/print_tlspin.sh" 2>/dev/null | grep '^TLS_PINNED_PUBKEY_SHA256' || true)
    echo -e "  ${BOLD}$TLSPIN_NOW${NC}"
    echo -e "  (dan vao PINNED_PUBKEYS_SHA256[] ben Android)"
fi
echo ""
if [ "$SSL_METHOD" = "2" ]; then
    echo -e "${YELLOW}${BOLD}⚠️  Luu y ve chung chi tu dan (vd Cloudflare Origin CA):${NC}"
    echo -e "  Chung chi nay KHONG duoc he thong/trinh duyet tin cay mac dinh."
    echo -e "  App phai tu pin chung chi nay (hoac root CA cua no) trong"
    echo -e "  network_security_config.xml, neu khong ket noi HTTPS se that bai."
    echo -e "  Het han: ${BOLD}$CERT_EXPIRY${NC}"
    echo -e "  Chung chi Origin CA CHI hop le neu domain o che do DNS only —"
    echo -e "  neu ban dang bat Proxy (Cloudflare cam), client se KHONG BAO GIO"
    echo -e "  thay chung chi nay, setup se khong hoat dong dung."
    echo ""
fi
echo -e "${CYAN}${BOLD}Quan ly server — chi can nho 1 lenh duy nhat:${NC}"
echo -e "  ${BOLD}mtunnel-token${NC}  ← mo menu: doi token / xem pubkey / TLS pin /"
echo -e "                  health / log / restart / signing-key export-import"
echo ""
echo -e "  Port dang dung : ${BOLD}$SSL_PORT${NC} $([ "$SSL_PORT" != "443" ] && echo "(khac 443 vi port 443 dang bi service khac chiem)")"
echo -e "  Xem log truc tiep (khong qua menu): journalctl -u mtunnel-license -f"
echo ""
echo -e "${CYAN}Thu hoi license:${NC}"
echo -e "  Server hien chi ho tro MOT token dung chung cho toan bo app."
echo -e "  De thu hoi tat ca app dang dung token cu: chay ${BOLD}mtunnel-token${NC} → chon muc 1"
echo ""
