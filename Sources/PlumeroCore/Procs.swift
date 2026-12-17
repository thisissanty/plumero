import Darwin
import Foundation

/// Un proceso identificado por número y hora de arranque, para no confundirlo
/// con otro que reutilice el mismo número más tarde.
public struct PidRef: Hashable, Sendable {
    public let pid: Int32
    public let start: Int
    public init(pid: Int32, start: Int) { self.pid = pid; self.start = start }
}

public struct Proc: Sendable {
    public let ref: PidRef
    public let ppid: Int32
    public let uid: UInt32
    public let name: String
    public let path: String
    public let args: String
    /// Memoria real que ocupa (la misma cifra que muestra el Monitor de Actividad).
    public let footprint: Int64
    /// Porcentaje de un núcleo usado desde la medición anterior.
    public let cpu: Double
    public var pid: Int32 { ref.pid }
}

public enum ProcInfo {
    public struct Basic {
        public let pid: Int32, ppid: Int32
        public let uid: UInt32
        public let start: Int
        public let name: String
        public let zombie: Bool
    }

    public static func allPids() -> [Int32] {
        let n = proc_listallpids(nil, 0)
        guard n > 0 else { return [] }
        var buf = [Int32](repeating: 0, count: Int(n) + 128)
        let got = proc_listallpids(&buf, Int32(buf.count * MemoryLayout<Int32>.size))
        return buf.prefix(Int(max(0, got))).filter { $0 > 0 }
    }

    public static func basic(_ pid: Int32) -> Basic? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        var name = withUnsafePointer(to: info.pbi_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: 32) { String(cString: $0) }
        }
        if name.isEmpty {
            name = withUnsafePointer(to: info.pbi_comm) {
                $0.withMemoryRebound(to: CChar.self, capacity: 16) { String(cString: $0) }
            }
        }
        return Basic(pid: pid, ppid: Int32(info.pbi_ppid), uid: info.pbi_uid, start: Int(info.pbi_start_tvsec),
                     name: name, zombie: info.pbi_status == 5)
    }

    public static func path(_ pid: Int32) -> String {
        var buf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(cString: buf) : ""
    }

    public static func arguments(_ pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > 4 else { return [] }
        let argc = buf.withUnsafeBytes { $0.load(as: Int32.self) }
        var i = 4
        while i < size, buf[i] != 0 { i += 1 }
        while i < size, buf[i] == 0 { i += 1 }
        var out: [String] = []
        while out.count < Int(argc), i < size {
            let from = i
            while i < size, buf[i] != 0 { i += 1 }
            out.append(String(decoding: buf[from..<i], as: UTF8.self))
            i += 1
        }
        return out
    }

    public static func cwd(_ pid: Int32) -> String {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return "" }
        return withUnsafePointer(to: info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
    }

    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return (UInt64(max(1, tb.numer)), UInt64(max(1, tb.denom)))
    }()

    public static func usage(_ pid: Int32) -> (footprint: Int64, cpuNanos: UInt64)? {
        var ri = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &ri) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard r == 0 else { return nil }
        let ticks = ri.ri_user_time &+ ri.ri_system_time
        return (Int64(ri.ri_phys_footprint), ticks / timebase.denom * timebase.numer + (ticks % timebase.denom) * timebase.numer / timebase.denom)
    }

    public static func isAlive(_ ref: PidRef) -> Bool {
        guard let b = basic(ref.pid) else { return false }
        return b.start == ref.start && !b.zombie
    }
}

/// Mide todos los procesos; entre dos llamadas calcula cuánto procesador usó cada uno.
public final class Sampler {
    private var previous: [PidRef: UInt64] = [:]
    private var previousAt: UInt64 = 0
    private var argsCache: [PidRef: String] = [:]
    private let me = getuid()

    public init() {}

    public func sample() -> [Proc] {
        let now = DispatchTime.now().uptimeNanoseconds
        let elapsed = previousAt > 0 ? now - previousAt : 0
        var current: [PidRef: UInt64] = [:]
        var args: [PidRef: String] = [:]
        var out: [Proc] = []
        for pid in ProcInfo.allPids() {
            guard let b = ProcInfo.basic(pid), !b.zombie else { continue }
            let ref = PidRef(pid: pid, start: b.start)
            let path = ProcInfo.path(pid)
            let use = ProcInfo.usage(pid)
            var cpu = 0.0
            if let nanos = use?.cpuNanos {
                current[ref] = nanos
                if elapsed > 0, let before = previous[ref], nanos >= before {
                    cpu = Double(nanos - before) / Double(elapsed) * 100
                }
            }
            var line = ""
            if b.uid == me {
                line = argsCache[ref] ?? String(ProcInfo.arguments(pid).joined(separator: " ").prefix(400))
                args[ref] = line
            }
            let last = (path as NSString).lastPathComponent
            out.append(Proc(ref: ref, ppid: b.ppid, uid: b.uid, name: last.isEmpty ? b.name : last, path: path,
                            args: line, footprint: use?.footprint ?? 0, cpu: cpu))
        }
        previous = current
        previousAt = now
        argsCache = args
        return out
    }
}

public struct ProcTree {
    public let procs: [Proc]
    public let byPid: [Int32: Proc]
    public let kids: [Int32: [Int32]]

    public init(_ procs: [Proc]) {
        self.procs = procs
        var by: [Int32: Proc] = [:]
        var kids: [Int32: [Int32]] = [:]
        for p in procs {
            by[p.pid] = p
            kids[p.ppid, default: []].append(p.pid)
        }
        byPid = by
        self.kids = kids
    }

    /// El proceso y todo lo que cuelga de él, con la raíz primero.
    public func subtree(_ pid: Int32) -> [Proc] {
        var out: [Proc] = []
        var queue = [pid]
        var seen = Set<Int32>()
        while let next = queue.first {
            queue.removeFirst()
            guard seen.insert(next).inserted, let p = byPid[next] else { continue }
            out.append(p)
            queue.append(contentsOf: kids[next] ?? [])
        }
        return out
    }

    public func ancestors(_ pid: Int32) -> [Proc] {
        var out: [Proc] = []
        var seen = Set<Int32>()
        var current = byPid[pid]?.ppid ?? 0
        while current > 1, seen.insert(current).inserted, let p = byPid[current] {
            out.append(p)
            current = p.ppid
        }
        return out
    }
}
