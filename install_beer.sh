#!/usr/bin/env bash
set -euo pipefail

REPO="${REPO:-ur6an/beer_wall_tv}"
BRANCH="${BRANCH:-main}"
INSTALL_DIR="${INSTALL_DIR:-/var/www/beer-wall-tv}"
LEGACY_DIR="/var/www/lamus"
BACKUP_DIR="${BACKUP_DIR:-/var/www/backup}"
UPDATE_SCRIPT_URL="${UPDATE_SCRIPT_URL:-https://raw.githubusercontent.com/${REPO}/refs/heads/${BRANCH}/update.sh}"
TMP_UPDATE_SCRIPT="/tmp/beer-wall-update.sh"

MODE=""
BROWSER_CHOICE="${BROWSER_CHOICE:-}"
PURGE_DATA=0
NON_INTERACTIVE=0

cleanup_tmp() {
    rm -f "${TMP_UPDATE_SCRIPT}"
}
trap cleanup_tmp EXIT

usage() {
    cat <<'EOF'
Użycie:
  sudo bash install_beer.sh [opcje]

Opcje:
  --browser=chromium|firefox   Wybór przeglądarki kiosku
  -b <chromium|firefox>        To samo co wyżej
  --uninstall                  Odinstaluj Beer Wall TV (wersja nowa + legacy /var/www/lamus)
  --purge-data                 Przy --uninstall usuń też dane, backupy i użytkownika kiosk
  -y, --yes                    Tryb nieinteraktywny (domyślnie instalacja; dla --uninstall zachowuje dane)
  -h, --help                   Pomoc
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --browser=*)
            BROWSER_CHOICE="${1#*=}"
            ;;
        -b|--browser)
            shift
            BROWSER_CHOICE="${1:-}"
            ;;
        --uninstall)
            MODE="uninstall"
            ;;
        --purge-data)
            PURGE_DATA=1
            ;;
        -y|--yes)
            NON_INTERACTIVE=1
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Nieznana opcja: $1" >&2
            usage
            exit 1
            ;;
    esac
    shift
done

if [ "$EUID" -ne 0 ]; then
    echo "Uruchom przez sudo" >&2
    exit 1
fi

# Wybór trybu na starcie (interaktywnie z /dev/tty, jeśli nie podano flag)
if [ -z "$MODE" ]; then
    if [ "$NON_INTERACTIVE" -eq 0 ] && [ -r /dev/tty ]; then
        echo ""
        echo "======================================"
        echo " Beer Wall TV — Wybierz akcję"
        echo "======================================"
        echo "  1) Zainstaluj / zaktualizuj (${INSTALL_DIR})"
        echo "  2) Odinstaluj (nowa wersja + legacy ${LEGACY_DIR})"
        read -r -p "Wybór [1/2, domyślnie 1]: " m_ans </dev/tty || m_ans="1"
        case "${m_ans:-1}" in
            2) MODE="uninstall" ;;
            *) MODE="install" ;;
        esac
    else
        MODE="install"
    fi
fi

# Nigdy nie używamy 'root' dla LightDM autologin (PAM blokuje na Debianie)
if [ -n "${SUDO_USER:-}" ] && [ "${SUDO_USER}" != "root" ]; then
    USER_NAME="$SUDO_USER"
else
    USER_NAME="kiosk"
fi

ensure_kiosk_user() {
    if ! id -u "$USER_NAME" >/dev/null 2>&1; then
        echo "== Tworzenie użytkownika kiosku: ${USER_NAME} =="
        useradd -m -s /bin/bash -G video,render,input "$USER_NAME"
        passwd -d "$USER_NAME" >/dev/null 2>&1 || true
    else
        usermod -aG video,render,input "$USER_NAME" 2>/dev/null || true
    fi
    USER_HOME="$(eval echo "~${USER_NAME}")"
}

pkg_has_candidate() {
    local pkg="$1"
    local cand
    cand="$(apt-cache policy "$pkg" 2>/dev/null | awk '/(Kandydująca|Candidate):/ {print $2; exit}')"
    [ -n "$cand" ] && [ "$cand" != "(none)" ] && [ "$cand" != "(brak)" ] && [ "$cand" != "brak" ]
}

resolve_browser_pkg() {
    local choice="$1"
    case "$choice" in
        firefox|firefox-esr)
            for pkg in firefox-esr firefox; do
                if pkg_has_candidate "$pkg"; then
                    echo "$pkg"
                    return 0
                fi
            done
            return 1
            ;;
        chromium|chromium-browser)
            if pkg_has_candidate "chromium"; then
                echo "chromium"
                return 0
            fi
            return 1
            ;;
        *)
            return 1
            ;;
    esac
}

