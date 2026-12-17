import Darwin
import Foundation

/// Foto del estado general: memoria, swap, carga, disco y tiempo encendida.
public struct SystemSnapshot: Sendable {
    public enum Health: Sendable { case ok, tight, over }

    public var memTotal: Int64 = 0
    public var wired: Int64 = 0
    public var apps: Int64 = 0
    public var compressed: Int64 = 0
    public var cached: Int64 = 0
    public var free: Int64 = 0
    public var swapUsed: Int64 = 0
    public var swapTotal: Int64 = 0
    /// 1 normal, 2 aviso, 4 crítica (lo que informa el kernel).
    public var pressure = 1
    public var load = 0.0
    public var cores = 1
    public var bootTime = 0
    public var diskFree: Int64 = 0
    public var diskTotal: Int64 = 0
    public var procCount = 0

    public var uptime: Int { max(0, Int(Date().timeIntervalSince1970) - bootTime) }
    public var diskUsedFraction: Double { diskTotal > 0 ? Double(diskTotal - diskFree) / Double(diskTotal) : 0 }

    public var health: Health {
        guard memTotal > 0 else { return .ok }
        let swap = Double(swapUsed) / Double(memTotal)
        let comp = Double(compressed) / Double(memTotal)
        if pressure >= 4 || swap > 0.2 || comp > 0.3 { return .over }
        if pressure >= 2 || swap > 0.05 || comp > 0.15 { return .tight }
        return .ok
    }

    public static func take() -> SystemSnapshot {
        var s = SystemSnapshot()
        s.memTotal = Int64(sysctlValue("hw.memsize", UInt64.self) ?? 0)
        let page = Int64(sysctlValue("hw.pagesize", Int64.self) ?? 16384)

        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if ok == KERN_SUCCESS {
            let purgeable = Int64(stats.purgeable_count)
            s.wired = Int64(stats.wire_count) * page
            s.compressed = Int64(stats.compressor_page_count) * page
            s.apps = max(0, Int64(stats.internal_page_count) - purgeable) * page
            s.cached = (Int64(stats.external_page_count) + purgeable) * page
            s.free = max(0, s.memTotal - s.wired - s.compressed - s.apps - s.cached)
        }

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            s.swapUsed = Int64(swap.xsu_used)
            s.swapTotal = Int64(swap.xsu_total)
        }
        s.pressure = Int(sysctlValue("kern.memorystatus_vm_pressure_level", Int32.self) ?? 1)

        var loads = [Double](repeating: 0, count: 3)
        if getloadavg(&loads, 3) > 0 { s.load = loads[0] }
        s.cores = ProcessInfo.processInfo.activeProcessorCount

        var boot = timeval()
        var bootSize = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &boot, &bootSize, nil, 0) == 0 { s.bootTime = boot.tv_sec }

        let url = URL(fileURLWithPath: "/System/Volumes/Data")
        if let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey]) {
            s.diskFree = v.volumeAvailableCapacityForImportantUsage ?? 0
            s.diskTotal = Int64(v.volumeTotalCapacity ?? 0)
        }
        return s
    }

    private static func sysctlValue<T>(_ name: String, _ type: T.Type) -> T? {
        var size = MemoryLayout<T>.size
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<T>.alignment)
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        guard sysctlbyname(name, raw, &size, nil, 0) == 0 else { return nil }
        return raw.load(as: T.self)
    }
}

public enum Fmt {
    private static let formatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .memory
        f.allowedUnits = [.useMB, .useGB]
        return f
    }()
    private static let diskFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useMB, .useGB, .useTB]
        return f
    }()

    public static func bytes(_ value: Int64) -> String { formatter.string(fromByteCount: max(0, value)) }
    public static func disk(_ value: Int64) -> String { diskFormatter.string(fromByteCount: max(0, value)) }

    /// «1 h 24 min», «8 días».
    public static func span(_ seconds: Int) -> String {
        let s = max(0, seconds)
        switch s {
        case ..<60: return "menos de 1 min"
        case ..<3600: return "\(s / 60) min"
        case ..<86_400:
            let m = (s % 3600) / 60
            return m == 0 ? "\(s / 3600) h" : "\(s / 3600) h \(m) min"
        case ..<172_800: return "1 día"
        default: return "\(s / 86_400) días"
        }
    }

    public static func percent(_ value: Double) -> String {
        value < 10 ? String(format: "%.1f %%", value).replacingOccurrences(of: ".", with: ",") : "\(Int(value.rounded())) %"
    }

    public static func tilde(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}
