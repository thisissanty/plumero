#!/bin/bash
# Compila Plumero y arma dist/Plumero.app, un .zip y un .dmg para compartir.
set -euo pipefail
cd "$(dirname "$0")"
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Recursos/Info.plist)
APP=dist/Plumero.app
rm -rf dist && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

ARCHS="--arch arm64 --arch x86_64"
swift build -c release $ARCHS 2>&1 | grep -E "error|Build complete" || true
cp "$(swift build -c release $ARCHS --show-bin-path 2>/dev/null)/Plumero" "$APP/Contents/MacOS/Plumero"
lipo -info "$APP/Contents/MacOS/Plumero"
cp Recursos/Info.plist "$APP/Contents/Info.plist"

# Ícono
TMP=$(mktemp -d)
swift Recursos/icono.swift "$TMP/icono.png"
mkdir "$TMP/Plumero.iconset"
for s in 16 32 128 256 512; do
    sips -z $s $s "$TMP/icono.png" --out "$TMP/Plumero.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) "$TMP/icono.png" --out "$TMP/Plumero.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$TMP/Plumero.iconset" -o "$APP/Contents/Resources/Plumero.icns"
cp "$TMP/icono.png" Recursos/icono.png

# Firma local (sin cuenta de desarrollador de Apple)
codesign --force --deep --sign - "$APP"

ditto -c -k --keepParent "$APP" "dist/Plumero-$VERSION.zip"
STAGE="$TMP/dmg" && mkdir "$STAGE" && cp -R "$APP" "$STAGE/" && ln -s /Applications "$STAGE/Aplicaciones"
hdiutil create -volname "Plumero" -srcfolder "$STAGE" -ov -format UDZO "dist/Plumero-$VERSION.dmg" >/dev/null
rm -rf "$TMP"
ls -lh dist
