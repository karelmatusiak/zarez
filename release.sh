#!/bin/zsh
# Vydání Zářezu: univerzální build → podpis Developer ID → DMG → notarizace Apple → update.json
#
# Jednorázová příprava notarizace (zadáte své Apple ID a heslo pro aplikace z appleid.apple.com):
#   xcrun notarytool store-credentials zarez-notary --apple-id VAS@EMAIL --team-id 5B9SH9Y572
#
# Použití:  ./release.sh                       (adresa ke stažení se vezme z DOWNLOAD_BASE)
#           DOWNLOAD_BASE="https://vas-web.cz/zarez" ./release.sh
set -euo pipefail
cd "$(dirname "$0")"

PROFILE="${NOTARY_PROFILE:-zarez-notary}"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
DMG="dist/Zarez-$VERSION.dmg"
ID=$(security find-identity -v -p codesigning | sed -nE 's/.*"(Developer ID Application:[^"]+)".*/\1/p' | head -1)
[[ -n "$ID" ]] || { echo "Chybí certifikát Developer ID Application."; exit 1; }

echo "▶︎ Sestavuji Zářez $VERSION (Apple Silicon + Intel)…"
UNIVERSAL=1 SIGN_ID="$ID" ./build.sh
codesign --verify --deep --strict "build.noindex/Zářez.app"

echo "▶︎ Vytvářím DMG…"
mkdir -p dist
STAGE=$(mktemp -d)
cp -R "build.noindex/Zářez.app" "$STAGE/"
ln -s /Applications "$STAGE/Aplikace (Applications)"
rm -f "$DMG"
hdiutil create -volname "Zářez $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null
rm -rf "$STAGE"
codesign --force --timestamp -s "$ID" "$DMG"

if xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1; then
  echo "▶︎ Notarizace u Applu (obvykle 1–5 min)…"
  xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait
  xcrun stapler staple "$DMG"
  spctl --assess --type open --context context:primary-signature -v "$DMG" && echo "✅ Gatekeeper: OK"
else
  echo "⚠️  Notarizace přeskočena – chybí profil '$PROFILE'. Spusťte jednou:"
  echo "    xcrun notarytool store-credentials $PROFILE --apple-id VAS@EMAIL --team-id 5B9SH9Y572"
fi

BASE="${DOWNLOAD_BASE:-https://example.com/zarez}"
cat > dist/update.json <<JSON
{
  "version": "$VERSION",
  "url": "$BASE/Zarez-$VERSION.dmg",
  "notes_cs": "Opravy a vylepšení.",
  "notes_en": "Fixes and improvements."
}
JSON
# Webová stránka ke stažení (verze se doplní automaticky)
sed -E "s/Zarez-[0-9.]+\.dmg/Zarez-$VERSION.dmg/g; s/Verze [0-9.]+ ·/Verze $VERSION ·/; s/Version [0-9.]+ ·/Version $VERSION ·/" web/index.html > dist/index.html
cp web/icon.png web/favicon.png dist/
echo "✅ Hotovo: složka dist/ – nahrajte celý její obsah na web ($DMG, $(du -h "$DMG" | cut -f1))"
