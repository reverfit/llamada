#!/bin/bash
# Compila Llamada (iPhone + Apple Watch) para TestFlight. Uso: ./subir.sh NUMERO_DE_COMPILACION
# Las llamadas usan el servidor de avisos definitivo de Apple (production).
set -e
cd "$(dirname "$0")"
[ -n "$1" ] || { echo "uso: ./subir.sh N"; exit 1; }
. ./comun.sh

# Con Xcode 27 una app sin ciclo de vida por escenas no arranca en iOS 27.
# Llamada es una app SwiftUI (@main App + WindowGroup), que ya va por escenas; si eso cambia, no se sube.
grep -q "^@main" Llamada/LlamadaApp.swift && grep -q "WindowGroup" Llamada/LlamadaApp.swift \
  || { echo "ALTO: Llamada ya no es una app SwiftUI con escenas"; exit 1; }
libre=$(df -k /System/Volumes/Data | awk 'NR==2{print int($4/1048576)}')
[ "$libre" -ge 5 ] || { echo "ALTO: quedan $libre GB libres"; exit 1; }

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export LLAMADA_BUILD=$1 LLAMADA_ENTORNO=production LLAMADA_APS=production
D=${TMPDIR:-/tmp}/llamada-subir
rm -rf "$D"; mkdir -p "$D"
./genera-secretos.sh >/dev/null
xcodegen generate >/dev/null
xcodebuild -project Llamada.xcodeproj -scheme Llamada -destination "generic/platform=iOS" -archivePath "$D/app.xcarchive" "${A[@]}" archive 2>&1 | grep -E "error:|ARCHIVE"
cat > "$D/eo.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string><key>teamID</key><string>$LLAMADA_EQUIPO</string>
<key>signingStyle</key><string>automatic</string><key>destination</key><string>export</string></dict></plist>
P
xcodebuild -exportArchive -archivePath "$D/app.xcarchive" -exportPath "$D/ipa" -exportOptionsPlist "$D/eo.plist" "${A[@]}" 2>&1 | grep -E "error|EXPORT"
ls "$D/ipa"
