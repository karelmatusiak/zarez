#!/bin/zsh
# Sestaví Zářez.app do složky build.noindex/ (přípona .noindex: Spotlight ani Launchpad ji neukazují vedle nainstalované aplikace)
#   ·  Builds Zářez.app into build.noindex/ (hidden from Spotlight and Launchpad)
# Podepisuje certifikátem Developer ID, pokud je v Klíčence (macOS si pak pamatuje oprávnění).
# Jiný certifikát: SIGN_ID="Apple Development: …" ./build.sh   ·   bez podpisu: SIGN_ID=- ./build.sh
set -euo pipefail
cd "$(dirname "$0")"
# UNIVERSAL=1 → jedna aplikace pro Apple Silicon i Intel
if [[ "${UNIVERSAL:-0}" == "1" ]]; then
  swift build -c release --arch arm64 --arch x86_64
  BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/Zarez"
else
  # vývojové sestavení: s ladicími příkazy (Zarez --show …); vydání (UNIVERSAL=1) je nemá
  swift build -c release -Xswiftc -DZAREZ_DEV
  BIN=".build/release/Zarez"
fi
APP="build.noindex/Zářez.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Zarez"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp THIRD_PARTY_NOTICES.md "$APP/Contents/Resources/THIRD_PARTY_NOTICES.md"
cp LICENSE "$APP/Contents/Resources/LICENSE.txt"

ID="${SIGN_ID:-$(security find-identity -v -p codesigning | sed -nE 's/.*"(Developer ID Application:[^"]+)".*/\1/p' | head -1)}"
if [[ -z "$ID" || "$ID" == "-" ]]; then
  codesign --force --deep -s - "$APP" >/dev/null
  echo "Podpis: provizorní (ad-hoc) – macOS se po každém sestavení znovu zeptá na oprávnění."
else
  codesign --force --options runtime --timestamp --entitlements Resources/Zarez.entitlements -s "$ID" "$APP"
  echo "Podpis: $ID"
fi
echo "Hotovo / Done: $APP"
