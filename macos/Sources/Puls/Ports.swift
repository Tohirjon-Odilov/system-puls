import Combine
import CPulsDarwin
import Darwin
import Foundation
import PulsCore

private let DOCKER_FORMAT = "{{.ID}}\t{{.Names}}\t{{.Image}}\t{{.Ports}}"

private let INTERNAL_MAC_DAEMONS: Set<String> = [
    "WindowServer", "ControlCenter", "Finder", "Dock", "SystemUIServer",
    "loginwindow", "launchd", "rapportd", "AirPlayXPCHelper", "sharingd",
    "com.docker.backend", "vpnkit", "OrbStack", "OrbStack Helper",
    "limactl", "qemu-system-aarch64", "qemu-system-x86_64", "Puls",
]

private struct RawSocketEntry: Sendable {
    let port: Int
    let pid: Int32
    let ppid: Int32
    let startSec: UInt64
    let physBytes: UInt64
    let host: String
    let comm: String
    let cwd: String
}

private struct RawPortsSnapshot: Sendable {
    let entries: [RawSocketEntry]
    let dockerText: String
}

private func locateDockerBinary() -> String? {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    var candidates: [String] = []
    if let envPath = ProcessInfo.processInfo.environment["PATH"] {
        for dir in envPath.split(separator: ":") {
            candidates.append("\(dir)/docker")
        }
    }
    candidates.append(contentsOf: [
        "/opt/homebrew/bin/docker",
        "/usr/local/bin/docker",
        "\(home)/.orbstack/bin/docker",
        "\(home)/.rd/bin/docker",
        "/Applications/Docker.app/Contents/Resources/bin/docker",
    ])
    for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
        return path
    }
    return nil
}

private func runCommand(executable: String, arguments: [String], timeoutSec: Double) -> String {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: executable)
    proc.arguments = arguments
    let outPipe = Pipe()
    proc.standardOutput = outPipe
    proc.standardError = FileHandle.nullDevice

    do {
        try proc.run()
    } catch {
        return ""
    }

    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSec) {
        if proc.isRunning {
            proc.terminate()
        }
    }

    let data = outPipe.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    guard proc.terminationStatus == 0 else { return "" }
    return String(data: data, encoding: .utf8) ?? ""
}

private func collectRawPorts(dockerPath: String?) -> RawPortsSnapshot {
    var rawPtr: UnsafeMutablePointer<PulsRawSocket>? = nil
    let count = puls_read_listening_sockets(&rawPtr)
    var entries: [RawSocketEntry] = []
    if count > 0, let ptr = rawPtr {
        entries.reserveCapacity(Int(count))
        for i in 0..<Int(count) {
            var item = ptr[i]
            let host = String(cString: puls_socket_host(&item))
            let comm = String(cString: puls_socket_comm(&item))
            let cwd = String(cString: puls_socket_cwd(&item))
            entries.append(RawSocketEntry(
                port: Int(item.port),
                pid: item.pid,
                ppid: item.ppid,
                startSec: item.start_sec,
                physBytes: item.phys_bytes,
                host: host,
                comm: comm,
                cwd: cwd
            ))
        }
    }
    if let ptr = rawPtr {
        puls_free_sockets(ptr)
    }

    let dockerText: String
    if let docker = dockerPath {
        dockerText = runCommand(
            executable: docker,
            arguments: ["ps", "--format", DOCKER_FORMAT],
            timeoutSec: 2.0
        )
    } else {
        dockerText = ""
    }

    return RawPortsSnapshot(entries: entries, dockerText: dockerText)
}

@MainActor
public final class PortTracker: ObservableObject {
    @Published public private(set) var ports: [PortItem] = []
    @Published public private(set) var hasSampled: Bool = false

    private let tracker: AppTracker
    private let notify: (String, String) -> Void
    private let homeDir: String
    private let dockerPath: String?
    private var inflight: Task<[PortItem], Never>? = nil

    public init(tracker: AppTracker, notify: @escaping (String, String) -> Void) {
        self.tracker = tracker
        self.notify = notify
        self.homeDir = FileManager.default.homeDirectoryForCurrentUser.path
        self.dockerPath = locateDockerBinary()
    }

