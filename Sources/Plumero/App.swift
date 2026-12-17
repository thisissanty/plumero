import PlumeroCore
import SwiftUI

@MainActor let sharedModel = AppModel()

struct PlumeroApp: App {
    private var model: AppModel { sharedModel }

    var body: some Scene {
        Window("Plumero", id: "main") {
            ContentView()
                .environment(model)
                .tint(Theme.accent)
                .frame(minWidth: 900, minHeight: 600)
                .onAppear { model.start() }
        }
        .defaultSize(width: 1080, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .toolbar) {
                Button("Medir de nuevo") { Task { await model.refresh() } }.keyboardShortcut("r")
            }
        }
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            VStack(spacing: 0) {
                List(selection: $model.pane) {
                    ForEach(Pane.allCases) { pane in
                        Label(pane.title, systemImage: pane.symbol)
                            .badge(badge(for: pane))
                            .tag(pane)
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                MemoryFooter()
            }
            .navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 300)
        } detail: {
            Group {
                if model.report == nil {
                    VStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Midiendo…").foregroundStyle(.secondary)
                    }
                } else {
                    switch model.pane ?? .overview {
                    case .overview: OverviewView()
                    case .apps: AppsView()
                    case .leftovers: LeftoversView()
                    case .startup: StartupView()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .textBackgroundColor))
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !model.ticked.isEmpty { BasketBar().transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
            .animation(.easeOut(duration: 0.2), value: model.ticked.isEmpty)
        }
        .sheet(isPresented: $model.showBasket) { BasketSheet().environment(model) }
    }

    private func badge(for pane: Pane) -> Text? {
        guard let report = model.report else { return nil }
        switch pane {
        case .leftovers: return report.leftovers.isEmpty ? nil : Text("\(report.leftovers.count)")
        case .startup:
            let active = model.startup.filter { !$0.removed }.count
            return active == 0 ? nil : Text("\(active)")
        default: return nil
        }
    }
}

/// Pie de la barra lateral: cuánta memoria quedó fuera de la RAM, siempre a la vista.
struct MemoryFooter: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let s = model.report?.system, s.memTotal > 0 {
            VStack(alignment: .leading, spacing: 6) {
                SizeBar(fraction: s.swapTotal > 0 ? Double(s.swapUsed) / Double(s.swapTotal) : 0,
                        color: s.health == .over ? Theme.strain : .secondary)
                Text(s.swapUsed > 0 ? "\(Fmt.bytes(s.swapUsed)) mudados al disco" : "Todo entra en la memoria")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }
}

struct BasketBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Cerca de \(Fmt.bytes(model.basketSize)) para liberar").font(.headline).monospacedDigit()
                Text(model.ticked.count == 1 ? "1 elemento tildado" : "\(model.ticked.count) elementos tildados")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Destildar todo") { model.ticked = [] }
            Button("Revisar y cerrar…") { model.openBasket() }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

struct BasketSheet: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch model.closePhase {
            case .review: review
            case .running: running
            case .done: done
            }
        }
        .frame(width: 560)
        .frame(minHeight: 320, maxHeight: 560)
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Esto se va a cerrar").font(.title3.weight(.semibold))
                Text("Primero se les pide cerrar. Lo que no responda queda abierto y se puede forzar después.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.basket) { entry in
                        HStack(alignment: .top, spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.title)
                                Text(entry.detail).font(.callout).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 12)
                            Text(Fmt.bytes(model.size(of: entry.refs))).monospacedDigit().foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        Divider().padding(.leading, 20)
                    }
                }
            }
            Divider()
            HStack {
                Spacer()
                Button("Cancelar") { model.showBasket = false }.keyboardShortcut(.cancelAction)
                Button("Cerrar \(model.basket.count == 1 ? "1 elemento" : "\(model.basket.count) elementos")") {
                    Task { await model.closeTicked() }
                }
                .buttonStyle(PrimaryButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
    }

    private var running: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Pidiendo cerrar…").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }

    private var done: some View {
        let s = model.summary
        return VStack(alignment: .leading, spacing: 14) {
            Text(s.closed == 0 && s.waitingApps.isEmpty ? "No se cerró nada" : "Se liberaron cerca de \(Fmt.bytes(s.freed))")
                .font(.title3.weight(.semibold))
            if s.closed > 0 {
                Label(s.closed == 1 ? "1 proceso cerrado." : "\(s.closed) procesos cerrados.", systemImage: "checkmark.circle")
            }
            if !s.waitingApps.isEmpty {
                Label("\(s.waitingApps.joined(separator: ", ")) sigue abierta: puede estar preguntando algo antes de salir.",
                      systemImage: "hourglass")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if s.refused > 0 {
                Label("\(s.refused) no se tocaron porque cambiaron o son del sistema.", systemImage: "hand.raised")
            }
            if !s.survivors.isEmpty {
                Label(s.survivors.count == 1 ? "1 proceso no respondió al pedido." : "\(s.survivors.count) procesos no respondieron al pedido.",
                      systemImage: "exclamationmark.circle")
                Text("Forzar el cierre los corta sin darles tiempo a guardar.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                if !s.survivors.isEmpty {
                    Button("Forzar el cierre") { Task { await model.forceSurvivors() } }
                }
                Button("Listo") { model.showBasket = false }
                    .buttonStyle(PrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
