#!/bin/zsh
# ─────────────────────────────────────────────────────────────────────────────
# Zářez – vydání nové verze jedním příkazem
#
#   ./publish.sh 1.0.1 "Co je nového česky" "What's new in English"
#
# Co udělá:
#   1. nastaví verzi v Resources/Info.plist
#   2. sestaví, podepíše a notarizuje DMG (./release.sh)
#   3. zkopíruje DMG + update.json do webu JinyUhel (public/downloads/zarez/)
#      a upraví verzi a velikost v src/lib/zarez.ts
#   4. po potvrzení: commit + push do větve „aplikace“ a nasazení na Cloudflare Pages
#   5. ověří, že jinyuhel.cz hlásí novou verzi
#
# Volby:
#   --dry-run     vše připraví, ale nic necommituje, nepushne ani nenasadí
#   --skip-build  nepřestavuje aplikaci, použije hotový dist/ (jen pro testování)
#   --yes         nebude se ptát na potvrzení
#
# Web: WEB_REPO (výchozí ~/Documents/zálohy/JinyUhel, pak ~/Documents/JinyUhel) – když chybí, naklonuje se z GitHubu.
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail
cd "$(dirname "$0")"
ZAREZ_DIR="$PWD"

DRY_RUN=0; SKIP_BUILD=0; ASSUME_YES=0; ARGS=()
for a in "$@"; do
  case "$a" in
    --dry-run) DRY_RUN=1 ;;
    --skip-build) SKIP_BUILD=1 ;;
    --yes|-y) ASSUME_YES=1 ;;
    *) ARGS+=("$a") ;;
  esac
done
VERSION="${ARGS[1]:-}"
NOTES_CS="${ARGS[2]:-Opravy a vylepšení.}"
NOTES_EN="${ARGS[3]:-Fixes and improvements.}"

if [[ -z "${WEB_REPO:-}" ]]; then
  WEB_REPO="$HOME/Documents/JinyUhel"
  [[ -d "$HOME/Documents/zálohy/JinyUhel/.git" ]] && WEB_REPO="$HOME/Documents/zálohy/JinyUhel"
fi
WEB_BRANCH="aplikace"
BASE_URL="https://jinyuhel.cz/downloads/zarez"
PLIST="Resources/Info.plist"

step() { print -P "\n%F{208}▶︎ $1%f"; }
die()  { print -P "%F{red}✖ $1%f" >&2; exit 1; }
ok()   { print -P "%F{green}✓ $1%f"; }

# Node + pnpm (stejně jako scripts/start-local.sh v repozitáři webu)
for d in "$HOME/.cache/codex-runtimes/codex-primary-runtime/dependencies/node/bin" \
         "$HOME/.cache/codex-runtimes/codex-primary-runtime/dependencies/bin/fallback" \
         "$HOME/.local/node/bin" /opt/homebrew/bin /usr/local/bin; do
  [[ -d "$d" ]] && export PATH="$d:$PATH"
done

