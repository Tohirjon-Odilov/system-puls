import AppKit
import Combine
import CPulsDarwin
import Darwin
import Foundation
import PulsCore
import UserNotifications

private let MINUTE_MS: Double = 60_000.0
private let CLOSE_CHECKS = 5
private let CLOSE_CHECK_SEC: UInt64 = 3

public struct BannerAction: Identifiable {
    public let id = UUID()
    public let title: String
    public let isProminent: Bool
    public let handler: () -> Void
}

public struct GuardBanner: Identifiable {
    public let id = UUID()
    public var title: String
    public var message: String
    public var isCritical: Bool
    public var actions: [BannerAction]
}

@MainActor
public final class Guard: ObservableObject {
    @Published public private(set) var banner: GuardBanner? = nil

    private let settings: PulsSettings
    private let tracker: AppTracker
    private let metrics: MetricsCollector
    private let openMenu: () -> Void

    private let trigger = Trigger(sustainMs: 10_000)
    private var busy = false
    private var diskWarned = false
    private var lastSnapshot: MetricsSnapshot? = nil

    private var countdownTimer: Timer? = nil
    private var countdownRemaining: Int = 0
    private var countdownTargetId: String? = nil

    private var cancellables = Set<AnyCancellable>()
    private var notificationBridge: NotificationBridge? = nil
    private var pendingActions: [String: () -> Void] = [:]
    private var pendingDismiss: (() -> Void)? = nil

    public init(
        settings: PulsSettings,
        tracker: AppTracker,
        metrics: MetricsCollector,
        openMenu: @escaping () -> Void
    ) {
        self.settings = settings
        self.tracker = tracker
        self.metrics = metrics
        self.openMenu = openMenu

        setupNotificationsIfBundled()

        // Rejim o'zgarsa, kutilayotgan avtomatik yopish bekor bo'ladi.
        settings.$mode
            .dropFirst()
            .sink { [weak self] _ in
                guard let self else { return }
                self.cancelCountdown()
                self.trigger.quiet(untilMs: 0)
            }
            .store(in: &cancellables)
    }

    public func options() -> GuardOptions {
        GuardOptions(
            idleMs: Double(settings.idleMinutes) * MINUTE_MS,
            cpuLimit: Double(settings.cpuLimit),
            minBytes: UInt64(settings.minAppMB) * MIB
        )
    }

    public func currentCandidates() -> [AppGroup] {
        candidates(tracker.groups, opts: options())
    }

    private func isHigh(_ m: MetricsSnapshot) -> Bool {
        Trigger.isHigh(usedPct: m.memPct, psi: m.psi, threshold: Double(settings.ramThreshold))
    }

