import AppKit
import SwiftUI
import UniformTypeIdentifiers

public struct PreferencesView: View {
    @ObservedObject var settings: PulsSettings
    @ObservedObject var tracker: AppTracker

    @State private var mountDraft: String = ""

    public init(settings: PulsSettings, tracker: AppTracker) {
        self.settings = settings
        self.tracker = tracker
    }

    public var body: some View {
        TabView {
            guardTab
                .tabItem {
                    Label("Himoyachi", systemImage: "shield.lefthalf.filled")
                }

            panelTab
                .tabItem {
                    Label("Panel", systemImage: "menubar.rectangle")
                }
        }
        .frame(width: 520, height: 540)
        .onAppear {
            mountDraft = settings.diskMount
        }
    }

    private var guardTab: some View {
        Form {
            Section("RAM to'lganda") {
                Picker("Nima qilinsin", selection: $settings.mode) {
                    ForEach(GuardMode.allCases) { m in
                        Text(m.prefsLabel).tag(m)
                    }
                }

                Stepper(value: $settings.ramThreshold, in: 50...98, step: 1) {
                    HStack {
                        Text("RAM to'ldi deb hisoblansin (%)")
                        Spacer()
                        Text("\(settings.ramThreshold)%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                Stepper(value: $settings.countdownSeconds, in: 5...300, step: 5) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Avtomatik yopishdan oldin kutish (soniya)")
                            Text("Shu vaqt ichida bekor qilish mumkin")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(settings.countdownSeconds) s")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                Stepper(value: $settings.cooldownMinutes, in: 1...240, step: 1) {
                    HStack {
                        Text("Takliflar orasidagi tanaffus (daqiqa)")
                        Spacer()
                        Text("\(settings.cooldownMinutes) daq")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Qaysi ilova ishlatilmayotgan hisoblanadi") {
                Stepper(value: $settings.idleMinutes, in: 1...1440, step: 5) {
                    HStack {
                        Text("Necha daqiqadan beri ochilmagan")
                        Spacer()
                        Text("\(settings.idleMinutes) daq")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                Stepper(value: $settings.cpuLimit, in: 1...100, step: 1) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("CPU sarfi shundan kam (%)")
                            Text("Bitta yadroga nisbatan. Ko'proq sarflasa, band hisoblanadi")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text("\(settings.cpuLimit)%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                Stepper(value: $settings.minAppMB, in: 20...8192, step: 50) {
                    HStack {
                        Text("Kamida shuncha RAM olgan (MB)")
                        Spacer()
                        Text("\(settings.minAppMB) MB")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                Toggle(isOn: $settings.quitTrayApps) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Fonda qolganini ham to'xtatish")
                        Text("Oynasi yopilgach menyu satrida yoki fonda qoladigan ilovalar uchun, masalan Telegram")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section {
                let items = resolvedProtectedApps()
                if items.isEmpty {
                    Text("Himoyalangan ilovalar yo'q")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(items, id: \.id) { item in
                        HStack(spacing: 10) {
                            Image(nsImage: item.icon)
                                .resizable()
                                .frame(width: 24, height: 24)
                            Text(item.name)
                            Spacer()
                            Button {
                                settings.setProtected(ids: [item.id], on: false)
                                tracker.refreshProtectionFlags()
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("Himoyadan chiqarish")
                        }
                    }
                }

                HStack {
                    Button("Ilova qo'shish…") {
                        pickProtectedApp()
                    }
                    Spacer()
                }
            } header: {
                Text("Hech qachon yopilmaydigan ilovalar")
            } footer: {
                Text("Ilova qo'shish uchun menyudagi qulf belgisini yoki \"Ilova qo'shish…\" tugmasini bosing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var panelTab: some View {
        Form {
            Section("Panelda ko'rsatish") {
                Toggle("Tarmoq tezligi", isOn: $settings.showNet)
                Toggle("CPU", isOn: $settings.showCpu)
                Toggle("CPU harorati", isOn: $settings.showTemp)
                Toggle("RAM", isOn: $settings.showRam)
                Toggle("Swap", isOn: $settings.showSwap)
                Toggle("Disk", isOn: $settings.showDisk)
            }

            Section("Boshqa") {
                if settings.launchAtLoginAvailable {
                    Toggle("Tizim yonganda avtomatik ishga tushirish", isOn: Binding(
                        get: { settings.launchAtLogin },
                        set: { settings.launchAtLogin = $0 }
                    ))
                }

                Stepper(value: $settings.interval, in: 1...10, step: 1) {
                    HStack {
                        Text("Yangilanish oralig'i (soniya)")
                        Spacer()
                        Text("\(settings.interval) s")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                Stepper(value: $settings.diskWarn, in: 50...100, step: 1) {
                    HStack {
                        Text("Disk to'lganda ogohlantirish (%)")
                        Spacer()
                        Text("\(settings.diskWarn)%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }

                HStack {
                    Text("Kuzatiladigan disk (papka yo'li)")
                    Spacer()
                    TextField("/", text: $mountDraft)
                        .frame(width: 160)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            applyMount()
                        }
                    Button("Saqlash") {
                        applyMount()
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func applyMount() {
        let cleaned = mountDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalPath = cleaned.isEmpty ? "/" : cleaned
        mountDraft = finalPath
        settings.diskMount = finalPath
    }

    private struct ResolvedApp {
        let id: String
        let name: String
        let icon: NSImage
    }

    private func resolvedProtectedApps() -> [ResolvedApp] {
        var out: [ResolvedApp] = []
        for id in settings.protectedApps {
            if id == "uz.puls.macos" { continue }
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                let name = FileManager.default.displayName(atPath: url.path)
                    .replacingOccurrences(of: ".app", with: "")
                let icon = NSWorkspace.shared.icon(forFile: url.path)
                out.append(ResolvedApp(id: id, name: name, icon: icon))
            } else if id.hasPrefix("/"), FileManager.default.fileExists(atPath: id) {
                let name = FileManager.default.displayName(atPath: id)
                let icon = NSWorkspace.shared.icon(forFile: id)
                out.append(ResolvedApp(id: id, name: name, icon: icon))
            }
            // O'rnatilmagan standart terminal ID'lar ro'yxatni chalg'itmasin.
        }
        return out
    }

    private func pickProtectedApp() {
        let panel = NSOpenPanel()
        panel.title = "Himoyalanadigan ilovani tanlang"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.applicationBundle]
        if panel.runModal() == .OK {
            var ids: [String] = []
            for url in panel.urls {
                if let bundle = Bundle(url: url), let bid = bundle.bundleIdentifier {
                    ids.append(bid)
                } else {
                    ids.append(url.path)
                }
            }
            settings.setProtected(ids: ids, on: true)
            tracker.refreshProtectionFlags()
        }
    }
}
