#!/usr/bin/env python3
"""Te llama al iPhone (app «Llamada») y espera su respuesta hablada, pasada a texto.

SOLO para lo urgente o lo que bloquea. Uso:
    python3 herramientas/llamame.py "mensaje" [--de Web] [--espera 300] [--conversar]
    python3 herramientas/llamame.py --sigue ID "lo que le contestas"     (con --conversar)
    python3 herramientas/llamame.py --cuelga ID "despedida"              (con --conversar)
    python3 herramientas/llamame.py --di ID "Vale, lo miro"             (frase rápida: no espera; él sigue con el tono)
    python3 herramientas/llamame.py --escucha ID                          (cuando él te llama: espera su primera frase)

--de         nombre corto del chat que llama; la voz dice «Te llama el chat Web.» (opcional)
--espera     segundos máximos esperando su respuesta (por defecto 300)
--conversar  deja la llamada abierta tras su respuesta: él oye un tono mientras piensas y tú sigues
             con --sigue (le dices algo y esperas su siguiente respuesta) o acabas con --cuelga.
             Sin --conversar, tras su respuesta oye «Recibido.» y se cuelga sola.

Imprime «LLAMADA: <id>» y su respuesta tras «RESPUESTA:». Código de salida: 0 contestó;
2 no contestó, colgó o rechazó; 1 fallo (sin iPhone registrado, aviso rechazado por Apple…).
"""
import argparse, base64, json, os, re, subprocess, sys, tempfile, time, urllib.request
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import ajustes

LLAVE = ajustes.APNS_KEY_PATH
LLAVE_ID = ajustes.APNS_KEY_ID
EQUIPO = ajustes.APPLE_TEAM_ID
TEMA = ajustes.BUNDLE_ID + ".voip"
TEMA_RELOJ = ajustes.BUNDLE_ID + ".watchkitapp.voip"
FINALES = {"contestada", "colgada", "rechazada", "sin_respuesta", "ocupada", "error"}


def entorno():
    return ajustes.SUPABASE_URL, ajustes.SUPABASE_SERVICE_ROLE_KEY


def rest(url, clave, metodo, ruta, cuerpo=None, extra=None):
    cab = {"apikey": clave, "Authorization": "Bearer " + clave, "Content-Type": "application/json"}
    cab.update(extra or {})
    datos = json.dumps(cuerpo).encode() if cuerpo is not None else None
    r = urllib.request.Request(url + "/rest/v1/" + ruta, data=datos, headers=cab, method=metodo)
    with urllib.request.urlopen(r, timeout=20) as resp:
        t = resp.read()
        return json.loads(t) if t else None


def b64(b):
    return base64.urlsafe_b64encode(b).rstrip(b"=").decode()


def der_a_crudo(der):
    """Firma ECDSA de openssl (DER) → r||s de 64 bytes, como pide JWT ES256."""
    i = 2 if der[1] < 0x80 else 3
    partes = []
    for _ in range(2):
        assert der[i] == 0x02
        largo = der[i + 1]
        n = der[i + 2:i + 2 + largo]
        partes.append(n.lstrip(b"\x00").rjust(32, b"\x00"))
        i += 2 + largo
    return partes[0] + partes[1]


def jwt_apns():
    cab = b64(json.dumps({"alg": "ES256", "kid": LLAVE_ID}).encode())
    carga = b64(json.dumps({"iss": EQUIPO, "iat": int(time.time())}).encode())
    firmar = f"{cab}.{carga}".encode()
    der = subprocess.run(["openssl", "dgst", "-sha256", "-sign", LLAVE], input=firmar,
                         capture_output=True, check=True).stdout
    return f"{cab}.{carga}.{b64(der_a_crudo(der))}"


