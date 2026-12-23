import AppKit
import Combine
import Foundation

private let DISK_REFRESH_MS: Double = 60_000.0

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var settings: PulsSettings!
    private var metrics: MetricsCollector!
    private var tracker: AppTracker!
    private var portTracker: PortTracker!
    private var ramGuard: Guard!
    private var menuBar: MenuBarController!

    private var timer: Timer? = nil
    private var lastSampleMs: Double = -.infinity
    private var lastPortSampleMs: Double = -.infinity
    private var lastDiskMs: Double = -.infinity
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        settings = PulsSettings()
        metrics = MetricsCollector()
        tracker = AppTracker(settings: settings)
        ramGuard = Guard(
            settings: settings,
            tracker: tracker,
            metrics: metrics,
            openMenu: { [weak self] in
                self?.menuBar?.openPopover()
            }
        )
        portTracker = PortTracker(
            tracker: tracker,
            notify: { [weak self] title, body in
                self?.ramGuard?.notifyInfo(title: title, body: body)
            }
        )
        menuBar = MenuBarController(
            settings: settings,
            metrics: metrics,
            tracker: tracker,
            portTracker: portTracker,
            ramGuard: ramGuard,
            onOpenPopover: { [weak self] in
                self?.sampleApps()
                self?.samplePorts()
            }
        )

        settings.$interval
            .dropFirst()
            .sink { [weak self] _ in
                self?.scheduleTimer()
            }
            .store(in: &cancellables)

        settings.$diskMount
            .dropFirst()
            .sink { [weak self] _ in
                self?.lastDiskMs = -.infinity
                self?.tick()
            }
            .store(in: &cancellables)

        scheduleTimer()
        tick()
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        ramGuard?.cancelCountdown()
    }

    private func scheduleTimer() {
        timer?.invalidate()
        let sec = TimeInterval(max(1, settings.interval))
        let t = Timer(timeInterval: sec, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        // Menyu ochiq turganda ham taymer to'xtab qolmasligi uchun `.common` rejimiga qo'shamiz.
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func tick() {
        let t = MetricsCollector.monotonicMs()
        if t - lastDiskMs >= DISK_REFRESH_MS {
            lastDiskMs = t
            metrics.refreshDisk(mount: settings.diskMount)
        }

        let snap = metrics.sample()
        menuBar.updateStatusBar(snap)
        ramGuard.update(snap)

        // Jarayonlar daraxtini sanash qimmatroq: faqat menyu ochiqligida yoki RAM to'layotganda tezlashadi.
        let near = snap.memPct >= Double(settings.ramThreshold - 10)
        let period: Double = menuBar.isPopoverShown ? 4_000.0 : (near ? 10_000.0 : 60_000.0)
        if t - lastSampleMs >= period {
            sampleApps()
        }

        // Portlar faqat menyu ochiq turganda yangilanadi: fonda 0% ortiqcha yuklama.
        if menuBar.isPopoverShown && (t - lastPortSampleMs >= 4_000.0) {
            samplePorts()
        }
    }

    private func sampleApps() {
        lastSampleMs = MetricsCollector.monotonicMs()
        Task { @MainActor [weak self] in
            await self?.tracker.sample()
        }
    }

    private func samplePorts() {
        lastPortSampleMs = MetricsCollector.monotonicMs()
        Task { @MainActor [weak self] in
            await self?.portTracker.sample()
        }
    }
}

@main
@MainActor
enum PulsMain {
    private static var retainedDelegate: AppDelegate?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        retainedDelegate = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
