#!/usr/bin/env python3
"""Centralita de «Llamada»: atiende las llamadas que haces desde el iPhone a sus chats anclados.

Corre siempre en el Mac (LaunchAgent, ver README). Cada cosa que él dice llega a Supabase como
un turno; aquí se le pasa a Claude (orden `claude -p`, con el final de ese chat como contexto) y su respuesta se
devuelve como turno para que el iPhone la lea en voz alta. Al colgar, lo hablado se deja en pendientes/<chat>.md
y el aviso hook-entrega.py se lo pasa al chat de verdad la próxima vez que él le escriba.
"""
import base64, datetime, glob, json, os, re, subprocess, sys, time, traceback, urllib.parse, urllib.request, uuid
import ajustes

NOMBRE = ajustes.NOMBRE
LLAMAME_PY = ajustes.LLAMAME
PIDE_PY = os.path.join(ajustes.CARPETA, "pide-a-la-app.py")

BASE = os.path.dirname(os.path.abspath(__file__))
SESIONES = os.path.expanduser("~/Library/Application Support/Claude/claude-code-sessions")
PROYECTOS = os.path.expanduser("~/.claude/projects")
PENDIENTES = os.path.join(BASE, "pendientes")
CLAUDE = os.path.expanduser("~/.local/bin/claude")
MODELO = os.environ.get("LLAMADA_MODELO", "sonnet")
FINALES = ("colgada", "rechazada", "sin_respuesta", "error", "ocupada")


