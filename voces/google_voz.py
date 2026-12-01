#!/usr/bin/env python3
"""Voz de Google (Chirp 3 HD) para la Llamada. Usa una llave de cuenta de servicio de Google Cloud (Text-to-Speech)."""
import base64, json, os, subprocess, sys, tempfile, time, urllib.request
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ajustes

LLAVE = ajustes.GOOGLE_TTS_KEY_PATH
if not LLAVE or not os.path.exists(LLAVE):
    raise ImportError("sin llave de Google: habla la voz del iPhone")
_t = {"t": None, "hasta": 0, "p": None}

CACHE = os.path.join(os.path.dirname(os.path.abspath(__file__)), ".token-google.json")  # fuera de git, solo él lo lee

def token():
    if _t["t"] and time.time() < _t["hasta"] - 120:
        return _t["t"], _t["p"]
    try:  # cada llamame.py es un proceso nuevo: el permiso (1 h) se guarda en disco para no pedirlo en cada frase
        c = json.load(open(CACHE))
        if time.time() < c["hasta"] - 120:
            _t.update(c)
            return _t["t"], _t["p"]
    except Exception:
        pass
    k = json.load(open(LLAVE))
    b = lambda x: base64.urlsafe_b64encode(x).rstrip(b"=")
    now = int(time.time())
    cab = b(json.dumps({"alg": "RS256", "typ": "JWT"}).encode())
    cue = b(json.dumps({"iss": k["client_email"], "scope": "https://www.googleapis.com/auth/cloud-platform",
                        "aud": k["token_uri"], "iat": now, "exp": now + 3600}).encode())
    with tempfile.NamedTemporaryFile("w", delete=False) as f:
        f.write(k["private_key"])
    try:
        firma = subprocess.run(["openssl", "dgst", "-sha256", "-sign", f.name], input=cab + b"." + cue,
                               capture_output=True, check=True).stdout
    finally:
        os.remove(f.name)
    jwt = (cab + b"." + cue + b"." + b(firma)).decode()
    r = json.load(urllib.request.urlopen(urllib.request.Request(k["token_uri"],
        data=("grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Ajwt-bearer&assertion=" + jwt).encode()), timeout=20))
    _t.update(t=r["access_token"], hasta=time.time() + r.get("expires_in", 3600), p=k["project_id"])
    try:
        fd = os.open(CACHE + ".tmp", os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump(_t, f)
        os.replace(CACHE + ".tmp", CACHE)
    except Exception:
        pass
    return _t["t"], _t["p"]

def pide(url, cuerpo=None, timeout=20):
    t, p = token()
    req = urllib.request.Request(url, data=json.dumps(cuerpo).encode() if cuerpo else None,
                                 headers={"Authorization": "Bearer " + t, "x-goog-user-project": p,
                                          "Content-Type": "application/json"})
    return json.load(urllib.request.urlopen(req, timeout=timeout))

def voces():
    return pide("https://texttospeech.googleapis.com/v1/voices?languageCode=es-ES")["voices"]

def sintetiza(texto, voz="es-ES-Chirp3-HD-Charon", formato="MP3"):
    """Devuelve los bytes del audio (MP3 por defecto)."""
    r = pide("https://texttospeech.googleapis.com/v1/text:synthesize",
             {"input": {"text": texto}, "voice": {"languageCode": "es-ES", "name": voz},
              "audioConfig": {"audioEncoding": formato}})
    return base64.b64decode(r["audioContent"])

if __name__ == "__main__":
    if sys.argv[1:] == ["voces"]:
        for v in voces():
            if "Chirp3" in v["name"]:
                print(v["name"], v["ssmlGender"])


# ---------- Para la Llamada: cada frase se graba y se deja en Supabase; el iPhone la busca por su huella ----------
import hashlib, threading

VOZ = "es-ES-Chirp3-HD-Aoede"
CUBO = "llamada-voz"

def huella(texto):
    return hashlib.sha256(texto.encode("utf-8")).hexdigest()[:32]

def saludo(de, mensaje):
    """Lo mismo que dice el iPhone al descolgar una llamada entrante."""
    de = (de or "").strip()
    return f"Hola {ajustes.SALUDO}. " + (f"Te llama el chat {de}. " if de else "") + mensaje

def subir(url, clave, lid, texto):
    """Graba el texto con Aoede y lo deja en llamada-voz/<llamada>/<huella>.mp3. Si falla, el iPhone usa Marisol."""
    if not texto.strip():
        return False
    try:
        audio = sintetiza(texto, VOZ)
        req = urllib.request.Request(f"{url}/storage/v1/object/{CUBO}/{lid}/{huella(texto)}.mp3", data=audio, method="POST",
                                     headers={"apikey": clave, "Authorization": "Bearer " + clave,
                                              "Content-Type": "audio/mpeg", "x-upsert": "true"})
        urllib.request.urlopen(req, timeout=15).read()
        return True
    except Exception as e:
        try:
            with open(os.path.expanduser("~/llamada-claude/registro/voz.log"), "a") as f:
                f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} fallo de voz: {e}\n")
        except Exception:
            pass
        return False

def subir_en_paralelo(url, clave, lid, texto):
    h = threading.Thread(target=subir, args=(url, clave, lid, texto), daemon=False)
    h.start()
    return h

def limpiar_viejas(url, clave, horas=24):
    """Borra las grabaciones de llamadas de hace más de un día (solo audio de este cubo)."""
    cab = {"apikey": clave, "Authorization": "Bearer " + clave, "Content-Type": "application/json"}
    lista = lambda prefijo: json.load(urllib.request.urlopen(urllib.request.Request(
        f"{url}/storage/v1/object/list/{CUBO}", data=json.dumps({"prefix": prefijo, "limit": 1000}).encode(),
        headers=cab, method="POST"), timeout=20))
    limite = time.time() - horas * 3600
    viejas = []
    for carpeta in lista(""):
        if carpeta["name"] == "mac":  # el «sigo vivo» de la centralita
            continue
        for f in lista(carpeta["name"] + "/"):
            cuando = f.get("created_at") or ""
            try:
                import datetime
                t = datetime.datetime.fromisoformat(cuando.replace("Z", "+00:00")).timestamp()
            except Exception:
                continue
            if t < limite:
                viejas.append(f"{carpeta['name']}/{f['name']}")
    for i in range(0, len(viejas), 100):
        urllib.request.urlopen(urllib.request.Request(f"{url}/storage/v1/object/{CUBO}",
            data=json.dumps({"prefixes": viejas[i:i + 100]}).encode(), headers=cab, method="DELETE"), timeout=20).read()
    return len(viejas)
