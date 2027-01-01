import WebKit
import XCTest
@testable import Orbit

final class OrbitProcessMonitorTests: XCTestCase {

    // MARK: - Sampling the real tree

    func test_samplingFindsThisProcessWithARealMemoryFootprint() throws {
        let sample = OrbitProcessMonitor.sample()

        let ownProcess = try XCTUnwrap(
            sample.processes.first { $0.processID == getpid() },
            "The sample does not contain the process doing the sampling; \(sample.processes.count) rows were returned."
        )

        XCTAssertTrue(ownProcess.isBrowserProcess)
        XCTAssertEqual(ownProcess.role, .browser)
        XCTAssertGreaterThan(
            ownProcess.memoryFootprintBytes, 0,
            "phys_footprint came back as zero, which no running process has — proc_pid_rusage is not being read."
        )
        XCTAssertGreaterThan(
            ownProcess.cpuTimeNanoseconds, 0,
            "A process that has executed test code has consumed CPU time."
        )
    }

    func test_theFirstSampleReportsNoCPURateAtAll() {
        let sample = OrbitProcessMonitor.sample()

        for process in sample.processes {
            XCTAssertEqual(
                process.cpuPercent, 0,
                "Process \(process.processID) reported \(process.cpuPercent)% from a single sample, with nothing to have measured it against."
            )
        }
        XCTAssertFalse(sample.baseline.isEmpty, "The first sample must still hand back a baseline for the second to use.")
    }

    func test_asecondSampleMeasuresCPUActuallyConsumedBetweenTheTwo() throws {
        let first = OrbitProcessMonitor.sample()

        var accumulator = 0.0
        let deadline = Date().addingTimeInterval(0.15)
        while Date() < deadline {
            for value in 0..<5_000 { accumulator += Double(value).squareRoot() }
        }
        XCTAssertGreaterThan(accumulator, 0, "Kept the optimiser from eliding the work above.")

        let second = OrbitProcessMonitor.sample(against: first.baseline)
        let ownProcess = try XCTUnwrap(second.processes.first { $0.processID == getpid() })

        XCTAssertGreaterThan(
            ownProcess.cpuPercent, 20,
            "This process spun a core for 150ms between the two samples and the monitor reported \(ownProcess.cpuPercent)%."
        )
        XCTAssertGreaterThan(
            ownProcess.cpuTimeNanoseconds,
            try XCTUnwrap(first.baseline.cpuTimeByProcessID[getpid()]),
            "The absolute CPU counter did not advance across the two samples."
        )
    }

    // MARK: - The rate arithmetic

    func test_cpuPercentReportsNothingRatherThanGuessingWhenItCannotBeMeasured() {
        XCTAssertEqual(
            OrbitProcessMonitor.cpuPercent(previousCPUTime: nil, currentCPUTime: 5_000_000, elapsedNanoseconds: 1_000_000_000), 0,
            "With no previous reading there is nothing to difference."
        )
        XCTAssertEqual(
            OrbitProcessMonitor.cpuPercent(previousCPUTime: 0, currentCPUTime: 5_000_000, elapsedNanoseconds: 0), 0,
            "Zero elapsed time would divide by zero."
        )
        XCTAssertEqual(
            OrbitProcessMonitor.cpuPercent(previousCPUTime: 9_000_000, currentCPUTime: 1_000_000, elapsedNanoseconds: 1_000_000_000), 0,
            "A counter that went backwards means the pid was recycled; the difference is meaningless, not negative."
        )
    }

    func test_cpuPercentIsAShareOfOneCoreAndIsNotClampedAtOneHundred() {
        let oneSecond: UInt64 = 1_000_000_000

        XCTAssertEqual(
            OrbitProcessMonitor.cpuPercent(previousCPUTime: 0, currentCPUTime: oneSecond, elapsedNanoseconds: oneSecond),
            100, accuracy: 0.0001
        )
        XCTAssertEqual(
            OrbitProcessMonitor.cpuPercent(previousCPUTime: 0, currentCPUTime: oneSecond / 2, elapsedNanoseconds: oneSecond),
            50, accuracy: 0.0001
        )
        XCTAssertEqual(
            OrbitProcessMonitor.cpuPercent(previousCPUTime: 0, currentCPUTime: oneSecond * 2, elapsedNanoseconds: oneSecond),
            200, accuracy: 0.0001,
            "A multi-threaded web content process genuinely exceeds one core, and clamping it would hide exactly the case this window is for."
        )
    }

