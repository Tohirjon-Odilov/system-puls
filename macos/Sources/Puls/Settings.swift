import AppKit
import Combine
import Foundation
import ServiceManagement

public enum GuardMode: String, CaseIterable, Identifiable {
    case off
    case suggest
    case auto

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .off: return "O'chiq"
        case .suggest: return "Taklif"
        case .auto: return "Avtomatik"
        }
    }

    public var prefsLabel: String {
        switch self {
        case .off: return "Hech narsa"
        case .suggest: return "Yopishni taklif qilsin"
        case .auto: return "Ogohlantirib, o'zi yopsin"
        }
    }

    public var hint: String {
        switch self {
        case .off: return "RAM to'lsa ham hech narsa qilinmaydi"
        case .suggest: return "RAM to'lsa, nimani yopish mumkinligini so'raydi"
        case .auto: return "RAM to'lsa, ogohlantirib o'zi yopadi"
        }
    }
}

@MainActor
public final class PulsSettings: ObservableObject {
    public static let defaultProtectedApps: [String] = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "com.mitchellh.ghostty",
        "com.github.wez.wezterm",
        "dev.warp.Warp-Stable",
        "co.zeit.hyper",
        "com.anthropic.claudefordesktop",
        "uz.yt.eimzo",
        "uz.e-imzo.app",
        "uz.puls.macos",
    ]

    private let defaults: UserDefaults

    @Published public var mode: GuardMode {
        didSet { defaults.set(mode.rawValue, forKey: "mode") }
    }
    @Published public var ramThreshold: Int {
        didSet { defaults.set(clamp(ramThreshold, 50, 98), forKey: "ram-threshold") }
    }
    @Published public var idleMinutes: Int {
        didSet { defaults.set(clamp(idleMinutes, 1, 1440), forKey: "idle-minutes") }
    }
    @Published public var minAppMB: Int {
        didSet { defaults.set(clamp(minAppMB, 20, 8192), forKey: "min-app-mb") }
    }
    @Published public var cpuLimit: Int {
        didSet { defaults.set(clamp(cpuLimit, 1, 100), forKey: "cpu-limit") }
    }
    @Published public var cooldownMinutes: Int {
        didSet { defaults.set(clamp(cooldownMinutes, 1, 240), forKey: "cooldown-minutes") }
    }
    @Published public var countdownSeconds: Int {
        didSet { defaults.set(clamp(countdownSeconds, 5, 300), forKey: "countdown-seconds") }
    }
    @Published public var quitTrayApps: Bool {
        didSet { defaults.set(quitTrayApps, forKey: "quit-tray-apps") }
    }
    @Published public var protectedApps: [String] {
        didSet { defaults.set(protectedApps, forKey: "protected-apps") }
    }
    @Published public var diskWarn: Int {
        didSet { defaults.set(clamp(diskWarn, 50, 100), forKey: "disk-warn") }
    }
    @Published public var diskMount: String {
        didSet {
            let trimmed = diskMount.trimmingCharacters(in: .whitespacesAndNewlines)
            defaults.set(trimmed.isEmpty ? "/" : trimmed, forKey: "disk-mount")
        }
    }
    @Published public var interval: Int {
        didSet { defaults.set(clamp(interval, 1, 10), forKey: "interval") }
    }

    @Published public var showNet: Bool {
        didSet { defaults.set(showNet, forKey: "show-net") }
    }
    @Published public var showCpu: Bool {
        didSet { defaults.set(showCpu, forKey: "show-cpu") }
    }
    @Published public var showTemp: Bool {
        didSet { defaults.set(showTemp, forKey: "show-temp") }
    }
    @Published public var showRam: Bool {
        didSet { defaults.set(showRam, forKey: "show-ram") }
    }
    @Published public var showSwap: Bool {
        didSet { defaults.set(showSwap, forKey: "show-swap") }
    }
    @Published public var showDisk: Bool {
        didSet { defaults.set(showDisk, forKey: "show-disk") }
    }

    /// E-IMZO kabi Java paketlar har xil bundle ID bilan chiqishi mumkin; birinchi marta ko'ringanda himoyalanadi.
    private var autoSeededIds: Set<String>

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            "mode": GuardMode.suggest.rawValue,
            "ram-threshold": 85,
            "idle-minutes": 30,
            "min-app-mb": 200,
            "cpu-limit": 5,
            "cooldown-minutes": 10,
            "countdown-seconds": 30,
            "quit-tray-apps": true,
            "protected-apps": Self.defaultProtectedApps,
            "disk-warn": 90,
            "disk-mount": "/",
            "interval": 2,
            "show-net": true,
            "show-cpu": true,
            "show-temp": false,
            "show-ram": true,
            "show-swap": false,
            "show-disk": true,
            "auto-seeded-ids": [String](),
        ])

        self.mode = GuardMode(rawValue: defaults.string(forKey: "mode") ?? "") ?? .suggest
        self.ramThreshold = defaults.integer(forKey: "ram-threshold")
        self.idleMinutes = defaults.integer(forKey: "idle-minutes")
        self.minAppMB = defaults.integer(forKey: "min-app-mb")
        self.cpuLimit = defaults.integer(forKey: "cpu-limit")
        self.cooldownMinutes = defaults.integer(forKey: "cooldown-minutes")
        self.countdownSeconds = defaults.integer(forKey: "countdown-seconds")
        self.quitTrayApps = defaults.bool(forKey: "quit-tray-apps")
        self.protectedApps = defaults.stringArray(forKey: "protected-apps") ?? Self.defaultProtectedApps
        self.diskWarn = defaults.integer(forKey: "disk-warn")
        self.diskMount = defaults.string(forKey: "disk-mount") ?? "/"
        self.interval = max(1, defaults.integer(forKey: "interval"))
        self.showNet = defaults.bool(forKey: "show-net")
        self.showCpu = defaults.bool(forKey: "show-cpu")
        self.showTemp = defaults.bool(forKey: "show-temp")
        self.showRam = defaults.bool(forKey: "show-ram")
        self.showSwap = defaults.bool(forKey: "show-swap")
        self.showDisk = defaults.bool(forKey: "show-disk")
        self.autoSeededIds = Set(defaults.stringArray(forKey: "auto-seeded-ids") ?? [])
    }

    public func isProtected(id: String, name: String) -> Bool {
        let lower = name.lowercased()
        if (lower.contains("e-imzo") || lower == "claude") && !autoSeededIds.contains(id) {
            autoSeededIds.insert(id)
            defaults.set(Array(autoSeededIds), forKey: "auto-seeded-ids")
            if !protectedApps.contains(id) {
                protectedApps.append(id)
            }
        }
        return protectedApps.contains(id)
    }

    public func setProtected(ids: [String], on: Bool) {
        var set = Set(protectedApps)
        for id in ids {
            if on {
                set.insert(id)
            } else {
                set.remove(id)
            }
        }
        protectedApps = Array(set).sorted()
    }

    // ---- Tizim yonganda birga ishga tushish (Launch at Login) ----

    public var launchAtLoginAvailable: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    public var launchAtLogin: Bool {
        get {
            guard launchAtLoginAvailable else { return false }
            return SMAppService.mainApp.status == .enabled
        }
        set {
            guard launchAtLoginAvailable else { return }
            objectWillChange.send()
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                NSLog("Puls: Launch at Login xatosi: \(error.localizedDescription)")
            }
        }
    }
}

private func clamp(_ value: Int, _ lower: Int, _ upper: Int) -> Int {
    min(upper, max(lower, value))
}
