import Foundation
import AVFoundation
import CallKit
import PushKit

/// La llamada en el Apple Watch. Igual que en el iPhone, salvo que el reloj no pasa la voz a texto:
/// graba lo que dice él hasta que se calla, manda el audio y el Mac lo convierte en texto.
final class Central: NSObject, ObservableObject {
    static let shared = Central()

    @Published var estado = "Conectando"
    @Published var chats: [ChatAnclado] = Central.chatsGuardados()
    @Published var enLlamada = false
    enum Fase { case conectando, hablando, escuchando, pensando }
    @Published var fase: Fase = .conectando
    @Published var conQuien = ""
    @Published var inicioLlamada: Date?
    @Published var silenciado = false
    @Published var activo: Bool = UserDefaults.standard.object(forKey: "activo") as? Bool ?? true {
        didSet { UserDefaults.standard.set(activo, forKey: "activo"); registrarToken() }
    }

    private struct Actual { let uuid: UUID; var id: String; let de: String; let saliente: Bool }

    private var registro: PKPushRegistry?
    private var token: String?
    private let proveedor: CXProvider
    private let controlador = CXCallController()
    private let voz = AVSpeechSynthesizer()
    private var tono: AVAudioPlayer?
    private var reproductor: AVAudioPlayer?
    private var colaVoz: [Data] = []
    private let dime: Data? = Bundle.main.url(forResource: "dime", withExtension: "mp3").flatMap { try? Data(contentsOf: $0) }
    private var grabadora: AVAudioRecorder?
    private let archivo = FileManager.default.temporaryDirectory.appendingPathComponent("dicho.m4a")

    private var actual: Actual?
    private var mensajeInicial = ""
    private var ultimoTurno: Int64 = 0
    private var descolgada = false
    private var cerrada = false
    private var escuchando = false
    private var esperando = false
    private var colgarAlAcabarDeHablar = false
    private var volverAEsperar = false
    private var dijoAlgo = false            // en toda la llamada
    private var hablaAhora = false          // en este turno ya ha hablado
    private var ultimaVoz = Date()
    private var inicioEscucha = Date()
    private var relojSinDescolgar: Timer?
    private var relojOtro: Timer?   // mientras suena: ¿se ha cogido o cortado en el otro aparato?
    private var relojEscucha: Timer?
    private var relojEspera: Timer?
    private var inicioEspera = Date()
    private var audioListo = false
    private var macApagado = false
    private var ultimaMiradaMac = Date()

    // Tiempos (segundos) y umbral de voz (decibelios del micro del reloj).
    private let sinDescolgar: TimeInterval = 45
    private let esperaPrimeraPalabra: TimeInterval = 20
    private let silencioFinal: TimeInterval = 1.6
    private let escuchaMaxima: TimeInterval = 55
    private let esperaMaximaClaude: TimeInterval = 15 * 60
    private let macSinSenales: TimeInterval = 90      // la centralita deja su «sigo vivo» cada 30 s
    private let umbralVoz: Float = -32

    override init() {
        let c = CXProviderConfiguration()
        c.supportsVideo = false
        c.maximumCallGroups = 1
        c.maximumCallsPerCallGroup = 1
        c.supportedHandleTypes = [.generic]
        c.includesCallsInRecents = false
        proveedor = CXProvider(configuration: c)
        super.init()
        proveedor.setDelegate(self, queue: nil)
        voz.delegate = self
        voz.usesApplicationAudioSession = true
        if let url = Bundle.main.url(forResource: "espera", withExtension: "wav") {
            tono = try? AVAudioPlayer(contentsOf: url)
            tono?.numberOfLoops = -1
            tono?.volume = 0.5
        }
    }

    func arrancar() {
        guard registro == nil else { return }
        let r = PKPushRegistry(queue: .main)
        r.delegate = self
        r.desiredPushTypes = [.voIP]
        registro = r
    }

    func pedirPermisos() {
        AVAudioApplication.requestRecordPermission { _ in }
        refrescarChats()
    }

    func refrescarChats() {
        Servidor.chats { lista in
            guard let lista else { return }
            self.chats = lista
            if let d = try? JSONEncoder().encode(lista) { UserDefaults.standard.set(d, forKey: "chats") }
        }
    }

