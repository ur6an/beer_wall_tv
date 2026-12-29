#!/usr/bin/env bash
set -euo pipefail

REPO="${REPO:-ur6an/beer_wall_tv}"
BRANCH="${BRANCH:-main}"
TARGET_DIR="${1:-$(pwd)}"
REF_OVERRIDE="${2:-}"

WEB_USER="${WEB_USER:-www-data}"
WEB_GROUP="${WEB_GROUP:-www-data}"

JP2_IMAGE_URL="${JP2_IMAGE_URL:-https://i.ebayimg.com/images/g/hiEAAOSwCQpjXUIE/s-l1200.jpg}"
JP2_IMAGE_REL="${JP2_IMAGE_REL:-assets/img/2137.jpg}"

ROOT_FILES=("admin.php" "turniej.php" "index.php" "functions.php" "app.js" "style.css" "update.sh" "version.json")
DIRS=("inc" "assets")
PRESERVE_FILES=("config.json" "cache.json" "logo.png")
PRESERVE_DIRS=("cache" "data")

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

# Jeśli użytkownik nie ma jeszcze własnego data/tournament.json, zainicjuj go z paczki
if [[ ! -f "${TARGET_DIR}/data/tournament.json" && -f "${SRC_ROOT}/data/tournament.json" ]]; then
  cp -f "${SRC_ROOT}/data/tournament.json" "${TARGET_DIR}/data/tournament.json"
  log "Zainicjowano data/tournament.json z paczki."
fi

# Usuń nieaktualny cache sprawdzania wersji z panelu admina
rm -f "${TARGET_DIR}/cache/update_check.json"

