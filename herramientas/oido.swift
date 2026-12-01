// Pasa a texto un audio (lo que dices en el Apple Watch) con el reconocedor de voz del propio Mac.
// Sin internet ni coste. Uso: oido fichero.m4a  → imprime el texto (vacío si no se entiende nada).
// Compilar: swiftc -O -parse-as-library oido.swift -o oido
import Foundation
import Speech
import AVFoundation

@main struct Oido {
    static func main() async {
        guard CommandLine.arguments.count > 1 else { FileHandle.standardError.write("uso: oido audio\n".data(using: .utf8)!); exit(1) }
        do {
            guard let idioma = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "es-ES")) else { exit(1) }
            let tr = SpeechTranscriber(locale: idioma, preset: .transcription)
            if let pedir = try await AssetInventory.assetInstallationRequest(supporting: [tr]) { try await pedir.downloadAndInstall() }
            let an = SpeechAnalyzer(modules: [tr])
            let f = try AVAudioFile(forReading: URL(fileURLWithPath: CommandLine.arguments[1]))
            async let texto: String = tr.results.reduce("") { $0 + String($1.text.characters) }
            if let fin = try await an.analyzeSequence(from: f) { try await an.finalizeAndFinish(through: fin) } else { await an.cancelAndFinishNow() }
            print(try await texto.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            FileHandle.standardError.write("\(error)\n".data(using: .utf8)!)
            exit(1)
        }
    }
}
