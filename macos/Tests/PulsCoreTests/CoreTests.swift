import XCTest
@testable import PulsCore

private struct MockApp: CandidateApp, Equatable {
    var id: String = "x"
    var isProtected: Bool = false
    var isFocused: Bool = false
    var isVisible: Bool = false
    var hasAudio: Bool = false
    var idleMs: Double = 5000
    var cpu: Double? = 0
    var anon: UInt64 = 500
    var isSnoozed: Bool = false
}

final class CoreTests: XCTestCase {
    func testCpuPercent() {
        let prev = CpuTicks(idle: 100, total: 100)
        let now = CpuTicks(idle: 175, total: 200)
        XCTAssertEqual(cpuPercent(prev: prev, now: now), 25.0, accuracy: 0.001)
    }

    func testAssignOwnersAndSumUsage() {
        let procs: [Int32: ProcInfo] = [
            10: ProcInfo(ppid: 1, ticks: 0, start: 1, anon: 9 * KIB),
            20: ProcInfo(ppid: 10, ticks: 0, start: 2, anon: 1 * KIB),
            21: ProcInfo(ppid: 20, ticks: 0, start: 3, anon: 2 * KIB),
            30: ProcInfo(ppid: 21, ticks: 0, start: 4, anon: 4 * KIB, swap: 7 * KIB),
            31: ProcInfo(ppid: 30, ticks: 500, start: 5, anon: 8 * KIB),
        ]
        let owners = assignOwners(procs: procs, windowPids: [20: "term", 30: "browser"])
        XCTAssertNil(owners[10])
        XCTAssertEqual(owners[20], "term")
        XCTAssertEqual(owners[21], "term")
        XCTAssertEqual(owners[30], "browser")
        XCTAssertEqual(owners[31], "browser")

        var prev = procs
        prev[31] = ProcInfo(ppid: 30, ticks: 0, start: 5, anon: 8 * KIB)
        let usage = sumUsage(procs: procs, owner: owners, prev: prev, elapsedMs: 10_000)
        XCTAssertEqual(usage["browser"]?.anon, 12 * KIB)
        XCTAssertEqual(usage["browser"]?.swap, 7 * KIB)
        XCTAssertEqual(usage["browser"]?.cpu ?? -1, 50.0, accuracy: 0.001)
        XCTAssertNil(sumUsage(procs: procs, owner: owners, prev: nil, elapsedMs: 0)["browser"]?.cpu)
    }

    func testKeepReasonsAndCandidates() {
        let opts = GuardOptions(idleMs: 1000, cpuLimit: 5, minBytes: 100)
        XCTAssertNil(keepReason(MockApp(), opts: opts))
        XCTAssertEqual(keepReason(MockApp(isProtected: true), opts: opts), .protected)
        XCTAssertEqual(keepReason(MockApp(isVisible: true), opts: opts), .visible)
        XCTAssertEqual(keepReason(MockApp(isFocused: true), opts: opts), .visible)
        XCTAssertEqual(keepReason(MockApp(hasAudio: true), opts: opts), .audio)
        XCTAssertEqual(keepReason(MockApp(idleMs: 10), opts: opts), .recent)
        XCTAssertEqual(keepReason(MockApp(cpu: 9), opts: opts), .busy)
        XCTAssertEqual(keepReason(MockApp(cpu: nil), opts: opts), .busy)
        XCTAssertEqual(keepReason(MockApp(anon: 5), opts: opts), .small)
        XCTAssertEqual(keepReason(MockApp(isSnoozed: true), opts: opts), .snoozed)

        let list = candidates([
            MockApp(id: "a", anon: 200),
            MockApp(id: "b", anon: 900),
            MockApp(id: "c", hasAudio: true, anon: 1500),
        ], opts: opts)
        XCTAssertEqual(list.map(\.id), ["b", "a"])
        XCTAssertEqual(pickToFree(list, bytes: 0).count, 1)
        XCTAssertEqual(pickToFree(list, bytes: 900).count, 1)
        XCTAssertEqual(pickToFree(list, bytes: 901).count, 2)
    }

