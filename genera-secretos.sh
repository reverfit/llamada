#!/bin/bash
# Lee config.env y escribe:
#   Llamada/Secretos.swift  (no va a git): URL y clave pública de Supabase, secreto de la app y tu nombre para el saludo.
#   supabase-listo.sql      (no va a git): las tablas y funciones, con la huella de tu secreto, para pegar en Supabase.
set -e
cd "$(dirname "$0")"
[ -f config.env ] || { echo "Falta config.env: copia config.example.env y rellénalo."; exit 1; }
v() { grep "^$1=" config.env | head -1 | cut -d= -f2- | sed -e 's/^"//' -e 's/"$//'; }
URL=$(v SUPABASE_URL); ANON=$(v SUPABASE_ANON_KEY); SEC=$(v APP_SECRET); NOM=$(v NOMBRE); SAL=$(v SALUDO)
SAL=${SAL:-$NOM}
if [ -z "$SEC" ]; then
  SEC=$(openssl rand -hex 32)
  echo "APP_SECRET=$SEC" >> config.env
  echo "Secreto nuevo creado y guardado en config.env"
fi
cat > Llamada/Secretos.swift <<X
enum Secretos {
    static let url = "$URL"
    static let anon = "$ANON"
    static let secreto = "$SEC"
    static let saludo = "$SAL"
}
X
HUELLA=$(printf %s "$SEC" | shasum -a 256 | cut -d' ' -f1)
for f in supabase.sql supabase-2.sql supabase-3.sql supabase-4.sql supabase-5.sql supabase-6.sql; do cat "$f"; echo; done \
  | sed "s/__HUELLA_DEL_SECRETO__/$HUELLA/g" > supabase-listo.sql
echo "Escritos Llamada/Secretos.swift y supabase-listo.sql"
