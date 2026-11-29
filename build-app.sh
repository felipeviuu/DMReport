#!/bin/zsh
# Compila DMReport y crea dist/DMReport.app (y dist/DMReport.zip para compartir).
#
# Firma, en este orden de preferencia:
#   1. "Developer ID Application" → firma para distribuir + notarización (si hay perfil de notarytool).
#   2. "Apple Development"        → firma válida para usarla en tus Macs.
#   3. Ad hoc                     → sin certificado.
#
# Variables opcionales:
#   SIGN_IDENTITY="Developer ID Application: Nombre (TEAMID)"   fuerza un certificado
#   NOTARY_PROFILE=DMReport                                     perfil guardado con `xcrun notarytool store-credentials`
#   VERSION=1.0.0
set -e
cd "$(dirname "$0")"

APP_NAME="DMReport"
BUNDLE_ID="io.github.felipeviuu.DMReport"
VERSION="${VERSION:-1.0.0}"
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
NOTARY_PROFILE="${NOTARY_PROFILE:-DMReport}"

swift build -c release

APP="dist/$APP_NAME.app"
rm -rf "$APP" "dist/Reportes Video.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/ReportesVideo "$APP/Contents/MacOS/$APP_NAME"
cp Assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>CFBundleDevelopmentRegion</key><string>es</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>© 2026 felipeviuu · Licencia MIT</string>
</dict></plist>
PLIST

# --- Elegir certificado ---------------------------------------------------
valid_identity() {   # primer certificado vigente cuyo nombre empiece con $1
  security find-identity -v -p codesigning | grep -o "\"$1[^\"]*\"" | tr -d '"' | while read -r name; do
    if security find-certificate -c "$name" -p 2>/dev/null | openssl x509 -noout -checkend 0 >/dev/null 2>&1; then
      echo "$name"; break
    fi
  done
}

IDENTITY="${SIGN_IDENTITY:-}"
[[ -z "$IDENTITY" ]] && IDENTITY="$(valid_identity 'Developer ID Application')"
[[ -z "$IDENTITY" ]] && IDENTITY="$(valid_identity 'Apple Development')"

if [[ -n "$IDENTITY" ]]; then
  echo "Firmando con: $IDENTITY"
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
else
  echo "Sin certificado: firma ad hoc"
  codesign --force --sign - "$APP"
fi
codesign --verify --strict --verbose=1 "$APP"

# --- Zip para compartir y notarización (solo con Developer ID) -----------
ZIP="dist/$APP_NAME.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

if [[ "$IDENTITY" == "Developer ID Application"* ]]; then
  if xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
    echo "Notarizando con el perfil '$NOTARY_PROFILE' (puede tardar unos minutos)…"
    xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$APP"
    rm -f "$ZIP"; ditto -c -k --keepParent "$APP" "$ZIP"
    spctl --assess --type execute --verbose "$APP"
  else
    echo "Aviso: no hay perfil de notarización '$NOTARY_PROFILE'. Créalo una vez con:"
    echo "  xcrun notarytool store-credentials $NOTARY_PROFILE --apple-id <tu Apple ID> --team-id <TEAMID>"
  fi
fi

echo "Listo: $APP  ($ZIP)"
