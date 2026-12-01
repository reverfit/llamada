# Llamada

<p align="center">
  <a href="docs/demo.mp4"><img src="docs/demo.gif" width="300" alt="Claude Code llama al iPhone y se le contesta hablando"></a><br>
  <a href="docs/demo.mp4">Vídeo con sonido · Video with sound</a>
</p>

**Tu Claude Code te llama al iPhone y al Apple Watch.** *(English below.)*

Cuando un chat de Claude Code acaba con una pregunta para ti y no contestas por escrito en un minuto, te suena el iPhone como una llamada de verdad (CallKit). Descuelgas, una voz te lee la pregunta y contestas hablando: tu respuesta llega al chat como si la hubieras escrito, y el chat te contesta por teléfono. También puedes llamar tú a tus chats desde la app.

## Cómo funciona

```
Chat de Claude Code ──(pregunta sin contestar)──▶ centralita.py (Mac)
        ▲                                               │  aviso VoIP (APNs)
        │ tu respuesta, por el socket del chat          ▼
   centralita.py ◀──── Supabase (turnos) ◀──── app Llamada (iPhone / Watch)
                                                  voz → texto en el propio iPhone
```

- **centralita.py**: se queda corriendo en el Mac. Vigila los chats, llama cuando hace falta y pasa lo que dices al chat.
- **herramientas/llamame.py**: lo usan los chats para hablar contigo durante la llamada (`--sigue`, `--di`, `--cuelga`) o para llamarte con algo urgente.
- **Llamada/** y **LlamadaReloj/**: apps de iPhone y Apple Watch, en SwiftUI con CallKit y PushKit.
- **Supabase**: guarda las llamadas y los turnos de la conversación. La app solo entra con un secreto propio, a través de funciones.
- **Voz**: la del iPhone o, si quieres, Google Text-to-Speech (Chirp 3 HD), que suena mucho más natural.

## Lo que necesitas

- Un Mac con [Claude Code](https://claude.com/claude-code) y la app de escritorio de Claude.
- Una cuenta de Apple Developer (99 $/año): los avisos VoIP no funcionan sin ella.
- Un proyecto de Supabase (sirve el gratuito).
- Xcode y [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
- Python 3.10 o posterior y `openssl` (ya vienen en macOS).

## Montaje

1. **Ajustes:** `cp config.example.env config.env` y rellénalo, y `cp chats.example.json chats.json` con los chats que podrás llamar desde la app. Su `id` es el `local_…` de cada sesión de la app de escritorio.
2. **Apple Developer:**
   - Crea el identificador de la app (el `BUNDLE_ID`) con Push Notifications.
   - Crea una llave de APNs (.p8) y pon su ruta y su id en `config.env`.
3. **Supabase:** ejecuta `./genera-secretos.sh` (crea el secreto de la app y `supabase-listo.sql`) y pega `supabase-listo.sql` en el editor SQL del proyecto.
4. **iPhone:** `./instala.sh`. Abre la app una vez y dale permiso de micrófono y de reconocimiento de voz: así se registra para recibir llamadas.
5. **Centralita:** `mkdir registro`, adapta `com.llamada.centralita.plist.ejemplo` y cárgalo con `launchctl`.
6. **Claude Code:** pon `"crossSessionInbound": "accept"` en `~/.claude/settings.json`, para que lo que dices entre en el chat al momento.
7. **Tus chats:** añade a tu `~/.claude/CLAUDE.md` algo así (con tu ruta):

   > Si te llega un mensaje «[Llamada de teléfono · ID …]», contesta con `python3 /ruta/llamada/herramientas/llamame.py --sigue ID "texto"` y despídete con `--cuelga ID "despedida"`. Para avisar de algo urgente: `llamame.py "mensaje" --de <chat> --conversar`.

Si en un chat dices «no me llames», ese chat deja de llamarte; con «ya puedes llamarme», vuelve a hacerlo. Si existe un archivo `PAUSA-GENERAL` en la carpeta, no llama ninguno.

## Avisos importantes

- **Seguridad:** la centralita lanza Claude Code con `--dangerously-skip-permissions` para contestarte sin pedir permisos. Quien pueda hablar por tu teléfono puede pedirle cosas a tus chats. Úsalo solo en tu Mac y con tu iPhone.
- **Piezas internas:** usa partes de Claude Code que no son públicas, como el socket de cada sesión y sus archivos en `~/.claude`. Una actualización de Claude Code puede romperlo.
- **Uso personal:** es un proyecto para una sola persona, no un servicio. Sin garantías.
- **Idioma:** el código, los textos y la voz están en español (es-ES). Si lo quieres en otro idioma, hay que traducir los textos de la centralita y de las apps, y cambiar el reconocedor de voz.

---

# Llamada (English)

**Your Claude Code calls you on your iPhone and Apple Watch.**

When a Claude Code chat ends its turn with a question and you don't reply in writing within a minute, your iPhone rings like a real call (CallKit). You pick up, a voice reads you the question and you answer by speaking. Your answer reaches the chat as if you had typed it, and the chat replies over the phone. You can also call your chats from the app.

**Pieces:**

- `centralita.py`: the Mac daemon that watches the chats and relays the conversation.
- `herramientas/llamame.py`: the CLI the chats use to talk to you during a call.
- The iPhone and Watch apps: SwiftUI, CallKit and PushKit.
- Supabase: the relay between the Mac and the phone.
- Voice: the iPhone's own voice, or optionally Google Text-to-Speech.

**Setup:**

1. Copy `config.example.env` to `config.env` and fill it in.
2. Run `./genera-secretos.sh` and paste `supabase-listo.sql` into the Supabase SQL editor.
3. Run `./instala.sh` to install the app on your iPhone, then open it once.
4. Load the LaunchAgent from `com.llamada.centralita.plist.ejemplo`.
5. Set `"crossSessionInbound": "accept"` in `~/.claude/settings.json`.
6. Tell your chats in `CLAUDE.md` how to use `llamame.py`, as in step 7 above.

You need an Apple Developer account, a Supabase project, Xcode and XcodeGen.

**Warnings:**

- **Security:** the daemon runs Claude Code with `--dangerously-skip-permissions`, so anyone who can talk through your phone can instruct your chats. Use it only on your own Mac and phone.
- **Internals:** it relies on Claude Code internals (per-session sockets and files under `~/.claude`), so a Claude Code update may break it.
- **Personal use:** this is a one-person project, not a service, and it comes with no warranty.
- **Language:** code comments, prompts and the voice are in Spanish (es-ES).

## Licencia / License

MIT. Ver / see `LICENSE`.

Música del vídeo / Video music: «Inspiring Cinematic Music», Tunetank (Pixabay Content License).
