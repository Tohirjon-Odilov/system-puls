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

// ---- Portlar mantig'i (Lokal TCP soketlar + Docker konteynerlar) ----

public let EPHEMERAL_PORT = 32_768

public func normalizeHost(_ raw: String) -> String {
    var h = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if h.hasPrefix("[") && h.hasSuffix("]") && h.count >= 2 {
        h = String(h.dropFirst().dropLast())
    }
    if let pct = h.firstIndex(of: "%") {
        h = String(h[..<pct])
    }
    if h.isEmpty || h == "0.0.0.0" || h == "::" || h == "*" || h == "::ffff:0.0.0.0" {
        return "0.0.0.0"
    }
    if h == "::1" || h.hasPrefix("127.") || h.lowercased().hasPrefix("::ffff:127.") {
        return "127.0.0.1"
    }
    return h
}

public func projectFromCwd(_ cwd: String, home: String = "") -> String {
    var clean = cwd
    while clean.count > 1 && clean.hasSuffix("/") {
        clean.removeLast()
    }
    var cleanHome = home
    while cleanHome.count > 1 && cleanHome.hasSuffix("/") {
        cleanHome.removeLast()
    }
    if clean.isEmpty || clean == "/" || clean == cleanHome ||
       clean == "/tmp" || clean == "/private/tmp" || clean == "/var" || clean == "/usr" {
        return ""
    }
    if let slash = clean.lastIndex(of: "/") {
        return String(clean[clean.index(after: slash)...])
    }
    return clean
}

public struct DockerPortInfo: Equatable, Sendable {
    public let port: Int
    public let host: String
    public let containerId: String
    public let name: String
    public let image: String
    public let targetPort: Int

    public init(port: Int, host: String, containerId: String, name: String, image: String, targetPort: Int) {
        self.port = port
        self.host = host
        self.containerId = containerId
        self.name = name
        self.image = image
        self.targetPort = targetPort
    }
}

/// `docker ps --format '{{.ID}}\t{{.Names}}\t{{.Image}}\t{{.Ports}}'` natijasini ajratadi.
public func parseDockerPorts(_ text: String) -> [Int: DockerPortInfo] {
    var out: [Int: DockerPortInfo] = [:]
    for line in text.split(whereSeparator: \.isNewline) {
        let cols = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard cols.count >= 4 else { continue }
        let containerId = cols[0].trimmingCharacters(in: .whitespaces)
        let name = cols[1].trimmingCharacters(in: .whitespaces)
        let image = cols[2].trimmingCharacters(in: .whitespaces)
        let portsStr = cols[3]
        if containerId.isEmpty || portsStr.isEmpty { continue }

        for rawPart in portsStr.split(separator: ",") {
            let part = rawPart.trimmingCharacters(in: .whitespaces)
            guard part.hasSuffix("/tcp"),
                  let arrowRange = part.range(of: "->") else { continue }

            let left = String(part[..<arrowRange.lowerBound])
            let rightWithProto = String(part[arrowRange.upperBound...])
            let right = String(rightWithProto.dropLast(4)) // "/tcp"

            let hostPart: String
            let portRangePart: String
            if let colon = left.lastIndex(of: ":") {
                hostPart = String(left[..<colon])
                portRangePart = String(left[left.index(after: colon)...])
            } else {
                hostPart = "0.0.0.0"
                portRangePart = left
            }

            let targetFirstStr = right.split(separator: "-").first.map(String.init) ?? right
            guard let baseTarget = Int(targetFirstStr) else { continue }

            let rangeBounds = portRangePart.split(separator: "-").compactMap { Int($0) }
            guard let startPort = rangeBounds.first else { continue }
            let endPort = rangeBounds.count > 1 ? rangeBounds[1] : startPort
            guard startPort > 0, endPort >= startPort else { continue }

            let host = normalizeHost(hostPart)
            for offset in 0...min(63, endPort - startPort) {
                let p = startPort + offset
                let mergedHost = (out[p]?.host == "0.0.0.0") ? "0.0.0.0" : host
                out[p] = DockerPortInfo(
                    port: p,
                    host: mergedHost,
                    containerId: containerId,
                    name: name,
                    image: image,
                    targetPort: baseTarget + offset
                )
            }
        }
    }
    return out
}