    func test_machTicksAreScaledIntoNanoseconds() {
        XCTAssertEqual(OrbitProcessMonitor.nanoseconds(fromMachTicks: 24_000_000, numer: 125, denom: 3), 1_000_000_000)
        XCTAssertEqual(OrbitProcessMonitor.nanoseconds(fromMachTicks: 1_234, numer: 1, denom: 1), 1_234)
        XCTAssertEqual(
            OrbitProcessMonitor.nanoseconds(fromMachTicks: UInt64.max / 100, numer: 125, denom: 3),
            UInt64((UInt128(UInt64.max / 100) * 125) / 3),
            "The intermediate product exceeds 64 bits and must not wrap."
        )
        XCTAssertEqual(OrbitProcessMonitor.nanoseconds(fromMachTicks: .max, numer: 125, denom: 3), .max)
    }

    // MARK: - Roles

    func test_webKitServiceNamesClassifyIntoTheirRoles() {
        let expected: [(String, OrbitProcessInfo.Role)] = [
            ("com.apple.WebKit.WebContent", .webContent),
            ("com.apple.WebKit.WebContent.Development", .webContent),
            ("com.apple.WebKit.Networking", .networking),
            ("com.apple.WebKit.GPU", .gpu),
            ("Orbit Helper", .helper),
            ("some-other-binary", .other),
        ]

        for (name, role) in expected {
            XCTAssertEqual(
                OrbitProcessInfo.Role.forExecutableName(name, isBrowserProcess: false), role,
                "\(name) classified as \(OrbitProcessInfo.Role.forExecutableName(name, isBrowserProcess: false)) rather than \(role)."
            )
        }
    }

    func test_theBrowserProcessIsClassifiedByItsIdentityNotItsName() {
        XCTAssertEqual(
            OrbitProcessInfo.Role.forExecutableName("com.apple.WebKit.WebContent", isBrowserProcess: true), .browser
        )
    }

    // MARK: - WebKit attribution

    func test_attributedProcessesJoinTheListWithTheirRolesAndTabTitles() {
        let own = getpid()
        let attribution = WebKitProcessAttribution(
            roles: [own &+ 1_000_000: .webContent],
            tabTitles: [own &+ 1_000_000: ["Example", "Docs"]]
        )

        XCTAssertEqual(
            OrbitProcessMonitor.processIdentifiers(attribution: attribution).last, own &+ 1_000_000,
            "An attributed pid was not added to the process list."
        )
        XCTAssertEqual(
            OrbitProcessMonitor.processIdentifiers(attribution: attribution).filter { $0 == own }.count, 1,
            "Orbit's own pid must not be listed twice."
        )
    }

    func test_theProcessListIsThisProcessThenItsChildrenThenAttributedServicesSortedOnceEach() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["600"]
        try child.run()
        addTeardownBlock {
            child.terminate()
            child.waitUntilExit()
        }
        let childPID = child.processIdentifier
        let own = getpid()
        let low = own &+ 999_000
        let high = own &+ 1_000_000

        let unattributed = OrbitProcessMonitor.processIdentifiers()
        XCTAssertEqual(unattributed.first, own, "This process leads the list.")
        XCTAssertEqual(unattributed.filter { $0 == childPID }.count, 1, "A spawned child is listed exactly once.")
        XCTAssertFalse(unattributed.contains(low) || unattributed.contains(high), "With no attribution nothing is added.")

