import SwiftUI
import WatchKit

@main
struct RelojApp: App {
    @WKApplicationDelegateAdaptor(Delegado.self) var delegado

    var body: some Scene {
        WindowGroup {
            Pantalla().environmentObject(Central.shared)
        }
    }
}

final class Delegado: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        // PushKit tiene que quedar registrado nada más arrancar: watchOS despierta la app con cada llamada.
        Central.shared.arrancar()
    }
}

struct Pantalla: View {
    @EnvironmentObject var central: Central

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(central.chats) { chat in
                        Button { central.llamar(chat) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "phone.fill").font(.footnote).foregroundStyle(.white)
                                    .frame(width: 28, height: 28).background(Circle().fill(Color.green))
                                Text(chat.nombre).lineLimit(2).minimumScaleFactor(0.8)
                            }
                        }
                        .disabled(central.enLlamada)
                    }
                } header: {
                    Text(central.estado)
                }
                Section {
                    Toggle("Sonar en el reloj", isOn: $central.activo)
                }
            }
            .navigationTitle("Llamada")
        }
        .onAppear { central.pedirPermisos() }
        .fullScreenCover(isPresented: Binding(get: { central.enLlamada }, set: { _ in })) {
            PantallaLlamada().environmentObject(central)
        }
    }
}

struct PantallaLlamada: View {
    @EnvironmentObject var central: Central

    var body: some View {
        VStack(spacing: 6) {
            Text(central.conQuien).font(.headline).lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(.center)
            TimelineView(.periodic(from: .now, by: 1)) { ctx in
                Text(tiempo(ctx.date)).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            }
            Image(systemName: icono).font(.title2).foregroundStyle(central.fase == .escuchando ? .green : .secondary)
                .frame(height: 30)
            Spacer(minLength: 0)
            HStack(spacing: 18) {
                Button { central.alternarSilencio() } label: {
                    Image(systemName: "mic.slash.fill").font(.title3)
                        .foregroundStyle(central.silenciado ? Color.black : Color.white)
                        .frame(width: 52, height: 52)
                        .background(Circle().fill(central.silenciado ? Color.white : Color.white.opacity(0.2)))
                }
                .buttonStyle(.plain)
                Button { central.colgar() } label: {
                    Image(systemName: "phone.down.fill").font(.title3).foregroundStyle(.white)
                        .frame(width: 52, height: 52)
                        .background(Circle().fill(Color(red: 1.0, green: 0.23, blue: 0.19)))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 4)
    }

    private var icono: String {
        switch central.fase {
        case .conectando: return "ellipsis"
        case .hablando: return "speaker.wave.2.fill"
        case .escuchando: return "waveform"
        case .pensando: return "hourglass"
        }
    }

    private func tiempo(_ ahora: Date) -> String {
        guard let inicio = central.inicioLlamada else { return "llamando…" }
        let s = max(0, Int(ahora.timeIntervalSince(inicio)))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}
