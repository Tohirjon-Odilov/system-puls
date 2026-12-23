import AppKit
import Combine
import PulsCore
import SwiftUI

private let MAX_ROWS = 8

private func reasonText(_ reason: KeepReason?) -> String? {
    switch reason {
    case .protected: return "himoyalangan"
    case .visible: return "hozir ochiq turibdi"
    case .audio: return "ovoz yoki mikrofon ishlayapti"
    case .busy: return "fonda ishlayapti"
    default: return nil
    }
}

private func levelColor(_ level: AlertLevel) -> Color {
    switch level {
    case .normal: return .primary
    case .warn: return .orange
    case .crit: return .red
    }
}

struct SparklineView: View {
    let values: [Double]
    let limit: Int
    let level: AlertLevel

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let baseColor = level == .normal ? Color.primary : levelColor(level)

            // Pastki chiziq
            let baseline = Path(CGRect(x: 0, y: h - 1, width: w, height: 1))
            context.fill(baseline, with: .color(baseColor.opacity(0.2)))

            guard values.count >= 2, limit > 1 else { return }
            let step = w / CGFloat(limit - 1)
            let x0 = w - CGFloat(values.count - 1) * step
            func yPos(_ v: Double) -> CGFloat {
                let clamped = min(100.0, max(0.0, v))
                return h - 1.0 - (h - 2.0) * CGFloat(clamped / 100.0)
            }

            var area = Path()
            area.move(to: CGPoint(x: x0, y: h))
            for (i, v) in values.enumerated() {
                area.addLine(to: CGPoint(x: x0 + CGFloat(i) * step, y: yPos(v)))
            }
            area.addLine(to: CGPoint(x: w, y: h))
            area.closeSubpath()
            context.fill(area, with: .color(baseColor.opacity(0.18)))

            var stroke = Path()
            for (i, v) in values.enumerated() {
                let pt = CGPoint(x: x0 + CGFloat(i) * step, y: yPos(v))
                if i == 0 {
                    stroke.move(to: pt)
                } else {
                    stroke.addLine(to: pt)
                }
            }
            context.stroke(stroke, with: .color(baseColor), lineWidth: 1.5)
        }
        .frame(height: 26)
    }
}

struct PillBarView: View {
    let percent: Double
    let level: AlertLevel

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let clamped = min(100.0, max(0.0, percent))
            let fillColor = level == .normal ? Color.primary : levelColor(level)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(fillColor.opacity(0.18))
                if clamped > 0 {
                    Capsule()
                        .fill(fillColor)
                        .frame(width: max(h, w * CGFloat(clamped / 100.0)))
                }
            }
        }
        .frame(height: 6)
    }
}

struct StatTileView<MeterContent: View>: View {
    let title: String
    let value: String
    let level: AlertLevel
    @ViewBuilder let meter: () -> MeterContent

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(value)
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(levelColor(level))
                    .lineLimit(1)
            }
            meter()
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
    }
}

struct AppRowView: View {
    let group: AppGroup
    let keep: KeepReason?
    let isClosing: Bool
    let onActivate: () -> Void
    let onToggleProtect: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onActivate) {
                HStack(spacing: 8) {
                    Image(nsImage: group.icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 26, height: 26)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(group.name)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Text(fmtBytes(group.anon))
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(.primary)

            Button(action: onToggleProtect) {
                Image(systemName: group.isProtected ? "lock.fill" : "lock.open")
                    .font(.system(size: 11.5))
                    .foregroundStyle(group.isProtected ? .primary : .secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(group.isProtected
                  ? "\(group.name): himoyani olib tashlash"
                  : "\(group.name): yopishdan himoyalash")

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle((!group.isProtected && !isClosing) ? .secondary : .quaternary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(group.isProtected || isClosing)
            .help("\(group.name) ilovasini yopish")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.001))
        )
    }

    private var subtitle: String {
        if isClosing {
            return "yopilmoqda…"
        }
        let swapSuffix = group.swap > 50 * MIB ? ", swapda \(fmtBytes(group.swap))" : ""
        let base = reasonText(keep) ?? fmtIdle(group.idleMs)
        return base + swapSuffix
    }
}

