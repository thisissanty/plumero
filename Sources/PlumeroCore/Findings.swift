import Darwin
import Foundation

/// Una app y todo lo que abrió, sumado.
public struct AppGroup: Identifiable, Sendable {
    public struct Part: Identifiable, Sendable {
        public let name: String
        public let count: Int
        public let footprint: Int64
        public let cpu: Double
        public var id: String { name }
    }

    public let name: String
    public let bundlePath: String?
    public let footprint: Int64
    public let cpu: Double
    public let refs: [PidRef]
    public let rootPids: [Int32]
    public let parts: [Part]
    public var id: String { "app:" + name }
}

public struct Leftover: Identifiable, Sendable {
    public enum Kind: Int, Sendable, CaseIterable { case tests, orphan, session }
    public enum Tier: Sendable { case safe, review }

    public let id: String
    public let kind: Kind
    public let tier: Tier
    public let title: String
    public let detail: String
    /// De las hojas hacia la raíz: el orden en que conviene cerrarlos.
    public let refs: [PidRef]
    public let footprint: Int64
    public let cpu: Double
    public let age: Int
}

public struct Report: Sendable {
    public var system = SystemSnapshot()
    public var groups: [AppGroup] = []
    public var otherCount = 0
    public var otherFootprint: Int64 = 0
    public var leftovers: [Leftover] = []
    public var footprintByRef: [PidRef: Int64] = [:]
    public init() {}
}

public enum Findings {
    static let devNames: Set<String> = ["node", "deno", "bun", "esbuild", "vite", "tsc", "tsserver", "ffmpeg", "ruby",
                                        "php", "java", "cargo", "rustc", "swift-build", "webpack", "npm", "npx", "uv"]

    public static func report(procs: [Proc], protected: Set<Int32>) -> Report {
        var report = Report()
        report.system = SystemSnapshot.take()
        report.system.procCount = procs.count
        let me = getuid()
        let mine = procs.filter { $0.uid == me }
        let tree = ProcTree(procs)
        for p in mine { report.footprintByRef[p.ref] = p.footprint }
        (report.groups, report.otherCount, report.otherFootprint) = groups(mine: mine, tree: tree, me: me)
        report.leftovers = leftovers(mine: mine, tree: tree, protected: protected)
        return report
    }

    // MARK: Apps

    static func bundlePath(_ path: String) -> String? {
        guard let range = path.range(of: ".app/") else { return nil }
        return String(path[..<range.lowerBound]) + ".app"
    }