uninstall_beer_wall() {
    echo "======================================"
    echo " Beer Wall TV Uninstaller"
    echo " Nowa wersja:   ${INSTALL_DIR}"
    echo " Wersja legacy: ${LEGACY_DIR}"
    echo "======================================"

    if [ "$NON_INTERACTIVE" -eq 0 ] && [ "$PURGE_DATA" -eq 0 ] && [ -r /dev/tty ]; then
        read -r -p "Usunąć również dane i kopie zapasowe (${INSTALL_DIR}, ${LEGACY_DIR}, ${BACKUP_DIR})? [t/N]: " ans </dev/tty || ans=""
        case "${ans,,}" in
            t|tak|y|yes) PURGE_DATA=1 ;;
        esac
    fi

    for svc in beer-wall-kiosk.service firefox-kiosk.service; do
        systemctl stop "$svc" 2>/dev/null || true
        systemctl disable "$svc" 2>/dev/null || true
        rm -f "/etc/systemd/system/${svc}"
    done
    systemctl daemon-reload

    rm -f /usr/local/bin/beer-wall-kiosk.sh /usr/local/bin/firefox-kiosk.sh /usr/local/bin/update-beer-wall
    rm -f /etc/sudoers.d/beer-wall-kiosk
    rm -f /etc/X11/xorg.conf.d/10-monitor.conf
    rm -f /etc/lightdm/lightdm.conf.d/10-autologin.conf
    rm -f /etc/apache2/conf-available/servername.conf /etc/apache2/conf-enabled/servername.conf

    for u in "$USER_NAME" "kiosk"; do
        if id -u "$u" >/dev/null 2>&1; then
            uh="$(eval echo "~${u}" 2>/dev/null || echo "")"
            if [ -n "$uh" ] && [ -f "${uh}/.config/openbox/autostart" ]; then
                rm -f "${uh}/.config/openbox/autostart"
            fi
        fi
    done

    if [ "$PURGE_DATA" -eq 1 ]; then
        rm -rf "${INSTALL_DIR}" "${LEGACY_DIR}" "${BACKUP_DIR}"
        rm -f /tmp/lamus.tar.gz /tmp/beer-wall-tv-install.tar.gz /tmp/beer-wall-tv-update.tar.gz /tmp/update.sh "${TMP_UPDATE_SCRIPT}"
        echo "Usunięto ${INSTALL_DIR}, ${LEGACY_DIR} oraz ${BACKUP_DIR}."
        if id -u kiosk >/dev/null 2>&1 && [ "${SUDO_USER:-}" != "kiosk" ]; then
            userdel -r kiosk 2>/dev/null || true
            echo "Usunięto użytkownika kiosk."
        fi
    else
        echo "Zachowano ${INSTALL_DIR}, ${LEGACY_DIR} oraz ${BACKUP_DIR} (użyj --purge-data aby usunąć)."
    fi

    systemctl unmask sleep.target suspend.target hibernate.target hybrid-sleep.target 2>/dev/null || true
    echo "Odinstalowanie zakończone."
}

if [ "$MODE" = "uninstall" ]; then
    uninstall_beer_wall
    exit 0
fi

ensure_kiosk_user

echo "======================================"
echo " Beer Wall TV Installer (Banana Pi M3)"
echo " Armbian/Debian + Apache/PHP-FPM"
echo " Cel: ${INSTALL_DIR}"
echo "======================================"
echo "Użytkownik kiosku: ${USER_NAME} (${USER_HOME})"

apt-get -o Acquire::ForceIPv4=true update || apt-get update

if [ -z "$BROWSER_CHOICE" ]; then
    if [ "$NON_INTERACTIVE" -eq 0 ] && [ -r /dev/tty ]; then
        echo ""
        echo "Wybierz przeglądarkę dla kiosku TV:"
        echo "  1) chromium (zalecane dla CSS/animacji, jeśli dostępne w APT)"
        echo "  2) firefox-esr (bezpieczny fallback dla długiego uptime)"
        read -r -p "Wybór [1/2, domyślnie 1]: " b_ans </dev/tty || b_ans="1"
        case "${b_ans:-1}" in
            2) BROWSER_CHOICE="firefox" ;;
            *) BROWSER_CHOICE="chromium" ;;
        esac
    else
        BROWSER_CHOICE="chromium"
    fi
fi