        let attribution = WebKitProcessAttribution(roles: [high: .gpu, childPID: .helper, low: .webContent], tabTitles: [:])
        XCTAssertEqual(
            OrbitProcessMonitor.processIdentifiers(attribution: attribution), unattributed + [low, high],
            "Attributed services follow the children in ascending order, and a pid that is already a child is not repeated."
        )
    }

    func test_anAttributedProcessCanBeEndedOnlyWhileTheAttributionNamesIt() {
        let stranger = pid_t(Int32.max - 1)
        let attribution = WebKitProcessAttribution(roles: [stranger: .gpu], tabTitles: [:])

        XCTAssertNil(OrbitProcessMonitor.refusalForEndingProcess(stranger, attribution: attribution))
        XCTAssertEqual(
            OrbitProcessMonitor.refusalForEndingProcess(stranger), .notAnOrbitProcess,
            "A pid Orbit's web views do not report must be refused."
        )
    }

    func test_subtitleNamesTheTabsAProcessIsRendering() {
        func process(_ titles: [String]) -> OrbitProcessInfo {
            OrbitProcessInfo(
                processID: 7, executableName: "com.apple.WebKit.WebContent", role: .webContent,
                memoryFootprintBytes: 0, cpuTimeNanoseconds: 0, cpuPercent: 0, tabTitles: titles
            )
        }

        XCTAssertEqual(TaskManagerView.subtitle(for: process([])), "PID 7 · com.apple.WebKit.WebContent")
        XCTAssertEqual(TaskManagerView.subtitle(for: process(["A"])), "PID 7 · com.apple.WebKit.WebContent · A")
        XCTAssertEqual(TaskManagerView.subtitle(for: process(["A", "B", "C"])), "PID 7 · com.apple.WebKit.WebContent · A +2 more")
    }

    func test_subtitleNamesTheExtensionsAProcessHosts() {
        func process(_ names: [String]) -> OrbitProcessInfo {
            OrbitProcessInfo(
                processID: 9, executableName: "com.apple.WebKit.WebContent", role: .extensionProcess,
                memoryFootprintBytes: 0, cpuTimeNanoseconds: 0, cpuPercent: 0, extensionNames: names
            )
        }

        XCTAssertEqual(OrbitProcessInfo.Role.extensionProcess.displayName, "Extension")
        XCTAssertEqual(TaskManagerView.subtitle(for: process(["Dark Reader"])), "PID 9 · com.apple.WebKit.WebContent · Dark Reader")
        XCTAssertEqual(TaskManagerView.subtitle(for: process(["A", "B"])), "PID 9 · com.apple.WebKit.WebContent · A +1 more")
    }

    func test_anExtensionProcessRowCarriesTheNameTheAttributionGivesIt() throws {
        let service = Process()
        service.executableURL = URL(fileURLWithPath: "/bin/sleep")
        service.arguments = ["600"]
        try service.run()
        addTeardownBlock {
            service.terminate()
            service.waitUntilExit()
        }
        let pid = service.processIdentifier
        let attribution = WebKitProcessAttribution(
            roles: [pid: .extensionProcess], tabTitles: [:], extensionNames: [pid: ["Wappalyzer"]]
        )
        let model = TaskManagerModel(attributionProvider: { attribution })

        model.refresh()

        let row = try XCTUnwrap(model.processes.first { $0.processID == pid }, "The extension process is missing from the list.")
        XCTAssertEqual(row.role, .extensionProcess)
        XCTAssertEqual(row.extensionNames, ["Wappalyzer"])
        XCTAssertTrue(row.tabTitles.isEmpty)
    }

    // MARK: - Ordering

    func test_orderingPutsTheBrowserFirstThenTheHeaviest() {
        func process(_ pid: pid_t, _ role: OrbitProcessInfo.Role, memory: UInt64) -> OrbitProcessInfo {
            OrbitProcessInfo(
                processID: pid,
                executableName: "x",
                role: role,
                memoryFootprintBytes: memory,
                cpuTimeNanoseconds: 0,
                cpuPercent: 0
            )
        }

        let sorted = OrbitProcessMonitor.sorted([
            process(30, .webContent, memory: 100),
            process(10, .browser, memory: 1),
            process(20, .gpu, memory: 900),
        ])

        XCTAssertEqual(sorted.map(\.processID), [10, 20, 30])
    }

    // MARK: - End Process

    /// This calls the real endProcess, which really would SIGKILL; it is safe
    /// only because the refusal is checked first — if that guard regressed,
    /// this test would kill the test runner.
    func test_endingTheBrowserProcessIsRefusedAndNothingIsSignalled() {
        XCTAssertEqual(OrbitProcessMonitor.refusalForEndingProcess(getpid()), .isBrowserProcess)
        XCTAssertEqual(OrbitProcessMonitor.endProcess(getpid()), .isBrowserProcess)
        XCTAssertNotEqual(getpid(), 0, "Still running, so nothing was signalled.")
    }

    /// `1` is launchd, which this process could not kill even if the guard
    /// were gone, so a regression here cannot damage the machine.
    func test_endingAProcessOrbitDoesNotOwnIsRefused() {
        XCTAssertEqual(OrbitProcessMonitor.refusalForEndingProcess(1), .notAnOrbitProcess)
        XCTAssertEqual(OrbitProcessMonitor.endProcess(1), .notAnOrbitProcess)
    }

    func test_theProcessListAlwaysContainsThisProcessAndNotLaunchd() {
        let identifiers = OrbitProcessMonitor.processIdentifiers()

        XCTAssertTrue(identifiers.contains(getpid()))
        XCTAssertFalse(identifiers.contains(1), "launchd is not a child of Orbit and must never be offered for ending.")
    }

    // MARK: - Formatting

    /// Asserted only as "names a unit and a non-zero figure", never an exact
    /// string — ByteCountFormatter is locale-sensitive.
    func test_memoryFootprintIsFormattedInBinaryUnits() {
        let process = OrbitProcessInfo(
            processID: 42,
            executableName: "com.apple.WebKit.GPU",
            role: .gpu,
            memoryFootprintBytes: 512 * 1024 * 1024,
            cpuTimeNanoseconds: 0,
            cpuPercent: 0
        )

        let text = process.memoryFootprintText
        XCTAssertTrue(text.contains("MB") || text.contains("GB"), "Unexpected unit in \(text).")
        XCTAssertTrue(text.contains(where: \.isNumber), "No figure in \(text).")
    }

    func test_smallCPUSharesAreNotRoundedAwayToZero() {
        let process = OrbitProcessInfo(
            processID: 42,
            executableName: "com.apple.WebKit.WebContent",
            role: .webContent,
            memoryFootprintBytes: 0,
            cpuTimeNanoseconds: 0,
            cpuPercent: 0.4
        )

        XCTAssertNotEqual(process.cpuPercentText, "0.0%", "0.4% was rounded down to nothing.")
        XCTAssertTrue(process.cpuPercentText.hasSuffix("%"))
    }
}

