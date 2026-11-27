#!/bin/zsh
# Compila la app y crea "Reportes Video.app" en la carpeta dist/.
set -e
cd "$(dirname "$0")"
swift build -c release
APP="dist/Reportes Video.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/ReportesVideo "$APP/Contents/MacOS/ReportesVideo"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Reportes Video</string>
  <key>CFBundleDisplayName</key><string>Reportes Video</string>
  <key>CFBundleIdentifier</key><string>com.local.reportesvideo</string>
  <key>CFBundleExecutable</key><string>ReportesVideo</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleDevelopmentRegion</key><string>es</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --deep --sign - "$APP"
echo "Listo: $APP"
