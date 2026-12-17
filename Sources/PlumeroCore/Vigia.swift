import Foundation

/// El vigía: una medición corta que corre cada tanto, avisa si algo se pasó de la raya y termina.
/// No queda residente: launchd lo despierta, mide en menos de un segundo y sale.
public enum Vigia {
    public struct Limits: Sendable {
        public var swapBytes: Int64 = 4 << 30
        public var testsSeconds = 30 * 60
        /// No repetir el mismo aviso antes de este tiempo.
        public var quietSeconds = 60 * 60
        public init() {}
    }

    public struct Alert: Sendable, Equatable {
        public let key: String
        public let title: String
        public let body: String
    }

    /// Qué avisos corresponden a esta medición. Función pura: no mira el reloj ni el disco.
    public static func alerts(system: SystemSnapshot, leftovers: [Leftover], limits: Limits) -> [Alert] {
        var out: [Alert] = []
        if system.swapUsed > limits.swapBytes {
            out.append(Alert(key: "swap", title: "La memoria no está alcanzando",
                             body: "Hay \(Fmt.bytes(system.swapUsed)) pasados al disco. Abrí Plumero para ver qué cerrar."))
        }
        let old = leftovers.filter { $0.kind == .tests && $0.age > limits.testsSeconds }
        if let worst = old.max(by: { $0.age < $1.age }) {
            let total = old.reduce(Int64(0)) { $0 + $1.footprint }
            let count = old.count == 1 ? "Una corrida de tests lleva" : "\(old.count) corridas de tests; la más vieja lleva"
            out.append(Alert(key: "tests", title: "Tests corriendo hace rato",
                             body: "\(count) \(Fmt.span(worst.age)) y ocupan \(Fmt.bytes(total)). Abrí Plumero para revisarlas."))
        }
        return out
    }

    /// De los avisos que corresponden, cuáles toca mostrar ahora según cuándo se mostró cada uno por última vez.
    public static func due(_ alerts: [Alert], lastShown: [String: Int], now: Int, limits: Limits) -> [Alert] {
        alerts.filter { now - (lastShown[$0.key] ?? 0) >= limits.quietSeconds }
    }

    public static let label = "app.plumero.vigia"

    /// El contenido del agente de launchd que despierta al vigía.
    public static func launchAgent(executable: String, everySeconds: Int, logPath: String) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key><string>\(label)</string>
            <key>ProgramArguments</key>
            <array><string>\(esc(executable))</string><string>--vigia</string></array>
            <key>StartInterval</key><integer>\(everySeconds)</integer>
            <key>RunAtLoad</key><true/>
            <key>ProcessType</key><string>Background</string>
            <key>LowPriorityIO</key><true/>
            <key>StandardOutPath</key><string>\(esc(logPath))</string>
            <key>StandardErrorPath</key><string>\(esc(logPath))</string>
        </dict>
        </plist>

        """
    }
}
