import AppKit
import Observation
import PlumeroCore
import SwiftUI

enum Pane: String, CaseIterable, Identifiable {
    case overview, apps, leftovers, startup
    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Resumen"
        case .apps: "Qué ocupa la memoria"
        case .leftovers: "Sobras de trabajo"
        case .startup: "Arranca solo"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "speedometer"
        case .apps: "square.grid.2x2"
        case .leftovers: "moon.zzz"
        case .startup: "power"
        }
    }
}

/// Algo tildado para cerrar: una app entera o una sobra.
struct BasketEntry: Identifiable {
    let id: String
    let title: String
    let detail: String
    let refs: [PidRef]
    /// Apps con ventana a las que se les pide salir como desde su menú.
    let appPids: [pid_t]
}

struct CloseSummary {
    var closed = 0
    var survivors: [PidRef] = []
    var waitingApps: [String] = []
    var refused = 0
    var freed: Int64 = 0
}

/// Hace las mediciones fuera del hilo de la interfaz.
final class Worker: @unchecked Sendable {
    private let sampler = Sampler()
    private let lock = NSLock()
    let protected = Closer.protected()

    func collect(withStartup: Bool) -> (Report, [StartupItem]?) {
        lock.lock()
        defer { lock.unlock() }
        let procs = sampler.sample()
        return (Findings.report(procs: procs, protected: protected), withStartup ? StartupItem.scan(procs: procs) : nil)
    }
}

@MainActor
@Observable
final class AppModel {
    enum ClosePhase { case review, running, done }

    var pane: Pane? = .overview
    var report: Report?
    var startup: [StartupItem] = []
    var ticked: Set<String> = []
    var showBasket = false
    var closePhase: ClosePhase = .review
    var summary = CloseSummary()
    var escobaInstalled = false
    /// El ítem de arranque que se está cambiando ahora, para no ofrecer dos cambios a la vez.
    var startupBusy: String?
    var startupError: String?
    var uninstallPlan: UninstallPlan?
    var startupNotice: String?

    @ObservationIgnored private let worker = Worker()
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var cycles = 0

    func start() {
        guard loop == nil else { return }
        escobaInstalled = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "app.escoba.mac") != nil
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    func refresh(force: Bool = false) async {
        // Con la lista de cierre abierta no se mueve nada debajo.
        if showBasket && !force { return }
        let worker = worker
        let wantStartup = cycles % 20 == 0
        cycles += 1
        let (report, startup) = await Task.detached(priority: .utility) { worker.collect(withStartup: wantStartup) }.value
        self.report = report
        if let startup { self.startup = startup }
        let valid = Set(report.groups.map(\.id) + report.leftovers.map(\.id))
        ticked.formIntersection(valid)
    }

    // MARK: Arranque

    /// Quita un programa del arranque o lo devuelve, y vuelve a leer la lista.
    func setStartup(_ item: StartupItem, removed: Bool) async {
        guard startupBusy == nil else { return }
        startupBusy = item.id
        let outcome = await Task.detached(priority: .userInitiated) { StartupControl.set(item, removed: removed) }.value
        let worker = worker
        if let fresh = await Task.detached(priority: .utility) { worker.collect(withStartup: true) }.value.1 { startup = fresh }
        startupBusy = nil
        if case .failed(let why) = outcome {
            startupError = "\(removed ? "No se pudo quitar del arranque" : "No se pudo devolver al arranque"): \(item.label). \(why)"
        }
    }

    /// Arma la lista de lo que se iría y abre la hoja de confirmación.
    func prepareUninstall(_ item: StartupItem) async {
        guard startupBusy == nil else { return }
        startupBusy = item.id
        uninstallPlan = await Task.detached(priority: .userInitiated) { Uninstaller.plan(for: item) }.value
        startupBusy = nil
    }

    func uninstall(_ plan: UninstallPlan) async {
        uninstallPlan = nil
        guard startupBusy == nil else { return }
        startupBusy = plan.item.id
        let outcome = await Task.detached(priority: .userInitiated) { Uninstaller.run(plan) }.value
        let worker = worker
        if let fresh = await Task.detached(priority: .utility) { worker.collect(withStartup: true) }.value.1 { startup = fresh }
        startupBusy = nil
        switch outcome {
        case .done: startupNotice = "Listo: \(plan.item.what) Quedó en la Papelera (\(Fmt.disk(plan.bytes))); vaciala para recuperar el espacio."
        case .cancelled: break
        case .failed(let why): startupError = "No se pudo eliminar \(plan.item.label). \(why)"
        }
    }

    // MARK: Tildar

    func tick(_ id: String) -> Binding<Bool> {
        Binding(get: { self.ticked.contains(id) },
                set: { if $0 { self.ticked.insert(id) } else { self.ticked.remove(id) } })
    }

    /// Apps con ventana dentro de un grupo, a las que se les puede pedir salir.
    func quittable(_ group: AppGroup) -> [NSRunningApplication] {
        group.rootPids.compactMap { NSRunningApplication(processIdentifier: $0) }.filter {
            $0.activationPolicy == .regular && !worker.protected.contains($0.processIdentifier)
                && $0.bundleIdentifier != "com.apple.finder" && $0.processIdentifier != getpid()
        }
    }

    var basket: [BasketEntry] {
        guard let report else { return [] }
        var out: [BasketEntry] = []
        for g in report.groups where ticked.contains(g.id) {
            out.append(BasketEntry(id: g.id, title: "Salir de \(g.name)",
                                   detail: "Se le pide salir como desde su menú. Si hay algo sin guardar, la app pregunta.",
                                   refs: g.refs, appPids: quittable(g).map(\.processIdentifier)))
        }
        for l in report.leftovers where ticked.contains(l.id) {
            out.append(BasketEntry(id: l.id, title: l.title, detail: l.detail, refs: l.refs, appPids: []))
        }
        return out
    }

    func size(of refs: [PidRef]) -> Int64 {
        guard let report else { return 0 }
        return Set(refs).reduce(0) { $0 + (report.footprintByRef[$1] ?? 0) }
    }

    var basketSize: Int64 { size(of: basket.flatMap(\.refs)) }

    func openBasket() {
        closePhase = .review
        summary = CloseSummary()
        showBasket = true
    }

    // MARK: Cerrar

    func closeTicked() async {
        let entries = basket
        guard !entries.isEmpty else { return }
        closePhase = .running
        let before = basketSize
        var result = CloseSummary()

        let apps = entries.flatMap(\.appPids).compactMap { NSRunningApplication(processIdentifier: $0) }
        apps.forEach { $0.terminate() }
        let refs = entries.filter { $0.appPids.isEmpty }.flatMap(\.refs)
        let outcome = await Task.detached { Closer.close(refs, force: false) }.value
        if !apps.isEmpty { try? await Task.sleep(for: .seconds(2)) }

        result.closed = outcome.closed.count
        result.survivors = outcome.survivors
        result.refused = outcome.refused.count
        result.waitingApps = apps.filter { !$0.isTerminated }.compactMap(\.localizedName)
        await refresh(force: true)
        result.freed = max(0, before - basketSize)
        summary = result
        closePhase = .done
    }

    func forceSurvivors() async {
        let refs = summary.survivors
        closePhase = .running
        let outcome = await Task.detached { Closer.close(refs, force: true) }.value
        let before = size(of: refs)
        await refresh(force: true)
        summary.closed += outcome.closed.count
        summary.survivors = outcome.survivors
        summary.freed += max(0, before - size(of: refs))
        closePhase = .done
    }

    func openEscoba() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "app.escoba.mac") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}