CURRENT=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PLIST")
[[ -n "$VERSION" ]] || die "Zadej verzi, např.:  ./publish.sh 1.0.1 \"Co je nového\" \"What's new\"   (teď je $CURRENT)"
[[ "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || die "Verze musí mít tvar X.Y.Z (např. 1.0.1)"

# ── Kontroly předem ──────────────────────────────────────────────────────────
step "Kontroluji nástroje a web"
command -v node >/dev/null || die "Chybí Node.js (potřeba pro sestavení webu)."
command -v pnpm >/dev/null || die "Chybí pnpm (corepack enable)."
if [[ ! -d "$WEB_REPO/.git" ]]; then
  command -v gh >/dev/null || die "Web není v $WEB_REPO a chybí gh pro naklonování."
  step "Klonuji web do $WEB_REPO"
  gh repo clone karelmatusiak/JinyUhel "$WEB_REPO" -- --branch "$WEB_BRANCH"
fi
cd "$WEB_REPO"
[[ -z "$(git status --porcelain)" ]] || die "Ve webu $WEB_REPO jsou neuložené změny. Ulož je nebo zahoď a zkus znovu."
git fetch -q origin "$WEB_BRANCH"
git checkout -q "$WEB_BRANCH"
git merge -q --ff-only "origin/$WEB_BRANCH" || die "Větev $WEB_BRANCH ve webu se rozešla s GitHubem – vyřeš ručně."
[[ -d node_modules ]] || pnpm install --frozen-lockfile
pnpm exec wrangler whoami 2>&1 | grep -q "You are logged in" || {
  [[ $DRY_RUN == 1 ]] && print "  (Cloudflare nepřihlášen – v dry-runu nevadí)" || die "Cloudflare: spusť nejdřív  cd $WEB_REPO && pnpm exec wrangler login"
}
cd "$ZAREZ_DIR"
ok "Web: $WEB_REPO (větev $WEB_BRANCH, aktuální)"

# ── 1. Verze ─────────────────────────────────────────────────────────────────
if [[ "$VERSION" != "$CURRENT" ]]; then
  step "Nastavuji verzi $CURRENT → $VERSION"
  IFS=. read -r MA MI PA <<< "$VERSION"
  BUILD=$(( MA * 10000 + MI * 100 + PA ))
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" "$PLIST"
else
  print "  Verze zůstává $VERSION"
fi

# ── 2. Sestavení + notarizace ────────────────────────────────────────────────
DMG="dist/Zarez-$VERSION.dmg"
if [[ $SKIP_BUILD == 1 ]]; then
  [[ -f "$DMG" ]] || die "--skip-build: chybí $DMG"
  print "  Přeskakuji sestavení, používám $DMG"
else
  step "Sestavuji a notarizuji (několik minut)"
  DOWNLOAD_BASE="$BASE_URL" ./release.sh
fi
spctl -a -t open --context context:primary-signature "$DMG" 2>/dev/null \
  && ok "DMG je notarizovaný" \
  || { [[ $SKIP_BUILD == 1 || $DRY_RUN == 1 ]] && print "  ⚠️  DMG není notarizovaný (u testu nevadí)" || die "DMG neprošel kontrolou Gatekeeper"; }

# update.json s poznámkami k vydání a SHA-256 DMG (aplikace od 1.5 ho při samoinstalaci ověřuje)
SHA=$(shasum -a 256 "$DMG" | cut -d' ' -f1)
python3 - "$VERSION" "$BASE_URL" "$NOTES_CS" "$NOTES_EN" "$SHA" > dist/update.json <<'PY'
import json, sys
v, base, cs, en, sha = sys.argv[1:6]
print(json.dumps({"version": v, "url": f"{base}/Zarez-{v}.dmg", "sha256": sha, "notes_cs": cs, "notes_en": en}, ensure_ascii=False, indent=2))
PY
SIZE=$(python3 -c "import os,sys; print(f'{os.path.getsize(sys.argv[1])/1e6:.1f}'.replace('.', ','))" "$DMG")

# ── 3. Web ───────────────────────────────────────────────────────────────────
step "Kopíruji do webu ($SIZE MB)"
DL="$WEB_REPO/public/downloads/zarez"
mkdir -p "$DL"
find "$DL" -name 'Zarez-*.dmg' ! -name "Zarez-$VERSION.dmg" -delete
cp "$DMG" "$DL/"
cp dist/update.json "$DL/update.json"
LIB="$WEB_REPO/src/lib/zarez.ts"
sed -i '' -E "s/export const ZAREZ_VERSION = '[^']*';/export const ZAREZ_VERSION = '$VERSION';/" "$LIB"
sed -i '' -E "s/export const ZAREZ_DMG_SIZE = '[^']*';/export const ZAREZ_DMG_SIZE = '$SIZE MB';/" "$LIB"
grep -q "ZAREZ_VERSION = '$VERSION'" "$LIB" || die "Nepodařilo se upravit verzi v $LIB"

cd "$WEB_REPO"
step "Sestavuji web"
pnpm pages:build >/dev/null
ok "Web sestaven"
print "\nZměny ve webu:"; git status --short

if [[ $DRY_RUN == 1 ]]; then
  print -P "\n%F{yellow}Dry-run: nic jsem necommitoval, nepushnul ani nenasadil.%f"
  print "Změny ve webu vrátíš:  cd $WEB_REPO && git checkout -- . && git clean -fd public/downloads"
  exit 0
fi

# ── 4. Potvrzení, GitHub, Cloudflare ─────────────────────────────────────────
if [[ $ASSUME_YES != 1 ]]; then
  print -n "\nZveřejnit Zářez $VERSION na GitHub a jinyuhel.cz? [a/N] "
  read -r answer
  [[ "$answer" == [aAyY]* ]] || die "Zrušeno – nic se nezveřejnilo (změny zůstaly ve $WEB_REPO)."
fi

step "Commit a push do $WEB_BRANCH"
git add public/downloads/zarez src/lib/zarez.ts
git add -u public/downloads/zarez
git commit -q -m "Zářez $VERSION"
git push -q origin "$WEB_BRANCH"
ok "GitHub: $(git rev-parse --short HEAD)"

step "Nasazuji na Cloudflare Pages"
# Astro adaptér přesměrovává wrangler na svou konfiguraci, kterou Pages odmítnou → dočasně odstavit
CFG=".wrangler/deploy/config.json"
[[ -f "$CFG" ]] && mv "$CFG" "$CFG.astro"
trap '[[ -f "$WEB_REPO/$CFG.astro" ]] && mv "$WEB_REPO/$CFG.astro" "$WEB_REPO/$CFG"' EXIT
pnpm exec wrangler pages deploy dist/client --project-name jinyuhel --branch "$WEB_BRANCH" \
  --commit-hash "$(git rev-parse --short HEAD)" --commit-message "Zářez $VERSION" | grep -E "complete|ERROR"

# ── 5. Ověření ───────────────────────────────────────────────────────────────
step "Ověřuji jinyuhel.cz"
sleep 5
LIVE=$(curl -s "$BASE_URL/update.json" | python3 -c "import json,sys; print(json.load(sys.stdin)['version'])")
CODE=$(curl -s -o /dev/null -w "%{http_code}" "$BASE_URL/Zarez-$VERSION.dmg")
[[ "$LIVE" == "$VERSION" && "$CODE" == "200" ]] \
  && ok "Hotovo: jinyuhel.cz nabízí Zářez $VERSION. Aplikace si ho najde do 24 hodin." \
  || die "Web zatím hlásí verzi $LIVE a DMG vrací $CODE – zkontroluj za chvíli znovu."

cd "$ZAREZ_DIR"
print "\nNezapomeň v projektu Zářez uložit změnu verze v $PLIST (git commit)."
