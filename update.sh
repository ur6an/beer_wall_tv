#!/usr/bin/env bash
set -euo pipefail

# Konfiguracja
REPO="${REPO:-ur6an/beer_wall_tv}"
BRANCH="${BRANCH:-main}"
TARGET_DIR="${1:-$(pwd)}"
REF_OVERRIDE="${2:-}"

WEB_USER="${WEB_USER:-www-data}"
WEB_GROUP="${WEB_GROUP:-www-data}"

ROOT_FILES=("admin.php" "index.php" "functions.php" "app.js" "style.css")
DIRS=("inc" "assets")
PRESERVE_FILES=("config.json" "cache.json" "logo.png")
PRESERVE_DIRS=("cache")

log()  { printf '[update] %s\n' "$*"; }
warn() { printf '[update][WARN] %s\n' "$*" >&2; }
die()  { printf '[update][ERR] %s\n' "$*" >&2; exit 1; }

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Brak wymaganego narzędzia: '$1'."
}

fetch_url() {
  local url="$1"
  local out="$2"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --connect-timeout 10 --max-time 60 -H "User-Agent: BeerWallTV-Updater" "$url" -o "$out"
  elif command -v wget >/dev/null 2>&1; then
    wget -q -T 30 --header="User-Agent: BeerWallTV-Updater" "$url" -O "$out"
  else
    die "Brak 'curl' ani 'wget' do pobrania aktualizacji."
  fi
}

require_cmd tar
require_cmd mktemp

TARGET_DIR="$(cd "$TARGET_DIR" && pwd)"
[[ -d "$TARGET_DIR" ]] || die "Katalog docelowy nie istnieje: $TARGET_DIR"

TMP_DIR="$(mktemp -d /tmp/beer_wall_update.XXXXXX)"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

VERSION_JSON="${TMP_DIR}/version.json"
ARCHIVE_URL=""
TARGET_VER=""

