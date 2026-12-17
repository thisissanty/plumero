import AppKit
import PlumeroCore
import SwiftUI

// MARK: Resumen

struct OverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            if let report = model.report {
                let s = report.system
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(headline(s))
                            .font(.system(size: 40, weight: .semibold))
                        Text(subline(s))
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    MemoryBar(system: s).padding(.top, 20)

                    VStack(alignment: .leading, spacing: 0) {
                        if let top = report.groups.first {
                            FindingRow(title: "\(top.name) y lo que abrió ocupan \(Fmt.bytes(top.footprint))",
                                       detail: nextHeaviest(report)) { model.pane = .apps }
                        }
                        if !report.leftovers.isEmpty {
                            let size = model.size(of: report.leftovers.flatMap(\.refs))
                            FindingRow(title: "\(report.leftovers.count) sobras de trabajo ocupan \(Fmt.bytes(size))",
                                       detail: leftoverLine(report)) { model.pane = .leftovers }
                        }
                        if s.load > Double(s.cores) * 2 {
                            FindingRow(title: "Hay más trabajo en cola del que el procesador puede atender",
                                       detail: "Carga de \(Int(s.load)) para \(s.cores) núcleos, con \(s.procCount) procesos abiertos. Cerrar sobras la baja.") {
                                model.pane = .leftovers
                            }
                        }
                        if s.uptime > 5 * 86_400 && s.swapUsed > 1 << 30 {
                            FindingRow(title: "Encendida hace \(Fmt.span(s.uptime)) sin reiniciar",
                                       detail: "Reiniciar vacía lo que se mudó al disco y limpia procesos que quedaron colgados.", action: nil)
                        }
                        if s.diskUsedFraction > 0.85 {
                            FindingRow(title: "Quedan \(Fmt.disk(s.diskFree)) libres en el disco",
                                       detail: model.escobaInstalled
                                           ? "La memoria que no entra se muda al disco y necesita lugar. Abrir Escoba para liberar espacio."
                                           : "La memoria que no entra se muda al disco y necesita lugar. Escoba, la app hermana, ayuda a liberarlo.",
                                       action: model.escobaInstalled ? { model.openEscoba() } : nil)
                        }
                        if !model.startup.isEmpty {
                            let running = model.startup.filter(\.running).count
                            FindingRow(title: "\(model.startup.count) programas de terceros arrancan solos",
                                       detail: running == 0 ? "Ninguno está corriendo ahora." : "\(running) están corriendo ahora.") {
                                model.pane = .startup
                            }
                        }
                    }
                    .padding(.top, 32)
                }
                .padding(.horizontal, 32)
                .padding(.vertical, 36)
                .frame(maxWidth: 760, alignment: .leading)
            }
        }
    }

    private func headline(_ s: SystemSnapshot) -> String {
        switch s.health {
        case .over: "La memoria no alcanza"
        case .tight: "La memoria va justa"
        case .ok: "Hay memoria de sobra"
        }
    }

    private func subline(_ s: SystemSnapshot) -> String {
        if s.swapUsed > 256 << 20 {
            return "De \(Fmt.bytes(s.memTotal)), \(Fmt.bytes(s.compressed)) están comprimidos y \(Fmt.bytes(s.swapUsed)) se mudaron al disco. Por eso todo tarda."
        }
        return "\(Fmt.bytes(s.memTotal)) instalados; nada se mudó al disco."
    }

    private func nextHeaviest(_ report: Report) -> String {
        let rest = report.groups.dropFirst().prefix(2).map { "\($0.name), \(Fmt.bytes($0.footprint))" }
        return rest.isEmpty ? "Ninguna otra app pasa los 100 MB." : "Le siguen \(rest.joined(separator: " y "))."
    }

    private func leftoverLine(_ report: Report) -> String {
        var parts: [String] = []
        let tests = report.leftovers.filter { $0.kind == .tests }.count
        let orphans = report.leftovers.filter { $0.kind == .orphan }.count
        let sessions = report.leftovers.filter { $0.kind == .session }.count
        if tests > 0 { parts.append(tests == 1 ? "1 tanda de tests colgada" : "\(tests) tandas de tests colgadas") }
        if orphans > 0 { parts.append(orphans == 1 ? "1 proceso sin dueño" : "\(orphans) procesos sin dueño") }
        if sessions > 0 { parts.append(sessions == 1 ? "1 sesión de agente abierta" : "\(sessions) sesiones de agentes abiertas") }
        return parts.joined(separator: ", ") + "."
    }
}

