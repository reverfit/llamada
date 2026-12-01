# Lo comparten instala.sh y subir.sh: lee config.env y prepara las variables de compilación.
[ -f config.env ] || { echo "Falta config.env: copia config.example.env y rellénalo."; exit 1; }
v() { grep "^$1=" config.env | head -1 | cut -d= -f2- | sed -e 's/^"//' -e 's/"$//' -e "s|^~|$HOME|"; }
export LLAMADA_BUNDLE=$(v BUNDLE_ID) LLAMADA_EQUIPO=$(v APPLE_TEAM_ID)
[ -n "$LLAMADA_BUNDLE" ] && [ -n "$LLAMADA_EQUIPO" ] || { echo "Faltan BUNDLE_ID o APPLE_TEAM_ID en config.env"; exit 1; }
# Llave de App Store Connect (opcional): sin ella, Xcode firma con la cuenta que tengas abierta en Xcode.
A=(-allowProvisioningUpdates)
if [ -n "$(v ASC_KEY_PATH)" ]; then
  A+=(-authenticationKeyPath "$(v ASC_KEY_PATH)" -authenticationKeyID "$(v ASC_KEY_ID)" -authenticationKeyIssuerID "$(v ASC_ISSUER_ID)")
fi