BROWSER_CHOICE="${BROWSER_CHOICE,,}"
case "$BROWSER_CHOICE" in
    firefox|firefox-esr) BROWSER_CHOICE="firefox" ;;
    chromium|chromium-browser) BROWSER_CHOICE="chromium" ;;
    *)
        echo "Nieznany wybór przeglądarki: ${BROWSER_CHOICE} (użyj chromium lub firefox)." >&2
        exit 1
        ;;
esac

BROWSER_PKG="$(resolve_browser_pkg "$BROWSER_CHOICE" || true)"
if [ -z "$BROWSER_PKG" ]; then
    OTHER_CHOICE="firefox"
    [ "$BROWSER_CHOICE" = "firefox" ] && OTHER_CHOICE="chromium"
    FALLBACK_PKG="$(resolve_browser_pkg "$OTHER_CHOICE" || true)"
    if [ -n "$FALLBACK_PKG" ]; then
        echo "UWAGA: brak kandydata dla '${BROWSER_CHOICE}', przełączam na '${FALLBACK_PKG}'."
        BROWSER_PKG="$FALLBACK_PKG"
        if [ "$FALLBACK_PKG" = "firefox-esr" ] || [ "$FALLBACK_PKG" = "firefox" ]; then
            BROWSER_CHOICE="firefox"
        else
            BROWSER_CHOICE="chromium"
        fi
    else
        echo "BŁĄD: brak kandydata w APT zarówno dla chromium, jak i firefox-esr." >&2
        exit 1
    fi
fi
echo "Wybrana przeglądarka: ${BROWSER_CHOICE} (pakiet: ${BROWSER_PKG})"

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
    "$BROWSER_PKG" \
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
# Pobranie i uruchomienie aktualnego update.sh z /tmp
# -----------------------------------------------------
echo "== Instalacja/aktualizacja Beer Wall TV przez update.sh =="

mkdir -p "${INSTALL_DIR}" "${INSTALL_DIR}/data" "${BACKUP_DIR}"
curl -fsSL -o "${TMP_UPDATE_SCRIPT}" "${UPDATE_SCRIPT_URL}"
chmod 755 "${TMP_UPDATE_SCRIPT}"

REPO="${REPO}" BRANCH="${BRANCH}" WEB_USER="www-data" WEB_GROUP="www-data" \
    bash "${TMP_UPDATE_SCRIPT}" "${INSTALL_DIR}"

if [ ! -f "${INSTALL_DIR}/index.php" ]; then
    echo "BŁĄD: po uruchomieniu update.sh brakuje ${INSTALL_DIR}/index.php" >&2
    exit 1
fi

# Zachowaj świeżą wersję update.sh po ewentualnym nadpisaniu przez paczkę
cp -f "${TMP_UPDATE_SCRIPT}" "${INSTALL_DIR}/update.sh"
chown www-data:www-data "${INSTALL_DIR}/update.sh"
chmod 755 "${INSTALL_DIR}/update.sh"

# -----------------------------------------------------
# Apache + PHP-FPM
# -----------------------------------------------------
a2enmod proxy_fcgi setenvif rewrite >/dev/null 2>&1 || true
if [ -f "/etc/apache2/conf-available/php${PHP_VERSION}-fpm.conf" ]; then
    a2enconf "php${PHP_VERSION}-fpm" >/dev/null 2>&1 || true
fi

cat >/etc/apache2/conf-available/servername.conf <<'EOF'
ServerName localhost
EOF
a2enconf servername >/dev/null 2>&1 || true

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
# Openbox + X11 + LightDM autologin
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
# Kiosk (wybór: chromium / firefox-esr)
# -----------------------------------------------------
cat >/usr/local/bin/beer-wall-kiosk.sh <<EOF
#!/usr/bin/env bash
set -u
export DISPLAY=:0
BROWSER_CHOICE="${BROWSER_CHOICE}"
BROWSER_PKG="${BROWSER_PKG}"
URL="http://localhost/"

# Poczekaj na gotowość X11 (max 15s przy starcie systemu; przy restarcie usługi rusza od razu)
for _ in \$(seq 1 15); do
    xset q >/dev/null 2>&1 && break
    sleep 1
done