    @discardableResult
    public func sample() async -> [PortItem] {
        if let task = inflight {
            return await task.value
        }
        let docker = self.dockerPath
        let task = Task { @MainActor [weak self] () -> [PortItem] in
            guard let self else { return [] }
            defer { self.inflight = nil }
            let raw = await Task.detached(priority: .utility) {
                collectRawPorts(dockerPath: docker)
            }.value
            return self.processSnapshot(raw)
        }
        inflight = task
        return await task.value
    }

    private func processSnapshot(_ raw: RawPortsSnapshot) -> [PortItem] {
        var protectedPids = Set<Int32>()
        for g in tracker.groups where g.isProtected {
            for p in g.pids {
                protectedPids.insert(p)
            }
        }

        // Bitta portni ota va bola jarayon meros qilib ushlab turgan bo'lsa, ota jarayonni tanlaymiz.
        var byPortEntries: [Int: [RawSocketEntry]] = [:]
        for e in raw.entries {
            byPortEntries[e.port, default: []].append(e)
        }

        var sockets: [ListeningSocket] = []
        var meta: [Int32: PidPortMeta] = [:]

        for (_, list) in byPortEntries {
            let pidSet = Set(list.map(\.pid))
            let chosen = list.first(where: { !pidSet.contains($0.ppid) }) ?? list[0]
            let combinedHost = list.contains(where: { normalizeHost($0.host) == "0.0.0.0" })
                ? "0.0.0.0"
                : chosen.host

            sockets.append(ListeningSocket(
                port: chosen.port,
                host: combinedHost,
                pid: chosen.pid,
                comm: chosen.comm
            ))

            if meta[chosen.pid] == nil {
                let lower = chosen.comm.lowercased()
                let isProtected = protectedPids.contains(chosen.pid) || lower.contains("e-imzo")
                let isInternal = INTERNAL_MAC_DAEMONS.contains(chosen.comm) ||
                    chosen.pid == ProcessInfo.processInfo.processIdentifier
                meta[chosen.pid] = PidPortMeta(
                    name: chosen.comm,
                    project: projectFromCwd(chosen.cwd, home: homeDir),
                    ram: chosen.physBytes,
                    start: chosen.startSec,
                    isProtected: isProtected,
                    isInternal: isInternal
                )
            }
        }

        let dockerMap = parseDockerPorts(raw.dockerText)
        let merged = mergePorts(sockets: sockets, dockerMap: dockerMap, metaByPid: meta)
        self.ports = merged
        self.hasSampled = true
        return merged
    }

    public func stop(_ item: PortItem) async {
        guard item.canStop else { return }

        if item.kind == .docker, !item.containerId.isEmpty, let docker = dockerPath {
            let cid = item.containerId
            await Task.detached(priority: .userInitiated) {
                _ = runCommand(executable: docker, arguments: ["stop", "-t", "3", cid], timeoutSec: 6.0)
            }.value
            await sample()
            let stillOpen = ports.contains { $0.port == item.port && $0.containerId == cid }
            notify(
                stillOpen ? "Port :\(item.port) bo'shamadi" : "Port :\(item.port) bo'shatildi",
                stillOpen
                    ? "\(item.name) konteynerini to'xtatib bo'lmadi."
                    : "Docker konteyner to'xtatildi: \(item.name)"
            )
            return
        }

        if item.kind == .process, item.pid > 1 {
            let pid = item.pid
            let expectedStart = item.start
            await Task.detached(priority: .userInitiated) {
                guard expectedStart > 0, puls_proc_start_sec(pid) == expectedStart else { return }
                _ = Darwin.kill(pid, SIGTERM)
                for _ in 0..<5 {
                    try? await Task.sleep(nanoseconds: 400_000_000)
                    if puls_proc_start_sec(pid) != expectedStart {
                        return
                    }
                }
                // 2 soniyada yopilmagan qotib qolgan serverni majburan bo'shatamiz.
                if puls_proc_start_sec(pid) == expectedStart {
                    _ = Darwin.kill(pid, SIGKILL)
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
            }.value

            await sample()
            let label = item.project.isEmpty ? item.name : "\(item.name) · \(item.project)"
            let alive = item.start > 0 && puls_proc_start_sec(pid) == item.start
            notify(
                alive ? "Port :\(item.port) bo'shamadi" : "Port :\(item.port) bo'shatildi",
                alive
                    ? "\(label) (PID \(pid)) jarayonini to'xtatib bo'lmadi."
                    : "To'xtatildi: \(label) (PID \(pid))"
            )
        }
    }
}