    static func groups(mine: [Proc], tree: ProcTree, me: UInt32) -> ([AppGroup], Int, Int64) {
        struct Acc { var bundle: String?; var members: [Proc] = []; var roots: [Int32] = [] }
        var acc: [String: Acc] = [:]
        for p in mine {
            var root = p
            for a in tree.ancestors(p.pid) where a.uid == me { root = a }
            let bundle = bundlePath(root.path)
            var name = bundle.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension } ?? root.name
            if name == "claude" { name = "Claude Code" }
            acc[name, default: Acc(bundle: bundle)].members.append(p)
            if root.pid == p.pid { acc[name]?.roots.append(p.pid) }
        }
        var groups: [AppGroup] = []
        var otherCount = 0
        var otherFootprint: Int64 = 0
        for (name, a) in acc {
            let total = a.members.reduce(Int64(0)) { $0 + $1.footprint }
            if total < 100 << 20 {
                otherCount += a.members.count
                otherFootprint += total
                continue
            }
            var byName: [String: (Int, Int64, Double)] = [:]
            for m in a.members {
                let key = shortName(m, group: name)
                let old = byName[key] ?? (0, 0, 0)
                byName[key] = (old.0 + 1, old.1 + m.footprint, old.2 + m.cpu)
            }
            let parts = byName.map { AppGroup.Part(name: $0.key, count: $0.value.0, footprint: $0.value.1, cpu: $0.value.2) }
                .sorted { $0.footprint > $1.footprint }
            groups.append(AppGroup(name: name, bundlePath: a.bundle, footprint: total,
                                   cpu: a.members.reduce(0) { $0 + $1.cpu }, refs: a.members.map(\.ref),
                                   rootPids: a.roots, parts: parts))
        }
        groups.sort { $0.footprint > $1.footprint }
        return (groups, otherCount, otherFootprint)
    }

    /// Nombre corto de un proceso dentro de su app: «Pestañas y extensiones» dice más que «Helper (Renderer)».
    static func shortName(_ p: Proc, group: String) -> String {
        if let runner = testRunner(p) { return "Tests de \(runner)" }
        let n = p.name
        if n.contains("(Renderer)") || n.contains("Renderer)") { return "Pestañas y ventanas" }
        if n.contains("(GPU)") || n.contains("GPU)") { return "Gráficos" }
        if n.contains("(Plugin)") { return "Complementos" }
        if n.contains("Helper") { return "Procesos auxiliares" }
        if n == "claude" { return "Sesiones de Claude Code" }
        if n.hasSuffix("-cli") || p.args.contains("mcp") || n.contains("mcp") { return "Conectores (MCP)" }
        if n == group { return "La app" }
        return n
    }

    // MARK: Sobras

    static func containsWord(_ hay: String, _ word: String) -> Bool {
        var from = hay.startIndex
        while let r = hay.range(of: word, range: from..<hay.endIndex) {
            let before = r.lowerBound == hay.startIndex ? " " : hay[hay.index(before: r.lowerBound)]
            let after = r.upperBound == hay.endIndex ? " " : hay[r.upperBound]
            if !before.isLetter, !after.isLetter { return true }
            from = r.upperBound
        }
        return false
    }

    static func testRunner(_ p: Proc) -> String? {
        let hay = p.args.lowercased()
        guard !hay.isEmpty else { return nil }
        for runner in ["vitest", "jest", "pytest", "mocha", "playwright test"] where containsWord(hay, runner) {
            return runner.replacingOccurrences(of: " test", with: "")
        }
        return nil
    }

    static func sessionKind(_ p: Proc) -> String? {
        if p.name == "claude", p.path.contains("claude") { return "Claude Code" }
        if p.name == "codex" { return "Codex" }
        return nil
    }

    static func leftovers(mine: [Proc], tree: ProcTree, protected: Set<Int32>) -> [Leftover] {
        let now = Int(Date().timeIntervalSince1970)
        var out: [Leftover] = []
        var inTests = Set<Int32>()

        func build(_ kind: Leftover.Kind, _ tier: Leftover.Tier, root: Proc, title: String, detail: String) {
            let members = tree.subtree(root.pid).filter { $0.uid == root.uid }
            guard !members.contains(where: { protected.contains($0.pid) }) else { return }
            out.append(Leftover(id: "\(kind.rawValue):\(root.pid):\(root.ref.start)", kind: kind, tier: tier, title: title,
                                detail: detail, refs: members.reversed().map(\.ref),
                                footprint: members.reduce(0) { $0 + $1.footprint },
                                cpu: members.reduce(0) { $0 + $1.cpu }, age: now - root.ref.start))
            if kind == .tests { members.forEach { inTests.insert($0.pid) } }
        }

        // Tests que siguen corriendo mucho después de lanzados.
        for p in mine {
            guard let runner = testRunner(p), now - p.ref.start > 15 * 60 else { continue }
            if let parent = tree.byPid[p.ppid], testRunner(parent) != nil { continue }
            let count = tree.subtree(p.pid).count
            let folder = Fmt.tilde(ProcInfo.cwd(p.pid))
            let procs = count == 1 ? "1 proceso" : "\(count) procesos"
            let place = folder.isEmpty ? "" : " en \(folder)"
            if p.ppid == 1 {
                build(.tests, .safe, root: p, title: "Tests de \(runner) corriendo hace \(Fmt.span(now - p.ref.start))",
                      detail: "\(procs)\(place). Quien los lanzó ya cerró: nadie espera el resultado.")
            } else {
                let owner = tree.ancestors(p.pid).compactMap { sessionKind($0) }.first
                let who = owner.map { "Los lanzó una sesión de \($0)" } ?? "Los lanzó otro programa"
                build(.tests, .review, root: p, title: "Tests de \(runner) corriendo hace \(Fmt.span(now - p.ref.start))",
                      detail: "\(procs)\(place). \(who): si esa tarea sigue esperando el resultado, lo va a ver cortado.")
            }
        }

        // Procesos de desarrollo que quedaron sin dueño.
        for p in mine where p.ppid == 1 && !inTests.contains(p.pid) && now - p.ref.start > 10 * 60 {
            guard devNames.contains(p.name) || p.name.hasPrefix("python") || p.name.contains("mcp") else { continue }
            let line = Fmt.tilde(p.args.isEmpty ? p.path : p.args)
            build(.orphan, .review, root: p, title: "\(p.name) sin dueño hace \(Fmt.span(now - p.ref.start))",
                  detail: "Quien lo lanzó ya cerró y quedó corriendo. \(String(line.prefix(140)))")
        }

        // Sesiones de agentes, con sus conectores.
        for p in mine {
            guard let kind = sessionKind(p) else { continue }
            if tree.ancestors(p.pid).contains(where: { sessionKind($0) != nil }) { continue }
            let members = tree.subtree(p.pid)
            let helpers = members.count - 1
            let busy = members.reduce(0) { $0 + $1.cpu } >= 1
            let folder = Fmt.tilde(ProcInfo.cwd(p.pid))
            var detail = folder.isEmpty || folder == "/" ? "" : "Carpeta \(folder). "
            detail += helpers == 1 ? "1 proceso auxiliar. " : "\(helpers) procesos auxiliares. "
            detail += busy ? "Está trabajando ahora. " : "Sin actividad ahora. "
            detail += "Cerrarla corta esa conversación; se retoma desde la app."
            build(.session, .review, root: p, title: "Sesión de \(kind) abierta hace \(Fmt.span(now - p.ref.start))", detail: detail)
        }

        return out.sorted { ($0.kind.rawValue, -$0.footprint) < ($1.kind.rawValue, -$1.footprint) }
    }
}

