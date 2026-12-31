#!/bin/bash
# Rade — construit Rade.app (Apple Silicon) avec les Command Line Tools et Rust.
#   bash build_app.sh            → build/Rade.app
#   bash build_app.sh --install  → copie aussi dans ~/Applications
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD="$HERE/build"
APP="$BUILD/Rade.app"
VERSION="0.1.0"

echo "▸ moteur (Rust)"
# les messages d'erreur de Rust citent les sources : sans le dossier de celui qui compile
RUSTFLAGS="--remap-path-prefix=$HERE=rade --remap-path-prefix=$HOME=~" MACOSX_DEPLOYMENT_TARGET=12.3 cargo build --release --offline --quiet --manifest-path "$HERE/moteur/Cargo.toml" -p rade
echo "▸ app (Swift)"
# le lien ne suit pas la bibliothèque Rust : on le refait à chaque fois
rm -f "$(swift build -c release --package-path "$HERE" --show-bin-path)/Rade"
(cd "$HERE" && swift build -c release --product Rade)
BIN="$(swift build -c release --package-path "$HERE" --show-bin-path)/Rade"

echo "▸ bundle"
rm -rf "$APP"
RES="$APP/Contents/Resources"
mkdir -p "$APP/Contents/MacOS" "$RES/Licences"
cp "$HERE/LICENSE" "$RES/Licences/Rade-GPL-3.0.txt"
cp "$HERE/moteur/LICENSE-fm1-emu" "$RES/Licences/fm1-emu-MIT.txt"
cp "$HERE/moteur/ORIGINE.txt" "$RES/Licences/"
cp "$HERE/ressources/"*.json "$RES/"
cp "$BIN" "$APP/Contents/MacOS/Rade"
strip -S "$APP/Contents/MacOS/Rade"      # les infos de débogage citent aussi ces dossiers

echo "▸ icône"
ICONSET="$BUILD/AppIcon.iconset"
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
swiftc -O "$HERE/scripts/make_icon.swift" -o "$BUILD/make_icon" 2>/dev/null
"$BUILD/make_icon" "$BUILD/icon_1024.png" >/dev/null
for s in 16 32 128 256 512; do
    sips -z $s $s "$BUILD/icon_1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    d=$((s * 2))
    sips -z $d $d "$BUILD/icon_1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$RES/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Rade</string>
    <key>CFBundleDisplayName</key><string>Rade</string>
    <key>CFBundleExecutable</key><string>Rade</string>
    <key>CFBundleIdentifier</key><string>com.robotariis.rade</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>LSMinimumSystemVersion</key><string>12.3</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>CFBundleDevelopmentRegion</key><string>fr</string>
    <key>CFBundleDocumentTypes</key>
    <array><dict>
        <key>CFBundleTypeName</key><string>Firmware du FM-1</string>
        <key>CFBundleTypeExtensions</key><array><string>fwsc</string></array>
        <key>CFBundleTypeRole</key><string>Viewer</string>
        <key>LSHandlerRank</key><string>Alternate</string>
    </dict></array>
    <key>NSHumanReadableCopyright</key><string>GPL v3. Émulateur fm1-emu : Joakim Eriksson (MIT). App : Robōtariis.</string>
</dict>
</plist>
PLIST

echo "▸ signature ad-hoc"
codesign --force --deep --sign - "$APP" >/dev/null

if [[ "${1:-}" == "--install" ]]; then
    mkdir -p "$HOME/Applications"
    rm -rf "$HOME/Applications/Rade.app"
    cp -R "$APP" "$HOME/Applications/"
    echo "✓ installé : ~/Applications/Rade.app"
fi
echo "✓ $APP"
