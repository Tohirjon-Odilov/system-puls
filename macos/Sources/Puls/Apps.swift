import AppKit
import Combine
import CoreGraphics
import CPulsDarwin
import Foundation
import PulsCore

private let MIN_CPU_WINDOW_MS: Double = 3000.0

public struct AppGroup: CandidateApp, Identifiable {
    public let id: String
    public let name: String
    public let icon: NSImage
    public var apps: [NSRunningApplication]
    public var pids: [Int32]
    public var starts: [Int32: UInt64]
    public var idleMs: Double
    public var isFocused: Bool
    public var isVisible: Bool
    public var isProtected: Bool
    public var isSnoozed: Bool
    public var hasAudio: Bool
    public var anon: UInt64
    public var swap: UInt64
    public var cpu: Double?
}

/// Barcha monitorlarda hozir ekranda ko'rinib turgan (oldingi oyna to'liq to'sib qo'ymagan) PID'lar.
public func visibleWindowPIDs() -> Set<Int32> {
    guard let list = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements],
        kCGNullWindowID
    ) as? [[String: Any]] else {
        return []
    }

    var above: [CGRect] = []
    var visible = Set<Int32>()

    for info in list {
        guard let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
              layer == 0,
              let pidNum = info[kCGWindowOwnerPID as String] as? NSNumber else {
            continue
        }
        let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
        if alpha <= 0.01 {
            continue
        }
        guard let rawBounds = info[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: rawBounds as CFDictionary),
              rect.width >= 40, rect.height >= 40 else {
            continue
        }

        let pid = pidNum.int32Value
        if !above.contains(where: { $0.contains(rect) }) {
            visible.insert(pid)
        }
        if alpha >= 0.95 {
            above.append(rect)
        }
    }
    return visible
}

/// Boshqa ish stolida (Space) yoki yig'ilgan holatda bo'lsa ham kamida bitta oynasi bor PID'lar.
public func pidsWithAnyWindow() -> Set<Int32> {
    guard let list = CGWindowListCopyWindowInfo(
        [.excludeDesktopElements],
        kCGNullWindowID
    ) as? [[String: Any]] else {
        return []
    }

    var out = Set<Int32>()
    for info in list {
        guard let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
              layer == 0,
              let pidNum = info[kCGWindowOwnerPID as String] as? NSNumber,
              let rawBounds = info[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation: rawBounds as CFDictionary),
              rect.width >= 20, rect.height >= 20 else {
            continue
        }
        out.insert(pidNum.int32Value)
    }
    return out
}

private struct RawSampleResult: Sendable {
    let procs: [Int32: ProcInfo]
    let audioPids: Set<Int32>
    let audioKnown: Bool
}

private func collectProcsAndAudio() -> RawSampleResult {
    var rawPtr: UnsafeMutablePointer<PulsRawProc>? = nil
    let count = puls_read_procs(&rawPtr)
    var procs: [Int32: ProcInfo] = [:]
    if count > 0, let ptr = rawPtr {
        procs.reserveCapacity(Int(count))
        for i in 0..<Int(count) {
            let item = ptr[i]
            procs[item.pid] = ProcInfo(
                ppid: item.ppid,
                ticks: item.ticks,
                start: item.start_sec,
                anon: item.phys_bytes,
                swap: 0
            )
        }
    }
    if let ptr = rawPtr {
        puls_free_procs(ptr)
    }

    var audioPtr: UnsafeMutablePointer<Int32>? = nil
    var known = false
    let audioCount = puls_read_audio_pids(&audioPtr, &known)
    var audioPids = Set<Int32>()
    if audioCount > 0, let aPtr = audioPtr {
        for i in 0..<Int(audioCount) {
            audioPids.insert(aPtr[i])
        }
    }
    if let aPtr = audioPtr {
        puls_free_pids(aPtr)
    }

    return RawSampleResult(procs: procs, audioPids: audioPids, audioKnown: known)
}

@MainActor
public final class AppTracker: ObservableObject {
    @Published public private(set) var groups: [AppGroup] = []
    @Published public private(set) var hasSampled: Bool = false
    public private(set) var audioKnown: Bool = false

    private let settings: PulsSettings
    private var lastUsed: [String: Double] = [:]
    private var snoozedUntil: [String: Double] = [:]
    private var focusId: String? = nil
    private var baseProcs: [Int32: ProcInfo]? = nil
    private var baseTimeMs: Double = 0
    private var inflight: Task<[AppGroup], Never>? = nil
    private var workspaceObserver: NSObjectProtocol? = nil

