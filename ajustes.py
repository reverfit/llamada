"""Ajustes de Llamada: se leen de config.env (copia de config.example.env), junto a este archivo.

Así ningún programa lleva dentro nombres, rutas ni llaves de nadie.
"""
import os

CARPETA = os.path.dirname(os.path.abspath(__file__))
_ARCHIVO = os.path.join(CARPETA, "config.env")


def _leer():
    v = {}
    if not os.path.exists(_ARCHIVO):
        raise SystemExit(f"Falta {_ARCHIVO}: copia config.example.env a config.env y rellénalo.")
    for linea in open(_ARCHIVO, encoding="utf-8"):
        linea = linea.strip()
        if not linea or linea.startswith("#") or "=" not in linea:
            continue
        k, _, x = linea.partition("=")
        v[k.strip()] = os.path.expanduser(x.strip().strip('"').strip("'"))
    return v


_v = _leer()


def dato(clave, defecto=None):
    x = os.environ.get(clave) or _v.get(clave) or defecto
    if x is None:
        raise SystemExit(f"Falta {clave} en config.env")
    return x


NOMBRE = dato("NOMBRE")                      # cómo te llaman los chats («Ana»)
SALUDO = dato("SALUDO", NOMBRE)              # cómo te saluda la voz («Hola Ana.»)
SUPABASE_URL = dato("SUPABASE_URL").rstrip("/")
SUPABASE_SERVICE_ROLE_KEY = dato("SUPABASE_SERVICE_ROLE_KEY")
APNS_KEY_PATH = dato("APNS_KEY_PATH")        # llave .p8 de los avisos de Apple
APNS_KEY_ID = dato("APNS_KEY_ID")
APPLE_TEAM_ID = dato("APPLE_TEAM_ID")
BUNDLE_ID = dato("BUNDLE_ID")                # p. ej. com.tuempresa.llamada
GOOGLE_TTS_KEY_PATH = dato("GOOGLE_TTS_KEY_PATH", "")   # opcional: voz de Google; sin ella habla el iPhone
LLAMAME = os.path.join(CARPETA, "herramientas", "llamame.py")