public struct ListeningSocket: Equatable, Sendable {
    public let port: Int
    public let host: String
    public let pid: Int32
    public let comm: String

    public init(port: Int, host: String, pid: Int32, comm: String) {
        self.port = port
        self.host = normalizeHost(host)
        self.pid = pid
        self.comm = comm
    }
}

public struct PidPortMeta: Equatable, Sendable {
    public var name: String?
    public var project: String
    public var ram: UInt64
    public var start: UInt64
    public var isProtected: Bool
    public var isInternal: Bool

    public init(
        name: String? = nil,
        project: String = "",
        ram: UInt64 = 0,
        start: UInt64 = 0,
        isProtected: Bool = false,
        isInternal: Bool = false
    ) {
        self.name = name
        self.project = project
        self.ram = ram
        self.start = start
        self.isProtected = isProtected
        self.isInternal = isInternal
    }
}

public enum PortKind: String, Equatable, Sendable {
    case docker
    case process
    case system
}

public struct PortItem: Identifiable, Equatable, Sendable {
    public var id: Int { port }
    public let port: Int
    public var host: String
    public let kind: PortKind
    public let name: String
    public let project: String
    public let image: String
    public let targetPort: Int
    public let pid: Int32
    public let start: UInt64
    public let containerId: String
    public let ram: UInt64
    public let isProtected: Bool
    public let isPrimary: Bool
    public let canStop: Bool
}

public func mergePorts(
    sockets: [ListeningSocket],
    dockerMap: [Int: DockerPortInfo],
    metaByPid: [Int32: PidPortMeta] = [:]
) -> [PortItem] {
    var byPort: [Int: PortItem] = [:]

    for (port, d) in dockerMap {
        byPort[port] = PortItem(
            port: port,
            host: d.host,
            kind: .docker,
            name: d.name,
            project: "",
            image: d.image,
            targetPort: d.targetPort,
            pid: 0,
            start: 0,
            containerId: d.containerId,
            ram: 0,
            isProtected: false,
            isPrimary: true,
            canStop: true
        )
    }

    for s in sockets {
        if dockerMap[s.port] != nil {
            continue
        }
        if var prev = byPort[s.port] {
            let combinedHost = (prev.host == "0.0.0.0" || s.host == "0.0.0.0") ? "0.0.0.0" : s.host
            if prev.pid > 0 || s.pid <= 0 {
                prev.host = combinedHost
                byPort[s.port] = prev
                continue
            }
        }
        let meta = s.pid > 0 ? metaByPid[s.pid] : nil
        let hasPid = s.pid > 0
        let isInternal = meta?.isInternal ?? false
        let isProtected = meta?.isProtected ?? false
        let resolvedName: String = {
            if let n = meta?.name, !n.isEmpty { return n }
            if !s.comm.isEmpty { return s.comm }
            return hasPid ? "PID \(s.pid)" : "Tizim xizmati"
        }()

        byPort[s.port] = PortItem(
            port: s.port,
            host: (byPort[s.port]?.host == "0.0.0.0" || s.host == "0.0.0.0") ? "0.0.0.0" : s.host,
            kind: hasPid ? .process : .system,
            name: resolvedName,
            project: meta?.project ?? "",
            image: "",
            targetPort: 0,
            pid: s.pid,
            start: meta?.start ?? 0,
            containerId: "",
            ram: meta?.ram ?? 0,
            isProtected: isProtected,
            isPrimary: hasPid && s.port < EPHEMERAL_PORT && !isInternal,
            canStop: s.pid > 1 && !isProtected && !isInternal
        )
    }

    return byPort.values.sorted { $0.port < $1.port }
}

public func filterPorts(_ ports: [PortItem], query: String = "", showAll: Bool = false) -> [PortItem] {
    var q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if q.hasPrefix(":") {
        q.removeFirst()
    }
    if q.isEmpty {
        return showAll ? ports : ports.filter(\.isPrimary)
    }
    return ports.filter { p in
        String(p.port).contains(q) ||
        p.name.lowercased().contains(q) ||
        p.project.lowercased().contains(q) ||
        p.image.lowercased().contains(q) ||
        p.host.lowercased().contains(q) ||
        (p.pid > 0 && String(p.pid).contains(q))
    }
}

