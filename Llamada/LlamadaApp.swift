import SwiftUI
import UIKit

@main
struct LlamadaApp: App {
    @UIApplicationDelegateAdaptor(Delegado.self) var delegado

    var body: some Scene {
        WindowGroup {
            Pantalla().environmentObject(Central.shared)
        }
    }
}

final class Delegado: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // PushKit tiene que quedar registrado nada más arrancar: iOS despierta la app en segundo plano con cada llamada.
        Central.shared.arrancar()
        return true
    }
}

struct Pantalla: View {
    @EnvironmentObject var central: Central
    @StateObject private var lista = Lista()
    @State private var modo: EditMode = .inactive

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(lista.visibles(central.chats)) { chat in
                        Button { central.llamar(chat) } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "phone.fill").foregroundStyle(.white)
                                    .frame(width: 40, height: 40).background(Circle().fill(Color.green))
                                Text(chat.nombre).font(.title3).foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .disabled(central.enLlamada || modo.isEditing)
                    }
                    .onDelete { lista.quitar($0, central.chats) }
                    .onMove { lista.mover($0, $1, central.chats) }
                } header: {
                    Text(central.estado)
                }

                if modo.isEditing && !lista.ocultos(central.chats).isEmpty {
                    Section("Quitados") {
                        ForEach(lista.ocultos(central.chats)) { chat in
                            Button { lista.recuperar(chat) } label: {
                                HStack(spacing: 14) {
                                    Image(systemName: "plus.circle.fill").font(.title2).foregroundStyle(.green)
                                    Text(chat.nombre).font(.title3).foregroundStyle(.primary)
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                        }
                    }
                }

                if !central.conversacion.isEmpty && !modo.isEditing {
                    Section("Última llamada") {
                        ForEach(central.conversacion) { l in
                            Text(l.texto).font(.body)
                                .foregroundStyle(l.deClaude ? Color.primary : Color.orange)
                        }
                    }
                }
            }
            .navigationTitle("Llamada")
            .toolbar { EditButton() }
            .environment(\.editMode, $modo)
            .refreshable { central.refrescarChats() }
        }
        .onAppear { central.pedirPermisos() }
        .fullScreenCover(isPresented: Binding(get: { central.enLlamada }, set: { _ in })) {
            PantallaLlamada().environmentObject(central)
        }
    }
}

/// Pantalla durante la llamada, igual que la de llamada del iPhone: nombre y tiempo arriba y abajo la rejilla de
/// seis botones (altavoz, FaceTime, silenciar / más, colgar, teclado). Los que no tienen sentido aquí, apagados.
struct PantallaLlamada: View {
    @EnvironmentObject var central: Central

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(white: 0.32), Color(white: 0.10)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            VStack(spacing: 0) {
                VStack(spacing: 6) {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text(estado(ctx.date))
                            .font(.system(size: 17))
                            .foregroundStyle(.white.opacity(0.75))
                            .monospacedDigit()
                    }
                    Text(central.conQuien)
                        .font(.system(size: 34, weight: .regular))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                }
                .padding(.top, 64)
                .padding(.horizontal, 24)

                Spacer()

                Grid(horizontalSpacing: 26, verticalSpacing: 26) {
                    GridRow {
                        boton(central.altavoz ? "speaker.wave.3.fill" : "speaker.wave.2.fill", "altavoz",
                              activo: central.altavoz) { central.alternarAltavoz() }
                        boton("video.fill", "FaceTime", apagado: true) {}
                        boton("mic.slash.fill", "silenciar", activo: central.silenciado) { central.alternarSilencio() }
                    }
                    GridRow {
                        boton("ellipsis", "más", apagado: true) {}
                        Button { central.colgar() } label: {
                            VStack(spacing: 8) {
                                Image(systemName: "phone.down.fill")
                                    .font(.system(size: 30))
                                    .foregroundStyle(.white)
                                    .frame(width: 80, height: 80)
                                    .background(Circle().fill(Color(red: 1.0, green: 0.23, blue: 0.19)))
                                Text("finalizar").font(.system(size: 13)).foregroundStyle(.white)
                                    .lineLimit(1).minimumScaleFactor(0.7)
                            }
                        }
                        boton("circle.grid.3x3.fill", "teclado", apagado: true) {}
                    }
                }
                .padding(.bottom, 60)
            }
        }
    }

    private func estado(_ ahora: Date) -> String {
        guard let inicio = central.inicioLlamada else { return "llamando…" }
        let s = max(0, Int(ahora.timeIntervalSince(inicio)))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    private func boton(_ icono: String, _ nombre: String, activo: Bool = false, apagado: Bool = false,
                       accion: @escaping () -> Void) -> some View {
        Button(action: accion) {
            VStack(spacing: 8) {
                Image(systemName: icono)
                    .font(.system(size: 28))
                    .foregroundStyle(activo ? Color.black : Color.white)
                    .frame(width: 80, height: 80)
                    .background(Circle().fill(activo ? Color.white : Color.white.opacity(0.2)))
                Text(nombre).font(.system(size: 13)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
            }
            .opacity(apagado ? 0.4 : 1)
        }
        .disabled(apagado)
    }
}