// MARK: - Live WebKit processes

@MainActor
final class WebKitProcessAttributionLiveTests: XCTestCase {

    func test_aLiveWebViewsServiceProcessesAppearInTheSampleWithTheirRoles() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            let contents = try await WebKitLiveEngineHost.makeContents()
            defer { contents.close() }

            let attribution = WebKitProcessAttribution.gather(from: [contents.webView])

            let webContent = try XCTUnwrap(
                attribution.roles.first { $0.value == .webContent }?.key,
                "The web view reported no WebContent process."
            )
            XCTAssertNotEqual(webContent, getpid())
            XCTAssertFalse(attribution.roles.values.contains(.browser))

            let sample = OrbitProcessMonitor.sample(attribution: attribution)
            let row = try XCTUnwrap(sample.processes.first { $0.processID == webContent }, "The WebContent process is not in the sample.")
            XCTAssertEqual(row.role, .webContent)
            XCTAssertTrue(row.executableName.contains("WebContent"), "Unexpected executable \(row.executableName).")
            XCTAssertGreaterThan(row.memoryFootprintBytes, 0)
            XCTAssertNil(OrbitProcessMonitor.refusalForEndingProcess(webContent, attribution: attribution))
            XCTAssertEqual(sample.processes.first?.processID, getpid(), "Orbit's own row must stay first.")

            for (pid, role) in attribution.roles {
                let name = try XCTUnwrap(sample.processes.first { $0.processID == pid }?.executableName)
                XCTAssertEqual(
                    OrbitProcessInfo.Role.forExecutableName(name, isBrowserProcess: false), role,
                    "\(name) is attributed as \(role) but its name says otherwise."
                )
            }
        }
    }

    func test_aWebContentProcessListsTheTabsItRenders() throws {
        try WebKitLiveEngineHost.runLive(timeout: 60) {
            let contents = try await WebKitLiveEngineHost.makeContents()
            defer { contents.close() }
            contents.webView.loadHTMLString("<html><head><title>Task Manager Probe</title></head></html>", baseURL: URL(string: "https://probe.orbit.test/"))
            let deadline = ContinuousClock.now + .seconds(10)
            while contents.webView.title != "Task Manager Probe", ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }

            let attribution = WebKitProcessAttribution.gather(from: [contents.webView])

            let titles = attribution.tabTitles.values.flatMap { $0 }
            XCTAssertTrue(titles.contains("Task Manager Probe"), "Tab titles were \(titles).")
        }
    }
}

// MARK: - The window's model

@MainActor
final class TaskManagerModelTests: XCTestCase {