struct PortRowView: View {
    let item: PortItem
    let isStopping: Bool
    let onStop: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(":\(item.port)")
                .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                .frame(minWidth: 50)
                .padding(.vertical, 3)
                .padding(.horizontal, 5)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                )

            VStack(alignment: .leading, spacing: 1) {
                Text(item.project.isEmpty ? item.name : "\(item.name) · \(item.project)")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)

            Button(action: onStop) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle((item.canStop && !isStopping) ? .secondary : .quaternary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!item.canStop || isStopping)
            .help("Port :\(item.port) (\(item.name)) ni to'xtatish")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.001))
        )
    }

    private var subtitle: String {
        if isStopping {
            return "to'xtatilmoqda…"
        }
        switch item.kind {
        case .docker:
            let arrow = (item.targetPort > 0 && item.targetPort != item.port) ? " → \(item.targetPort)" : ""
            return "Docker · \(item.image)\(arrow) · \(item.host)"
        case .process:
            let mem = item.ram >= MIB ? " · \(fmtBytes(item.ram))" : ""
            let prot = item.isProtected ? " · himoyalangan" : ""
            return "\(item.host) · PID \(item.pid)\(mem)\(prot)"
        case .system:
            return "\(item.host) · tizim xizmati"
        }
    }
}

private enum MenuTab: String, Identifiable {
    case apps
    case ports
    var id: String { rawValue }
}

public final class PopoverSession: ObservableObject {
    @Published public var openGeneration: Int = 0
    public init() {}
}

public struct MenuPopoverView: View {
    @ObservedObject var settings: PulsSettings
    @ObservedObject var metrics: MetricsCollector
    @ObservedObject var tracker: AppTracker
    @ObservedObject var portTracker: PortTracker
    @ObservedObject var ramGuard: Guard
    @ObservedObject var session: PopoverSession

    let onOpenPreferences: () -> Void
    let onClosePopover: () -> Void

    @State private var selectedTab: MenuTab = .apps
    @State private var frozenIds: [String] = []
    @State private var closingIds: Set<String> = []
    @State private var portQuery: String = ""
    @State private var showAllPorts: Bool = false
    @State private var stoppingPorts: Set<Int> = []