    /// Har bir o'lchovdan keyin chaqiriladi.
    public func update(_ m: MetricsSnapshot) {
        checkDisk(m)
        lastSnapshot = m

        let mode = settings.mode
        if mode == .off || busy || countdownTimer != nil {
            return
        }
        let nowMs = MetricsCollector.monotonicMs()
        if !trigger.update(high: isHigh(m), now: nowMs) {
            return
        }

        busy = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.busy = false }
            await self.act(mode: mode, snapshot: m)
        }
    }

    private func act(mode: GuardMode, snapshot m: MetricsSnapshot) async {
        await tracker.sample()
        guard settings.mode == mode else { return } // O'lchov paytida rejim almashgan bo'lishi mumkin

        let found = currentCandidates()
        let cooldownMs = Double(settings.cooldownMinutes) * MINUTE_MS
        trigger.quiet(untilMs: MetricsCollector.monotonicMs() + cooldownMs)

        if found.isEmpty {
            let top = tracker.groups.prefix(3)
                .map { "\($0.name) (\(fmtBytes($0.anon)))" }
                .joined(separator: ", ")
            let body = top.isEmpty
                ? "Yopsa bo'ladigan bo'sh turgan ilova topilmadi."
                : "Yopsa bo'ladigan bo'sh turgan ilova topilmadi. Eng ko'p joy olganlari: \(top)"
            notify(
                title: "RAM \(Int(m.memPct.rounded()))% to'ldi",
                body: body,
                critical: false,
                actions: [
                    ("OPEN_MENU", "Ro'yxatni ochish", false, { [weak self] in self?.openMenu() }),
                ]
            )
            return
        }

        // Ovoz holatini aniq bilmasak, qo'ng'iroq yoki musiqani uzib qo'ymaslik uchun taklif rejimiga tushamiz.
        if mode == .auto && tracker.audioKnown, let first = found.first {
            startCountdown(for: first, snapshot: m)
        } else {
            suggest(found: found, snapshot: m, cooldownMs: cooldownMs)
        }
    }

    private func suggest(found: [AppGroup], snapshot m: MetricsSnapshot, cooldownMs: Double) {
        let target = Double(settings.ramThreshold - 10)
        let needPct = max(0.0, m.memPct - target) / 100.0
        let needBytes = UInt64(Double(m.mem.total) * needPct)
        let picked = Array(pickToFree(found, bytes: needBytes).prefix(5))
        let listText = picked.map { "\($0.name) (\(fmtBytes($0.anon)))" }.joined(separator: ", ")
        let totalFree = picked.reduce(UInt64(0)) { $0 + $1.anon }

        notify(
            title: "RAM \(Int(m.memPct.rounded()))% to'ldi",
            body: "Ishlatilmayapti: \(listText)",
            critical: false,
            actions: [
                ("SUGGEST_CLOSE", "Yopish (≈\(fmtBytes(totalFree)))", true, { [weak self] in
                    guard let self else { return }
                    self.clearBannerAndNote()
                    Task { await self.close(picked) }
                }),
                ("OPEN_MENU", "Ro'yxatni ochish", false, { [weak self] in
                    self?.openMenu()
                }),
                ("SUGGEST_LATER", "Keyinroq", false, { [weak self] in
                    guard let self else { return }
                    self.clearBannerAndNote()
                    self.trigger.quiet(untilMs: MetricsCollector.monotonicMs() + 3.0 * cooldownMs)
                }),
            ]
        )
    }

    private func startCountdown(for group: AppGroup, snapshot m: MetricsSnapshot) {
        cancelCountdown()
        let sec = max(5, settings.countdownSeconds)
        countdownRemaining = sec
        countdownTargetId = group.id

        let cancelAction: () -> Void = { [weak self] in
            guard let self, self.countdownTimer != nil else { return }
            self.cancelCountdown()
            self.tracker.snooze(group, durationMs: 60.0 * MINUTE_MS)
        }
        let protectAction: () -> Void = { [weak self] in
            guard let self else { return }
            self.cancelCountdown()
            self.setProtected(group, on: true)
        }

        let body = "RAM \(Int(m.memPct.rounded()))% to'ldi. Bu ilova \(fmtBytes(group.anon)) olgan, \(fmtIdle(group.idleMs))."
        notify(
            title: "\(group.name) \(sec) soniyadan keyin yopiladi",
            body: body,
            critical: true,
            actions: [
                ("COUNTDOWN_CANCEL", "Bekor qilish", true, cancelAction),
                ("COUNTDOWN_PROTECT", "Hech qachon yopma", false, protectAction),
            ],
            onDismiss: cancelAction
        )

        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.countdownRemaining -= 1
                if self.countdownRemaining > 0 {
                    self.banner?.title = "\(group.name) \(self.countdownRemaining) soniyadan keyin yopiladi"
                } else {
                    let targetId = self.countdownTargetId
                    self.cancelCountdown()
                    if let id = targetId {
                        await self.autoClose(id: id)
                    }
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        countdownTimer = t
    }

    public func cancelCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        countdownTargetId = nil
        countdownRemaining = 0
        clearBannerAndNote()
    }

    private func autoClose(id: String) async {
        // Kutish davomida holat o'zgargan bo'lishi mumkin (masalan foydalanuvchi ilovani ochgan): qayta tekshiramiz.
        await tracker.sample()
        clearBannerAndNote()
        guard let snap = lastSnapshot,
              tracker.audioKnown,
              isHigh(snap),
              let target = currentCandidates().first(where: { $0.id == id }) else {
            trigger.quiet(untilMs: MetricsCollector.monotonicMs() + MINUTE_MS)
            return
        }
        await close([target])
        // Yetmasa, bir daqiqadan keyin navbatdagi ilovaga o'tadi.
        trigger.quiet(untilMs: MetricsCollector.monotonicMs() + MINUTE_MS)
    }

    public func setProtected(_ group: AppGroup, on: Bool) {
        settings.setProtected(ids: [group.id], on: on)
        tracker.refreshProtectionFlags()
    }

    /// Oddiy "Quit" (`Cmd+Q`) so'rovi; `forceTerminate` / `SIGKILL` hech qachon ishlatilmaydi.
    public func close(_ list: [AppGroup]) async {
        guard !list.isEmpty else { return }
        clearBannerAndNote()
        let before = metrics.sample().mem.used
        let quitBackground = settings.quitTrayApps

        var targets: [CloseTarget] = []
        targets.reserveCapacity(list.count)
        for g in list {
            for app in g.apps where !app.isTerminated {
                app.terminate()
            }
            targets.append(CloseTarget(pids: g.pids, starts: g.starts))
        }

        let results = await withTaskGroup(of: (Int, CloseOutcome).self) { taskGroup in
            for (idx, target) in targets.enumerated() {
                taskGroup.addTask {
                    let res = await waitForClose(target: target, quitTrayApps: quitBackground)
                    return (idx, res)
                }
            }
            var map: [Int: CloseOutcome] = [:]
            for await (idx, outcome) in taskGroup {
                map[idx] = outcome
            }
            return list.indices.map { map[$0] ?? .waiting }
        }

        let closed = zip(list, results).filter { $0.1 == .closed }.map(\.0)
        let waiting = zip(list, results).filter { $0.1 == .waiting }.map(\.0)
        let background = zip(list, results).filter { $0.1 == .background }.map(\.0)

        var parts: [String] = []
        if !closed.isEmpty {
            let after = metrics.sample().mem.used
            let names = closed.map(\.name).joined(separator: ", ")
            parts.append("Yopildi: \(names). RAM: \(fmtBytes(before)) → \(fmtBytes(after)).")
        }
        if !waiting.isEmpty {
            for g in waiting {
                tracker.snooze(g, durationMs: 60.0 * MINUTE_MS)
            }
            let names = waiting.map(\.name).joined(separator: ", ")
            parts.append("\(names) yopilmadi, ehtimol saqlanmagan ish bor. Oynasini tekshiring.")
        }
        if !background.isEmpty {
            let names = background.map(\.name).joined(separator: ", ")
            parts.append("\(names) oynasi yopildi, lekin fonda ishlayapti.")
        }

        notify(
            title: !closed.isEmpty ? "RAM bo'shatildi" : "Ilova yopilmadi",
            body: parts.joined(separator: " "),
            critical: false,
            actions: []
        )
        await tracker.sample()
    }

    private func checkDisk(_ m: MetricsSnapshot) {
        guard let disk = m.disk else { return }
        let limit = Double(settings.diskWarn)
        if disk.pct < limit - 1.0 {
            diskWarned = false
        } else if disk.pct >= limit && !diskWarned {
            diskWarned = true
            notify(
                title: "Disk \(Int(disk.pct.rounded()))% to'ldi",
                body: "Bo'sh joy: \(fmtBytes(disk.free))",
                critical: false,
                actions: []
            )
        }
    }

    // ---- Bildirishnomalar (UNUserNotificationCenter + menyu ichidagi jonli banner) ----

    private var canUseSystemNotifications: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    private func setupNotificationsIfBundled() {
        guard canUseSystemNotifications else { return }
        let center = UNUserNotificationCenter.current()
        let bridge = NotificationBridge { [weak self] actionId in
            Task { @MainActor [weak self] in
                self?.handleNotificationResponse(actionId: actionId)
            }
        }
        self.notificationBridge = bridge
        center.delegate = bridge

        let suggestCategory = UNNotificationCategory(
            identifier: "PULS_SUGGEST",
            actions: [
                UNNotificationAction(identifier: "SUGGEST_CLOSE", title: "Yopish", options: []),
                UNNotificationAction(identifier: "OPEN_MENU", title: "Ro'yxatni ochish", options: [.foreground]),
                UNNotificationAction(identifier: "SUGGEST_LATER", title: "Keyinroq", options: []),
            ],
            intentIdentifiers: [],
            options: []
        )
        let countdownCategory = UNNotificationCategory(
            identifier: "PULS_COUNTDOWN",
            actions: [
                UNNotificationAction(identifier: "COUNTDOWN_CANCEL", title: "Bekor qilish", options: []),
                UNNotificationAction(identifier: "COUNTDOWN_PROTECT", title: "Hech qachon yopma", options: []),
            ],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
        let infoCategory = UNNotificationCategory(
            identifier: "PULS_INFO",
            actions: [
                UNNotificationAction(identifier: "OPEN_MENU", title: "Ro'yxatni ochish", options: [.foreground]),
            ],
            intentIdentifiers: [],
            options: []
        )
        center.setNotificationCategories([suggestCategory, countdownCategory, infoCategory])
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func handleNotificationResponse(actionId: String) {
        if actionId == UNNotificationDismissActionIdentifier {
            pendingDismiss?()
            return
        }
        if actionId == UNNotificationDefaultActionIdentifier {
            openMenu()
            return
        }
        pendingActions[actionId]?()
    }

    public func dismissBanner() {
        let onDismiss = pendingDismiss
        clearBannerAndNote()
        onDismiss?()
    }

    private func clearBannerAndNote() {
        banner = nil
        pendingActions.removeAll()
        pendingDismiss = nil
        if canUseSystemNotifications {
            let center = UNUserNotificationCenter.current()
            center.removeDeliveredNotifications(withIdentifiers: ["puls-active"])
            center.removePendingNotificationRequests(withIdentifiers: ["puls-active"])
        }
    }

    private func notify(
        title: String,
        body: String,
        critical: Bool,
        actions: [(id: String, label: String, prominent: Bool, fn: () -> Void)],
        onDismiss: (() -> Void)? = nil
    ) {
        clearBannerAndNote()
        for item in actions {
            pendingActions[item.id] = item.fn
        }
        pendingDismiss = onDismiss

        if !actions.isEmpty || critical {
            banner = GuardBanner(
                title: title,
                message: body,
                isCritical: critical,
                actions: actions.map { item in
                    BannerAction(title: item.label, isProminent: item.prominent, handler: item.fn)
                }
            )
        }

        guard canUseSystemNotifications else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = critical ? .default : nil
        content.interruptionLevel = critical ? .timeSensitive : .active

        if critical {
            content.categoryIdentifier = "PULS_COUNTDOWN"
        } else if actions.contains(where: { $0.id == "SUGGEST_CLOSE" }) {
            content.categoryIdentifier = "PULS_SUGGEST"
        } else if actions.contains(where: { $0.id == "OPEN_MENU" }) {
            content.categoryIdentifier = "PULS_INFO"
        }

        let req = UNNotificationRequest(identifier: "puls-active", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req) { _ in }
    }

    public func notifyInfo(title: String, body: String) {
        guard canUseSystemNotifications else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let req = UNNotificationRequest(identifier: "puls-port-info", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req) { _ in }
    }
}

private struct CloseTarget: Sendable {
    let pids: [Int32]
    let starts: [Int32: UInt64]
}

private enum CloseOutcome: Sendable {
    case closed
    case waiting
    case background
}

private func isSameProcess(starts: [Int32: UInt64], pid: Int32) -> Bool {
    guard let expected = starts[pid], expected > 0 else { return false }
    return puls_proc_start_sec(pid) == expected
}

private func waitForClose(target: CloseTarget, quitTrayApps: Bool) async -> CloseOutcome {
    var sentSigterm = false
    for i in 0..<CLOSE_CHECKS {
        try? await Task.sleep(nanoseconds: CLOSE_CHECK_SEC * 1_000_000_000)

        let alive = target.pids.filter { isSameProcess(starts: target.starts, pid: $0) }
        if alive.isEmpty {
            return .closed
        }

        let windowed = pidsWithAnyWindow()
        if alive.contains(where: { windowed.contains($0) }) {
            continue // Saqlash oynasi (Save dialog) ochiq turgan bo'lishi mumkin
        }
        if sentSigterm {
            continue
        }
        if !quitTrayApps {
            return .background
        }
        // Hamma oynasi yopilgan, ammo jarayon fonda qoldi: SIGTERM bilan odatiy yakunlashni so'raymiz.
        if i >= 1 {
            for pid in alive {
                _ = Darwin.kill(pid, SIGTERM)
            }
            sentSigterm = true
        }
    }

    let windowed = pidsWithAnyWindow()
    let stillHasWindow = target.pids.contains {
        isSameProcess(starts: target.starts, pid: $0) && windowed.contains($0)
    }
    return stillHasWindow ? .waiting : .background
}

private final class NotificationBridge: NSObject, UNUserNotificationCenterDelegate {
    private let onAction: (String) -> Void

    init(onAction: @escaping (String) -> Void) {
        self.onAction = onAction
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        onAction(response.actionIdentifier)
        completionHandler()
    }
}