    private static func chatsGuardados() -> [ChatAnclado] {
        guard let d = UserDefaults.standard.data(forKey: "chats") else { return [] }
        return (try? JSONDecoder().decode([ChatAnclado].self, from: d)) ?? []
    }

    private func registrarToken() {
        guard let token else { return }
        let entorno = Bundle.main.object(forInfoDictionaryKey: "LlamadaEntorno") as? String ?? "sandbox"
        Servidor.registrar(token: token, entorno: entorno, activo: activo) { ok in
            self.estado = ok ? (self.activo ? "Suena en el reloj y en el iPhone" : "Suena solo en el iPhone") : "Sin conexión"
        }
    }

    // MARK: Llamar tú

    func llamar(_ chat: ChatAnclado) {
        guard actual == nil else { return }
        let uuid = UUID()
        prepararNueva(Actual(uuid: uuid, id: "", de: chat.nombre, saliente: true))
        let accion = CXStartCallAction(call: uuid, handle: CXHandle(type: .generic, value: "Claude · \(chat.nombre)"))
        controlador.request(CXTransaction(action: accion)) { error in
            DispatchQueue.main.async { if error != nil { self.limpiar(); self.estado = "No se pudo llamar" } }
        }
        Servidor.iniciar(chat: chat.id) { id in
            guard self.actual?.uuid == uuid else { return }
            if let id { self.actual?.id = id; self.enviarSiPendiente() } else { self.decirYColgar("No consigo conectar con el Mac.", estado: "error") }
        }
        Servidor.macVivo { edad in
            guard self.actual?.uuid == uuid, let edad, edad > self.macSinSenales else { return }
            self.avisarMacApagado()
        }
    }

    /// El Mac está apagado o dormido: nadie va a contestar (ni a pasar a texto lo que diga), se dice y se cuelga.
    private func avisarMacApagado() {
        macApagado = true
        guard audioListo, !cerrada else { return }
        reproductor?.stop(); reproductor = nil; colaVoz = []
        voz.stopSpeaking(at: .immediate)
        decirYColgar("El Mac está apagado o dormido. Ahora no te puede contestar ningún chat.", estado: "error")
    }

    func colgar() {
        guard let a = actual else { return }
        controlador.request(CXTransaction(action: CXEndCallAction(call: a.uuid))) { _ in }
    }

    func alternarSilencio() {
        guard let a = actual else { return }
        controlador.request(CXTransaction(action: CXSetMutedCallAction(call: a.uuid, muted: !silenciado))) { _ in }
    }

    // MARK: Ciclo de la conversación

    private func prepararNueva(_ a: Actual) {
        actual = a
        ultimoTurno = 0
        descolgada = false; cerrada = false; escuchando = false; esperando = false
        colgarAlAcabarDeHablar = false; volverAEsperar = false; dijoAlgo = false; pendienteDeEnviar = nil
        enLlamada = true
        fase = .conectando
        conQuien = a.de.isEmpty ? "Claude" : a.de
        inicioLlamada = nil
        silenciado = false
        audioListo = false; macApagado = false
    }

