// Sof mantiq: AppKit va SwiftUI'ga bog'liq emas, shuning uchun `swift test` bilan alohida sinaladi.
import Foundation

public let KIB: UInt64 = 1024
public let MIB: UInt64 = KIB * 1024
public let GIB: UInt64 = MIB * 1024
public let CLK_TCK: Double = 100.0 // 1/100 soniya birligi

public struct CpuTicks: Equatable, Sendable {
    public let idle: UInt64
    public let total: UInt64

    public init(idle: UInt64, total: UInt64) {
        self.idle = idle
        self.total = total
    }
}

public func cpuPercent(prev: CpuTicks, now: CpuTicks) -> Double {
    guard now.total > prev.total else { return 0 }
    let totalDelta = Double(now.total - prev.total)
    let idleDelta = now.idle >= prev.idle ? Double(now.idle - prev.idle) : 0
    let pct = 100.0 * (1.0 - idleDelta / totalDelta)
    return min(100.0, max(0.0, pct))
}

public struct ProcInfo: Equatable, Sendable {
    public let ppid: Int32
    public let ticks: UInt64
    public let start: UInt64
    public let anon: UInt64
    public let swap: UInt64

    public init(ppid: Int32, ticks: UInt64, start: UInt64, anon: UInt64, swap: UInt64 = 0) {
        self.ppid = ppid
        self.ticks = ticks
        self.start = start
        self.anon = anon
        self.swap = swap
    }
}

public struct UsageSummary: Equatable, Sendable {
    public var anon: UInt64 = 0
    public var swap: UInt64 = 0
    public var ticks: UInt64 = 0
    public var cpu: Double? = nil

    public init(anon: UInt64 = 0, swap: UInt64 = 0, ticks: UInt64 = 0, cpu: Double? = nil) {
        self.anon = anon
        self.swap = swap
        self.ticks = ticks
        self.cpu = cpu
    }
}

/// Har bir jarayonni oynasi bor eng yaqin ajdodiga biriktiradi.
/// Shu sababli terminaldan ochilgan GUI dastur terminalga emas, o'ziga yoziladi.
public func assignOwners<Owner: Hashable>(
    procs: [Int32: ProcInfo],
    windowPids: [Int32: Owner]
) -> [Int32: Owner] {
    var resolved: [Int32: Owner?] = [:]

    func find(_ startPid: Int32) -> Owner? {
        var pid = startPid
        var path: [Int32] = []
        var result: Owner? = nil

        while pid > 1 && path.count < 200 {
            if let cached = resolved[pid] {
                result = cached
                break
            }
            path.append(pid)
            if let direct = windowPids[pid] {
                result = direct
                break
            }
            pid = procs[pid]?.ppid ?? 0
        }
        for p in path {
            resolved[p] = result
        }
        return result
    }

    for pid in procs.keys {
        _ = find(pid)
    }

    var out: [Int32: Owner] = [:]
    out.reserveCapacity(resolved.count)
    for (pid, maybeOwner) in resolved {
        if let owner = maybeOwner {
            out[pid] = owner
        }
    }
    return out
}

/// Guruhlar bo'yicha RAM, swap va CPU (bitta yadroga nisbatan %) yig'indisi.
public func sumUsage<Owner: Hashable>(
    procs: [Int32: ProcInfo],
    owner: [Int32: Owner],
    prev: [Int32: ProcInfo]?,
    elapsedMs: Double
) -> [Owner: UsageSummary] {
    var out: [Owner: UsageSummary] = [:]
    for (pid, p) in procs {
        guard let key = owner[pid] else { continue }
        var s = out[key] ?? UsageSummary()
        s.anon += p.anon
        s.swap += p.swap
        if let prevMap = prev {
            if let before = prevMap[pid], before.start == p.start {
                if p.ticks >= before.ticks {
                    s.ticks += p.ticks - before.ticks
                }
            } else {
                // O'lchovlar orasida paydo bo'lgan yordamchi jarayon
                s.ticks += p.ticks
            }
        }
        out[key] = s
    }

    let hasCpu = (prev != nil && elapsedMs > 0)
    for key in out.keys {
        if hasCpu, let ticks = out[key]?.ticks {
            out[key]?.cpu = 100.0 * Double(ticks) / CLK_TCK / (elapsedMs / 1000.0)
        } else {
            out[key]?.cpu = nil
        }
    }
    return out
}

public enum KeepReason: String, Equatable, Sendable {
    case protected
    case visible
    case audio
    case recent
    case busy
    case small
    case snoozed
}

public struct GuardOptions: Equatable, Sendable {
    public var idleMs: Double
    public var cpuLimit: Double
    public var minBytes: UInt64

