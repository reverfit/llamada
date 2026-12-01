import Foundation

/// Cómo quiere él la lista de chats en su iPhone: en qué orden y cuáles ha quitado. Se guarda en el propio iPhone,
/// así que no toca la lista del Mac; un chat quitado se recupera desde «Editar».
final class Lista: ObservableObject {
    @Published private(set) var orden: [String]
    @Published private(set) var quitados: Set<String>

    init() {
        let d = UserDefaults.standard
        orden = d.stringArray(forKey: "lista.orden") ?? []
        quitados = Set(d.stringArray(forKey: "lista.quitados") ?? [])
    }

    func visibles(_ todos: [ChatAnclado]) -> [ChatAnclado] {
        let v = todos.filter { !quitados.contains($0.id) }
        return v.sorted { posicion($0, en: todos) < posicion($1, en: todos) }
    }

    func ocultos(_ todos: [ChatAnclado]) -> [ChatAnclado] {
        todos.filter { quitados.contains($0.id) }
    }

    func mover(_ desde: IndexSet, _ hasta: Int, _ todos: [ChatAnclado]) {
        var v = visibles(todos).map(\.id)
        v.move(fromOffsets: desde, toOffset: hasta)
        orden = v
        guardar()
    }

    func quitar(_ posiciones: IndexSet, _ todos: [ChatAnclado]) {
        let v = visibles(todos)
        for i in posiciones where i < v.count { quitados.insert(v[i].id) }
        guardar()
    }

    func recuperar(_ chat: ChatAnclado) {
        quitados.remove(chat.id)
        orden.removeAll { $0 == chat.id }
        orden.append(chat.id)
        guardar()
    }

    /// Los que él ha ordenado van primero, en su orden; los nuevos, detrás, en el orden del Mac.
    private func posicion(_ c: ChatAnclado, en todos: [ChatAnclado]) -> Int {
        if let i = orden.firstIndex(of: c.id) { return i }
        return orden.count + (todos.firstIndex(of: c) ?? 0)
    }

    private func guardar() {
        UserDefaults.standard.set(orden, forKey: "lista.orden")
        UserDefaults.standard.set(Array(quitados), forKey: "lista.quitados")
    }
}
