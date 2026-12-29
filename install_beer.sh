#!/usr/bin/env bash
set -euo pipefail

REPO="${REPO:-ur6an/beer_wall_tv}"
BRANCH="${BRANCH:-main}"
INSTALL_DIR="/var/www/beer-wall-tv"
BACKUP_DIR="/var/www/backup"
ARCHIVE_URL="${ARCHIVE_URL:-https://raw.githubusercontent.com/${REPO}/refs/heads/${BRANCH}/lamus1.tar.gz}"
UPDATE_ARCHIVE_URL="${UPDATE_ARCHIVE_URL:-https://raw.githubusercontent.com/${REPO}/refs/heads/${BRANCH}/beer_wall_tv-latest.tar.gz}"

echo "======================================"
echo " Beer Wall TV Installer (Banana Pi M3)"
echo " Armbian + Apache/PHP-FPM + Firefox ESR"
echo " Cel: ${INSTALL_DIR}"
echo "======================================"

if [ "$EUID" -ne 0 ]; then
    echo "Uruchom przez sudo"
    exit 1
fi

if [ -n "${SUDO_USER:-}" ]; then
    USER_NAME="$SUDO_USER"
else
    USER_NAME="$(logname 2>/dev/null || echo "pi")"
fi

USER_HOME="$(eval echo "~${USER_NAME}")"
echo "Użytkownik: ${USER_NAME} (${USER_HOME})"

# -----------------------------------------------------
# Pakiety systemowe
# -----------------------------------------------------
apt-get update
apt-get install -y \
    apache2 \
    libapache2-mod-fcgid \
    php \
    php-fpm \
    php-cli \
    php-mbstring \
    php-curl \
    php-xml \
    php-zip \
    firefox-esr \
    xserver-xorg \
    xinit \
    openbox \
    lightdm \
    unclutter \
    xdotool \
    x11-xserver-utils \
    curl \
    tar \
    ca-certificates \
    watchdog

PHP_VERSION="$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;')"

# -----------------------------------------------------
# Pobranie i rozpakowanie Beer Wall TV
# -----------------------------------------------------
echo "== Pobieranie strony do ${INSTALL_DIR} =="

if [ -d "${INSTALL_DIR}" ] && [ "$(ls -A "${INSTALL_DIR}" 2>/dev/null || true)" != "" ]; then
    mkdir -p "${BACKUP_DIR}"
    cp -a "${INSTALL_DIR}" "${BACKUP_DIR}/beer-wall-tv_pre_install_$(date +%Y%m%d_%H%M)"
fi

rm -rf "${INSTALL_DIR}"
mkdir -p "${INSTALL_DIR}" "${INSTALL_DIR}/data"

TMP_TAR="/tmp/beer-wall-tv-install.tar.gz"
curl -fL -o "${TMP_TAR}" "${ARCHIVE_URL}"
tar -xzf "${TMP_TAR}" -C "${INSTALL_DIR}"

if [ ! -f "${INSTALL_DIR}/index.php" ]; then
    echo "Brak index.php w ${INSTALL_DIR}"
    exit 1
fi

# Zachowaj domyślne cytaty, jeśli brak aktywnego quotes.json
if [ -f "${INSTALL_DIR}/data/quotes.default.json" ] && [ ! -f "${INSTALL_DIR}/data/quotes.json" ]; then
    cp -p "${INSTALL_DIR}/data/quotes.default.json" "${INSTALL_DIR}/data/quotes.json"
fi

chown -R www-data:www-data "${INSTALL_DIR}"
find "${INSTALL_DIR}" -type d -exec chmod 755 {} +
find "${INSTALL_DIR}" -type f -exec chmod 644 {} +
chmod 775 "${INSTALL_DIR}/data"
find "${INSTALL_DIR}/data" -type f -exec chmod 664 {} +
[ -f "${INSTALL_DIR}/update.sh" ] && chmod 755 "${INSTALL_DIR}/update.sh"

# -----------------------------------------------------
# Apache + PHP-FPM
# -----------------------------------------------------
a2enmod proxy_fcgi setenvif rewrite >/dev/null 2>&1 || true
if [ -f "/etc/apache2/conf-available/php${PHP_VERSION}-fpm.conf" ]; then
    a2enconf "php${PHP_VERSION}-fpm" >/dev/null 2>&1 || true
fi

cat >/etc/apache2/sites-available/000-default.conf <<EOF
<VirtualHost *:80>
    DocumentRoot ${INSTALL_DIR}

    <Directory ${INSTALL_DIR}>
        Options FollowSymLinks
        AllowOverride All
        Require all granted
    </Directory>

    DirectoryIndex index.php index.html

    ErrorLog \${APACHE_LOG_DIR}/error.log
    CustomLog \${APACHE_LOG_DIR}/access.log combined
</VirtualHost>
EOF

apache2ctl configtest
systemctl enable apache2
systemctl restart apache2

if systemctl list-unit-files | grep -q "php${PHP_VERSION}-fpm.service"; then
    systemctl enable "php${PHP_VERSION}-fpm"
    systemctl restart "php${PHP_VERSION}-fpm"
fi

# -----------------------------------------------------
# Openbox + X11 (brak wygaszania)
# -----------------------------------------------------
mkdir -p "${USER_HOME}/.config/openbox"
cat >"${USER_HOME}/.config/openbox/autostart" <<'EOF'
#!/usr/bin/env bash
xset s off
xset s noblank
xset -dpms
unclutter -idle 0.5 -root -jitter 2 &
EOF
chmod +x "${USER_HOME}/.config/openbox/autostart"
chown -R "${USER_NAME}:${USER_NAME}" "${USER_HOME}/.config"