    func test_endProcessIsUnavailableUntilATaskIsSelected() {
        let model = TaskManagerModel()
        model.refresh()

        XCTAssertNil(model.selectedProcess)
        XCTAssertFalse(model.canEndSelectedProcess)
        XCTAssertEqual(model.endProcessRefusal, .notAnOrbitProcess)
    }

    func test_selectingOrbitsOwnRowStillLeavesEndProcessUnavailable() {
        let model = TaskManagerModel()
        model.refresh()

        model.selectedProcessID = getpid()

        XCTAssertEqual(model.selectedProcess?.role, .browser, "Precondition: Orbit's own row is in the list.")
        XCTAssertEqual(model.endProcessRefusal, .isBrowserProcess)
        XCTAssertFalse(model.canEndSelectedProcess)
        XCTAssertEqual(model.endSelectedProcess(), .isBrowserProcess, "The model attempted to end Orbit itself.")
    }

    func test_aSelectionThatNoLongerExistsIsClearedOnRefresh() {
        let model = TaskManagerModel()
        model.refresh()

        model.selectedProcessID = pid_t(Int32.max)
        model.refresh()

        XCTAssertNil(model.selectedProcessID, "A stale selection survived a refresh.")
        XCTAssertFalse(model.canEndSelectedProcess)
    }

    func test_cpuIsReportedAsUnmeasuredUntilASecondRefreshHasHappened() {
        let model = TaskManagerModel()

        model.refresh()
        XCTAssertFalse(model.hasMeasuredCPU, "A single sample cannot have measured a rate.")

        model.refresh()
        XCTAssertTrue(model.hasMeasuredCPU)
    }

    func test_aWindowNobodyCanSeeIsNotSampled() {
        let model = TaskManagerModel()
        model.start()
        defer { model.stop() }

        model.windowVisibilityDidChange(isVisible: false)
        XCTAssertFalse(model.isSampling)

        model.windowVisibilityDidChange(isVisible: true)
        XCTAssertTrue(model.isSampling)
    }

    func test_startingTheModelFillsTheListFromABackgroundSample() async throws {
        let model = TaskManagerModel(attributionProvider: { .none })
        model.start()
        defer { model.stop() }

        let deadline = ContinuousClock.now + .seconds(10)
        while model.processes.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(model.processes.first?.processID, getpid())
    }

    func test_closingKeepsTheRowsUntilTheNextTurnAndThenDropsThem() async throws {
        let model = TaskManagerModel(attributionProvider: { .none })
        model.refresh()

        model.releaseRetainedSampleAfterClose()
        XCTAssertFalse(model.processes.isEmpty, "The closing window must not flash an empty table.")

        let deadline = ContinuousClock.now + .seconds(10)
        while !model.processes.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(model.processes.isEmpty)
    }

    func test_reopeningBeforeTheReleaseRanStartsANewInterval() {
        let model = TaskManagerModel(attributionProvider: { .none })
        model.refresh()
        model.refresh()
        XCTAssertTrue(model.hasMeasuredCPU)

        model.releaseRetainedSampleAfterClose()
        model.start()
        defer { model.stop() }

        XCTAssertFalse(model.hasMeasuredCPU)
    }

    func test_theModelListsWhateverTheAttributionProviderReports() throws {
        let service = Process()
        service.executableURL = URL(fileURLWithPath: "/bin/sleep")
        service.arguments = ["600"]
        try service.run()
        addTeardownBlock {
            service.terminate()
            service.waitUntilExit()
        }
        let stranger = service.processIdentifier
        let attribution = WebKitProcessAttribution(roles: [stranger: .networking], tabTitles: [:])
        let model = TaskManagerModel(attributionProvider: { attribution })

        model.refresh()

        let row = try XCTUnwrap(model.processes.first { $0.processID == stranger }, "The attributed process is missing from the list.")
        XCTAssertEqual(row.role, .networking)
        XCTAssertEqual(model.processes.first?.processID, getpid())

        model.selectedProcessID = stranger
        XCTAssertNil(model.endProcessRefusal, "An attributed Orbit service must be endable.")
    }

    func test_theListIsTheRealProcessTreeWithOrbitFirst() throws {
        let model = TaskManagerModel()
        model.refresh()

        XCTAssertFalse(model.processes.isEmpty)
        XCTAssertEqual(
            model.processes.first?.processID, getpid(),
            "Orbit's own process is not the first row."
        )
        XCTAssertEqual(
            Set(model.processes.map(\.processID)).count, model.processes.count,
            "The same process appears twice."
        )
    }
}