    private func configurarAudio() {
        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [])
    }

    private func hablar(_ t: String) {
        tono?.stop()
        fase = .hablando
        if inicioLlamada == nil { inicioLlamada = Date() }
        let u = AVSpeechUtterance(string: t)
        u.voice = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "es-ES" }
            .max { $0.quality.rawValue < $1.quality.rawValue } ?? AVSpeechSynthesisVoice(language: "es-ES")
        u.postUtteranceDelay = 0.15
        voz.speak(u)
    }

    /// Las frases con la voz de Google (Aoede) que graba el Mac; si alguna no llega, la voz del reloj.
    private func decir(_ frases: [String], respaldo: String, reintentar: TimeInterval = 2) {
        guard let a = actual else { return }
        let id = a.id, uuid = a.uuid
        let limite = Date().addingTimeInterval(reintentar)
        var audios = [Data?](repeating: nil, count: frases.count)
        var pendientes = frases.count
        func buscar(_ i: Int) {
            Servidor.audio(llamada: id, texto: frases[i]) { d in
                guard self.actual?.uuid == uuid else { return }
                if d == nil && Date() < limite {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { buscar(i) }
                    return
                }
                audios[i] = d
                pendientes -= 1
                if pendientes == 0 {
                    let todos = audios.compactMap { $0 }
                    if todos.count == frases.count { self.reproducir(todos) } else { self.hablar(respaldo) }
                }
            }
        }
        if frases.isEmpty { hablar(respaldo); return }
        for i in frases.indices { buscar(i) }
    }

    private func reproducir(_ audios: [Data]) {
        tono?.stop()
        fase = .hablando
        if inicioLlamada == nil { inicioLlamada = Date() }
        colaVoz = audios
        siguienteVoz()
    }

    private func siguienteVoz() {
        guard !colaVoz.isEmpty else { acaboDeHablar(); return }
        let d = colaVoz.removeFirst()
        guard let p = try? AVAudioPlayer(data: d) else { siguienteVoz(); return }
        p.delegate = self
        p.volume = 1.0
        reproductor = p
        if !p.play() { siguienteVoz() }
    }

    /// Graba hasta que él se calla (o 20 s sin decir nada, o 55 s en total).
    private func escuchar() {
        guard actual != nil, !cerrada, !escuchando else { return }
        guard AVAudioApplication.shared.recordPermission == .granted else {
            decirYColgar("Me falta el permiso del micrófono.", estado: "error")
            return
        }
        try? FileManager.default.removeItem(at: archivo)
        let ajustes: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000,
                                      AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000]
        guard let g = try? AVAudioRecorder(url: archivo, settings: ajustes) else {
            decirYColgar("No puedo usar el micrófono.", estado: "error")
            return
        }
        g.isMeteringEnabled = true
        guard g.record() else {
            decirYColgar("No puedo usar el micrófono.", estado: "error")
            return
        }
        grabadora = g
        escuchando = true
        hablaAhora = false
        inicioEscucha = Date()
        ultimaVoz = Date()
        fase = .escuchando
        relojEscucha?.invalidate()
        relojEscucha = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.medir() }
    }

    private func medir() {
        guard escuchando, let g = grabadora else { return }
        g.updateMeters()
        let ahora = Date()
        if !silenciado && g.averagePower(forChannel: 0) > umbralVoz {
            hablaAhora = true
            ultimaVoz = ahora
        }
        if hablaAhora && ahora.timeIntervalSince(ultimaVoz) > silencioFinal { finTurno(); return }
        if !hablaAhora && ahora.timeIntervalSince(inicioEscucha) > esperaPrimeraPalabra { finTurno(); return }
        if ahora.timeIntervalSince(inicioEscucha) > escuchaMaxima { finTurno() }
    }

    private func pararEscucha() {
        relojEscucha?.invalidate()
        guard escuchando else { return }
        escuchando = false
        grabadora?.stop()
        grabadora = nil
    }

    private func finTurno() {
        guard escuchando else { return }
        pararEscucha()
        guard hablaAhora, let audio = try? Data(contentsOf: archivo), audio.count > 1000 else {
            colgarDesdeAqui(estado: dijoAlgo || actual?.saliente == true ? "colgada" : "sin_respuesta")
            return
        }
        dijoAlgo = true
        pendienteDeEnviar = audio
        enviarSiPendiente()
        empezarEspera()
    }

    private var pendienteDeEnviar: Data?

    private func enviarSiPendiente() {
        guard let a = actual, !a.id.isEmpty, let audio = pendienteDeEnviar else { return }
        pendienteDeEnviar = nil
        Servidor.oir(id: a.id, audio: audio) { ok in
            if !ok && self.actual?.uuid == a.uuid { self.decirYColgar("No consigo enviar lo que has dicho.", estado: "error") }
        }
    }

    /// `retrasoTono`: tras una frase con más detrás, el tono espera un poco por si el resto ya está listo.
    private func empezarEspera(retrasoTono: TimeInterval = 0) {
        esperando = true
        fase = .pensando
        inicioEspera = Date()
        ultimaMiradaMac = Date()
        let uuid = actual?.uuid
        let ponerTono = {
            guard self.esperando, self.actual?.uuid == uuid else { return }
            self.tono?.currentTime = 0
            self.tono?.play()
        }
        if retrasoTono > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + retrasoTono, execute: ponerTono) } else { ponerTono() }
        relojEspera?.invalidate()
        relojEspera = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in self?.mirarRespuesta() }
        if retrasoTono > 0 { mirarRespuesta() }
    }

    private func pararEspera() {
        esperando = false
        relojEspera?.invalidate()
        tono?.stop()
    }

    private func mirarRespuesta() {
        guard esperando, let a = actual, !a.id.isEmpty else { return }
        if Date().timeIntervalSince(inicioEspera) > esperaMaximaClaude {
            pararEspera()
            decirYColgar("Se ha cortado la conexión con el Mac.", estado: "error")
            return
        }
        if Date().timeIntervalSince(inicioEspera) > 20 && Date().timeIntervalSince(ultimaMiradaMac) > 30 {
            ultimaMiradaMac = Date()
            let uuid = a.uuid
            Servidor.macVivo { edad in
                guard self.esperando, self.actual?.uuid == uuid, let edad, edad > self.macSinSenales else { return }
                self.pararEspera()
                self.decirYColgar("Se ha apagado o dormido el Mac. Cuando vuelva, el chat recibirá lo que le has dicho.", estado: "error")
            }
        }
        Servidor.leer(id: a.id, desde: ultimoTurno) { turnos in
            guard self.esperando, self.actual?.uuid == a.uuid, let turnos, !turnos.isEmpty else { return }
            self.esperando = false
            self.relojEspera?.invalidate()
            self.ultimoTurno = turnos.map(\.id).max() ?? self.ultimoTurno
            let dicho = turnos.map(\.texto).joined(separator: " ")
            self.colgarAlAcabarDeHablar = turnos.contains { $0.fin }
            self.volverAEsperar = !self.colgarAlAcabarDeHablar && (turnos.last?.sigue ?? false)
            self.decir(turnos.map(\.texto), respaldo: dicho)
        }
    }

    private func decirYColgar(_ t: String, estado: String) {
        guard let a = actual, !cerrada else { return }
        pararEscucha(); pararEspera()
        cerrada = true
        Servidor.contestar(id: a.id, estado: estado)
        if descolgada || a.saliente {
            colgarAlAcabarDeHablar = true
            hablar(t)
        } else {
            terminarLlamada()
        }
    }

    private func colgarDesdeAqui(estado: String) {
        guard let a = actual else { return }
        if !cerrada { cerrada = true; Servidor.contestar(id: a.id, estado: estado) }
        terminarLlamada()
    }

    private func terminarLlamada() {
        guard let a = actual else { return }
        controlador.request(CXTransaction(action: CXEndCallAction(call: a.uuid))) { error in
            if error != nil {
                DispatchQueue.main.async {
                    self.proveedor.reportCall(with: a.uuid, endedAt: nil, reason: .remoteEnded)
                    self.limpiar()
                }
            }
        }
    }

    /// Suenan el iPhone y el reloj a la vez: si se descuelga, se rechaza o se acaba en el otro, aquí deja de sonar
    /// sin tocar el estado de la llamada.
    private func vigilarOtroAparato(uuid: UUID, id: String) {
        relojOtro?.invalidate()
        relojOtro = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] t in
            guard let self, let a = self.actual, a.uuid == uuid, !self.descolgada, !self.cerrada else { t.invalidate(); return }
            Servidor.estado(id: id) { e in
                guard let e, let a = self.actual, a.uuid == uuid, !self.descolgada, !self.cerrada else { return }
                guard e != "enviando" && e != "sonando" else { return }
                self.cerrada = true
                self.proveedor.reportCall(with: uuid, endedAt: nil, reason: e == "descolgada" ? .answeredElsewhere : .remoteEnded)
                self.limpiar()
            }
        }
    }

    private func limpiar() {
        relojSinDescolgar?.invalidate()
        relojOtro?.invalidate()
        pararEscucha(); pararEspera()
        if voz.isSpeaking { voz.stopSpeaking(at: .immediate) }
        reproductor?.stop(); reproductor = nil; colaVoz = []
        actual = nil
        enLlamada = false
    }

    fileprivate func acaboDeHablar() {
        guard actual != nil else { return }
        if colgarAlAcabarDeHablar {
            colgarDesdeAqui(estado: "colgada")
        } else if volverAEsperar && !cerrada {
            volverAEsperar = false
            empezarEspera(retrasoTono: 1.0)
        } else if descolgada && !cerrada && !esperando {
            escuchar()
        }
    }
}

