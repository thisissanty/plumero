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

// Qué se iría al eliminar un programa de la computadora, sin tocar nada: Plumero --plan-eliminar com.ejemplo.agente
if let i = CommandLine.arguments.firstIndex(of: "--plan-eliminar"), CommandLine.arguments.count > i + 1 {
    let wanted = CommandLine.arguments[i + 1]
    let items = StartupItem.scan(procs: Sampler().sample()).filter { $0.label == wanted }
    if items.isEmpty { print("No hay nada que arranque solo con ese nombre."); exit(1) }
    for item in items {
        let plan = Uninstaller.plan(for: item)
        print("\(item.label) (\(item.path))")
        print("  recibos: \(plan.packages)  servicios: \(plan.labels)  contraseña: \(plan.needsPassword ? "sí" : "no")  ocupa: \(Fmt.disk(plan.bytes))")
        for p in plan.paths { print("  \(p)") }
    }
    exit(0)
}

// Prueba interna de eliminar de la computadora, con un programa descartable: Plumero --probar-eliminar
if CommandLine.arguments.contains("--probar-eliminar") {
    var pass = true
    func check(_ name: String, _ ok: Bool) { print("\(ok ? "bien " : "MAL  ")\(name)"); if !ok { pass = false } }
    let fm = FileManager.default
    let protected = Uninstaller.protectedExact()
    func ok(_ p: String) -> Bool { Uninstaller.removable(p, protected: protected, ownBundle: "/Applications/Plumero.app") }

    // Qué rutas se aceptan.
    for bad in ["/", "/Applications", "/Library/LaunchAgents", "/usr/local/lib", "/usr/bin/ssh", "/System/Library/x", "/bin/sh",
                NSHomeDirectory(), NSHomeDirectory() + "/Documents", NSHomeDirectory() + "/Library/Application Support",
                "/Users", "/usr/local/lib/../../bin/sh", "relativa/ruta", "/Applications/Plumero.app", "/Applications/Plumero.app/Contents",
                "/Library/Apple/x", "/a/b\nc", "/usr/local/lib/"] {
        check("no se toca \(bad.debugDescription)", !ok(bad))
    }
    for good in ["/usr/local/lib/ClassicClient", "/Applications/Thales", "/Library/LaunchAgents/com.ejemplo.plist",
                 NSHomeDirectory() + "/Library/LaunchAgents/com.ejemplo.plist", "/Applications/Ejemplo.app"] {
        check("se acepta \(good)", ok(good))
    }

    // Del recibo a pocas rutas, con un disco inventado.
    let disk: [String: [String]] = ["/Applications": ["Otra.app", "Marca"], "/Applications/Marca": ["Cosa.app"],
                                    "/Applications/Marca/Cosa.app": ["a", "b"], "/Applications/Otra.app": ["x"],
                                    "/usr": ["local"], "/usr/local": ["lib"], "/usr/local/lib": ["Cosa", "ajeno.dylib", "suelto.dylib"],
                                    "/usr/local/lib/Cosa": ["uno", "agregado-por-otro"], "/Library": ["LaunchAgents"],
                                    "/Library/LaunchAgents": ["cosa.plist", "otro.plist"]]
    let files: Set<String> = ["/Applications/Marca/Cosa.app/a", "/Applications/Marca/Cosa.app/b", "/Applications/Otra.app/x",
                              "/usr/local/lib/ajeno.dylib", "/usr/local/lib/suelto.dylib", "/usr/local/lib/Cosa/uno",
                              "/usr/local/lib/Cosa/agregado-por-otro", "/Library/LaunchAgents/cosa.plist", "/Library/LaunchAgents/otro.plist"]
    let owned: Set<String> = ["/Applications", "/Applications/Marca", "/Applications/Marca/Cosa.app", "/Applications/Marca/Cosa.app/a",
                              "/Applications/Marca/Cosa.app/b", "/usr", "/usr/local", "/usr/local/lib", "/usr/local/lib/Cosa",
                              "/usr/local/lib/Cosa/uno", "/usr/local/lib/suelto.dylib", "/usr/local/lib/ya-no-esta", "/Library",
                              "/Library/LaunchAgents", "/Library/LaunchAgents/cosa.plist"]
    let roots = Uninstaller.roots(owned: owned, exists: { disk[$0] != nil || files.contains($0) }, children: { disk[$0] }, removable: ok)
    check("carpeta propia entera, carpeta compartida archivo por archivo: \(roots)",
          Set(roots) == ["/Applications/Marca", "/usr/local/lib/Cosa/uno", "/usr/local/lib/suelto.dylib", "/Library/LaunchAgents/cosa.plist"])
    check("sin rutas anidadas", Uninstaller.withoutNested(["/a/b", "/a/b/c", "/a/bc", "/a/b"]) == ["/a/b", "/a/bc"])
    check("app que lo contiene", Uninstaller.enclosingApp("/Applications/Uno.app/Contents/Dos.app/Contents/MacOS/x") == "/Applications/Uno.app"
          && Uninstaller.enclosingApp("/usr/local/bin/x") == nil)

    // De punta a punta, sin contraseña: un agente y su programa, ambos descartables.
    let label = "app.plumero.prueba-eliminar"
    let agent = NSHomeDirectory() + "/Library/LaunchAgents/\(label).plist"
    let folder = NSHomeDirectory() + "/Library/Application Support/Plumero/prueba-eliminar"
    let appDir = folder + "/Prueba.app/Contents/MacOS"
    try? fm.removeItem(atPath: folder)
    try! fm.createDirectory(atPath: appDir, withIntermediateDirectories: true)
    try! fm.copyItem(atPath: "/bin/sleep", toPath: appDir + "/prueba")
    let plist: [String: Any] = ["Label": label, "ProgramArguments": [appDir + "/prueba", "600"], "RunAtLoad": true]
    try! PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: URL(fileURLWithPath: agent))
    let domain = StartupControl.domain(.user)
    _ = StartupControl.run("/bin/launchctl", ["enable", "\(domain)/\(label)"])
    _ = StartupControl.run("/bin/launchctl", ["bootstrap", domain, agent])
    usleep(600_000)
    func loaded() -> Bool { StartupControl.run("/bin/launchctl", ["print", "\(domain)/\(label)"]).status == 0 }
    if let item = StartupItem.scan(procs: Sampler().sample()).first(where: { $0.label == label }) {
        let plan = Uninstaller.plan(for: item)
        check("plan: el archivo de arranque y la app que lo contiene, sin contraseña: \(plan.paths)",
              Set(plan.paths) == [agent, folder + "/Prueba.app"] && !plan.needsPassword && plan.packages.isEmpty)
        check("corría antes de eliminar", loaded())
        check("eliminar devuelve hecho", Uninstaller.run(plan) == .done)
        check("ya no está cargado ni en su lugar", !loaded() && !fm.fileExists(atPath: agent) && !fm.fileExists(atPath: folder + "/Prueba.app"))
        check("desapareció de la lista", !StartupItem.scan(procs: Sampler().sample()).contains { $0.label == label })
        let trash = (try? fm.contentsOfDirectory(atPath: NSHomeDirectory() + "/.Trash")) ?? []
        check("quedó en la Papelera (si macOS deja mirarla)", trash.isEmpty || trash.contains { $0.hasPrefix(label) })
    } else { check("el agente de prueba aparece en la lista", false) }
    _ = StartupControl.run("/bin/launchctl", ["bootout", "\(domain)/\(label)"])
    try? fm.removeItem(atPath: agent)
    try? fm.removeItem(atPath: folder)
    print(pass ? "CORRECTO" : "FALLÓ")
    exit(pass ? 0 : 1)
}

// Para abrir directo en una pantalla: Plumero --pantalla leftovers
if let i = CommandLine.arguments.firstIndex(of: "--pantalla"), CommandLine.arguments.count > i + 1,
   let pane = Pane(rawValue: CommandLine.arguments[i + 1]) {
    MainActor.assumeIsolated { sharedModel.pane = pane }
}

// Para abrir directo la hoja de eliminar de un programa: Plumero --pantalla startup --hoja-eliminar com.ejemplo.agente
if let i = CommandLine.arguments.firstIndex(of: "--hoja-eliminar"), CommandLine.arguments.count > i + 1 {
    let wanted = CommandLine.arguments[i + 1]
    MainActor.assumeIsolated {
        Task {
            try? await Task.sleep(for: .seconds(2))
            if let item = StartupItem.scan(procs: Sampler().sample()).first(where: { $0.label == wanted }) {
                await sharedModel.prepareUninstall(item)
            }
        }
    }
}

PlumeroApp.main()