def enviar_aviso(token, ent, carga, tema=TEMA):
    servidor = "api.sandbox.push.apple.com" if ent == "sandbox" else "api.push.apple.com"
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
        json.dump(carga, f)
        ruta = f.name
    try:
        r = subprocess.run([
            "curl", "-sS", "--http2", "-o", "-", "-w", "\n%{http_code}",
            "-H", f"authorization: bearer {jwt_apns()}",
            "-H", f"apns-topic: {tema}", "-H", "apns-push-type: voip",
            "-H", "apns-priority: 10", "-H", "apns-expiration: 0",
            "--data-binary", f"@{ruta}", f"https://{servidor}/3/device/{token}",
        ], capture_output=True, text=True, timeout=30)
    finally:
        os.unlink(ruta)
    cuerpo, _, codigo = r.stdout.rpartition("\n")
    return codigo.strip(), (cuerpo or r.stderr).strip()


def destinos(rest_fn):
    """A qué aparatos llamar: el iPhone y, si tiene puesto «Sonar en el reloj», también el Apple Watch (suenan los
    dos y lo coge en el que quiera). rest_fn(metodo, ruta) → filas. Devuelve [(token, entorno, tema), ...]."""
    lista = []
    d = rest_fn("GET", "llamada_dispositivo?id=eq.1&select=token,entorno")
    if d:
        lista.append((d[0]["token"], d[0]["entorno"], TEMA))
    try:
        r = rest_fn("GET", "llamada_reloj?id=eq.1&activo=is.true&select=token,entorno")
    except Exception:
        r = None
    if r:
        lista.append((r[0]["token"], r[0]["entorno"], TEMA_RELOJ))
    return lista


def avisar_todos(lista, carga):
    """Manda el aviso de llamada a cada aparato. Devuelve (codigo, detalle): 200 si al menos uno lo aceptó."""
    malos = []
    for token, ent, tema in lista:
        codigo, detalle = enviar_aviso(token, ent, carga, tema)
        if codigo == "200":
            continue
        malos.append(f"{tema} {codigo} {detalle}")
    if len(malos) < len(lista):
        return "200", "; ".join(malos)
    return (malos[0].split(" ")[1] if malos else "000"), "; ".join(malos)


def voz():
    """La voz de Google (Aoede); si no se puede cargar, el iPhone tira de Marisol."""
    try:
        sys.path.insert(0, os.path.join(ajustes.CARPETA, "voces"))
        import google_voz
        return google_voz
    except Exception:
        return None


def trozos(texto):
    """La primera frase sola (desde unas 25 letras) y el resto junto: el iPhone empieza a hablar con la primera
    mientras aquí se graba lo demás (grabar todo de una vez tarda 1,2 s; la primera frase, 0,4)."""
    frases = [f for f in re.split(r"(?<=[.!?…])\s+", texto.strip()) if f]
    primero = ""
    while frases and len(primero) < 25:
        primero = (primero + " " + frases.pop(0)).strip()
    resto = " ".join(frases)
    return [primero, resto] if primero and len(resto) >= 15 else [texto]


def turno_claude(url, clave, lid, texto, fin=False, sigue=False, grabar=True):
    g = voz() if grabar else None
    partes = trozos(texto) if g else [texto]
    ultimo = None
    for i, parte in enumerate(partes):
        hay_mas = i < len(partes) - 1
        if g:
            g.subir(url, clave, lid, parte)  # antes de publicar la frase, para que el iPhone ya la encuentre
        # Mientras queden trozos, «sigue»: el iPhone dice este y vuelve a mirar enseguida por el siguiente.
        cuerpo = {"llamada_id": lid, "quien": "claude", "texto": parte, "fin": fin and not hay_mas}
        if sigue or hay_mas:
            cuerpo["sigue"] = True
        ultimo = rest(url, clave, "POST", "llamada_turno", cuerpo, {"Prefer": "return=representation"})[0]["id"]
    return ultimo


