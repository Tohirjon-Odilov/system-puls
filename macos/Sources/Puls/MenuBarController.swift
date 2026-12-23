import AppKit
import Combine
import PulsCore
import SwiftUI

@MainActor
public final class MenuBarController: NSObject {
    private let settings: PulsSettings
    private let metrics: MetricsCollector
    private let tracker: AppTracker
    private let onOpenPopover: () -> Void

    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private let session = PopoverSession()
    private var prefsWindow: NSWindow? = nil
    private var cancellables = Set<AnyCancellable>()

    public var isPopoverShown: Bool {
        popover.isShown
    }

    public init(
        settings: PulsSettings,
        metrics: MetricsCollector,
        tracker: AppTracker,
        portTracker: PortTracker,
        ramGuard: Guard,
        onOpenPopover: @escaping () -> Void
    ) {
        self.settings = settings
        self.metrics = metrics
        self.tracker = tracker
        self.onOpenPopover = onOpenPopover

        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        super.init()

        self.popover.behavior = .transient
        self.popover.animates = true

        let rootView = MenuPopoverView(
            settings: settings,
            metrics: metrics,
            tracker: tracker,
            portTracker: portTracker,
            ramGuard: ramGuard,
            session: session,
            onOpenPreferences: { [weak self] in self?.openPreferences() },
            onClosePopover: { [weak self] in self?.closePopover() }
        )
        self.popover.contentViewController = NSHostingController(rootView: rootView)

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        // Sozlamalardagi ko'rinish kalitlari o'zgarganda panel yozuvini darhol yangilaymiz.
        settings.objectWillChange
            .sink { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self, let snap = self.metrics.current else { return }
                    self.updateStatusBar(snap)
                }
            }
            .store(in: &cancellables)

        updatePlaceholder()
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        if popover.isShown {
            closePopover()
        } else {
            openPopover()
        }
    }

    public func openPopover() {
        guard let button = statusItem.button else { return }
        session.openGeneration += 1
        onOpenPopover()
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    public func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    public func openPreferences() {
        if prefsWindow == nil {
            let view = PreferencesView(settings: settings, tracker: tracker)
            let hosting = NSHostingController(rootView: view)
            let window = NSWindow(contentViewController: hosting)
            window.title = "Puls — Sozlamalar"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            self.prefsWindow = window
        }
        NSApp.activate()
        prefsWindow?.makeKeyAndOrderFront(nil)
    }

    private func updatePlaceholder() {
        guard let button = statusItem.button else { return }
        let img = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "Puls")
        img?.isTemplate = true
        button.image = img
        button.title = ""
    }

    public func updateStatusBar(_ m: MetricsSnapshot) {
        guard let button = statusItem.button else { return }

        let ramLimit = Double(settings.ramThreshold)
        let diskLimit = Double(settings.diskWarn)

        let cpuLevel = AlertLevel.evaluate(m.cpu, warn: 80, crit: 95)
        let tempLevel = AlertLevel.evaluate(m.temp ?? 0, warn: 80, crit: 92)
        let ramLevel = AlertLevel.evaluate(m.memPct, warn: ramLimit - 10, crit: ramLimit)
        let diskLevel = AlertLevel.evaluate(m.disk?.pct ?? 0, warn: diskLimit - 5, crit: diskLimit)

        var pieces: [(caption: String?, value: String, level: AlertLevel)] = []

        if settings.showNet {
            pieces.append((nil, "↑ \(fmtRate(m.tx))  ↓ \(fmtRate(m.rx))", .normal))
        }
        if settings.showCpu {
            pieces.append(("CPU", "\(Int(m.cpu.rounded()))%", cpuLevel))
        }
        if settings.showTemp {
            let tStr = m.temp != nil ? "\(Int(m.temp!.rounded()))°" : "–"
            pieces.append((nil, tStr, tempLevel))
        }
        if settings.showRam {
            pieces.append(("RAM", fmtPair(m.mem.used, m.mem.total), ramLevel))
        }
        if settings.showSwap {
            pieces.append(("Swap", fmtPair(m.mem.swapUsed, m.mem.swapTotal), .normal))
        }
        if settings.showDisk {
            let dStr = m.disk != nil ? fmtPair(m.disk!.used, m.disk!.size) : "…"
            pieces.append(("Disk", dStr, diskLevel))
        }

        if pieces.isEmpty {
            button.attributedTitle = NSAttributedString(string: "")
            updatePlaceholder()
            return
        }

        button.image = nil

        let captionFont = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .medium)
        let result = NSMutableAttributedString()

        for (index, piece) in pieces.enumerated() {
            if index > 0 {
                result.append(NSAttributedString(
                    string: "   ",
                    attributes: [.font: captionFont]
                ))
            }
            if let cap = piece.caption {
                result.append(NSAttributedString(
                    string: "\(cap) ",
                    attributes: [
                        .font: captionFont,
                        .foregroundColor: NSColor.secondaryLabelColor,
                    ]
                ))
            }
            let color: NSColor = {
                switch piece.level {
                case .normal: return NSColor.labelColor
                case .warn: return NSColor.systemOrange
                case .crit: return NSColor.systemRed
                }
            }()
            result.append(NSAttributedString(
                string: piece.value,
                attributes: [
                    .font: valueFont,
                    .foregroundColor: color,
                ]
            ))
        }

        button.attributedTitle = result
    }
}