mkdir -p /etc/X11/xorg.conf.d
cat >/etc/X11/xorg.conf.d/10-monitor.conf <<'EOF'
Section "ServerFlags"
    Option "BlankTime" "0"
    Option "StandbyTime" "0"
    Option "SuspendTime" "0"
    Option "OffTime" "0"
EndSection

Section "Extensions"
    Option "DPMS" "Disable"
EndSection
EOF

# -----------------------------------------------------
# LightDM autologin
# -----------------------------------------------------
mkdir -p /etc/lightdm/lightdm.conf.d
cat >/etc/lightdm/lightdm.conf.d/10-autologin.conf <<EOF
[Seat:*]
autologin-user=${USER_NAME}
autologin-user-timeout=0
user-session=openbox
xserver-command=X -s 0 -dpms
EOF
systemctl enable lightdm

# -----------------------------------------------------
# Firefox ESR kiosk
# -----------------------------------------------------
cat >/usr/local/bin/firefox-kiosk.sh <<'EOF'
#!/usr/bin/env bash
export DISPLAY=:0
sleep 15

while true; do
    firefox-esr --kiosk --private-window http://localhost/
    sleep 5
done
EOF
chmod 755 /usr/local/bin/firefox-kiosk.sh

cat >/etc/systemd/system/firefox-kiosk.service <<EOF
[Unit]
Description=Beer Wall Firefox Kiosk
After=graphical.target

[Service]
User=${USER_NAME}
Environment=DISPLAY=:0
ExecStart=/usr/local/bin/firefox-kiosk.sh
Restart=always
RestartSec=5

[Install]
WantedBy=graphical.target
EOF

systemctl daemon-reload
systemctl enable firefox-kiosk.service

# -----------------------------------------------------
# Skrypt aktualizacji
# -----------------------------------------------------
cat >/usr/local/bin/update-beer-wall <<EOF
#!/usr/bin/env bash
set -euo pipefail

INSTALL_DIR="${INSTALL_DIR}"
BACKUP_DIR="${BACKUP_DIR}"
DATE="\$(date +%Y%m%d_%H%M)"
TMP_TAR="/tmp/beer-wall-tv-update.tar.gz"

mkdir -p "\${BACKUP_DIR}"
cp -a "\${INSTALL_DIR}" "\${BACKUP_DIR}/beer-wall-tv_\${DATE}"

if [ -f "\${INSTALL_DIR}/version.json" ]; then
    PKG_URL="\$(php -r '\$j=@json_decode(@file_get_contents("${INSTALL_DIR}/version.json"),true); echo \$j["archive_url"] ?? "";')"
else
    PKG_URL=""
fi
PKG_URL="\${PKG_URL:-${UPDATE_ARCHIVE_URL}}"

curl -fL -o "\${TMP_TAR}" "\${PKG_URL}"

# Zachowaj lokalny stan (data/tournament.json, quotes.json, config.json, cache.json, logo.png)
TMP_KEEP="\$(mktemp -d /tmp/beer-wall-keep.XXXXXX)"
for item in config.json cache.json logo.png data; do
    if [ -e "\${INSTALL_DIR}/\${item}" ]; then
        cp -a "\${INSTALL_DIR}/\${item}" "\${TMP_KEEP}/"
    fi
done

rm -rf "\${INSTALL_DIR:?}"/*
tar -xzf "\${TMP_TAR}" -C "\${INSTALL_DIR}"

for item in config.json cache.json logo.png; do
    if [ -e "\${TMP_KEEP}/\${item}" ]; then
        cp -a "\${TMP_KEEP}/\${item}" "\${INSTALL_DIR}/"
    fi
done
if [ -d "\${TMP_KEEP}/data" ]; then
    mkdir -p "\${INSTALL_DIR}/data"
    cp -a "\${TMP_KEEP}/data/." "\${INSTALL_DIR}/data/"
fi
rm -rf "\${TMP_KEEP}"

chown -R www-data:www-data "\${INSTALL_DIR}"
chmod 775 "\${INSTALL_DIR}/data"
find "\${INSTALL_DIR}/data" -type f -exec chmod 664 {} +

apache2ctl configtest
systemctl restart apache2
if systemctl list-unit-files | grep -q "php${PHP_VERSION}-fpm.service"; then
    systemctl restart "php${PHP_VERSION}-fpm"
fi
EOF
chmod 755 /usr/local/bin/update-beer-wall

# -----------------------------------------------------
# Watchdog (Banana Pi M3 / Allwinner)
# -----------------------------------------------------
echo "== Watchdog =="
modprobe a83t_wdt 2>/dev/null || modprobe sunxi_wdt 2>/dev/null || true

cat >/etc/watchdog.conf <<'EOF'
watchdog-device = /dev/watchdog
watchdog-timeout = 15
interval = 10
priority = 0
EOF

mkdir -p /etc/systemd/system/watchdog.service.d
cat >/etc/systemd/system/watchdog.service.d/override.conf <<'EOF'
[Service]
Restart=always
RestartSec=5
LimitRTPRIO=infinity
LimitMEMLOCK=infinity
EOF

systemctl daemon-reload
systemctl enable watchdog.service

if [ -e /dev/watchdog ]; then
    systemctl stop watchdog.service || true
    sleep 2
    systemctl start watchdog.service || echo "UWAGA: watchdog nie wystartował automatycznie"
    systemctl status watchdog.service --no-pager || true
else
    echo "UWAGA: brak /dev/watchdog na tym kernelu — pomijam start usługi watchdog."
fi

# -----------------------------------------------------
# Blokada uśpienia
# -----------------------------------------------------
systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target >/dev/null 2>&1 || true

echo ""
echo "======================================"
echo " INSTALACJA ZAKOŃCZONA"
echo " Katalog: ${INSTALL_DIR}"
echo " Następny krok: sudo reboot"
echo "======================================"
