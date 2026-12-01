#!/bin/bash
# Compila Llamada (firma de desarrollo) y la instala en tu iPhone, por cable o por wifi.
#   ./instala.sh          compilar e instalar
#   ./instala.sh compilar solo compilar
set -e
cd "$(dirname "$0")"
. ./comun.sh
IPHONE=$(v IPHONE_UDID)   # sale en: xcrun devicectl list devices
D=${TMPDIR:-/tmp}/llamada-build
export LLAMADA_BUILD=${LLAMADA_BUILD:-1} LLAMADA_ENTORNO=sandbox LLAMADA_APS=development   # firma de desarrollo
./genera-secretos.sh >/dev/null
xcodegen generate >/dev/null
xcodebuild -project Llamada.xcodeproj -scheme Llamada -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "$D" "${A[@]}" -allowProvisioningDeviceRegistration build 2>&1 | grep -E "error:|warning: .*(Llamada/)|BUILD (SUCCEEDED|FAILED)" || true
APP="$D/Build/Products/Release-iphoneos/Llamada.app"
[ -d "$APP" ] || { echo "No se ha compilado"; exit 1; }
[ "$1" = "compilar" ] && exit 0
[ -n "$IPHONE" ] || { echo "Pon IPHONE_UDID en config.env para instalarla"; exit 1; }
xcrun devicectl device install app --device "$IPHONE" "$APP"