    public init(settings: PulsSettings) {
        self.settings = settings
        self.workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onFocusChanged()
            }
        }
        onFocusChanged()
    }

    deinit {
        if let obs = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
    }

    public static func appIdentifier(for app: NSRunningApplication) -> String {
        app.bundleIdentifier
            ?? app.executableURL?.path
            ?? "pid:\(app.processIdentifier)"
    }

    private func onFocusChanged() {
        let t = MetricsCollector.monotonicMs()
        if let prev = focusId {
            lastUsed[prev] = t
        }
        if let front = NSWorkspace.shared.frontmostApplication,
           front.activationPolicy == .regular {
            let id = Self.appIdentifier(for: front)
            focusId = id
            lastUsed[id] = t
        } else {
            focusId = nil
        }
    }

    public func snooze(_ group: AppGroup, durationMs: Double) {
        let until = MetricsCollector.monotonicMs() + durationMs
        snoozedUntil[group.id] = until
        if let idx = groups.firstIndex(where: { $0.id == group.id }) {
            groups[idx].isSnoozed = true
        }
    }

    public func refreshProtectionFlags() {
        for i in groups.indices {
            groups[i].isProtected = settings.isProtected(id: groups[i].id, name: groups[i].name)
        }
    }

    /// Bir vaqtda faqat bitta o'lchov ketadi; qolgan chaqiruvlar o'sha natijani kutadi.
    @discardableResult
    public func sample() async -> [AppGroup] {
        if let task = inflight {
            return await task.value
        }
        let task = Task { @MainActor [weak self] () -> [AppGroup] in
            guard let self else { return [] }
            defer { self.inflight = nil }
            return await self.performSample()
        }
        inflight = task
        return await task.value
    }

    private func performSample() async -> [AppGroup] {
        let raw = await Task.detached(priority: .utility) {
            collectProcsAndAudio()
        }.value

        let t = MetricsCollector.monotonicMs()
        onFocusChanged()

        let visiblePids = visibleWindowPIDs()
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier > 1
        }

        var windowPids: [Int32: String] = [:]
        var byId: [String: AppGroup] = [:]
        var order: [String] = []

        let fallbackIcon = NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil) ?? NSImage()

        for app in running {
            let pid = app.processIdentifier
            let id = Self.appIdentifier(for: app)
            let name = app.localizedName
                ?? app.bundleURL?.deletingPathExtension().lastPathComponent
                ?? id

            let focused = (id == focusId) || app.isActive
            let visible = visiblePids.contains(pid)
            if focused || visible || lastUsed[id] == nil {
                lastUsed[id] = t
            }

            let idle = max(0.0, t - (lastUsed[id] ?? t))
            let prot = settings.isProtected(id: id, name: name)
            let snoozed = (snoozedUntil[id] ?? 0) > t

            if var existing = byId[id] {
                existing.apps.append(app)
                if !existing.pids.contains(pid) {
                    existing.pids.append(pid)
                }
                existing.idleMs = min(existing.idleMs, idle)
                existing.isFocused = existing.isFocused || focused
                existing.isVisible = existing.isVisible || visible
                existing.isProtected = existing.isProtected || prot
                existing.isSnoozed = existing.isSnoozed || snoozed
                byId[id] = existing
            } else {
                let g = AppGroup(
                    id: id,
                    name: name,
                    icon: app.icon ?? fallbackIcon,
                    apps: [app],
                    pids: [pid],
                    starts: [:],
                    idleMs: idle,
                    isFocused: focused,
                    isVisible: visible,
                    isProtected: prot,
                    isSnoozed: snoozed,
                    hasAudio: false,
                    anon: 0,
                    swap: 0,
                    cpu: nil
                )
                byId[id] = g
                order.append(id)
            }
            windowPids[pid] = id
        }

        let aliveIds = Set(order)
        for key in Array(lastUsed.keys) where !aliveIds.contains(key) {
            lastUsed.removeValue(forKey: key)
        }

        let owner = assignOwners(procs: raw.procs, windowPids: windowPids)

        // Ovoz chiqarayotgan yoki yordamchi oynasi ko'rinib turgan bola jarayonlar ham ota ilovaga o'tadi.
        for vPid in visiblePids {
            if let gid = owner[vPid], var g = byId[gid] {
                g.isVisible = true
                lastUsed[gid] = t
                g.idleMs = 0
                byId[gid] = g
            }
        }

        self.audioKnown = raw.audioKnown
        for aPid in raw.audioPids {
            if let gid = owner[aPid], var g = byId[gid] {
                g.hasAudio = true
                byId[gid] = g
            }
        }

        let elapsed = baseProcs != nil ? (t - baseTimeMs) : 0
        let enough = baseProcs != nil && elapsed >= MIN_CPU_WINDOW_MS
        let usage = sumUsage(
            procs: raw.procs,
            owner: owner,
            prev: enough ? baseProcs : nil,
            elapsedMs: elapsed
        )
        let oldCpu = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0.cpu) })

        if enough || baseProcs == nil {
            baseProcs = raw.procs
            baseTimeMs = t
        }

        var updated: [AppGroup] = []
        updated.reserveCapacity(order.count)
        for id in order {
            guard var g = byId[id] else { continue }
            let u = usage[id]
            g.anon = u?.anon ?? 0
            g.swap = u?.swap ?? 0
            if enough {
                g.cpu = u?.cpu ?? 0
            } else {
                g.cpu = oldCpu[id] ?? nil
            }
            var starts: [Int32: UInt64] = [:]
            for p in g.pids {
                if let st = raw.procs[p]?.start {
                    starts[p] = st
                }
            }
            g.starts = starts
            updated.append(g)
        }

        updated.sort { $0.anon > $1.anon }
        self.groups = updated
        self.hasSampled = true
        return updated
    }
}