struct FindingRow: View {
    let title: String
    let detail: String
    let action: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            Button { action?() } label: {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(.headline).monospacedDigit()
                        Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    if action != nil {
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                }
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(action != nil)
            Divider()
        }
    }
}

/// La RAM repartida: lo comprimido es la señal de que no alcanza.
struct MemoryBar: View {
    let system: SystemSnapshot

    private var segments: [(String, Int64, Color)] {
        [("Apps", system.apps, Theme.straw),
         ("Sistema", system.wired, Color.secondary),
         ("Comprimida", system.compressed, Theme.strain),
         ("Caché", system.cached, Color.primary.opacity(0.22)),
         ("Libre", system.free, Color.primary.opacity(0.08))]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(segments, id: \.0) { segment in
                        Rectangle().fill(segment.2)
                            .frame(width: max(0, (geo.size.width - 8) * Double(segment.1) / Double(max(1, system.memTotal))))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5))
            }
            .frame(height: 18)
            .accessibilityHidden(true)
            HStack(spacing: 18) {
                ForEach(segments, id: \.0) { segment in
                    HStack(spacing: 6) {
                        Circle().fill(segment.2).frame(width: 8, height: 8)
                        Text("\(segment.0) \(Fmt.bytes(segment.1))").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
        }
    }
}

// MARK: Qué ocupa la memoria

struct AppsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: "Qué ocupa la memoria",
                         subtitle: "Cada app con todo lo que abrió: pestañas, conectores y tareas. Tildar una le pide salir.")
            Divider()
            if let report = model.report {
                let top = Double(report.groups.first?.footprint ?? 1)
                List {
                    ForEach(report.groups) { group in
                        AppRow(group: group, top: top)
                    }
                    Text("Otros \(report.otherCount) procesos chicos suman \(Fmt.bytes(report.otherFootprint)).")
                        .font(.callout).foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                }
            }
        }
    }
}

struct AppRow: View {
    @Environment(AppModel.self) private var model
    let group: AppGroup
    let top: Double

    var body: some View {
        let canQuit = !model.quittable(group).isEmpty
        HStack(alignment: .top, spacing: 12) {
            Toggle("Salir de \(group.name)", isOn: model.tick(group.id))
                .toggleStyle(.checkbox).labelsHidden()
                .disabled(!canQuit)
                .opacity(canQuit ? 1 : 0)
                .padding(.top, 3)
            icon.frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(group.name).font(.headline)
                    Spacer()
                    if group.cpu >= 1 {
                        Text("\(Fmt.percent(group.cpu)) de un núcleo").font(.callout).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Text(Fmt.bytes(group.footprint)).monospacedDigit().frame(minWidth: 76, alignment: .trailing)
                }
                SizeBar(fraction: Double(group.footprint) / top)
                Text(partsLine).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
    }

    private var partsLine: String {
        group.parts.prefix(4).map { part in
            "\(part.name)\(part.count > 1 ? " ×\(part.count)" : ""): \(Fmt.bytes(part.footprint))"
        }.joined(separator: "; ")
    }

    @ViewBuilder private var icon: some View {
        if let bundle = group.bundlePath {
            Image(nsImage: NSWorkspace.shared.icon(forFile: bundle)).resizable().accessibilityHidden(true)
        } else {
            Image(systemName: "terminal").font(.system(size: 18)).foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }
}

// MARK: Sobras de trabajo

struct LeftoversView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            ScreenHeader(title: "Sobras de trabajo",
                         subtitle: "Tests que nunca terminaron, procesos que quedaron sin dueño y sesiones de agentes abiertas.") {
                if let safe = model.report?.leftovers.filter({ $0.tier == .safe }), !safe.isEmpty {
                    Button("Tildar lo seguro") { safe.forEach { model.ticked.insert($0.id) } }
                }
            }
            Divider()
            if let report = model.report, !report.leftovers.isEmpty {
                List {
                    ForEach(Leftover.Kind.allCases, id: \.rawValue) { kind in
                        let items = report.leftovers.filter { $0.kind == kind }
                        if !items.isEmpty {
                            Section(heading(kind)) {
                                ForEach(items) { item in LeftoverRow(item: item) }
                            }
                        }
                    }
                }
            } else {
                EmptyState(symbol: "checkmark.circle", title: "No quedó nada colgado",
                           message: "Acá aparecen los tests que siguen corriendo, los procesos sin dueño y las sesiones de agentes abiertas.")
            }
        }
    }

    private func heading(_ kind: Leftover.Kind) -> String {
        switch kind {
        case .tests: "Tests que siguen corriendo"
        case .orphan: "Procesos sin dueño"
        case .session: "Sesiones de agentes"
        }
    }
}

