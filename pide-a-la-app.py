#!/usr/bin/env python3
"""Pasa un encargo a un chat ABIERTO de la app de escritorio y espera su resultado.

Para la copia en segundo plano de un chat cerrado (`claude -p --resume`), que no tiene las herramientas de la app:
encender o apagar el Control remoto de los chats, archivar, mandar mensajes a otros chats… (29-nov-2026).

    python3 {PIDE_PY} "Enciende el Control remoto de todos los chats anclados" [--no-despertar local_…]

Imprime «RESULTADO: …» (salida 0), o «FALLO: …» (salida 1) si ningún chat abierto lo recoge o no contesta en 3 min.
"""
import glob, json, os, socket, subprocess, sys, time, uuid
import ajustes

NOMBRE = ajustes.NOMBRE

BASE = os.path.dirname(os.path.abspath(__file__))
CLAUDE = os.path.expanduser("~/.local/bin/claude")
SESIONES_APP = os.path.expanduser("~/Library/Application Support/Claude/claude-code-sessions")
PROYECTOS = os.path.expanduser("~/.claude/projects")
ENCARGOS = os.path.join(BASE, "encargos")
PREFERIDO = "local_4a57cca9-96bd-49c4-bd88-1966537b37b9"  # «Consultas»: el chat de andar por casa


def local_de(cli):
    for f in glob.glob(os.path.join(SESIONES_APP, "*", "*", "local_*.json")):
        try:
            if json.load(open(f, encoding="utf-8")).get("cliSessionId") == cli:
                return os.path.basename(f)[:-5]
        except Exception:
            pass
    return None


def porteros(evitar):
    """Chats abiertos en la app y parados (sin turno en marcha), el preferido primero y luego los anclados."""
    try:
        r = subprocess.run([CLAUDE, "agents", "--json"], capture_output=True, text=True, timeout=30,
                           cwd=os.path.expanduser("~"))
        estado = {a["sessionId"]: a.get("status") for a in json.loads(r.stdout) if a.get("sessionId")}
    except Exception:
        estado = {}
    anclados = [c["id"] for c in json.load(open(os.path.join(BASE, "chats.json"), encoding="utf-8"))]
    orden = [PREFERIDO] + anclados
    lista = []
    for f in glob.glob(os.path.expanduser("~/.claude/sessions/*.json")):
        try:
            d = json.load(open(f, encoding="utf-8"))
        except Exception:
            continue
        cli, ruta = d.get("sessionId"), d.get("messagingSocketPath")
        if d.get("entrypoint") != "claude-desktop" or not ruta or not os.path.exists(ruta):
            continue
        if estado.get(cli) not in ("idle", None):
            continue
        local = local_de(cli)
        if not local or local in evitar:
            continue
        lista.append((orden.index(local) if local in orden else 99, cli, local, ruta))
    return sorted(lista)


def entregar(ruta, texto):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(5)
    s.connect(ruta)
    linea = {"type": "user", "message": {"role": "user", "content": texto},
             "from": f"Llamada (iPhone de {NOMBRE})", "from_mode": "bypass"}
    s.sendall((json.dumps(linea, ensure_ascii=False) + "\n").encode("utf-8"))
    s.close()


def recogido(cli, marca, espera=8.0):
    rutas = glob.glob(os.path.join(PROYECTOS, "*", cli + ".jsonl"))
    fin = time.time() + espera
    while rutas and time.time() < fin:
        with open(rutas[0], "rb") as f:
            f.seek(0, 2)
            f.seek(max(0, f.tell() - 400_000))
            if marca.encode() in f.read():
                return True
        time.sleep(0.5)
    return False


def main():
    args = sys.argv[1:]
    evitar = set()
    if "--no-despertar" in args:
        i = args.index("--no-despertar")
        evitar.add(args[i + 1])
        del args[i:i + 2]
    if not args:
        print(__doc__)
        return 1
    encargo = " ".join(args)
    eid = uuid.uuid4().hex[:12]
    os.makedirs(ENCARGOS, exist_ok=True)
    salida = os.path.join(ENCARGOS, eid + ".txt")
    marca = f"Encargo de la Llamada {eid}"
    aviso_despertar = "".join(
        f" Excepción: el chat {x} está ahora mismo en una llamada con {NOMBRE} en segundo plano; a ese NO lo despiertes"
        " (dos copias del mismo chat a la vez lo estropean): si no se deja, dilo en el resultado." for x in evitar)
    texto = (f"[{marca}] {NOMBRE} ha pedido por teléfono, en un chat que está cerrado en el Mac y por eso no tiene las "
             f"herramientas de la app, esto: «{encargo}».\n\n"
             "Hazlo tú con las herramientas de la app (mcp__ccd_session_mgmt__*: set_remote_control para el Control "
             "remoto, list_sessions para encontrar los chats; los anclados son los fijados, «pinned», y la lista de la "
             "Llamada está en ~/llamada-claude/chats.json). Si set_remote_control no deja porque el chat está parado, "
             "despiértalo antes con mcp__ccd_session_mgmt__send_message y el texto «Hola, solo para despertarte: no "
             "hagas nada y contesta Listo», espera unos segundos y vuelve a intentarlo." + aviso_despertar +
             " No hagas nada más que el encargo; si pide algo que haya que confirmar con él (publicar, borrar, enviar), "
             "no lo hagas y dilo.\n\n"
             f"Al acabar, escribe el resultado en dos o tres frases habladas (se le leerá por teléfono) en el archivo "
             f"{salida} — por ejemplo con: cat > '{salida}' <<'FIN' … FIN. Después contesta aquí solo «Hecho».")
    for _, cli, local, ruta in porteros(evitar):
        try:
            entregar(ruta, texto)
        except Exception:
            continue
        if not recogido(cli, marca):
            continue
        fin = time.time() + 180
        while time.time() < fin:
            if os.path.exists(salida) and os.path.getsize(salida) > 0:
                time.sleep(0.5)
                print("RESULTADO:", open(salida, encoding="utf-8").read().strip())
                return 0
            time.sleep(1)
        print(f"FALLO: el chat abierto ({local}) recogió el encargo pero no ha contestado en 3 minutos.")
        return 1
    print("FALLO: no hay ningún chat abierto y parado en la app del Mac que pueda hacerlo.")
    return 1


if __name__ == "__main__":
    sys.exit(main())