def esperar_respuesta(url, clave, lid, desde, espera):
    """Espera lo siguiente que diga él (turnos posteriores a `desde`) o que la llamada acabe."""
    print(f"LLAMADA: {lid}", flush=True)
    fin = time.time() + espera
    estado = None
    while time.time() < fin:
        time.sleep(0.4)
        turnos = rest(url, clave, "GET", f"llamada_turno?llamada_id=eq.{lid}&quien=eq.usuario&id=gt.{desde}&select=texto&order=id")
        if turnos:
            print("RESPUESTA:")
            print(" ".join(t["texto"] for t in turnos))
            return 0
        f = rest(url, clave, "GET", f"llamada?id=eq.{lid}&select=estado")[0]
        if f["estado"] != estado:
            estado = f["estado"]
            if estado not in FINALES:
                print(f"Estado: {estado}", flush=True)
        if estado in FINALES:
            time.sleep(2)  # por si lo último que dijo llega justo detrás del colgado
            turnos = rest(url, clave, "GET", f"llamada_turno?llamada_id=eq.{lid}&quien=eq.usuario&id=gt.{desde}&select=texto&order=id")
            if turnos:
                print("RESPUESTA (y colgó):")
                print(" ".join(t["texto"] for t in turnos))
                return 0
            textos = {"colgada": "Colgó sin decir nada más.", "rechazada": "Rechazó la llamada.",
                      "sin_respuesta": "No contestó.", "ocupada": "Estaba en otra llamada de Claude.",
                      "error": "La app dio un error (¿permisos de micrófono o de voz?)."}
            print(textos.get(estado, estado))
            return 2
    print("No contestó a tiempo." if estado in (None, "enviando", "sonando") else f"Sin respuesta a tiempo (estado: {estado}).")
    return 2


def main():
    p = argparse.ArgumentParser()
    p.add_argument("mensaje", nargs="?", default="")
    p.add_argument("--de", default="")
    p.add_argument("--espera", type=int, default=300)
    p.add_argument("--conversar", action="store_true")
    p.add_argument("--sigue", metavar="ID")
    p.add_argument("--cuelga", metavar="ID")
    p.add_argument("--di", metavar="ID")
    p.add_argument("--escucha", metavar="ID")
    a = p.parse_args()
    url, clave = entorno()

    if a.escucha:
        sys.exit(esperar_respuesta(url, clave, a.escucha, 0, a.espera))
    if a.di:
        turno_claude(url, clave, a.di, a.mensaje, sigue=True)
        print("Dicho; él sigue oyendo el tono hasta tu siguiente --sigue o --cuelga.")
        sys.exit(0)
    if a.cuelga:
        turno_claude(url, clave, a.cuelga, a.mensaje, fin=True)
        print("Despedida enviada; la llamada se cuelga al decirla.")
        sys.exit(0)
    if a.sigue:
        t = turno_claude(url, clave, a.sigue, a.mensaje)
        sys.exit(esperar_respuesta(url, clave, a.sigue, t, a.espera))

    if os.path.exists(os.path.join(ajustes.CARPETA, "PAUSA-GENERAL")):
        print(f"PAUSA GENERAL: {ajustes.NOMBRE} ha pedido que ningún chat le llame. Escríbele aquí, sin llamar.")
        sys.exit(2)
    disp = destinos(lambda m, r: rest(url, clave, m, r))
    if not disp:
        print("ERROR: no hay iPhone registrado (abre la app Llamada una vez).")
        sys.exit(1)
    lid = rest(url, clave, "POST", "llamada", {"de": a.de or None, "mensaje": a.mensaje},
               {"Prefer": "return=representation"})[0]["id"]
    t = turno_claude(url, clave, lid, a.mensaje, grabar=False)
    g = voz()
    if g:  # el saludo se graba mientras suena; el iPhone lo busca al descolgar
        g.subir_en_paralelo(url, clave, lid, g.saludo(a.de, a.mensaje))
    codigo, detalle = avisar_todos(disp, {"id": lid, "de": a.de, "mensaje": a.mensaje, "turno": t})
    if codigo != "200":
        rest(url, clave, "PATCH", f"llamada?id=eq.{lid}", {"estado": "error", "respuesta": f"APNs {codigo} {detalle}"[:500]})
        print(f"ERROR: Apple no aceptó el aviso ({codigo} {detalle}).")
        sys.exit(1)
    print("Llamando…", flush=True)
    r = esperar_respuesta(url, clave, lid, t, a.espera)
    if r == 0 and not a.conversar:
        turno_claude(url, clave, lid, "Recibido.", fin=True)
    sys.exit(r)


if __name__ == "__main__":
    main()
