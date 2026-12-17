import Foundation
import PlumeroCore

// Modo de línea de comandos para verificar el motor: Plumero --diagnostico
if CommandLine.arguments.contains("--diagnostico") {
    let sampler = Sampler()
    _ = sampler.sample()
    usleep(1_000_000)
    let procs = sampler.sample()
    let report = Findings.report(procs: procs, protected: Closer.protected())
    let s = report.system
    let health = ["ok": "holgada", "tight": "justa", "over": "no alcanza"]["\(s.health)"] ?? ""
    print("memoria: \(health). \(Fmt.bytes(s.memTotal)) instalados, apps \(Fmt.bytes(s.apps)), fija \(Fmt.bytes(s.wired)), comprimida \(Fmt.bytes(s.compressed)), caché \(Fmt.bytes(s.cached)), libre \(Fmt.bytes(s.free))")
    print("swap: \(Fmt.bytes(s.swapUsed)) de \(Fmt.bytes(s.swapTotal)); presión \(s.pressure)")
    print("carga: \(String(format: "%.1f", s.load)) para \(s.cores) núcleos; \(s.procCount) procesos; encendida hace \(Fmt.span(s.uptime))")
    print("disco: \(Fmt.disk(s.diskFree)) libres de \(Fmt.disk(s.diskTotal)) (\(Int(s.diskUsedFraction * 100)) % usado)")
    print("apps:")
    for g in report.groups.prefix(12) {
        print("  \(Fmt.bytes(g.footprint))\t\(Fmt.percent(g.cpu))\t\(g.name) (\(g.refs.count) proc.)")
        for p in g.parts.prefix(4) { print("      \(Fmt.bytes(p.footprint))\t\(p.name) ×\(p.count)") }
    }
    print("  \(Fmt.bytes(report.otherFootprint))\totros \(report.otherCount) procesos")
    print("sobras:")
    for l in report.leftovers {
        print("  \(l.tier == .safe ? "seguro " : "revisar")\t\(Fmt.bytes(l.footprint))\t\(l.title) [\(l.refs.count)]")
        print("      \(l.detail)")
    }
    print("arranque:")
    for item in StartupItem.scan(procs: procs) {
        print("  \(item.removed ? "quitado  " : item.running ? "corriendo" : "en espera")\t\(item.label)\t\(item.what)")
    }
    exit(0)
}

// Prueba interna del cierre sobre procesos descartables: Plumero --probar-cierre
if CommandLine.arguments.contains("--probar-cierre") {
    func spawn(_ script: String) -> PidRef {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script]
        try! p.run()
        usleep(300_000)
        return PidRef(pid: p.processIdentifier, start: ProcInfo.basic(p.processIdentifier)?.start ?? 0)
    }
    let docile = spawn("exec sleep 300")
    let stubborn = spawn("trap '' TERM; while true; do sleep 1; done")
    let foreign = PidRef(pid: 1, start: ProcInfo.basic(1)?.start ?? 0)
    let stale = PidRef(pid: docile.pid, start: docile.start - 999)
    let mine = PidRef(pid: getpid(), start: ProcInfo.basic(getpid())?.start ?? 0)

    let first = Closer.close([docile, stubborn, foreign, mine], force: false, wait: 2)
    print("pedido: cerrados \(first.closed.count) (espera 1), siguen \(first.survivors.count) (espera 1), rechazados \(first.refused.count) (espera 2)")
    let reused = Closer.close([stale], force: true, wait: 1)
    print("número reutilizado: cerrados \(reused.closed.count) (espera 1, ya no existe), rechazados \(reused.refused.count)")
    let second = Closer.close(first.survivors, force: true, wait: 2)
    print("forzado: cerrados \(second.closed.count) (espera 1), siguen \(second.survivors.count) (espera 0)")
    let pass = first.closed == [docile] && first.survivors == [stubborn] && first.refused.count == 2
        && second.closed == [stubborn] && second.survivors.isEmpty && ProcInfo.isAlive(mine)
    print(pass ? "CORRECTO" : "FALLÓ")
    exit(pass ? 0 : 1)
}

