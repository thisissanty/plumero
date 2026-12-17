import Foundation

/// Eliminar de la computadora un programa que arranca solo.
///
/// Primero se arma un plan: qué archivos y carpetas son del programa. Sale del recibo que dejó su
/// instalador (pkgutil) y, si no hay recibo, del archivo de arranque y el programa al que apunta.
/// Nada se borra: todo se mueve a una carpeta que termina en la Papelera, con su ruta original
/// adentro, así que se puede recuperar a mano hasta que se vacíe.
public struct UninstallPlan: Sendable, Identifiable {
    public let item: StartupItem
    /// Recibos de instalador que se olvidan al terminar.
    public let packages: [String]
    /// Lo que se mueve a la Papelera. Ninguna ruta está dentro de otra.
    public let paths: [String]
    /// Servicios de launchd que se detienen antes de mover nada.
    public let labels: [String]
    public let bytes: Int64
    public let needsPassword: Bool
    public var id: String { item.id }
}

public enum Uninstaller {
    // MARK: Qué se puede tocar

    /// Carpetas que nunca se mueven enteras, aunque un recibo diga que son suyas.
    public static func protectedExact() -> Set<String> {
        let home = NSHomeDirectory()
        var set: Set<String> = ["/", "/Applications", "/Applications/Utilities", "/Library", "/usr", "/usr/local", "/opt",
                                "/opt/homebrew", "/private", "/private/etc", "/private/var", "/private/tmp", "/etc", "/var",
                                "/tmp", "/Users", "/Users/Shared", "/Volumes", home, home + "/Library",
                                home + "/Library/Application Support", home + "/Library/Preferences",
                                home + "/Library/LaunchAgents", home + "/Library/Containers", home + "/Library/Caches"]
        // Los hijos directos de estas carpetas son de todos: /Library/LaunchAgents, /usr/local/lib, ~/Documents…
        for shared in ["/Library", "/usr/local", "/opt/homebrew", home] {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: shared)) ?? [] where !name.hasSuffix(".app") {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: shared + "/" + name, isDirectory: &isDir), isDir.boolValue {
                    set.insert(shared + "/" + name)
                }
            }
        }
        return set
    }

    static let forbiddenPrefixes = ["/System", "/bin", "/sbin", "/usr/bin", "/usr/sbin", "/usr/lib", "/usr/libexec",
                                    "/usr/share", "/usr/standalone", "/private/var/db", "/Library/Apple", "/dev", "/cores"]

    /// Una ruta que Plumero acepta mover: completa, sin vueltas, fuera del sistema y que no sea una carpeta compartida.
    public static func removable(_ path: String, protected: Set<String>, ownBundle: String = Bundle.main.bundlePath) -> Bool {
        guard path.hasPrefix("/"), path.count > 1, !path.hasSuffix("/") else { return false }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return false }
        guard path.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }) else { return false }
        if protected.contains(path) { return false }
        if forbiddenPrefixes.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) { return false }
        // Nada que contenga a la casa del usuario ni a Plumero mismo.
        for keep in [NSHomeDirectory(), ownBundle] where keep == path || keep.hasPrefix(path + "/") { return false }
        if path == ownBundle || path.hasPrefix(ownBundle + "/") { return false }
        return true
    }

    // MARK: De la lista del recibo a lo que se mueve

    /// Reduce la lista de un recibo a pocas rutas: una carpeta va entera solo si todo lo que hay adentro
    /// figura en el recibo; si alguien más dejó algo ahí, se llevan los archivos uno por uno.
    /// `children` devuelve el contenido de una carpeta, o nil si la ruta no es una carpeta.
    public static func roots(owned: Set<String>, exists: (String) -> Bool, children: (String) -> [String]?,
                             removable: (String) -> Bool) -> [String] {
        var whole: [String: Bool] = [:]
        func isWhole(_ dir: String) -> Bool {
            if let known = whole[dir] { return known }
            var all = true
            for name in children(dir) ?? [] where name != ".DS_Store" {
                let child = dir + "/" + name
                if !owned.contains(child) { all = false; break }
                if children(child) != nil, !isWhole(child) { all = false; break }
            }
            whole[dir] = all
            return all
        }
        var out: [String] = []
        func visit(_ path: String) {
            guard exists(path) else { return }
            guard let inside = children(path) else {
                if removable(path) { out.append(path) }
                return
            }
            if removable(path), isWhole(path) { out.append(path); return }
            for name in inside.sorted() where owned.contains(path + "/" + name) { visit(path + "/" + name) }
        }
        let tops = owned.filter { !owned.contains(($0 as NSString).deletingLastPathComponent) }
        for top in tops.sorted() { visit(top) }
        return out
    }

    /// Saca las rutas que ya están dentro de otra de la lista.
    public static func withoutNested(_ paths: [String]) -> [String] {
        let unique = Array(Set(paths)).sorted()
        return unique.filter { p in !unique.contains { $0 != p && p.hasPrefix($0 + "/") } }
    }

    /// El `.app` más externo que contiene a la ruta, si hay alguno.
    public static func enclosingApp(_ path: String) -> String? {
        var current = ""
        for part in path.split(separator: "/") {
            current += "/" + part
            if part.hasSuffix(".app") { return current }
        }
        return nil
    }

    // MARK: Plan

    public static func plan(for item: StartupItem) -> UninstallPlan {
        let fm = FileManager.default
        let protected = protectedExact()
        func ok(_ p: String) -> Bool { removable(p, protected: protected) }
        func exists(_ p: String) -> Bool { (try? fm.attributesOfItem(atPath: p)) != nil }
        func children(_ p: String) -> [String]? {
            guard let type = (try? fm.attributesOfItem(atPath: p))?[.type] as? FileAttributeType, type == .typeDirectory else { return nil }
            return (try? fm.contentsOfDirectory(atPath: p)) ?? []
        }

        var paths: [String] = []
        if ok(item.path) { paths.append(item.path) }

        // Recibos de instalador que reclaman el programa o su archivo de arranque.
        var packages: [String] = []
        for file in [item.program, item.path] where file.hasPrefix("/") && exists(file) {
            for line in StartupControl.run("/usr/sbin/pkgutil", ["--file-info", file]).out.split(separator: "\n") where line.hasPrefix("pkgid: ") {
                let id = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                if validPackage(id), !packages.contains(id) { packages.append(id) }
            }
        }
        for id in packages {
            let info = StartupControl.run("/usr/sbin/pkgutil", ["--pkg-info-plist", id]).out
            guard let plist = try? PropertyListSerialization.propertyList(from: Data(info.utf8), format: nil) as? [String: Any],
                  (plist["volume"] as? String ?? "/") == "/" else { continue }
            var base = "/" + (plist["install-location"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if base == "/" { base = "" }
            let listed = StartupControl.run("/usr/sbin/pkgutil", ["--files", id]).out.split(separator: "\n")
            let owned = Set(listed.map { base + "/" + $0 })
            paths += roots(owned: owned, exists: exists, children: children, removable: ok)
        }

        // Sin recibo: el programa al que apunta, o la app que lo contiene.
        if packages.isEmpty, item.program.hasPrefix("/"), exists(item.program) {
            if let app = enclosingApp(item.program), ok(app) { paths.append(app) }
            else if ok(item.program) { paths.append(item.program) }
        }
        paths = withoutNested(paths)

        // Otros servicios del mismo programa que también hay que detener.
        var labels = [item.label]
        for p in paths where p.hasSuffix(".plist") && (p.contains("/LaunchAgents/") || p.contains("/LaunchDaemons/")) {
            let label = (fm.contents(atPath: p)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }?["Label"] as? String
                ?? ((p as NSString).lastPathComponent as NSString).deletingPathExtension
            if StartupControl.validLabel(label), !labels.contains(label) { labels.append(label) }
        }

        let needs = !packages.isEmpty || item.scope == .daemon
            || paths.contains { !fm.isWritableFile(atPath: ($0 as NSString).deletingLastPathComponent) || !ownedByMe($0) }
        return UninstallPlan(item: item, packages: packages, paths: paths, labels: labels,
                             bytes: paths.reduce(0) { $0 + size($1) }, needsPassword: needs)
    }

    static func validPackage(_ id: String) -> Bool {
        StartupControl.validLabel(id) && !id.hasPrefix("com.apple.")
    }

    static func ownedByMe(_ path: String) -> Bool {
        ((try? FileManager.default.attributesOfItem(atPath: path))?[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
    }

    static func size(_ path: String) -> Int64 {
        let url = URL(fileURLWithPath: path)
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        func one(_ u: URL) -> Int64 { Int64((try? u.resourceValues(forKeys: Set(keys)))?.totalFileAllocatedSize ?? 0) }
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: [], errorHandler: nil) else { return one(url) }
        var total = one(url)
        for case let u as URL in walker { total += one(u) }
        return total
    }

    // MARK: Ejecutar

    /// El guion que detiene los servicios, mueve cada ruta a la carpeta de retiro conservando su ubicación
    /// original y olvida los recibos. Cada ruta viaja entre comillas simples.
    public static func script(_ plan: UninstallPlan, stage: String, uid: uid_t) -> String {
        let q = StartupControl.shellQuote
        var lines: [String] = []
        for label in plan.labels {
            lines.append("/bin/launchctl bootout \(q("gui/\(uid)/\(label)")) 2>/dev/null")
            if plan.needsPassword { lines.append("/bin/launchctl bootout \(q("system/\(label)")) 2>/dev/null") }
        }
        lines.append("/bin/mkdir -p \(q(stage))")
        for path in plan.paths {
            let dest = stage + path
            lines.append("/bin/mkdir -p \(q((dest as NSString).deletingLastPathComponent)) && /bin/mv \(q(path)) \(q(dest))")
        }
        if plan.needsPassword {
            for id in plan.packages { lines.append("/usr/sbin/pkgutil --forget \(q(id)) >/dev/null 2>&1") }
            lines.append("/usr/sbin/chown -R \(uid) \(q(stage))")
        }
        lines.append("true")
        return lines.joined(separator: "\n")
    }

    public static func stageFolder(for label: String, now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return NSHomeDirectory() + "/Library/Application Support/Plumero/Eliminados/\(label) \(f.string(from: now))"
    }

    public static func run(_ plan: UninstallPlan) -> StartupControl.Outcome {
        let protected = protectedExact()
        guard !plan.paths.isEmpty, plan.paths.allSatisfy({ removable($0, protected: protected) }),
              plan.labels.allSatisfy(StartupControl.validLabel), plan.packages.allSatisfy(validPackage) else {
            return .failed("No hay nada que Plumero pueda eliminar con seguridad.")
        }
        let stage = stageFolder(for: plan.item.label)
        let text = script(plan, stage: stage, uid: getuid())
        let r: (status: Int32, out: String, err: String)
        if plan.needsPassword {
            r = StartupControl.run("/usr/bin/osascript", ["-e", "on run argv", "-e", "do shell script (item 1 of argv) with administrator privileges",
                                                          "-e", "end run", text])
            if r.status != 0, r.err.contains("-128") { return .cancelled }
        } else {
            r = StartupControl.run("/bin/sh", ["-c", text])
        }
        // A la Papelera, como lo haría el Finder. Si no se puede, queda en la carpeta de retiro.
        let fm = FileManager.default
        var trashed = true
        if fm.fileExists(atPath: stage) {
            do { try fm.trashItem(at: URL(fileURLWithPath: stage), resultingItemURL: nil) } catch { trashed = false }
        }
        let left = plan.paths.filter { (try? fm.attributesOfItem(atPath: $0)) != nil }
        if !left.isEmpty {
            let why = r.err.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failed("Quedaron \(left.count) sin mover, por ejemplo \(left[0]). \(why)")
        }
        return trashed ? .done : .failed("Se movió todo, pero no pude mandarlo a la Papelera. Quedó en \(stage).")
    }
}