def log(*a):
    print(datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S"), *a, flush=True)


URL, CLAVE = ajustes.SUPABASE_URL, ajustes.SUPABASE_SERVICE_ROLE_KEY


def rest(metodo, ruta, cuerpo=None, extra=None):
    cab = {"apikey": CLAVE, "Authorization": "Bearer " + CLAVE, "Content-Type": "application/json"}
    cab.update(extra or {})
    datos = json.dumps(cuerpo).encode() if cuerpo is not None else None
    r = urllib.request.Request(URL + "/rest/v1/" + ruta, data=datos, headers=cab, method=metodo)
    with urllib.request.urlopen(r, timeout=20) as resp:
        t = resp.read()
        return json.loads(t) if t else None


# ── Chats ─────────────────────────────────────────────────────────────────────

def subir_chats():
    chats = json.load(open(os.path.join(BASE, "chats.json"), encoding="utf-8"))
    filas = [{"id": c["id"], "nombre": c["nombre"], "orden": i} for i, c in enumerate(chats)]
    rest("POST", "llamada_chat", filas, {"Prefer": "resolution=merge-duplicates,return=minimal"})
    ids = ",".join('"%s"' % c["id"] for c in chats)
    rest("DELETE", "llamada_chat?id=not.in.(" + urllib.parse.quote(ids) + ")", extra={"Prefer": "return=minimal"})
    log("chats subidos:", len(filas))


def ficha_chat(local_id):
    """(id de la conversación de Claude, carpeta, título) del chat de la app de escritorio."""
    for f in glob.glob(os.path.join(SESIONES, "*", "*", local_id + ".json")):
        try:
            d = json.load(open(f, encoding="utf-8"))
            return d.get("cliSessionId"), d.get("cwd"), d.get("title", "")
        except Exception:
            pass
    return None, None, ""


def limpiar(t):
    t = re.sub(r"<system-reminder>.*?</system-reminder>", "", t, flags=re.S)
    return t.strip()


def final_del_chat(cli_id, max_car=24000):
    """El texto (sin capturas ni herramientas) de la última parte del chat."""
    rutas = glob.glob(os.path.join(PROYECTOS, "*", (cli_id or "-") + ".jsonl"))
    if not rutas:
        return "(no se ha encontrado el chat)"
    with open(rutas[0], "rb") as f:
        f.seek(0, 2)
        tam = f.tell()
        f.seek(max(0, tam - 12_000_000))
        crudo = f.read().decode("utf-8", "ignore").splitlines()[1:]
    piezas = []
    for linea in crudo:
        try:
            e = json.loads(linea)
        except Exception:
            continue
        if e.get("type") not in ("user", "assistant") or e.get("isMeta") or e.get("isSidechain"):
            continue
        c = (e.get("message") or {}).get("content")
        textos = []
        if isinstance(c, str):
            textos.append(c)
        elif isinstance(c, list):
            textos += [b.get("text", "") for b in c if isinstance(b, dict) and b.get("type") == "text"]
        t = limpiar("\n".join(textos))
        if not t or t.startswith("<"):
            continue
        quien = NOMBRE if e["type"] == "user" else "Claude"
        piezas.append(f"{quien}: {t}")
    salida, total = [], 0
    for p in reversed(piezas):
        p = p[:4000]
        if total + len(p) > max_car:
            break
        salida.append(p)
        total += len(p)
    return "\n\n".join(reversed(salida)) or "(chat vacío)"


# ── Claude ────────────────────────────────────────────────────────────────────

def instrucciones(nombre, contexto):
    hoy = datetime.datetime.now().strftime("%d-%m-%Y %H:%M")
    return f"""Estás hablando POR TELÉFONO con {NOMBRE} desde la app «Llamada» ({hoy}). Él oye tus respuestas con una voz sintética y te habla; lo que dice llega pasado a texto y puede traer errores de reconocimiento: interprétalo con sentido común y, si algo dudoso es importante, pregúntaselo.
Eres la continuación del chat «{nombre}»: más abajo tienes el final de ese chat para saber en qué estabais. Tienes las mismas reglas, memoria, herramientas y cerrojos que ese chat.
Reglas de la llamada:
- Contesta corto, como en una llamada de verdad: dos o tres frases, en español de España, de tú. Nada de listas, markdown, rutas, código, enlaces ni emojis. Números, horas y fechas, escritos como se dicen.
- Puedes mirar y hacer lo mismo que el chat. Antes de publicar, enviar, borrar o tocar producción, repítele en la llamada exactamente qué vas a hacer y espera a que te diga que sí.
- Si algo va a tardar más de un par de minutos, díselo antes de ponerte y ofrécele dejarlo encargado para el chat.
- No le propongas colgar ni descansar.
- Esta copia SOLO existe mientras dura la llamada: no puedes esperar respuestas de otros chats ni llamarle tú después. Si le pasas un encargo a otro chat (SendMessage a su id local_...), pídele en ese mismo mensaje que, al terminar, llame él a {NOMBRE} con la app Llamada (python3 {LLAMAME_PY} "resumen" --de "<su nombre>" --conversar, siguiendo con --sigue y acabando con --cuelga). Nunca le digas a {NOMBRE} «te llamo yo».

--- Final del chat «{nombre}» ---
{contexto}"""


def para_voz(t):
    t = re.sub(r"```.*?```", "", t, flags=re.S)
    t = re.sub(r"[*_#`>|]", "", t)
    t = re.sub(r"\[([^\]]+)\]\([^)]+\)", r"\1", t)
    t = re.sub(r"https?://\S+", "", t)
    t = re.sub(r"\n\s*[-•]\s*", "\n", t)
    t = re.sub(r"\s*\n+\s*", " ", t).strip()
    return t[:2500] or "No tengo nada que decir a eso."


def preguntar_a_claude(llamada, texto):
    local_id = llamada["chat"]
    cli_id, carpeta, _ = ficha_chat(local_id)
    nombre = llamada.get("de") or "chat"
    sesion = llamada.get("sesion")
    cmd = [CLAUDE, "-p", texto, "--model", MODELO, "--output-format", "json", "--dangerously-skip-permissions"]
    if sesion:
        cmd += ["--resume", sesion]
    else:
        sesion = str(uuid.uuid4())
        rest("PATCH", f"llamada?id=eq.{llamada['id']}", {"sesion": sesion}, {"Prefer": "return=minimal"})
        cmd += ["--session-id", sesion, "--append-system-prompt", instrucciones(nombre, final_del_chat(cli_id))]
    carpeta = carpeta if carpeta and os.path.isdir(carpeta) else os.path.expanduser("~")
    log(f"[{nombre}] {NOMBRE}: {texto}")
    inicio = time.time()
    try:
        r = subprocess.run(cmd, cwd=carpeta, capture_output=True, text=True, timeout=900)
        salida = r.stdout
        j = json.loads(salida[salida.find("{"):salida.rfind("}") + 1])
        if j.get("is_error"):
            respuesta = "Perdona, me ha fallado algo en el Mac: " + str(j.get("result", ""))[:200]
        else:
            respuesta = para_voz(j.get("result") or "")
    except subprocess.TimeoutExpired:
        respuesta = "Perdona, esto me está llevando demasiado tiempo. Lo dejo encargado para el chat."
    except Exception as e:
        respuesta = "Perdona, me ha fallado algo en el Mac."
        log("error claude:", repr(e), (r.stderr if "r" in dir() else "")[:500])
    log(f"[{nombre}] Claude ({time.time() - inicio:.0f} s): {respuesta}")
    return respuesta


# ── Llamada al chat de verdad ────────────────────────────────────────────────

RELEVO = "haiku"  # solo entrega el mensaje: rápido y barato


def mensaje_para_el_chat(lid, texto=None, pregunta=False):
    """texto=None: aviso nada más descolgar (el chat escucha su primera frase con --escucha)."""
    if texto is None:
        cabeza = (f"[Llamada de teléfono de {NOMBRE} · ID {lid}] {NOMBRE} te está llamando AHORA al iPhone desde la "
                  f"app Llamada. Escucha lo que te dice con: python3 {LLAMAME_PY} --escucha {lid} "
                  "(te devuelve su primera frase en cuanto acabe de hablar).\n\n")
    elif pregunta:
        cabeza = (f"[Llamada de teléfono · ID {lid}] Como {NOMBRE} no te contestó por escrito en un minuto, la app "
                  f"Llamada le ha llamado al iPhone y le ha leído tu pregunta. Te contesta por teléfono: «{texto}»\n\n")
    else:
        cabeza = (f"[Llamada de teléfono de {NOMBRE} · ID {lid}] {NOMBRE} te está llamando AHORA al iPhone desde la "
                  f"app Llamada y te dice: «{texto}»\n\n")
    return (cabeza +
            f"Contéstale hablando con: python3 {LLAMAME_PY} --sigue {lid} \"tu respuesta\" — la voz del iPhone "
            "se la lee y la orden te devuelve lo siguiente que diga él (mientras esperas, él oye un tono). Sigue así toda "
            "la conversación. Respuestas cortas y habladas: dos o tres frases, de tú, sin listas, rutas, código ni enlaces. "
            f"Si para contestar tienes que mirar o trabajar algo, antes dile una frase corta con python3 "
            f"{LLAMAME_PY} --di {lid} \"Vale, lo miro\" (no espera y él sigue oyendo el tono) y luego dale la "
            "respuesta con --sigue. "
            f"Para acabar, despídete SIEMPRE con: python3 {LLAMAME_PY} --cuelga {lid} \"despedida\". "
            "Si cuelga él, la orden te lo dice y ya no hace falta despedirse. "
            "Al acabar la llamada, escribe en el chat la conversación entera, para que él la vea escrita: cada cosa que "
            f"dijo él como «{NOMBRE} (por teléfono): …» y cada respuesta tuya como «Claude: …», y después sigue con lo que "
            "se haya acordado.")


def entregar_por_socket(cli, mensaje):
    """Deja el mensaje directamente en el chat abierto (socket propio de cada sesión, ~/.claude/sessions/<pid>.json)."""
    for f in glob.glob(os.path.expanduser("~/.claude/sessions/*.json")):
        try:
            d = json.load(open(f, encoding="utf-8"))
        except Exception:
            continue
        ruta = d.get("messagingSocketPath")
        if d.get("sessionId") != cli or not ruta or not os.path.exists(ruta):
            continue
        try:
            import socket
            s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            s.settimeout(5)
            s.connect(ruta)
            linea = {"type": "user", "message": {"role": "user", "content": mensaje},
                     "from": f"Llamada (iPhone de {NOMBRE})", "from_mode": "bypass"}
            s.sendall((json.dumps(linea, ensure_ascii=False) + "\n").encode("utf-8"))
            s.close()
            return True
        except Exception as e:
            log("socket del chat no disponible:", repr(e))
    return False


def llego_al_chat(cli, lid, espera=6.0):
    """¿Ha entrado el mensaje de esta llamada en la conversación del chat (en cola o ya leído)?"""
    rutas = glob.glob(os.path.join(PROYECTOS, "*", cli + ".jsonl"))
    if not rutas:
        return False
    marca = f"ID {lid}".encode()
    fin = time.time() + espera
    while True:
        try:
            with open(rutas[0], "rb") as f:
                f.seek(0, 2)
                f.seek(max(0, f.tell() - 400_000))
                for linea in f.read().splitlines():
                    if marca in linea and b'"type":"assistant"' not in linea:
                        return True
        except OSError:
            pass
        if time.time() > fin:
            return False
        time.sleep(0.5)


def chats_vivos():
    """Conversaciones abiertas ahora mismo en el Mac (id → estado), según la propia orden de Claude."""
    try:
        r = subprocess.run([CLAUDE, "agents", "--json"], capture_output=True, text=True, timeout=30,
                           cwd=os.path.expanduser("~"))
        return {a["sessionId"]: a.get("status") for a in json.loads(r.stdout) if a.get("sessionId")}
    except Exception as e:
        log("no se pudo ver qué chats están abiertos:", repr(e))
        return {}


def pasar_al_chat(llamada, texto=None):
    """Mete lo que has dicho tú en el chat de verdad; a partir de ahí el chat le contesta con llamame.py --sigue.

    Si el chat está abierto en la app, se le manda un mensaje (Haiku + SendMessage). Si no lo está, se continúa esa
    misma conversación en segundo plano con `claude -p --resume <id>` (mismo chat, misma historia; la app lo enseña
    al abrirlo).
    """
    nombre = llamada.get("de") or "chat"
    cli, carpeta, titulo = ficha_chat(llamada["chat"])
    mensaje = mensaje_para_el_chat(llamada["id"], texto, llamada.get("sentido") == "pregunta")
    log(f"[{nombre}] " + (f"{NOMBRE}: {texto}" if texto else "descuelga: aviso al chat"))
    inicio = time.time()
    ok, resultado = False, ""
    if cli and entregar_por_socket(cli, mensaje):
        # El socket acepta el mensaje aunque el chat luego lo retenga sin enseñarlo (pasó del 19 al 23-nov):
        # solo vale si aparece de verdad en la conversación.
        if llego_al_chat(cli, llamada["id"]):
            ok = True
            log(f"[{nombre}] entregado directo al chat ({time.time() - inicio:.1f} s)")
        else:
            log(f"[{nombre}] el chat no ha recogido el mensaje del socket: lo mando por el relevo")
    if not ok and cli and cli in chats_vivos():
        instruccion = (f"Usa la herramienta SendMessage para enviar al chat «{titulo}» (id {llamada['chat']}; si no lo "
                       "encuentras por el id, búscalo con ListAgents por su título) EXACTAMENTE el texto que va entre "
                       "<<< y >>>, sin cambiar nada. Después contesta solo ENTREGADO si se entregó o quedó en cola, o "
                       "FALLO: motivo si no se pudo.\n<<<\n" + mensaje + "\n>>>")
        try:
            r = subprocess.run([CLAUDE, "-p", instruccion, "--model", RELEVO, "--output-format", "json",
                                "--dangerously-skip-permissions", "--max-turns", "8"],
                               cwd=os.path.expanduser("~"), capture_output=True, text=True, timeout=120)
            j = json.loads(r.stdout[r.stdout.find("{"):r.stdout.rfind("}") + 1])
            resultado = str(j.get("result") or "")
            ok = not j.get("is_error") and "ENTREGADO" in resultado.upper()
        except Exception as e:
            resultado = repr(e)
        log(f"[{nombre}] relevo al chat abierto ({time.time() - inicio:.0f} s): {resultado[:200]}")
    if not ok and cli and glob.glob(os.path.join(PROYECTOS, "*", cli + ".jsonl")):
        # Chat cerrado (o el relevo falló): se sigue la misma conversación en segundo plano.
        os.makedirs(os.path.join(BASE, "registro"), exist_ok=True)
        salida = open(os.path.join(BASE, "registro", f"chat-{llamada['id']}.log"), "w")
        # Esta copia no tiene las herramientas de la app (Control remoto, otros chats…): se las pide a un chat abierto.
        mensaje += ("\n\nOjo: este chat está cerrado en el Mac y le contestas desde una copia en segundo plano, que NO "
                    "tiene las herramientas de la app de escritorio (encender o apagar el Control remoto de los chats, "
                    "ver, archivar o escribir a otros chats). Si te pide algo de eso, dile antes con --di que lo pides "
                    f"y hazlo con: python3 {PIDE_PY} \"el encargo, claro y completo\" "
                    f"--no-despertar {llamada['chat']} — se lo pasa a un chat abierto, espera y te devuelve el "
                    "RESULTADO (hasta 3 minutos). Nunca le digas que no puedes sin haberlo intentado así.")
        subprocess.Popen([CLAUDE, "-p", mensaje, "--resume", cli, "--dangerously-skip-permissions"],
                         cwd=carpeta if carpeta and os.path.isdir(carpeta) else os.path.expanduser("~"),
                         stdout=salida, stderr=subprocess.STDOUT, start_new_session=True)
        ok = True
        log(f"[{nombre}] chat cerrado: sigo su conversación en segundo plano ({cli})")
    if ok:
        rest("PATCH", f"llamada?id=eq.{llamada['id']}", {"sesion": "chat"}, {"Prefer": "return=minimal"})
    else:
        LLAMAME.turno_claude(URL, CLAVE, llamada["id"],
                             f"No consigo pasarle tu llamada al chat {nombre} ahora mismo. Inténtalo en un rato.", fin=True)


# ── Fin de llamada: lo hablado se le pasa al chat de verdad ──────────────────

def dejar_resumen(llamada):
    if llamada.get("sesion") in ("chat", "avisando") or llamada.get("sentido") == "pregunta":  # el chat de verdad ya lo tiene
        rest("PATCH", f"llamada?id=eq.{llamada['id']}", {"resumen_hecho": True}, {"Prefer": "return=minimal"})
        return
    turnos = rest("GET", f"llamada_turno?llamada_id=eq.{llamada['id']}&select=quien,texto&order=id")
    if turnos:
        os.makedirs(PENDIENTES, exist_ok=True)
        hora = datetime.datetime.fromisoformat(llamada["creada"].replace("Z", "+00:00")).astimezone()
        lineas = [f"[Llamada de teléfono] El {hora:%d-%m-%Y} a las {hora:%H:%M} {NOMBRE} llamó a este chat desde la app "
                  "Llamada y habló con una copia de él (con el final de este chat como contexto, misma carpeta y reglas). "
                  "Esto es lo que se habló; tenlo en cuenta como si hubiera pasado aquí, y si se acordó algo que quede por "
                  "hacer, retómalo:"]
        lineas += [f"{NOMBRE if t['quien'] == 'usuario' else 'Claude'}: {t['texto']}" for t in turnos]
        ruta = os.path.join(PENDIENTES, llamada["chat"] + ".md")
        with open(ruta, "a", encoding="utf-8") as f:
            f.write("\n".join(lineas) + "\n\n")
        log(f"[{llamada.get('de')}] resumen guardado ({len(turnos)} turnos)")
    rest("PATCH", f"llamada?id=eq.{llamada['id']}", {"resumen_hecho": True}, {"Prefer": "return=minimal"})


# ── Preguntas de los chats anclados sin contestar en 1 minuto ────────────────

import importlib.util
_spec = importlib.util.spec_from_file_location("llamame", LLAMAME_PY)
LLAMAME = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(LLAMAME)

ESPERA_PREGUNTA = 60          # segundos sin contestar por escrito antes de llamar
FRESCURA = 10 * 60            # solo preguntas de los últimos 10 minutos (las viejas ya no se llaman)
ESTADO = os.path.join(BASE, "estado.json")   # pausas por chat y preguntas ya llamadas
RE_PAUSA = re.compile(r"\b(no me llames|deja de llamarme|no me llam[eé]is|pausa (las )?llamadas|sin llamadas)\b", re.I)
RE_REANUDA = re.compile(r"\b(puedes (volver a )?llamarme|vuelve a llamarme|reactiva (las )?llamadas|quita la pausa)\b", re.I)
# También cuenta como pregunta que el chat le pida algo al final aunque no lleve «?» («dime ya», «avísame», «pulsa»…).
RE_ESPERA = re.compile(r"\b(dime|d[ií]melo|av[ií]same|me (dices|avisas|confirmas)|conf[ií]rmame|dame (el|tu) (ok|visto bueno)|"
                       r"p[uú]ls(a|alo|ala)|cuando (lo )?(tengas|hagas|pulses|acabes|termines)|espero (tu|a que)|"
                       r"te toca|necesito (tu|que)|elige|escoge|contesta)\b", re.I)


def espera_respuesta(texto):
    t = texto.strip()
    if "?" in t[-900:]:
        return True
    ultimo = [p for p in re.split(r"\n\s*\n", t) if p.strip()][-1:] or [""]
    # Opciones numeradas al final («1. …, 2. …»): es una pregunta aunque no lleve «?».
    if len(re.findall(r"(?m)^\s*(?:\*\*)?[1-9][.)]\s", ultimo[0])) >= 2:
        return True
    return bool(RE_ESPERA.search(ultimo[0][-500:]))

_indice = {"hora": 0, "chats": {}}


def indice_chats():
    """id de conversación → ficha del chat en la app (cada minuto se rehace)."""
    if time.time() - _indice["hora"] > 60:
        chats = {}
        for f in glob.glob(os.path.join(SESIONES, "*", "*", "local_*.json")):
            try:
                d = json.load(open(f, encoding="utf-8"))
            except Exception:
                continue
            if d.get("cliSessionId"):
                chats[d["cliSessionId"]] = {"local": d.get("sessionId"), "titulo": d.get("title") or "Claude",
                                            "tarea": bool(d.get("scheduledTaskId")), "archivado": bool(d.get("isArchived"))}
        _indice.update(hora=time.time(), chats=chats)
    return _indice["chats"]


def leer_estado():
    try:
        return json.load(open(ESTADO, encoding="utf-8"))
    except Exception:
        return {"pausa": {}, "llamadas": []}


def guardar_estado(e):
    e["llamadas"] = e["llamadas"][-500:]
    json.dump(e, open(ESTADO, "w", encoding="utf-8"), ensure_ascii=False)


def nombre_corto(local, titulo):
    for c in json.load(open(os.path.join(BASE, "chats.json"), encoding="utf-8")):
        if c["id"] == local:
            return c["nombre"]
    return titulo


def final_de_conversacion(ruta):
    """Lo último que pasó en el chat: ('pregunta', uuid, hora, texto), o None si no espera nada; y los textos de él."""
    with open(ruta, "rb") as f:
        f.seek(0, 2)
        f.seek(max(0, f.tell() - 2_000_000))
        lineas = f.read().decode("utf-8", "ignore").splitlines()[1:]
    ultimo, suyos = None, []
    for linea in lineas:
        try:
            e = json.loads(linea)
        except Exception:
            continue
        if e.get("type") not in ("user", "assistant") or e.get("isSidechain"):
            continue
        c = (e.get("message") or {}).get("content")
        if e["type"] == "user":
            if e.get("isMeta") or e.get("isCompactSummary"):
                continue
            if isinstance(c, list) and any(isinstance(b, dict) and b.get("type") == "tool_result" for b in c):
                ultimo = None  # el turno sigue en marcha
                continue
            t = c if isinstance(c, str) else " ".join(b.get("text", "") for b in c or [] if isinstance(b, dict))
            # Para la pausa solo cuenta lo que él escribe, no resúmenes ni avisos que mete el sistema.
            if not re.match(r"\s*(<|This session is being continued|\[Llamada)", t or ""):
                suyos.append(t)
            ultimo = None
        else:
            m = e.get("message") or {}
            textos = [b.get("text", "") for b in c or [] if isinstance(b, dict) and b.get("type") == "text"]
            if m.get("stop_reason") == "end_turn" and any(textos):
                ultimo = ("fin", e.get("uuid"), e.get("timestamp"), "\n".join(textos))
            else:
                ultimo = None
    return ultimo, suyos


def vigilar_preguntas():
    """Si un chat acabó preguntándole algo y él no contesta por escrito en 1 minuto, se le llama."""
    hubo = False
    est = leer_estado()
    cambiado = False
    chats = indice_chats()
    ahora = time.time()
    for ruta in glob.glob(os.path.join(PROYECTOS, "*", "*.jsonl")):
        try:
            mt = os.path.getmtime(ruta)
        except OSError:
            continue
        if ahora - mt > FRESCURA + 120:
            continue
        cli = os.path.basename(ruta)[:-6]
        ficha = chats.get(cli)
        if not ficha or ficha["tarea"] or ficha["archivado"]:
            continue
        local = ficha["local"]
        try:
            ultimo, suyos = final_de_conversacion(ruta)
        except Exception:
            continue
        # Pausa o vuelta a llamar, según lo último que él haya dicho al respecto en ese chat.
        for t in suyos:
            if RE_REANUDA.search(t or ""):
                if est["pausa"].pop(local, None):
                    cambiado = True; log(f"[{ficha['titulo']}] llamadas reanudadas")
            elif RE_PAUSA.search(t or ""):
                if not est["pausa"].get(local):
                    est["pausa"][local] = True; cambiado = True; log(f"[{ficha['titulo']}] llamadas en pausa")
        if not ultimo or est["pausa"].get(local) or os.path.exists(os.path.join(BASE, "PAUSA-GENERAL")):
            continue
        _, uuid_msg, cuando, texto = ultimo
        if uuid_msg in est["llamadas"] or not espera_respuesta(texto):
            continue
        try:
            hace = ahora - datetime.datetime.fromisoformat(cuando.replace("Z", "+00:00")).timestamp()
        except Exception:
            continue
        if hace < ESPERA_PREGUNTA or hace > FRESCURA:
            continue
        if hay_llamada_en_curso():
            break  # se llamará al acabar la que está en marcha
        est["llamadas"].append(uuid_msg)
        cambiado = True
        hubo = True
        llamar_por_pregunta(local, nombre_corto(local, ficha["titulo"]), texto)
    if cambiado:
        guardar_estado(est)
    return hubo


def pregunta_para_voz(texto):
    """Los últimos párrafos, hasta el de la pregunta, en texto para decir en voz alta."""
    parrafos = [p for p in re.split(r"\n\s*\n", texto.strip()) if p.strip()]
    elegidos, total = [], 0
    for p in reversed(parrafos):
        if elegidos and (total + len(p) > 900 or any("?" in e for e in elegidos)):
            break
        elegidos.insert(0, p)
        total += len(p)
    t = para_voz("\n".join(elegidos))
    return t if len(t) <= 1200 else "…" + t[-1200:]


def hay_llamada_en_curso():
    hace = (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(minutes=5)).isoformat()
    return bool(rest("GET", f"llamada?estado=in.(enviando,sonando,descolgada)&actualizada=gt.{urllib.parse.quote(hace)}&select=id&limit=1"))


def llamar_por_pregunta(local, nombre, texto_completo):
    texto = pregunta_para_voz(texto_completo)
    disp = LLAMAME.destinos(rest)
    if not disp:
        log("sin iPhone registrado")
        return
    lid = rest("POST", "llamada", {"sentido": "pregunta", "chat": local, "de": nombre, "mensaje": texto},
               {"Prefer": "return=representation"})[0]["id"]
    t = rest("POST", "llamada_turno", {"llamada_id": lid, "quien": "claude", "texto": texto},
             {"Prefer": "return=representation"})[0]["id"]
    g = LLAMAME.voz()
    if g:  # el saludo se graba mientras suena; el iPhone lo busca al descolgar
        g.subir_en_paralelo(URL, CLAVE, lid, g.saludo(nombre, texto))
    codigo, detalle = LLAMAME.avisar_todos(disp, {"id": lid, "de": nombre, "mensaje": texto, "turno": t})
    log(f"[{nombre}] llamada por pregunta sin contestar: APNs {codigo} · {texto[:120]}")
    if codigo != "200":
        rest("PATCH", f"llamada?id=eq.{lid}", {"estado": "error", "respuesta": f"APNs {codigo} {detalle}"[:500]},
             {"Prefer": "return=minimal"})


# ── Apple Watch: lo que dice {NOMBRE} llega en audio y se pasa a texto aquí ───────

OIDO = os.path.join(BASE, "herramientas", "oido")


def oir_audios():
    """El reloj no tiene reconocimiento de voz: deja el audio en llamada_audio y aquí se convierte en su turno."""
    hubo = False
    for a in rest("GET", "llamada_audio?hecho=is.false&select=id,llamada_id,audio&order=id&limit=5") or []:
        hubo = True
        rest("PATCH", f"llamada_audio?id=eq.{a['id']}", {"hecho": True, "audio": ""}, {"Prefer": "return=minimal"})
        ruta = os.path.join("/tmp", f"llamada-reloj-{a['id']}.m4a")
        texto = ""
        try:
            with open(ruta, "wb") as f:
                f.write(base64.b64decode(a["audio"]))
            r = subprocess.run([OIDO, ruta], capture_output=True, text=True, timeout=40)
            texto = r.stdout.strip()
            if r.returncode != 0:
                log("oido falló:", r.stderr[-300:])
        except Exception:
            log("oido error:", traceback.format_exc()[-400:])
        finally:
            if os.path.exists(ruta):
                os.remove(ruta)
        if texto:
            rest("POST", "llamada_turno", {"llamada_id": a["llamada_id"], "quien": "usuario", "texto": texto},
                 {"Prefer": "return=minimal"})
            rest("PATCH", f"llamada?id=eq.{a['llamada_id']}", {"actualizada": datetime.datetime.now(datetime.timezone.utc).isoformat()},
                 {"Prefer": "return=minimal"})
            log("reloj:", texto[:120])
        else:
            LLAMAME.turno_claude(URL, CLAVE, a["llamada_id"], "No te he entendido. Repítelo, por favor.")
            log("reloj: audio sin texto")
    return hubo


# ── Bucle ─────────────────────────────────────────────────────────────────────

def vuelta():
    hubo = oir_audios()
    recien = urllib.parse.quote((datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(minutes=2)).isoformat())
    for l in rest("GET", f"llamada?sentido=eq.saliente&estado=eq.descolgada&sesion=is.null&creada=gt.{recien}"
                         "&select=id,sentido,chat,de,sesion") or []:
        hubo = True
        rest("PATCH", f"llamada?id=eq.{l['id']}", {"sesion": "avisando"}, {"Prefer": "return=minimal"})
        pasar_al_chat(l)
    turnos = rest("GET", "llamada_turno?quien=eq.usuario&atendido=is.false&order=id"
                         "&select=id,texto,llamada!inner(id,sentido,chat,de,sesion)&llamada.sentido=in.(saliente,pregunta)")
    for t in turnos or []:
        hubo = True
        rest("PATCH", f"llamada_turno?id=eq.{t['id']}", {"atendido": True}, {"Prefer": "return=minimal"})
        llamada = t["llamada"]
        # La sesión puede haberse creado en un turno anterior de esta misma vuelta.
        llamada["sesion"] = rest("GET", f"llamada?id=eq.{llamada['id']}&select=sesion")[0]["sesion"]
        if llamada["sesion"] in ("chat", "avisando"):
            continue  # el chat de verdad ya está en la llamada y lee él solo lo que dice {NOMBRE}
        if os.environ.get("LLAMADA_COPIA") == "1":
            respuesta = preguntar_a_claude(llamada, t["texto"])
            rest("POST", "llamada_turno", {"llamada_id": llamada["id"], "quien": "claude", "texto": respuesta},
                 {"Prefer": "return=minimal"})
        else:
            pasar_al_chat(llamada, t["texto"])
    # Llamadas que el iPhone no llegó a marcar como colgadas: si Claude habló hace más de 3 minutos y él no ha
    # vuelto a decir nada, la llamada ya acabó.
    # Si lo último fue la despedida (fin), basta con 40 segundos.
    ahora_utc = datetime.datetime.now(datetime.timezone.utc)
    hace = (ahora_utc - datetime.timedelta(minutes=3)).isoformat()
    hace_fin = (ahora_utc - datetime.timedelta(seconds=40)).isoformat()
    for l in rest("GET", "llamada?estado=in.(sonando,descolgada)&select=id,actualizada,"
                         "llamada_turno(quien,creado,fin)&llamada_turno.order=id.desc&llamada_turno.limit=1") or []:
        ult = (l.get("llamada_turno") or [None])[0]
        referencia = ult["creado"] if ult else l["actualizada"]
        limite = hace_fin if (ult and ult.get("fin")) else hace
        if (not ult or ult["quien"] == "claude") and referencia < limite:
            rest("PATCH", f"llamada?id=eq.{l['id']}", {"estado": "colgada"}, {"Prefer": "return=minimal"})
            log("llamada sin colgar dada por acabada:", l["id"])
    if vigilar_preguntas():
        hubo = True
    estados = ",".join(FINALES)
    for l in rest("GET", f"llamada?sentido=in.(saliente,pregunta)&resumen_hecho=is.false&estado=in.({estados})"
                         "&select=id,chat,de,creada,sesion,sentido") or []:
        hubo = True
        dejar_resumen(l)
    return hubo


def latido():
    """«Sigo vivo» para la app: si al llamar ve que esto tiene más de minuto y medio, avisa de que el Mac está
    apagado o dormido en vez de dejarle esperando (29-nov: el Mac se quedó sin batería y nadie le contestó)."""
    req = urllib.request.Request(f"{URL}/storage/v1/object/llamada-voz/mac/vivo.mp3",
                                 data=str(int(time.time())).encode(), method="POST",
                                 headers={"apikey": CLAVE, "Authorization": "Bearer " + CLAVE, "Content-Type": "audio/mpeg",  # el cubo solo admite mp3; dentro va la hora en texto
                                          "x-upsert": "true", "cache-control": "max-age=0, no-cache"})
    urllib.request.urlopen(req, timeout=10).read()


def main():
    log("centralita arrancada; modelo", MODELO)
    subir_chats()
    ultimo = 0.0
    limpieza = 0.0
    vivo = 0.0
    while True:
        if time.time() - vivo > 30:
            vivo = time.time()
            try:
                latido()
            except Exception as e:
                log("no se pudo dejar el «sigo vivo»:", repr(e))
        try:
            if vuelta():
                ultimo = time.time()
            if time.time() - limpieza > 3600 and time.time() - ultimo > 600:
                limpieza = time.time()
                g = LLAMAME.voz()
                if g:
                    n = g.limpiar_viejas(URL, CLAVE)
                    if n:
                        log(f"grabaciones de voz de hace más de un día borradas: {n}")
        except Exception:
            log("error:", traceback.format_exc()[-800:])
            time.sleep(5)
        # Rápida mientras hay una llamada reciente; tranquila el resto del tiempo.
        time.sleep(0.4 if time.time() - ultimo < 600 else 1.0)


if __name__ == "__main__":
    if len(sys.argv) > 1 and sys.argv[1] == "chats":
        subir_chats()
    else:
        main()