// El vigía: mide una vez, avisa si hace falta y termina. Lo despierta launchd cada 10 minutos.
//   Plumero --vigia            una medición
//   Plumero --instalar-vigia   deja el agente de launchd andando
//   Plumero --quitar-vigia     lo saca
// Para probarlo sin esperar a que la máquina se cargue: PLUMERO_SWAP_MB=0 PLUMERO_TESTS_MIN=0 Plumero --vigia
do {
    let args = CommandLine.arguments
    let home = FileManager.default.homeDirectoryForCurrentUser
    let agent = home.appendingPathComponent("Library/LaunchAgents/\(Vigia.label).plist")
    let support = home.appendingPathComponent("Library/Application Support/Plumero")
    let stateFile = support.appendingPathComponent("vigia.json")
    let log = home.appendingPathComponent("Library/Logs/Plumero-vigia.log").path

    func launchctl(_ arguments: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    if args.contains("--vigia") {
        var limits = Vigia.Limits()
        let env = ProcessInfo.processInfo.environment
        if let mb = env["PLUMERO_SWAP_MB"].flatMap(Int64.init) { limits.swapBytes = mb << 20 }
        if let min = env["PLUMERO_TESTS_MIN"].flatMap(Int.init) { limits.testsSeconds = min * 60 }
        if let min = env["PLUMERO_SILENCIO_MIN"].flatMap(Int.init) { limits.quietSeconds = min * 60 }

        let report = Findings.report(procs: Sampler().sample(), protected: Closer.protected())
        let alerts = Vigia.alerts(system: report.system, leftovers: report.leftovers, limits: limits)
        let now = Int(Date().timeIntervalSince1970)
        var shown = (try? JSONDecoder().decode([String: Int].self, from: Data(contentsOf: stateFile))) ?? [:]
        let due = Vigia.due(alerts, lastShown: shown, now: now, limits: limits)

        for alert in due {
            // El texto viaja como argumento, no dentro del guion, así no hay nada que escapar.
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", "on run argv", "-e", "display notification (item 2 of argv) with title \"Plumero\" subtitle (item 1 of argv)",
                           "-e", "end run", alert.title, alert.body]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            if (try? p.run()) != nil { p.waitUntilExit() }
            shown[alert.key] = now
        }
        if !due.isEmpty {
            try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            try? JSONEncoder().encode(shown).write(to: stateFile, options: .atomic)
        }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let tests = report.leftovers.filter { $0.kind == .tests }.map(\.age).max() ?? 0
        print("\(stamp) swap \(Fmt.bytes(report.system.swapUsed)), tests más viejos \(Fmt.span(tests)), corresponden \(alerts.map(\.key)), avisados \(due.map(\.key))")
        exit(0)
    }

    if args.contains("--instalar-vigia") {
        guard let exe = Bundle.main.executablePath else { print("No encuentro el ejecutable."); exit(1) }
        let plist = Vigia.launchAgent(executable: exe, everySeconds: 600, logPath: log)
        do {
            try FileManager.default.createDirectory(at: agent.deletingLastPathComponent(), withIntermediateDirectories: true)
            try plist.write(to: agent, atomically: true, encoding: .utf8)
        } catch { print("No pude escribir \(agent.path): \(error.localizedDescription)"); exit(1) }
        let domain = "gui/\(getuid())"
        _ = launchctl(["bootout", "\(domain)/\(Vigia.label)"])
        let status = launchctl(["bootstrap", domain, agent.path])
        print(status == 0 ? "Vigía instalado: mide cada 10 minutos con \(exe)" : "launchctl devolvió \(status) al cargar \(agent.path)")
        exit(status == 0 ? 0 : 1)
    }

    if args.contains("--quitar-vigia") {
        _ = launchctl(["bootout", "gui/\(getuid())/\(Vigia.label)"])
        try? FileManager.default.removeItem(at: agent)
        print("Vigía quitado.")
        exit(0)
    }
}

// Prueba interna de quitar y devolver al arranque, con un agente descartable: Plumero --probar-arranque
if CommandLine.arguments.contains("--probar-arranque") {
    let label = "app.plumero.prueba-arranque"
    let path = NSHomeDirectory() + "/Library/LaunchAgents/\(label).plist"
    let domain = StartupControl.domain(.user)
    func launchctl(_ a: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = a
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }
    func loaded() -> Bool { launchctl(["print", "\(domain)/\(label)"]) == 0 }
    func item() -> StartupItem? { StartupItem.scan(procs: Sampler().sample()).first { $0.label == label } }
    let plist: [String: Any] = ["Label": label, "ProgramArguments": ["/bin/sleep", "600"], "RunAtLoad": true]
    try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: URL(fileURLWithPath: path))
    _ = launchctl(["enable", "\(domain)/\(label)"])
    _ = launchctl(["bootstrap", domain, path])
    usleep(500_000)

    var pass = true
    func check(_ name: String, _ ok: Bool) { print("\(ok ? "bien " : "MAL  ")\(name)"); if !ok { pass = false } }
    check("arranca cargado y aparece en la lista como activo", loaded() && item()?.removed == false)
    if let it = item() {
        check("quitar devuelve hecho", StartupControl.set(it, removed: true) == .done)
        check("quitado: launchd ya no lo tiene cargado", !loaded())
        check("quitado: no se deja volver a cargar", launchctl(["bootstrap", domain, path]) != 0 && !loaded())
        check("quitado: la lista lo marca como quitado y el archivo sigue", item()?.removed == true && FileManager.default.fileExists(atPath: path))
    }
    if let it = item() {
        check("devolver devuelve hecho", StartupControl.set(it, removed: false) == .done)
        usleep(500_000)
        check("devuelto: cargado otra vez y activo en la lista", loaded() && item()?.removed == false)
    }
    check("nombre raro rechazado", !StartupControl.validLabel("a; rm -rf x") && !StartupControl.validLabel(""))
    check("lectura de deshabilitados", StartupControl.parseDisabled("\t\"a.b\" => disabled\n\t\"c.d\" => enabled\n\t\"e\" => true\n") == ["a.b", "e"])

    _ = launchctl(["bootout", "\(domain)/\(label)"])
    try? FileManager.default.removeItem(atPath: path)
    print(pass ? "CORRECTO" : "FALLÓ")
    exit(pass ? 0 : 1)
}

// Para abrir directo en una pantalla: Plumero --pantalla leftovers
if let i = CommandLine.arguments.firstIndex(of: "--pantalla"), CommandLine.arguments.count > i + 1,
   let pane = Pane(rawValue: CommandLine.arguments[i + 1]) {
    MainActor.assumeIsolated { sharedModel.pane = pane }
}

PlumeroApp.main()