# 1. Ustalenie źródła paczki (.tar.gz)
if [[ -n "$REF_OVERRIDE" ]]; then
  if [[ "$REF_OVERRIDE" == http://* || "$REF_OVERRIDE" == https://* ]]; then
    ARCHIVE_URL="$REF_OVERRIDE"
  else
    ARCHIVE_URL="https://github.com/${REPO}/archive/refs/heads/${REF_OVERRIDE}.tar.gz"
  fi
  log "Pobieranie paczki z podanego źródła: $ARCHIVE_URL"
else
  VERSION_URL="https://raw.githubusercontent.com/${REPO}/refs/heads/${BRANCH}/version.json"
  log "Sprawdzanie version.json: $VERSION_URL"
  if fetch_url "$VERSION_URL" "$VERSION_JSON"; then
    if command -v php >/dev/null 2>&1; then
      ARCHIVE_URL="$(php -r '
        $d = json_decode(@file_get_contents($argv[1]), true);
        echo is_array($d) ? trim((string)($d["archive_url"] ?? "")) : "";
      ' "$VERSION_JSON")"
      TARGET_VER="$(php -r '
        $d = json_decode(@file_get_contents($argv[1]), true);
        echo is_array($d) ? trim((string)($d["version"] ?? "")) : "";
      ' "$VERSION_JSON")"
    elif command -v python3 >/dev/null 2>&1; then
      ARCHIVE_URL="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("archive_url","").strip())' "$VERSION_JSON")"
      TARGET_VER="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("version","").strip())' "$VERSION_JSON")"
    fi
  fi

  if [[ -z "$ARCHIVE_URL" ]]; then
    warn "Nie udało się odczytać archive_url z version.json — używam paczki gałęzi ${BRANCH}."
    ARCHIVE_URL="https://github.com/${REPO}/archive/refs/heads/${BRANCH}.tar.gz"
  fi
  log "Docelowa wersja: ${TARGET_VER:-nieznana} | URL: $ARCHIVE_URL"
fi

ARCHIVE_FILE="${TMP_DIR}/package.tar.gz"
EXTRACT_DIR="${TMP_DIR}/extracted"
mkdir -p "$EXTRACT_DIR"

log "Pobieranie archiwum..."
fetch_url "$ARCHIVE_URL" "$ARCHIVE_FILE"

log "Rozpakowywanie archiwum..."
tar -xzf "$ARCHIVE_FILE" -C "$EXTRACT_DIR"

# Obsługa archiwów z pojedynczym katalogiem głównym (np. beer_wall_tv-main/ lub release.sh)
SRC_ROOT="$EXTRACT_DIR"
mapfile -t TOP_ENTRIES < <(find "$EXTRACT_DIR" -mindepth 1 -maxdepth 1)
if [[ ${#TOP_ENTRIES[@]} -eq 1 && -d "${TOP_ENTRIES[0]}" ]]; then
  SRC_ROOT="${TOP_ENTRIES[0]}"
fi

# 2. Backup plików konfiguracyjnych / cache przed nadpisaniem
BACKUP_DIR="${TMP_DIR}/backup"
mkdir -p "$BACKUP_DIR"

for f in "${PRESERVE_FILES[@]}"; do
  if [[ -f "${TARGET_DIR}/$f" ]]; then
    cp -p "${TARGET_DIR}/$f" "${BACKUP_DIR}/$f"
  fi
done

# 3. Kopiowanie nowych plików i katalogów aplikacji
COPIED=0

for f in "${ROOT_FILES[@]}"; do
  if [[ -f "${SRC_ROOT}/$f" ]]; then
    cp -f "${SRC_ROOT}/$f" "${TARGET_DIR}/$f"
    COPIED=$((COPIED + 1))
  else
    warn "Brak pliku w paczce: $f"
  fi
done

for d in "${DIRS[@]}"; do
  if [[ -d "${SRC_ROOT}/$d" ]]; then
    rm -rf "${TARGET_DIR}/$d"
    cp -R "${SRC_ROOT}/$d" "${TARGET_DIR}/$d"
    COPIED=$((COPIED + 1))
  else
    warn "Brak katalogu w paczce: $d"
  fi
done

# 4. Przywrócenie zachowanych plików (jeśli archiwum by je zawierało)
for f in "${PRESERVE_FILES[@]}"; do
  if [[ -f "${BACKUP_DIR}/$f" ]]; then
    cp -p "${BACKUP_DIR}/$f" "${TARGET_DIR}/$f"
  fi
done

# Upewnienie się, że katalog cache/ i podkatalog logos/ istnieją
mkdir -p "${TARGET_DIR}/cache/logos" "${TARGET_DIR}/cache/update_tmp"

# 5. Ustawienie uprawnień (z bezpiecznym fallbackiem gdy brak root/chown)
log "Ustawianie uprawnień w ${TARGET_DIR}..."

if [[ "$(id -u)" -eq 0 ]] && getent passwd "$WEB_USER" >/dev/null 2>&1 && getent group "$WEB_GROUP" >/dev/null 2>&1; then
  chown -R "${WEB_USER}:${WEB_GROUP}" "$TARGET_DIR"
else
  warn "Brak uprawnień root lub użytkownika ${WEB_USER}:${WEB_GROUP} — pomijam chown."
fi

# Katalogi: 755, pliki: 644 (z zachowaniem wykonalności dla skryptów .sh)
find "$TARGET_DIR" -type d -exec chmod 755 {} +
find "$TARGET_DIR" -type f -exec chmod 644 {} +

for script in "release.sh" "update.sh"; do
  if [[ -f "${TARGET_DIR}/${script}" ]]; then
    chmod 755 "${TARGET_DIR}/${script}"
  fi
done

# Katalog cache/ musi być zapisywalny dla serwera WWW
for p_dir in "${PRESERVE_DIRS[@]}"; do
  if [[ -d "${TARGET_DIR}/${p_dir}" ]]; then
    chmod -R 775 "${TARGET_DIR}/${p_dir}"
  fi
done

# 6. Szybki test składni PHP (jeśli dostępne)
if command -v php >/dev/null 2>&1; then
  log "Weryfikacja składni PHP..."
  php -l "${TARGET_DIR}/functions.php" >/dev/null
  php -l "${TARGET_DIR}/index.php" >/dev/null
  if [[ -f "${TARGET_DIR}/admin.php" ]]; then
    php -l "${TARGET_DIR}/admin.php" >/dev/null
  fi
  find "${TARGET_DIR}/inc" -maxdepth 1 -name '*.php' -exec php -l {} + >/dev/null
fi

log "Zakończono pomyślnie (zaktualizowano ${COPIED} elementów)."
