import Foundation
import UIKit
import CryptoKit

struct ChatAnclado: Identifiable, Codable, Hashable { let id: String; let nombre: String }
struct TurnoClaude { let id: Int64; let texto: String; let fin: Bool; let sigue: Bool }

/// Habla con Supabase por funciones que piden la clave secreta de la app.
enum Servidor {
    static func registrar(token: String, entorno: String, hecho: @escaping (Bool) -> Void) {
        rpc("llamada_registrar", ["p_secreto": Secretos.secreto, "p_token": token, "p_entorno": entorno], intentos: 3) { d in hecho(d != nil) }
    }

    static func contestar(id: String, estado: String, respuesta: String? = nil, hecho: (() -> Void)? = nil) {
        guard !id.isEmpty else { hecho?(); return }
        let cuerpo: [String: Any] = ["p_secreto": Secretos.secreto, "p_id": id, "p_estado": estado, "p_respuesta": respuesta ?? NSNull()]
        rpc("llamada_contestar", cuerpo, intentos: 3) { _ in hecho?() }
    }

    static func chats(hecho: @escaping ([ChatAnclado]?) -> Void) {
        rpc("llamada_chats", ["p_secreto": Secretos.secreto], intentos: 2) { d in
            guard let d, let filas = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { hecho(nil); return }
            hecho(filas.compactMap { f in
                guard let id = f["id"] as? String, let n = f["nombre"] as? String else { return nil }
                return ChatAnclado(id: id, nombre: n)
            })
        }
    }

    static func iniciar(chat: String, hecho: @escaping (String?) -> Void) {
        rpc("llamada_iniciar", ["p_secreto": Secretos.secreto, "p_chat": chat], intentos: 3) { d in
            guard let d, let id = try? JSONSerialization.jsonObject(with: d, options: .fragmentsAllowed) as? String else { hecho(nil); return }
            hecho(id)
        }
    }

    static func decir(id: String, texto: String, hecho: @escaping (Bool) -> Void) {
        rpc("llamada_decir", ["p_secreto": Secretos.secreto, "p_id": id, "p_texto": texto], intentos: 3) { d in hecho(d != nil) }
    }

    /// En qué está la llamada (para dejar de sonar si se ha cogido o cortado en el otro aparato).
    static func estado(id: String, hecho: @escaping (String?) -> Void) {
        rpc("llamada_estado", ["p_secreto": Secretos.secreto, "p_id": id], intentos: 1) { d in
            guard let d else { hecho(nil); return }
            hecho(try? JSONSerialization.jsonObject(with: d, options: .fragmentsAllowed) as? String)
        }
    }

    static func leer(id: String, desde: Int64, hecho: @escaping ([TurnoClaude]?) -> Void) {
        rpc("llamada_leer", ["p_secreto": Secretos.secreto, "p_id": id, "p_desde": desde], intentos: 1) { d in
            guard let d, let filas = try? JSONSerialization.jsonObject(with: d) as? [[String: Any]] else { hecho(nil); return }
            hecho(filas.compactMap { f in
                guard let n = (f["id"] as? NSNumber)?.int64Value, let t = f["texto"] as? String else { return nil }
                return TurnoClaude(id: n, texto: t, fin: (f["fin"] as? Bool) ?? false, sigue: (f["sigue"] as? Bool) ?? false)
            })
        }
    }

    /// La frase grabada con la voz de Google, si el Mac ya la ha dejado (si no, nil y habla Marisol).
    static func audio(llamada: String, texto: String, hecho: @escaping (Data?) -> Void) {
        let h = SHA256.hash(data: Data(texto.utf8)).map { String(format: "%02x", $0) }.joined().prefix(32)
        guard !llamada.isEmpty, let url = URL(string: Secretos.url + "/storage/v1/object/public/llamada-voz/\(llamada)/\(h).mp3") else {
            hecho(nil); return
        }
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        r.setValue(Secretos.anon, forHTTPHeaderField: "apikey")
        URLSession.shared.dataTask(with: r) { datos, respuesta, _ in
            let ok = (respuesta as? HTTPURLResponse)?.statusCode == 200 && (datos?.count ?? 0) > 500
            DispatchQueue.main.async { hecho(ok ? datos : nil) }
        }.resume()
    }

    /// Segundos desde el último «sigo vivo» de la centralita del Mac (cada 30 s); nil si no se ha podido mirar.
    static func macVivo(hecho: @escaping (TimeInterval?) -> Void) {
        guard let url = URL(string: Secretos.url + "/storage/v1/object/public/llamada-voz/mac/vivo.mp3?t=\(Int(Date().timeIntervalSince1970))") else {
            hecho(nil); return
        }
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        r.setValue(Secretos.anon, forHTTPHeaderField: "apikey")
        URLSession.shared.dataTask(with: r) { datos, respuesta, _ in
            var edad: TimeInterval?
            if (respuesta as? HTTPURLResponse)?.statusCode == 200, let datos,
               let t = String(data: datos, encoding: .utf8).flatMap({ TimeInterval($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) {
                edad = Date().timeIntervalSince1970 - t
            }
            DispatchQueue.main.async { hecho(edad) }
        }.resume()
    }

    /// Llama a una función de Supabase; devuelve el cuerpo de la respuesta (o nil si falla).
    private static func rpc(_ funcion: String, _ cuerpo: [String: Any], intentos: Int, hecho: @escaping (Data?) -> Void) {
        guard let url = URL(string: Secretos.url + "/rest/v1/rpc/" + funcion) else { hecho(nil); return }
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.httpMethod = "POST"
        r.setValue(Secretos.anon, forHTTPHeaderField: "apikey")
        r.setValue("Bearer " + Secretos.anon, forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: cuerpo)

        // Al colgar, iOS puede dormir la app enseguida: se pide tiempo para que lo último salga.
        // (Se pide en el acto, no en diferido: al colgar, iOS duerme la app enseguida y el aviso de «colgada» se perdía.)
        var fondo = UIBackgroundTaskIdentifier.invalid
        let pedirTiempo = { fondo = UIApplication.shared.beginBackgroundTask { UIApplication.shared.endBackgroundTask(fondo) } }
        if Thread.isMainThread { pedirTiempo() } else { DispatchQueue.main.sync(execute: pedirTiempo) }
        URLSession.shared.dataTask(with: r) { datos, respuesta, error in
            let codigo = (respuesta as? HTTPURLResponse)?.statusCode ?? 0
            let ok = error == nil && (200..<300).contains(codigo)
            if !ok && intentos > 1 && codigo < 400 {
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) { rpc(funcion, cuerpo, intentos: intentos - 1, hecho: hecho) }
            } else {
                DispatchQueue.main.async { hecho(ok ? (datos ?? Data()) : nil) }
            }
            DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(fondo) }
        }.resume()
    }
}