    public init(
        settings: PulsSettings,
        metrics: MetricsCollector,
        tracker: AppTracker,
        portTracker: PortTracker,
        ramGuard: Guard,
        session: PopoverSession,
        onOpenPreferences: @escaping () -> Void,
        onClosePopover: @escaping () -> Void
    ) {
        self.settings = settings
        self.metrics = metrics
        self.tracker = tracker
        self.portTracker = portTracker
        self.ramGuard = ramGuard
        self.session = session
        self.onOpenPreferences = onOpenPreferences
        self.onClosePopover = onClosePopover
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let banner = ramGuard.banner {
                bannerView(banner)
            }

            statsGrid

            Divider()

            tabPicker

            if selectedTab == .apps {
                appsSection
                Divider()
                modeSection
            } else {
                portsSection
            }

            Divider()

            footerSection
        }
        .padding(12)
        .frame(width: 356)
        .onAppear {
            syncFrozenOrder(reset: true)
        }
        .onChange(of: session.openGeneration) { _, _ in
            closingIds.removeAll()
            stoppingPorts.removeAll()
            syncFrozenOrder(reset: true)
        }
        .onChange(of: tracker.groups.map(\.id)) { _, _ in
            syncFrozenOrder(reset: false)
        }
    }

    @ViewBuilder
    private func bannerView(_ banner: GuardBanner) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: banner.isCritical ? "exclamationmark.triangle.fill" : "memorychip")
                    .foregroundStyle(banner.isCritical ? .red : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(banner.title)
                        .font(.system(size: 12, weight: .semibold))
                    Text(banner.message)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            if !banner.actions.isEmpty {
                HStack(spacing: 6) {
                    ForEach(banner.actions) { action in
                        if action.isProminent {
                            Button(action.title, action: action.handler)
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                        } else {
                            Button(action.title, action: action.handler)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill((banner.isCritical ? Color.red : Color.orange).opacity(0.12))
        )
    }

    private var statsGrid: some View {
        let m = metrics.current
        let cpuVal = m?.cpu ?? 0
        let tempStr: String = {
            if let t = m?.temp { return "  \(Int(t.rounded()))°C" }
            return ""
        }()
        let cpuLevel: AlertLevel = {
            let cLvl = AlertLevel.evaluate(cpuVal, warn: 80, crit: 95)
            let tLvl = AlertLevel.evaluate(m?.temp ?? 0, warn: 80, crit: 92)
            if cLvl == .crit || tLvl == .crit { return .crit }
            if cLvl == .warn || tLvl == .warn { return .warn }
            return .normal
        }()

        let ramPct = m?.memPct ?? 0
        let ramLimit = Double(settings.ramThreshold)
        let ramLevel = AlertLevel.evaluate(ramPct, warn: ramLimit - 10, crit: ramLimit)
        let ramText = m != nil ? fmtPair(m!.mem.used, m!.mem.total) : "…"

        let swapTotal = m?.mem.swapTotal ?? 0
        let swapUsed = m?.mem.swapUsed ?? 0
        let swapText = swapTotal > 0 ? fmtPair(swapUsed, swapTotal) : "yo'q"
        let swapPct = swapTotal > 0 ? (100.0 * Double(swapUsed) / Double(swapTotal)) : 0

        let disk = m?.disk
        let diskText = disk != nil ? fmtPair(disk!.used, disk!.size) : "…"
        let diskPct = disk?.pct ?? 0
        let diskWarn = Double(settings.diskWarn)
        let diskLevel = AlertLevel.evaluate(diskPct, warn: diskWarn - 5, crit: diskWarn)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                StatTileView(
                    title: "CPU",
                    value: "\(Int(cpuVal.rounded()))%\(tempStr)",
                    level: cpuLevel
                ) {
                    SparklineView(
                        values: metrics.cpuHistory,
                        limit: MetricsCollector.historyLimit,
                        level: cpuLevel
                    )
                }

                StatTileView(
                    title: "RAM",
                    value: ramText,
                    level: ramLevel
                ) {
                    SparklineView(
                        values: metrics.ramHistory,
                        limit: MetricsCollector.historyLimit,
                        level: ramLevel
                    )
                }
            }

            HStack(spacing: 8) {
                StatTileView(title: "Swap", value: swapText, level: .normal) {
                    PillBarView(percent: swapPct, level: .normal)
                }

                StatTileView(title: "Disk", value: diskText, level: diskLevel) {
                    PillBarView(percent: diskPct, level: diskLevel)
                }
            }

            Text("Tarmoq   ↑ \(fmtRate(m?.tx ?? 0))   ↓ \(fmtRate(m?.rx ?? 0))")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
        }
    }

    private var displayedGroups: [AppGroup] {
        let byId = Dictionary(uniqueKeysWithValues: tracker.groups.map { ($0.id, $0) })
        var rows: [AppGroup] = []
        for id in frozenIds {
            if let g = byId[id] {
                rows.append(g)
            }
            if rows.count >= MAX_ROWS {
                break
            }
        }
        return rows
    }

    private var appsSection: some View {
        let opts = ramGuard.options()
        let closable = ramGuard.currentCandidates()
        let freeableSum = closable.reduce(UInt64(0)) { $0 + $1.anon }

        return VStack(alignment: .leading, spacing: 4) {
            Text("Ochiq ilovalar")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            if !tracker.hasSampled && tracker.groups.isEmpty {
                Text("Hisoblanmoqda…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            } else if displayedGroups.isEmpty {
                Text("Ochiq ilovalar topilmadi")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 1) {
                    ForEach(displayedGroups) { group in
                        AppRowView(
                            group: group,
                            keep: keepReason(group, opts: opts),
                            isClosing: closingIds.contains(group.id),
                            onActivate: {
                                group.apps.first?.unhide()
                                _ = group.apps.first?.activate(options: [.activateAllWindows])
                                onClosePopover()
                            },
                            onToggleProtect: {
                                ramGuard.setProtected(group, on: !group.isProtected)
                            },
                            onClose: {
                                closingIds.insert(group.id)
                                Task {
                                    await ramGuard.close([group])
                                    closingIds.remove(group.id)
                                }
                            }
                        )
                    }
                }
            }

            Button {
                let targets = closable
                guard !targets.isEmpty else { return }
                for g in targets {
                    closingIds.insert(g.id)
                }
                Task {
                    await ramGuard.close(targets)
                    for g in targets {
                        closingIds.remove(g.id)
                    }
                }
            } label: {
                HStack {
                    Text(closable.isEmpty
                         ? "Hozir yopsa bo'ladigan ilova yo'q"
                         : "Ishlatilmayotgan \(closable.count) ta ilovani yopish (≈\(fmtBytes(freeableSum)))")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(closable.isEmpty ? .secondary : .primary)
            .disabled(closable.isEmpty)
        }
    }

    private var tabPicker: some View {
        let primaryCount = portTracker.ports.filter(\.isPrimary).count
        let portsTitle = primaryCount > 0 ? "Portlar (\(primaryCount))" : "Portlar"

        return Picker("", selection: $selectedTab) {
            Text("Ilovalar").tag(MenuTab.apps)
            Text(portsTitle).tag(MenuTab.ports)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var portsSection: some View {
        let all = portTracker.ports
        let primaryCount = all.filter(\.isPrimary).count
        let allLabel = all.count > primaryCount ? "Barchasi (\(all.count))" : "Barchasi"
        let filtered = filterPorts(all, query: portQuery, showAll: showAllPorts)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                TextField("Port yoki nom (3000, node)…", text: $portQuery)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))

                if !portQuery.isEmpty {
                    Button {
                        portQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                Toggle(allLabel, isOn: $showAllPorts)
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .font(.system(size: 11))
            }

            if !portTracker.hasSampled && all.isEmpty {
                Text("Hisoblanmoqda…")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
            } else if filtered.isEmpty {
                Text(!portQuery.trimmingCharacters(in: .whitespaces).isEmpty
                     ? "Mos port topilmadi"
                     : "Hozir ochiq dev/Docker portlar yo'q")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(filtered) { item in
                            PortRowView(
                                item: item,
                                isStopping: stoppingPorts.contains(item.port),
                                onStop: {
                                    stoppingPorts.insert(item.port)
                                    Task {
                                        await portTracker.stop(item)
                                        stoppingPorts.remove(item.port)
                                    }
                                }
                            )
                        }
                    }
                }
                .frame(maxHeight: 280)
            }
        }
    }

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("RAM to'lganda")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            Picker("", selection: $settings.mode) {
                ForEach(GuardMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text(settings.mode.hint)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }

    private var footerSection: some View {
        HStack {
            Button("Sozlamalar…") {
                onClosePopover()
                onOpenPreferences()
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))

            Spacer()

            Button("Chiqish") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
    }

    private func syncFrozenOrder(reset: Bool) {
        let currentIds = tracker.groups.map(\.id)
        if reset || frozenIds.isEmpty {
            frozenIds = Array(currentIds.prefix(MAX_ROWS))
            return
        }
        let alive = Set(currentIds)
        var kept = frozenIds.filter { alive.contains($0) }
        for id in currentIds where kept.count < MAX_ROWS {
            if !kept.contains(id) {
                kept.append(id)
            }
        }
        frozenIds = kept
    }
}