struct LeftoverRow: View {
    @Environment(AppModel.self) private var model
    let item: Leftover

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Toggle(item.title, isOn: model.tick(item.id)).toggleStyle(.checkbox).labelsHidden().padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                Text(item.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 3) {
                Text(Fmt.bytes(item.footprint)).monospacedDigit()
                Text(item.tier == .safe ? "Seguro de cerrar" : "Revisar antes")
                    .font(.caption)
                    .foregroundStyle(item.tier == .safe ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { model.tick(item.id).wrappedValue.toggle() }
    }
}

// MARK: Arranca solo

struct StartupView: View {
    @Environment(AppModel.self) private var model
    @StateObject private var pending = Box<StartupItem?>(nil)

    var body: some View {
        @Bindable var model = model
        let active = model.startup.filter { !$0.removed }
        let removed = model.startup.filter(\.removed)
        VStack(spacing: 0) {
            ScreenHeader(title: "Arranca solo",
                         subtitle: "Programas de terceros que macOS inicia sin que los abras. Quitarlos del arranque no desinstala nada y se deshace acá mismo; en «Más» también se pueden eliminar de la computadora.") {
                Button("Abrir Ítems de inicio…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
            Divider()
            if model.startup.isEmpty {
                EmptyState(symbol: "power", title: "Nada de terceros arranca solo",
                           message: "Acá aparecen los actualizadores y servicios que otras apps dejan instalados.")
            } else {
                List {
                    if !active.isEmpty {
                        Section(removed.isEmpty ? "" : "Arrancan solos") {
                            ForEach(active) { row($0) }
                        }
                    }
                    if !removed.isEmpty {
                        Section("Quitados del arranque") {
                            ForEach(removed) { row($0) }
                        }
                    }
                }
            }
        }
        .alert("¿Quitar del arranque?", isPresented: Binding(get: { pending.value != nil }, set: { if !$0 { pending.value = nil } }),
               presenting: pending.value) { item in
            Button("Quitar del arranque") {
                pending.value = nil
                Task { await model.setStartup(item, removed: true) }
            }
            Button("Cancelar", role: .cancel) { pending.value = nil }
        } message: { item in
            Text(confirmation(item))
        }
        .sheet(item: $model.uninstallPlan) { plan in UninstallSheet(plan: plan).environment(model) }
        .alert("Eliminado", isPresented: Binding(get: { model.startupNotice != nil }, set: { if !$0 { model.startupNotice = nil } })) {
            Button("Entendido", role: .cancel) { model.startupNotice = nil }
        } message: {
            Text(model.startupNotice ?? "")
        }
        .alert("No se pudo cambiar", isPresented: Binding(get: { model.startupError != nil }, set: { if !$0 { model.startupError = nil } })) {
            Button("Entendido", role: .cancel) { model.startupError = nil }
        } message: {
            Text(model.startupError ?? "")
        }
    }

    @ViewBuilder
    private func row(_ item: StartupItem) -> some View {
        let busy = model.startupBusy == item.id
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.what).foregroundStyle(item.removed ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                Text(item.label).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 3) {
                Text(status(item))
                    .foregroundStyle(item.running && !item.removed ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                Text(scope(item.scope)).font(.caption).foregroundStyle(.secondary)
            }
            if busy {
                ProgressView().controlSize(.small).frame(width: 150)
            } else if item.removed {
                Button("Devolver al arranque") { Task { await model.setStartup(item, removed: false) } }
                    .frame(width: 150, alignment: .trailing)
                    .disabled(model.startupBusy != nil)
            } else {
                Button("Quitar del arranque") { pending.value = item }
                    .frame(width: 150, alignment: .trailing)
                    .disabled(model.startupBusy != nil)
            }
            Menu("Más") {
                Button("Mostrar en el Finder") { revealInFinder(item.path) }
                Divider()
                Button("Eliminar de la computadora…", role: .destructive) { Task { await model.prepareUninstall(item) } }
            }
            .fixedSize()
            .disabled(model.startupBusy != nil)
        }
        .padding(.vertical, 4)
    }

    private func status(_ item: StartupItem) -> String {
        if item.removed { return item.running ? "Quitado; sigue abierto hasta reiniciar" : "No arranca solo" }
        return item.running ? "Corriendo ahora" : "En espera"
    }

    private func confirmation(_ item: StartupItem) -> String {
        var text = "\(item.what)\n\(item.label)\n\nSe detiene ahora y deja de iniciarse solo. No se desinstala nada: lo devolvés desde esta misma pantalla."
        text += " La app dueña puede volver a ponerlo cuando se actualice."
        if StartupControl.needsPassword(item.scope) {
            text += "\n\nEs un servicio del sistema: macOS te va a pedir la contraseña de administrador."
        }
        return text
    }

    private func scope(_ scope: StartupItem.Scope) -> String {
        switch scope {
        case .user: "Solo en tu usuario"
        case .allUsers: "Para todos los usuarios"
        case .daemon: "Servicio del sistema"
        }
    }
}

struct UninstallSheet: View {
    @Environment(AppModel.self) private var model
    let plan: UninstallPlan

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(plan.paths.isEmpty ? "No hay nada para eliminar" : "Esto se va de la computadora").font(.title3.weight(.semibold))
                Text(plan.item.what + " " + plan.item.label).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            Divider()
            if plan.paths.isEmpty {
                Text("Plumero no encontró archivos de este programa que pueda mover con seguridad. Probá con el desinstalador de la app dueña.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(20)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(plan.paths, id: \.self) { path in
                            HStack(spacing: 12) {
                                Text(Fmt.tilde(path)).font(.callout).textSelection(.enabled)
                                    .lineLimit(2).truncationMode(.middle)
                                Spacer(minLength: 12)
                                Button("Mostrar") { revealInFinder(path) }.controlSize(.small)
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 8)
                            Divider().padding(.leading, 20)
                        }
                    }
                }
                Divider()
                Text(note).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20).padding(.vertical, 12)
            }
            Divider()
            HStack {
                Spacer()
                Button(plan.paths.isEmpty ? "Cerrar" : "Cancelar") { model.uninstallPlan = nil }.keyboardShortcut(.cancelAction)
                if !plan.paths.isEmpty {
                    Button("Eliminar (\(Fmt.disk(plan.bytes)))", role: .destructive) { Task { await model.uninstall(plan) } }
                }
            }
            .padding(16)
        }
        .frame(width: 600)
        .frame(minHeight: 260, maxHeight: 560)
    }

    private var note: String {
        var text = "Se detiene y todo lo de la lista va a la Papelera, dentro de una carpeta con su ubicación original: hasta que la vacíes se puede recuperar a mano."
        if !plan.packages.isEmpty { text += " La lista sale del recibo que dejó su instalador." }
        else { text += " No dejó recibo de instalador, así que solo se lleva lo que arranca; pueden quedar preferencias sueltas." }
        if plan.needsPassword { text += " macOS te va a pedir la contraseña de administrador." }
        return text
    }
}