// MARK: - Avisos VoIP

extension Central: PKPushRegistryDelegate {
    func pushRegistry(_ registry: PKPushRegistry, didUpdate credentials: PKPushCredentials, for type: PKPushType) {
        token = credentials.token.map { String(format: "%02x", $0) }.joined()
        registrarToken()
    }

    func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
        estado = "Sin conexión"
    }

    func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload,
                      for type: PKPushType, completion: @escaping () -> Void) {
        let d = payload.dictionaryPayload
        let id = d["id"] as? String ?? ""
        let de = (d["de"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let mensaje = d["mensaje"] as? String ?? ""
        let turno = (d["turno"] as? NSNumber)?.int64Value ?? 0

        let u = CXCallUpdate()
        u.remoteHandle = CXHandle(type: .generic, value: "Claude")
        u.localizedCallerName = de.isEmpty ? "Claude" : "Claude · \(de)"
        u.hasVideo = false
        u.supportsHolding = false
        u.supportsGrouping = false
        u.supportsUngrouping = false
        u.supportsDTMF = false

        let ocupada = actual != nil
        let uuid = UUID()
        proveedor.reportNewIncomingCall(with: uuid, update: u) { error in
            DispatchQueue.main.async {
                if error != nil {
                    Servidor.contestar(id: id, estado: "error")
                } else if ocupada {
                    self.proveedor.reportCall(with: uuid, endedAt: nil, reason: .failed)
                    Servidor.contestar(id: id, estado: "ocupada")
                } else {
                    self.prepararNueva(Actual(uuid: uuid, id: id, de: de, saliente: false))
                    self.ultimoTurno = turno
                    self.mensajeInicial = "Hola \(Secretos.saludo). " + (de.isEmpty ? "" : "Te llama el chat \(de). ") + mensaje
                    Servidor.contestar(id: id, estado: "sonando")
                    self.vigilarOtroAparato(uuid: uuid, id: id)
                    self.relojSinDescolgar = Timer.scheduledTimer(withTimeInterval: self.sinDescolgar, repeats: false) { _ in
                        guard let a = self.actual, a.uuid == uuid, !self.descolgada else { return }
                        self.proveedor.reportCall(with: uuid, endedAt: nil, reason: .unanswered)
                        Servidor.contestar(id: id, estado: "sin_respuesta")
                        self.limpiar()
                    }
                }
                completion()
            }
        }
    }
}

// MARK: - CallKit

extension Central: CXProviderDelegate {
    func providerDidReset(_ provider: CXProvider) {
        if let a = actual, !cerrada { Servidor.contestar(id: a.id, estado: "error") }
        limpiar()
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        configurarAudio()
        descolgada = true
        action.fulfill()
        proveedor.reportOutgoingCall(with: action.callUUID, startedConnectingAt: nil)
        proveedor.reportOutgoingCall(with: action.callUUID, connectedAt: nil)
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        guard let a = actual, a.uuid == action.callUUID else { action.fail(); return }
        descolgada = true
        relojSinDescolgar?.invalidate()
        relojOtro?.invalidate()
        configurarAudio()
        Servidor.contestar(id: a.id, estado: "descolgada")
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        silenciado = action.isMuted
        action.fulfill()
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        guard let a = actual, descolgada, !cerrada else { return }
        audioListo = true
        if macApagado { avisarMacApagado(); return }
        if a.saliente {
            if let d = dime { reproducir([d]) } else { hablar("Dime.") }
        } else {
            decir([mensajeInicial], respaldo: mensajeInicial, reintentar: 3)
        }
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {}

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        guard let a = actual, a.uuid == action.callUUID else { action.fulfill(); return }
        if !cerrada {
            cerrada = true
            if !descolgada {
                Servidor.contestar(id: a.id, estado: "rechazada")
            } else {
                // Colgó él mientras hablaba: lo dicho se envía y luego se marca como colgada.
                let hablaba = escuchando && hablaAhora
                pararEscucha()
                if hablaba, !a.id.isEmpty, let audio = try? Data(contentsOf: archivo), audio.count > 1000 {
                    Servidor.oir(id: a.id, audio: audio) { _ in Servidor.contestar(id: a.id, estado: "colgada") }
                } else {
                    Servidor.contestar(id: a.id, estado: "colgada")
                }
            }
        }
        limpiar()
        action.fulfill()
    }
}

// MARK: - Voz

extension Central: AVAudioPlayerDelegate {
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async {
            guard player === self.reproductor else { return }
            self.siguienteVoz()
        }
    }
}

extension Central: AVSpeechSynthesizerDelegate {
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { self.acaboDeHablar() }
    }
}