// MARK: Arranque

public struct StartupItem: Identifiable, Sendable {
    public enum Scope: Sendable { case user, allUsers, daemon }
    public let path: String
    public let label: String
    public let program: String
    public let what: String
    public let scope: Scope
    public let running: Bool
    /// Quitado del arranque: launchd lo tiene marcado para no cargarlo. El archivo sigue en su lugar.
    public let removed: Bool
    public var id: String { path }

    static let known: [(String, String)] = [
        ("com.google.keystone", "Actualizador de Google Chrome."),
        ("com.google.GoogleUpdater", "Actualizador de Google Chrome."),
        ("com.microsoft.OneDrive", "Actualizador de OneDrive."),
        ("com.microsoft.SyncReporter", "Informe de sincronización de OneDrive."),
        ("com.microsoft.update", "Actualizador de Microsoft Office."),
        ("com.microsoft.autoupdate", "Actualizador de Microsoft Office."),
        ("com.microsoft.office.licensing", "Licencia de Microsoft Office."),
        ("us.zoom", "Actualizador de Zoom."),
        ("com.philandro.anydesk", "AnyDesk, control remoto. Queda escuchando aunque no se use."),
        ("com.ea.app", "EA app, la tienda de juegos de Electronic Arts."),
        ("com.valvesoftware", "Limpieza de Steam."),
        ("sh.brew.ollama", "Ollama, el servicio de modelos locales."),
        ("com.pioneerdj", "Actualizador de firmware de Pioneer DJ."),
        ("com.gemalto", "Lector de tarjetas y cédula (Gemalto)."),
        ("gg.now", "Limpieza de now.gg / BlueStacks."),
        ("com.openai", "Actualizador de una app de OpenAI."),
        ("app.plumero.vigia", "El vigía de Plumero: mide cada 10 minutos y avisa si falta memoria."),
    ]

    public static func scan(procs: [Proc]) -> [StartupItem] {
        let running = Set(procs.map(\.path))
        let places: [(String, Scope)] = [
            (NSHomeDirectory() + "/Library/LaunchAgents", .user),
            ("/Library/LaunchAgents", .allUsers),
            ("/Library/LaunchDaemons", .daemon),
        ]
        var out: [StartupItem] = []
        let offUser = StartupControl.disabledLabels(.user)
        let offSystem = StartupControl.disabledLabels(.daemon)
        for (folder, scope) in places {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            for name in names.sorted() where name.hasSuffix(".plist") {
                let path = folder + "/" + name
                guard let data = FileManager.default.contents(atPath: path),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
                else { continue }
                if plist["Disabled"] as? Bool == true { continue }
                let label = plist["Label"] as? String ?? (name as NSString).deletingPathExtension
                let program = plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first ?? ""
                let what = known.first { label.hasPrefix($0.0) }?.1 ?? "Programa de terceros sin descripción conocida."
                let removed = (scope == .daemon ? offSystem : offUser).contains(label)
                out.append(StartupItem(path: path, label: label, program: program, what: what, scope: scope,
                                       running: !program.isEmpty && running.contains(program), removed: removed))
            }
        }
        // Lo que sigue arrancando solo va primero; lo ya quitado, al final.
        return out.filter { !$0.removed } + out.filter(\.removed)
    }
}