    public init(idleMs: Double, cpuLimit: Double, minBytes: UInt64) {
        self.idleMs = idleMs
        self.cpuLimit = cpuLimit
        self.minBytes = minBytes
    }
}

public protocol CandidateApp {
    var id: String { get }
    var isProtected: Bool { get }
    var isFocused: Bool { get }
    var isVisible: Bool { get }
    var hasAudio: Bool { get }
    var idleMs: Double { get }
    var cpu: Double? { get }
    var anon: UInt64 { get }
    var isSnoozed: Bool { get }
}

/// Ilova nega yopilmasligi kerakligi; `nil` — yopsa bo'ladi.
public func keepReason<T: CandidateApp>(_ g: T, opts: GuardOptions) -> KeepReason? {
    if g.isProtected { return .protected }
    if g.isFocused || g.isVisible { return .visible }
    if g.hasAudio { return .audio }
    if g.idleMs < opts.idleMs { return .recent }
    guard let cpu = g.cpu, cpu < opts.cpuLimit else { return .busy }
    if g.anon < opts.minBytes { return .small }
    if g.isSnoozed { return .snoozed }
    return nil
}

public func candidates<T: CandidateApp>(_ groups: [T], opts: GuardOptions) -> [T] {
    groups
        .filter { keepReason($0, opts: opts) == nil }
        .sorted { $0.anon > $1.anon }
}

/// Kerakli hajmni bo'shatadigan eng kam sonli ilovalar.
public func pickToFree<T: CandidateApp>(_ list: [T], bytes: UInt64) -> [T] {
    var out: [T] = []
    var sum: UInt64 = 0
    for g in list {
        if !out.isEmpty && sum >= bytes {
            break
        }
        out.append(g)
        sum += g.anon
    }
    return out
}

/// RAM haqiqatan to'lganini aniqlaydi: qisqa sakrashlarga e'tibor bermaydi.
public final class Trigger {
    private let sustainMs: Double
    private var since: Double? = nil
    private var quietUntil: Double = 0

    public init(sustainMs: Double = 10_000) {
        self.sustainMs = sustainMs
    }

    public static func isHigh(usedPct: Double, psi: Double, threshold: Double) -> Bool {
        usedPct >= threshold || (psi >= 5.0 && usedPct >= 70.0)
    }

    public func update(high: Bool, now: Double) -> Bool {
        if !high {
            since = nil
            return false
        }
        if since == nil {
            since = now
        }
        guard let start = since else { return false }
        return (now - start >= sustainMs) && (now >= quietUntil)
    }

    public func quiet(untilMs: Double) {
        quietUntil = untilMs
    }
}

// ---- Formatlash yordamchilari ----

private func fmtTenths(_ value: Double) -> String {
    let clamped = max(0.0, value)
    let tenths = Int((clamped * 10.0).rounded(.toNearestOrAwayFromZero))
    return "\(tenths / 10).\(tenths % 10)"
}

public func fmtBytes(_ bytes: UInt64) -> String {
    if bytes >= GIB {
        return "\(fmtTenths(Double(bytes) / Double(GIB))) GB"
    }
    let mb = Int((Double(bytes) / Double(MIB)).rounded(.toNearestOrAwayFromZero))
    return "\(mb) MB"
}

public func fmtPair(_ used: UInt64, _ total: UInt64) -> String {
    func num(_ v: UInt64) -> String {
        let g = Double(v) / Double(GIB)
        if g >= 100.0 {
            return "\(Int(g.rounded(.toNearestOrAwayFromZero)))"
        }
        return fmtTenths(g)
    }
    return "\(num(used))/\(num(total))G"
}

public func fmtRate(_ bps: Double) -> String {
    let safe = max(0.0, bps)
    // 1000 KB/s o'rniga 1.0 MB/s: menyu satri eni barqaror turadi.
    if safe >= 1000.0 * Double(MIB) {
        return "\(fmtTenths(safe / Double(GIB))) GB/s"
    }
    if safe >= 1000.0 * Double(KIB) {
        return "\(fmtTenths(safe / Double(MIB))) MB/s"
    }
    return "\(fmtTenths(safe / Double(KIB))) KB/s"
}

public func fmtIdle(_ ms: Double) -> String {
    let min = Int(floor(max(0.0, ms) / 60_000.0))
    if min < 1 {
        return "hozirgina ishlatilgan"
    }
    if min < 60 {
        return "\(min) daqiqa oldin ishlatilgan"
    }
    let h = min / 60
    if h < 24 {
        return "\(h) soat oldin ishlatilgan"
    }
    return "\(h / 24) kun oldin ishlatilgan"
}
