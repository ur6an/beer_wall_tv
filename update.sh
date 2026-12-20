#!/usr/bin/env bash
set -euo pipefail

REPO="${REPO:-ur6an/beer_wall_tv}"
BRANCH="${BRANCH:-main}"
TARGET_DIR="${1:-$(pwd)}"
REF_OVERRIDE="${2:-}"

WEB_USER="${WEB_USER:-www-data}"
WEB_GROUP="${WEB_GROUP:-www-data}"

JP2_PAGE_URL="${JP2_PAGE_URL:-https://cdn.galleries.smcloud.net/t/galleries/gf-7w9w-6S5d-RD3H_papiez-994x828.webp}"
JP2_REL_PATH="assets/img/2137.jpg"

ROOT_FILES=("admin.php" "index.php" "functions.php" "app.js" "style.css" "update.sh")
DIRS=("inc" "assets")
PRESERVE_FILES=("config.json" "cache.json" "logo.png")
PRESERVE_DIRS=("cache" "assets/img")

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

is_image_file() {
  local file="$1"
  [[ -f "$file" && -s "$file" ]] || return 1

  if command -v file >/dev/null 2>&1; then
    file -b --mime-type "$file" 2>/dev/null | grep -Eq '^image/(jpeg|jpg|png|webp|gif)'
    return $?
  fi

  local magic
  magic="$(head -c 4 "$file" | od -An -tx1 | tr -d ' \n')"
  case "$magic" in
    ffd8ff*|89504e47*|47494638*) return 0 ;;
    52494646*) grep -q "WEBP" "$file" 2>/dev/null && return 0 ;;
  esac
  return 1
}

download_jp2_image() {
  local dest="$1"
  local tmp_page="${TMP_DIR}/jp2_page.html"
  local tmp_img="${TMP_DIR}/jp2_img.bin"
  local img_url=""

  mkdir -p "$(dirname "$dest")"

  if [[ "$JP2_PAGE_URL" =~ \.(jpe?g|png|webp|gif)(\?.*)?$ ]]; then
    img_url="$JP2_PAGE_URL"
  elif fetch_url "$JP2_PAGE_URL" "$tmp_page" 2>/dev/null; then
    if command -v php >/dev/null 2>&1; then
      img_url="$(php -r '
        $html = @file_get_contents($argv[1]);
        $base = $argv[2];
        if (!$html) exit(0);
        if (preg_match("/<meta[^>]+property=[\"'\'']og:image[\"'\''][^>]+content=[\"'\'']([^\"'\'']+)[\"'\'']/i", $html, $m)) {
            $u = html_entity_decode($m[1], ENT_QUOTES);
        } elseif (preg_match_all("/<img[^>]+src=[\"'\'']([^\"'\'']+)[\"'\'']/i", $html, $ms) && !empty($ms[1])) {
            $u = "";
            foreach ($ms[1] as $cand) {
                $cand = html_entity_decode($cand, ENT_QUOTES);
                if (preg_match("/(logo|icon|avatar|emoji|svg|spinner)/i", $cand)) continue;
                $u = $cand;
                break;
            }
        } else {
            $u = "";
        }
        if ($u === "") exit(0);
        if (str_starts_with($u, "//")) $u = "https:" . $u;
        elseif (str_starts_with($u, "/")) {
            $p = parse_url($base);
            $u = ($p["scheme"] ?? "https") . "://" . ($p["host"] ?? "") . $u;
        }
        echo trim($u);
      ' "$tmp_page" "$JP2_PAGE_URL")"
    fi
  fi

  if [[ -n "$img_url" ]] && fetch_url "$img_url" "$tmp_img" 2>/dev/null && is_image_file "$tmp_img"; then
    cp -f "$tmp_img" "$dest"
    log "Pobrano obrazek 21:37 z: $img_url"
    return 0
  fi

  warn "Nie udało się pobrać obrazka 21:37 ze strony ${JP2_PAGE_URL} — zachowuję istniejący plik (jeśli jest)."
  return 1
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

BACKUP_DIR="${TMP_DIR}/backup"
mkdir -p "$BACKUP_DIR"

for f in "${PRESERVE_FILES[@]}"; do
  if [[ -f "${TARGET_DIR}/$f" ]]; then
    cp -p "${TARGET_DIR}/$f" "${BACKUP_DIR}/$f"
  fi
done

for d in "${PRESERVE_DIRS[@]}"; do
  if [[ -d "${TARGET_DIR}/$d" ]]; then
    mkdir -p "${BACKUP_DIR}/$d"
    cp -a "${TARGET_DIR}/$d/." "${BACKUP_DIR}/$d/" 2>/dev/null || true
  fi
done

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
    cp -a "${BACKUP_DIR}/$d/." "${TARGET_DIR}/$d/" 2>/dev/null || true
  fi
done

mkdir -p "${TARGET_DIR}/cache/logos" "${TARGET_DIR}/cache/update_tmp" "${TARGET_DIR}/assets/img"

if [[ ! -f "${TARGET_DIR}/${JP2_REL_PATH}" ]] || ! is_image_file "${TARGET_DIR}/${JP2_REL_PATH}"; then
  download_jp2_image "${TARGET_DIR}/${JP2_REL_PATH}" || true
fi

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

for p_dir in "cache"; do
  if [[ -d "${TARGET_DIR}/${p_dir}" ]]; then
    chmod -R 775 "${TARGET_DIR}/${p_dir}"
  fi
done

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