    func testTrigger() {
        let t = Trigger(sustainMs: 10_000)
        XCTAssertFalse(t.update(high: true, now: 0))
        XCTAssertFalse(t.update(high: true, now: 9000))
        XCTAssertTrue(t.update(high: true, now: 10_000))

        t.quiet(untilMs: 50_000)
        XCTAssertFalse(t.update(high: true, now: 20_000))
        XCTAssertTrue(t.update(high: true, now: 50_000))

        _ = t.update(high: false, now: 51_000)
        XCTAssertFalse(t.update(high: true, now: 52_000))

        XCTAssertTrue(Trigger.isHigh(usedPct: 85, psi: 0, threshold: 85))
        XCTAssertTrue(Trigger.isHigh(usedPct: 75, psi: 6, threshold: 85))
        XCTAssertFalse(Trigger.isHigh(usedPct: 50, psi: 9, threshold: 85))
    }

    func testFormatters() {
        XCTAssertEqual(fmtPair(UInt64(22.84 * Double(GIB)), UInt64(30.5 * Double(GIB))), "22.8/30.5G")
        XCTAssertEqual(fmtPair(169 * GIB, 233 * GIB), "169/233G")
        XCTAssertEqual(fmtBytes(UInt64(1.25 * Double(GIB))), "1.3 GB")
        XCTAssertEqual(fmtRate(7.3 * 1024), "7.3 KB/s")
        XCTAssertEqual(fmtRate(16.8 * 1024), "16.8 KB/s")
        XCTAssertEqual(fmtRate(1010 * 1024), "1.0 MB/s")
        XCTAssertEqual(fmtRate(12.5 * Double(MIB)), "12.5 MB/s")
        XCTAssertEqual(fmtIdle(15_000), "hozirgina ishlatilgan")
        XCTAssertEqual(fmtIdle(5 * 60_000), "5 daqiqa oldin ishlatilgan")
        XCTAssertEqual(fmtIdle(2 * 3_600_000), "2 soat oldin ishlatilgan")
    }

    func testPorts() {
        let dockerText = [
            "e8bcf2\tsozly-grafana\tgrafana/grafana:11.2.0\t0.0.0.0:3000->3000/tcp, [::]:3000->3000/tcp",
            "7c9df7\tdebt-crm-web\tdebt-crm-web\t80/tcp, 127.0.0.1:8090->8080/tcp",
        ].joined(separator: "\n")
        let docker = parseDockerPorts(dockerText)
        XCTAssertEqual(docker[3000]?.name, "sozly-grafana")
        XCTAssertEqual(docker[3000]?.host, "0.0.0.0")
        XCTAssertEqual(docker[8090]?.targetPort, 8080)
        XCTAssertNil(docker[80])

        let sockets = [
            ListeningSocket(port: 53, host: "127.0.0.53%lo", pid: 0, comm: ""),
            ListeningSocket(port: 3000, host: "0.0.0.0", pid: 500, comm: "com.docker.backend"),
            ListeningSocket(port: 4200, host: "127.0.0.1", pid: 83049, comm: "node"),
            ListeningSocket(port: 64443, host: "::ffff:127.0.0.1", pid: 89830, comm: "E-IMZO"),
        ]
        let meta: [Int32: PidPortMeta] = [
            83049: PidPortMeta(
                project: projectFromCwd("/Users/u/IdeaProjects/hrm-mono", home: "/Users/u"),
                ram: 180 * MIB
            ),
            89830: PidPortMeta(isProtected: true),
        ]

        let merged = mergePorts(sockets: sockets, dockerMap: docker, metaByPid: meta)
        let primary = filterPorts(merged, query: "", showAll: false)
        XCTAssertEqual(primary.map(\.port), [3000, 4200, 8090])
        XCTAssertEqual(primary[0].kind, .docker)
        XCTAssertEqual(primary[1].project, "hrm-mono")

        let searchHidden = filterPorts(merged, query: ":64443", showAll: false)
        XCTAssertEqual(searchHidden.count, 1)
        XCTAssertEqual(searchHidden[0].name, "E-IMZO")
        XCTAssertFalse(searchHidden[0].canStop)

        XCTAssertEqual(filterPorts(merged, query: "", showAll: true).count, 5)
    }
}

