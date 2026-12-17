import Darwin
import Foundation

/// Cierra procesos con cuidado: primero pide, y solo fuerza si se le indica.
public enum Closer {
    public struct Outcome: Sendable {
        public var closed: [PidRef] = []
        public var survivors: [PidRef] = []
        /// Procesos que Plumero se negó a tocar (del sistema, de otro usuario o propios).
        public var refused: [PidRef] = []
    }

    /// Plumero y la cadena de programas que lo abrió: nunca se ofrecen ni se cierran.
    public static func protected() -> Set<Int32> {
        var out: Set<Int32> = [getpid()]
        var current = getppid()
        while current > 1, out.insert(current).inserted {
            current = ProcInfo.basic(current)?.ppid ?? 0
        }
        return out
    }

    static func allowed(_ ref: PidRef, protected: Set<Int32>) -> Bool {
        guard ref.pid > 1, !protected.contains(ref.pid), let b = ProcInfo.basic(ref.pid) else { return false }
        guard b.uid == getuid(), b.start == ref.start else { return false }
        let path = ProcInfo.path(ref.pid)
        return !path.hasPrefix("/System/") && !path.hasPrefix("/usr/libexec/") && !path.hasPrefix("/sbin/")
    }

    /// Un proceso ajeno que no se deja leer sigue existiendo: no cuenta como cerrado.
    static func exists(_ ref: PidRef) -> Bool {
        if ProcInfo.basic(ref.pid) != nil { return ProcInfo.isAlive(ref) }
        return kill(ref.pid, 0) == 0 || errno == EPERM
    }

    public static func close(_ refs: [PidRef], force: Bool, wait: Double = 3) -> Outcome {
        var outcome = Outcome()
        let guarded = protected()
        var seen = Set<PidRef>()
        var sent: [PidRef] = []
        for ref in refs where seen.insert(ref).inserted {
            guard exists(ref) else { outcome.closed.append(ref); continue }
            guard allowed(ref, protected: guarded) else { outcome.refused.append(ref); continue }
            kill(ref.pid, force ? SIGKILL : SIGTERM)
            sent.append(ref)
        }
        let deadline = Date().addingTimeInterval(wait)
        var pending = sent
        while !pending.isEmpty, Date() < deadline {
            usleep(100_000)
            pending = pending.filter { ProcInfo.isAlive($0) }
        }
        let alive = Set(pending)
        outcome.closed += sent.filter { !alive.contains($0) }
        outcome.survivors = pending
        return outcome
    }
}
