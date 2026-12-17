import Foundation

/// Quitar algo del arranque y devolverlo, sin borrar nada.
///
/// Quitar = pedirle a launchd que lo detenga ahora y que no lo vuelva a cargar («disable»).
/// El archivo del programa queda donde estaba, así que devolverlo es deshacer esas dos cosas.
public enum StartupControl {
    public enum Outcome: Sendable, Equatable {
        case done
        /// La persona cerró el pedido de contraseña.
        case cancelled
        case failed(String)
    }

    public static func domain(_ scope: StartupItem.Scope) -> String {
        scope == .daemon ? "system" : "gui/\(getuid())"
    }

    /// Los servicios del sistema solo los cambia un administrador: macOS pide la contraseña.
    public static func needsPassword(_ scope: StartupItem.Scope) -> Bool { scope == .daemon }

    /// Solo se aceptan nombres de servicio con forma normal; cualquier otro no se toca.
    public static func validLabel(_ label: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return !label.isEmpty && label.count < 200 && label.unicodeScalars.allSatisfy(allowed.contains)
    }

    /// Lee la salida de `launchctl print-disabled`: líneas como `"com.ejemplo.agente" => disabled`.
    public static func parseDisabled(_ text: String) -> Set<String> {
        var out: Set<String> = []
        for line in text.split(separator: "\n") {
            let parts = line.components(separatedBy: "=>")
            guard parts.count == 2 else { continue }
            let state = parts[1].trimmingCharacters(in: .whitespaces)
            guard state == "disabled" || state == "true" else { continue }
            out.insert(parts[0].trimmingCharacters(in: CharacterSet(charactersIn: " \t\"")))
        }
        return out
    }

    public static func disabledLabels(_ scope: StartupItem.Scope) -> Set<String> {
        parseDisabled(run("/bin/launchctl", ["print-disabled", domain(scope)]).out)
    }

    public static func set(_ item: StartupItem, removed: Bool) -> Outcome {
        guard validLabel(item.label) else { return .failed("El nombre del servicio tiene una forma que Plumero no reconoce.") }
        let dom = domain(item.scope)
        let target = "\(dom)/\(item.label)"
        // El primer paso de cada par puede fallar sin que importe: detener algo que no estaba
        // cargado, o cargar algo que ya lo estaba. El que decide es el cambio de «disable».
        let steps: [[String]] = removed
            ? [["bootout", target], ["disable", target]]
            : [["enable", target], ["bootstrap", dom, item.path]]

        if needsPassword(item.scope) {
            let script = steps.map { "/bin/launchctl " + $0.map(shellQuote).joined(separator: " ") }.joined(separator: "; ") + "; true"
            let r = run("/usr/bin/osascript", ["-e", "on run argv", "-e", "do shell script (item 1 of argv) with administrator privileges",
                                               "-e", "end run", script])
            if r.status != 0 {
                return r.err.contains("-128") ? .cancelled : .failed(r.err.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        } else {
            for step in steps { _ = run("/bin/launchctl", step) }
        }

        let isRemoved = disabledLabels(item.scope).contains(item.label)
        if isRemoved == removed { return .done }
        return .failed(removed ? "macOS no aceptó quitarlo del arranque." : "macOS no aceptó devolverlo al arranque.")
    }

    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func run(_ tool: String, _ arguments: [String]) -> (status: Int32, out: String, err: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { return (-1, "", error.localizedDescription) }
        let o = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: e, as: UTF8.self))
    }
}
