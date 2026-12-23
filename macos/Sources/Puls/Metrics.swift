import Combine
import CPulsDarwin
import Foundation
import PulsCore

public struct MemorySnapshot: Equatable, Sendable {
    public let total: UInt64
    public let used: UInt64
    public let available: UInt64
    public let swapTotal: UInt64
    public let swapUsed: UInt64
}

public struct DiskSnapshot: Equatable, Sendable {
    public let size: UInt64
    public let used: UInt64
    public let free: UInt64
    public let pct: Double
}

public struct MetricsSnapshot: Equatable, Sendable {
    public let cpu: Double
    public let temp: Double?
    public let mem: MemorySnapshot
    public let memPct: Double
    public let psi: Double
    public let rx: Double
    public let tx: Double
    public let disk: DiskSnapshot?
}

public enum AlertLevel: Equatable, Sendable {
    case normal
    case warn
    case crit

    public static func evaluate(_ value: Double, warn: Double, crit: Double) -> AlertLevel {
        if value >= crit { return .crit }
        if value >= warn { return .warn }
        return .normal
    }
}

@MainActor
public final class MetricsCollector: ObservableObject {
    public static let historyLimit = 60

    @Published public private(set) var current: MetricsSnapshot? = nil
    @Published public private(set) var cpuHistory: [Double] = []
    @Published public private(set) var ramHistory: [Double] = []

    private var prevTime: Double? = nil
    private var prevCpu: CpuTicks? = nil
    private var prevRx: UInt64 = 0
    private var prevTx: UInt64 = 0
    private var disk: DiskSnapshot? = nil

    public init() {}

    public static func monotonicMs() -> Double {
        ProcessInfo.processInfo.systemUptime * 1000.0
    }

    @discardableResult
    public func sample() -> MetricsSnapshot {
        var raw = PulsRawMetrics()
        puls_read_metrics(&raw)

        let nowMs = Self.monotonicMs()
        let cpuTicks = CpuTicks(idle: raw.cpu_idle, total: raw.cpu_total)
        let cpuValue: Double
        if let prev = prevCpu {
            cpuValue = cpuPercent(prev: prev, now: cpuTicks)
        } else {
            cpuValue = 0
        }
        prevCpu = cpuTicks

        var rxRate = 0.0
        var txRate = 0.0
        if let lastMs = prevTime {
            let sec = (nowMs - lastMs) / 1000.0
            if sec > 0 {
                if raw.net_rx >= prevRx {
                    rxRate = Double(raw.net_rx - prevRx) / sec
                }
                if raw.net_tx >= prevTx {
                    txRate = Double(raw.net_tx - prevTx) / sec
                }
            }
        }
        prevTime = nowMs
        prevRx = raw.net_rx
        prevTx = raw.net_tx

        let mem = MemorySnapshot(
            total: raw.mem_total,
            used: raw.mem_used,
            available: raw.mem_available,
            swapTotal: raw.swap_total,
            swapUsed: raw.swap_used
        )
        let memPct = mem.total > 0 ? (100.0 * Double(mem.used) / Double(mem.total)) : 0.0
        let temp = raw.temp_celsius > 0 ? raw.temp_celsius : nil

        let snap = MetricsSnapshot(
            cpu: cpuValue,
            temp: temp,
            mem: mem,
            memPct: memPct,
            psi: raw.psi,
            rx: rxRate,
            tx: txRate,
            disk: disk
        )
        current = snap
        pushHistory(&cpuHistory, value: cpuValue)
        pushHistory(&ramHistory, value: memPct)
        return snap
    }

    public func refreshDisk(mount: String) {
        let path = mount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "/" : mount
        let url = URL(fileURLWithPath: path)
        if let values = try? url.resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]), let totalInt = values.volumeTotalCapacity, totalInt > 0 {
            let total = UInt64(totalInt)
            // APFS'da kesh va vaqtinchalik snapshotlar kerak bo'lsa bo'shaydi; Finder ham shuni ko'rsatadi.
            let freeBytes: UInt64
            if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
                freeBytes = min(total, UInt64(important))
            } else if let avail = values.volumeAvailableCapacity, avail >= 0 {
                freeBytes = min(total, UInt64(avail))
            } else {
                freeBytes = 0
            }
            let used = total >= freeBytes ? (total - freeBytes) : 0
            let pct = 100.0 * Double(used) / Double(max(1, total))
            disk = DiskSnapshot(size: total, used: used, free: freeBytes, pct: pct)
            return
        }

        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: path),
           let sizeNum = attrs[.systemSize] as? NSNumber,
           let freeNum = attrs[.systemFreeSize] as? NSNumber {
            let total = sizeNum.uint64Value
            let free = min(total, freeNum.uint64Value)
            let used = total - free
            let pct = 100.0 * Double(used) / Double(max(1, total))
            disk = DiskSnapshot(size: total, used: used, free: free, pct: pct)
        }
    }

    private func pushHistory(_ buf: inout [Double], value: Double) {
        buf.append(value)
        if buf.count > Self.historyLimit {
            buf.removeFirst(buf.count - Self.historyLimit)
        }
    }
}