while true; do
    if [ "\${BROWSER_CHOICE}" = "firefox" ]; then
        if command -v "\${BROWSER_PKG}" >/dev/null 2>&1; then
            "\${BROWSER_PKG}" --kiosk --private-window "\${URL}"
        else
            firefox-esr --kiosk --private-window "\${URL}"
        fi
    else
        if command -v "\${BROWSER_PKG}" >/dev/null 2>&1; then
            "\${BROWSER_PKG}" --kiosk --incognito --noerrdialogs --disable-session-crashed-bubble "\${URL}"
        else
            chromium --kiosk --incognito --noerrdialogs --disable-session-crashed-bubble "\${URL}"
        fi
    fi
    sleep 5
done
EOF
chmod 755 /usr/local/bin/beer-wall-kiosk.sh

systemctl disable firefox-kiosk.service 2>/dev/null || true
rm -f /etc/systemd/system/firefox-kiosk.service

cat >/etc/systemd/system/beer-wall-kiosk.service <<EOF
[Unit]
Description=Beer Wall TV Kiosk
After=graphical.target

[Service]
User=${USER_NAME}
Environment=DISPLAY=:0
ExecStart=/usr/local/bin/beer-wall-kiosk.sh
Restart=always
RestartSec=5

[Install]
WantedBy=graphical.target
EOF

systemctl daemon-reload
systemctl enable beer-wall-kiosk.service

# Zezwól wyłącznie na restart usługi kiosku z panelu admina (www-data)
SYSTEMCTL_BIN="$(command -v systemctl || echo /usr/bin/systemctl)"
SUDOERS_FILE="/etc/sudoers.d/beer-wall-kiosk"
if command -v visudo >/dev/null 2>&1; then
    echo "www-data ALL=(root) NOPASSWD: ${SYSTEMCTL_BIN} restart beer-wall-kiosk.service" > "${SUDOERS_FILE}"
    chmod 0440 "${SUDOERS_FILE}"
    if ! visudo -cf "${SUDOERS_FILE}" >/dev/null 2>&1; then
        echo "UWAGA: niepoprawna składnia ${SUDOERS_FILE} — usuwam plik." >&2
        rm -f "${SUDOERS_FILE}"
    fi
else
    echo "UWAGA: brak 'visudo' — pomijam tworzenie ${SUDOERS_FILE} (przycisk restartu kiosku w admin.php wymaga sudoers)." >&2
fi

# -----------------------------------------------------
# Wrapper aktualizacji (/usr/local/bin/update-beer-wall)
# -----------------------------------------------------
cat >/usr/local/bin/update-beer-wall <<EOF
#!/usr/bin/env bash
set -euo pipefail

INSTALL_DIR="${INSTALL_DIR}"
UPDATE_SCRIPT_URL="${UPDATE_SCRIPT_URL}"
TMP_SCRIPT="/tmp/beer-wall-update.sh"
REPO="${REPO}"
BRANCH="${BRANCH}"
REF_OVERRIDE="\${1:-}"

cleanup() {
    rm -f "\${TMP_SCRIPT}"
}
trap cleanup EXIT

mkdir -p "\${INSTALL_DIR}" "\${INSTALL_DIR}/data"
curl -fsSL -o "\${TMP_SCRIPT}" "\${UPDATE_SCRIPT_URL}"
chmod 755 "\${TMP_SCRIPT}"

REPO="\${REPO}" BRANCH="\${BRANCH}" WEB_USER="www-data" WEB_GROUP="www-data" \
    bash "\${TMP_SCRIPT}" "\${INSTALL_DIR}" "\${REF_OVERRIDE}"

cp -f "\${TMP_SCRIPT}" "\${INSTALL_DIR}/update.sh"
chown www-data:www-data "\${INSTALL_DIR}/update.sh"
chmod 755 "\${INSTALL_DIR}/update.sh"

apache2ctl configtest
systemctl restart apache2

PHP_VER="\$(php -r 'echo PHP_MAJOR_VERSION.".".PHP_MINOR_VERSION;' 2>/dev/null || true)"
if [ -n "\${PHP_VER}" ] && systemctl list-unit-files | grep -q "php\${PHP_VER}-fpm.service"; then
    systemctl restart "php\${PHP_VER}-fpm"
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

systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target >/dev/null 2>&1 || true

echo ""
echo "======================================"
echo " INSTALACJA ZAKOŃCZONA"
echo " Katalog: ${INSTALL_DIR}"
echo " Użytkownik kiosku: ${USER_NAME}"
echo " Przeglądarka: ${BROWSER_CHOICE} (${BROWSER_PKG})"
echo " Aktualizacja: sudo /usr/local/bin/update-beer-wall"
echo " Odinstalowanie: sudo bash /tmp/install_beer.sh --uninstall"
echo " Następny krok: sudo reboot"
echo "======================================"