ensure_jp2_image() {
  local target="${TARGET_DIR}/${JP2_IMAGE_REL}"
  local target_dir
  target_dir="$(dirname "$target")"

  mkdir -p "$target_dir"

  if [[ -s "$target" ]]; then
    log "Obrazek 21:37 już istnieje: ${target}"
    return 0
  fi

  log "Pobieranie obrazka 21:37 do ${target}..."
  local tmp_img="${TMP_DIR}/jp2_image.tmp"

  if fetch_url "$JP2_IMAGE_URL" "$tmp_img" && [[ -s "$tmp_img" ]]; then
    if command -v file >/dev/null 2>&1 && ! file -b "$tmp_img" | grep -qiE 'jpeg|jpg|png|webp|image'; then
      warn "Pobrany plik 21:37 nie wygląda na obrazek — pomijam zapis."
      rm -f "$tmp_img"
      return 0
    fi
    cp -f "$tmp_img" "$target"
    rm -f "$tmp_img"
    log "Zapisano obrazek 21:37: ${target}"
  else
    rm -f "$tmp_img"
    warn "Nie udało się pobrać obrazka 21:37 z ${JP2_IMAGE_URL}"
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

SRC_ROOT="$EXTRACT_DIR"
mapfile -t TOP_ENTRIES < <(find "$EXTRACT_DIR" -mindepth 1 -maxdepth 1)
if [[ ${#TOP_ENTRIES[@]} -eq 1 && -d "${TOP_ENTRIES[0]}" ]]; then
  SRC_ROOT="${TOP_ENTRIES[0]}"
fi
if [[ ! -f "${SRC_ROOT}/functions.php" && -f "${SRC_ROOT}/lamus/functions.php" ]]; then
  SRC_ROOT="${SRC_ROOT}/lamus"
fi
[[ -f "${SRC_ROOT}/functions.php" ]] || die "Archiwum nie zawiera functions.php — przerywam aktualizację."

if command -v php >/dev/null 2>&1; then
  log "Weryfikacja składni PHP w pobranej paczce..."
  find "$SRC_ROOT" -path "${SRC_ROOT}/cache" -prune -o -path "${SRC_ROOT}/dist" -prune -o -name '*.php' -exec php -l {} + >/dev/null
fi

BACKUP_DIR="${TMP_DIR}/backup"
mkdir -p "$BACKUP_DIR"

for f in "${PRESERVE_FILES[@]}"; do
  if [[ -f "${TARGET_DIR}/$f" ]]; then
    cp -p "${TARGET_DIR}/$f" "${BACKUP_DIR}/$f"
  fi
done

for d in "${PRESERVE_DIRS[@]}"; do
  if [[ -d "${TARGET_DIR}/$d" ]]; then
    cp -R -p "${TARGET_DIR}/$d" "${BACKUP_DIR}/$d"
  fi
done

# Zachowaj lokalny assets/img przed podmianą katalogu assets/
if [[ -d "${TARGET_DIR}/assets/img" ]]; then
  mkdir -p "${BACKUP_DIR}/assets_img"
  cp -R -p "${TARGET_DIR}/assets/img/." "${BACKUP_DIR}/assets_img/"
fi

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

for f in "${PRESERVE_FILES[@]}"; do
  if [[ -f "${BACKUP_DIR}/$f" ]]; then
    cp -p "${BACKUP_DIR}/$f" "${TARGET_DIR}/$f"
  fi
done

for d in "${PRESERVE_DIRS[@]}"; do
  if [[ -d "${BACKUP_DIR}/$d" ]]; then
    mkdir -p "${TARGET_DIR}/$d"
    cp -R -p "${BACKUP_DIR}/$d/." "${TARGET_DIR}/$d/"
  fi
done

if [[ -d "${BACKUP_DIR}/assets_img" ]]; then
  mkdir -p "${TARGET_DIR}/assets/img"
  cp -R -p "${BACKUP_DIR}/assets_img/." "${TARGET_DIR}/assets/img/"
fi

mkdir -p "${TARGET_DIR}/cache/logos" "${TARGET_DIR}/cache/update_tmp" "${TARGET_DIR}/data" "${TARGET_DIR}/assets/img"

# Zawsze aktualizuj wzorzec domyślnych cytatów z paczki (jeśli jest)
if [[ -f "${SRC_ROOT}/data/quotes.default.json" ]]; then
  cp -f "${SRC_ROOT}/data/quotes.default.json" "${TARGET_DIR}/data/quotes.default.json"
  log "Zaktualizowano data/quotes.default.json z paczki."
fi

# Jeśli użytkownik nie ma jeszcze własnego data/quotes.json, zainicjuj go z wzorca
if [[ ! -f "${TARGET_DIR}/data/quotes.json" ]]; then
  if [[ -f "${TARGET_DIR}/data/quotes.default.json" ]]; then
    cp -f "${TARGET_DIR}/data/quotes.default.json" "${TARGET_DIR}/data/quotes.json"
    log "Zainicjowano data/quotes.json z data/quotes.default.json."
  elif [[ -f "${SRC_ROOT}/data/quotes.json" ]]; then
    cp -f "${SRC_ROOT}/data/quotes.json" "${TARGET_DIR}/data/quotes.json"
    log "Zainicjowano data/quotes.json z paczki."
  fi
fi

# Jeśli użytkownik nie ma jeszcze własnego data/tournament.json, zainicjuj go z paczki
if [[ ! -f "${TARGET_DIR}/data/tournament.json" && -f "${SRC_ROOT}/data/tournament.json" ]]; then
  cp -f "${SRC_ROOT}/data/tournament.json" "${TARGET_DIR}/data/tournament.json"
  log "Zainicjowano data/tournament.json z paczki."
fi

# Usuń nieaktualny cache sprawdzania wersji z panelu admina
rm -f "${TARGET_DIR}/cache/update_check.json"

ensure_jp2_image

log "Ustawianie uprawnień w ${TARGET_DIR}..."

if [[ "$(id -u)" -eq 0 ]] && getent passwd "$WEB_USER" >/dev/null 2>&1 && getent group "$WEB_GROUP" >/dev/null 2>&1; then
  chown -R "${WEB_USER}:${WEB_GROUP}" "$TARGET_DIR"
else
  warn "Brak uprawnień root lub użytkownika ${WEB_USER}:${WEB_GROUP} — pomijam chown."
fi

find "$TARGET_DIR" -type d -exec chmod 755 {} +
find "$TARGET_DIR" -type f -exec chmod 644 {} +

for script in "release.sh" "update.sh"; do
  if [[ -f "${TARGET_DIR}/${script}" ]]; then
    chmod 755 "${TARGET_DIR}/${script}"
  fi
done

for p_dir in "${PRESERVE_DIRS[@]}"; do
  if [[ -d "${TARGET_DIR}/${p_dir}" ]]; then
    find "${TARGET_DIR}/${p_dir}" -type d -exec chmod 775 {} +
    find "${TARGET_DIR}/${p_dir}" -type f -exec chmod 664 {} +
  fi
done

if command -v php >/dev/null 2>&1; then
  log "Weryfikacja składni PHP..."
  find "$TARGET_DIR" -path "${TARGET_DIR}/cache" -prune -o -path "${TARGET_DIR}/dist" -prune -o -name '*.php' -exec php -l {} + >/dev/null
fi

log "Zakończono pomyślnie (zaktualizowano ${COPIED} elementów)."
