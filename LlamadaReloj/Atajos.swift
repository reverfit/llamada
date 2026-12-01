import AppIntents

/// «Llamar a Web»: para el botón de acción del Apple Watch Ultra (Ajustes › Botón de acción › Atajo).
/// Abre la app y llama al chat Web al momento. Está en la app del iPhone y en la del reloj (mismo nombre) para que
/// el atajo hecho en Atajos del iPhone con «Mostrar en Apple Watch» funcione en el reloj.
struct LlamarAWeb: AppIntent {
    static var title: LocalizedStringResource = "Llamar a Web"
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        Central.shared.arrancar()
        Central.shared.llamar(ChatAnclado(id: "local_472276a9-6bcc-495a-8af4-ba48ee5f7325", nombre: "Web"))
        return .result()
    }
}

struct AtajosLlamada: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: LlamarAWeb(), phrases: ["Llamar a Web con \(.applicationName)"],
                    shortTitle: "Llamar a Web", systemImageName: "phone.fill")
    }
}
