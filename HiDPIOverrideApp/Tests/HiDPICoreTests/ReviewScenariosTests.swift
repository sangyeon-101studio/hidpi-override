import Foundation
import XCTest
@testable import HiDPICore

private final class StatefulMockGraphics: DisplayGraphicsProviding, @unchecked Sendable {
    struct SwitchCall: Equatable {
        let displayID: UInt32
        let target: DisplayModeInfo
        let persistence: DisplayModePersistence
    }

    private let lock = NSLock()
    var externals: [CGExternalDisplayInfo]
    var modesByID: [UInt32: [DisplayModeInfo]]
    var currentByID: [UInt32: DisplayModeInfo?]
    var nativeByID: [UInt32: Resolution]
    var switchCalls: [SwitchCall] = []
    var failNextSwitchError: Error?
    var skipApplyingModeOnSwitch = false
    var skipNextSwitch = false
    var modeReads = 0
    var currentReads = 0
    var detections = 0

    init(
        externals: [CGExternalDisplayInfo] = [],
        modesByID: [UInt32: [DisplayModeInfo]] = [:],
        currentByID: [UInt32: DisplayModeInfo?] = [:],
        nativeByID: [UInt32: Resolution] = [:]
    ) {
        self.externals = externals
        self.modesByID = modesByID
        self.currentByID = currentByID
        self.nativeByID = nativeByID
    }

    func withLock<T>(_ body: (StatefulMockGraphics) -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body(self)
    }

    func onlineExternalDisplayInfos() -> [CGExternalDisplayInfo] {
        withLock { $0.externals }
    }

    func modes(for displayID: UInt32) -> [DisplayModeInfo] {
        withLock { $0.modeReads += 1; return $0.modesByID[displayID] ?? [] }
    }

    func currentMode(for displayID: UInt32) -> DisplayModeInfo? {
        withLock { $0.currentReads += 1; return $0.currentByID[displayID] ?? nil }
    }

    func nativeResolution(for displayID: UInt32) -> Resolution? {
        withLock { $0.nativeByID[displayID] }
    }

    func switchMode(displayID: UInt32, to target: DisplayModeInfo, persistence: DisplayModePersistence) throws {
        try lock.withLock {
            switchCalls.append(SwitchCall(displayID: displayID, target: target, persistence: persistence))
            if let err = failNextSwitchError {
                failNextSwitchError = nil
                throw err
            }
            if skipNextSwitch { skipNextSwitch = false; return }
            if !skipApplyingModeOnSwitch {
                currentByID[displayID] = target
            }
        }
    }
}

/// Executes PrivilegedCommandPlan shell commands directly in a temp sandbox (no osascript / no root).
private func runPlanInTempSandbox(_ plan: PrivilegedCommandPlan) -> PrivilegedResult {
    for var cmd in plan.commands {
        // Strip "-o root -g wheel" from `/usr/bin/install` so non-root temp directory tests execute real install
        if cmd.first == "/usr/bin/install" {
            var filtered: [String] = []
            var idx = 0
            while idx < cmd.count {
                if cmd[idx] == "-o" || cmd[idx] == "-g" {
                    idx += 2
                    continue
                }
                filtered.append(cmd[idx])
                idx += 1
            }
            cmd = filtered
        }
        let out = ProcessRunner.run(executable: cmd[0], arguments: Array(cmd.dropFirst()), timeout: 5)
        if out.exitCode != 0 {
            return PrivilegedResult(
                succeeded: false,
                exitCode: out.exitCode,
                message: "명령 실패(\(cmd.joined(separator: " "))): \(out.stderrString)",
                backupFilePath: plan.backupFilePath
            )
        }
    }
    return PrivilegedResult(
        succeeded: true,
        exitCode: 0,
        message: "샌드박스 실행 성공",
        backupFilePath: plan.backupFilePath
    )
}

final class ReviewScenariosTests: XCTestCase {
    private var tempDir: URL!
    private var overridesRoot: String!
    private var backupRoot: String!
    private var suiteName: String!
    private var defaults: UserDefaults!

    private let mode2752 = DisplayModeInfo(
        width: 2752, height: 1152, pixelWidth: 5504, pixelHeight: 2304,
        refreshRate: 100, ioFlags: 3, isUsableForDesktopGUI: true
    )
    private let mode3008 = DisplayModeInfo(
        width: 3008, height: 1260, pixelWidth: 6016, pixelHeight: 2520,
        refreshRate: 100, ioFlags: 3, isUsableForDesktopGUI: true
    )
    private let modeNative = DisplayModeInfo(
        width: 3440, height: 1440, pixelWidth: 3440, pixelHeight: 1440,
        refreshRate: 100, ioFlags: HiDPIConstants.nativeModeFlag, isUsableForDesktopGUI: true
    )

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HiDPIReviewTests-\(UUID().uuidString)")
        overridesRoot = tempDir.appendingPathComponent("Overrides").path
        backupRoot = tempDir.appendingPathComponent("Backups").path
        try FileManager.default.createDirectory(atPath: overridesRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: backupRoot, withIntermediateDirectories: true)
        suiteName = "HiDPIReviewTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDownWithError() throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Scenario 1: Async Detail Race & Pre-Write Disk Re-check & Backup Failure Abort

    @MainActor
    func testScenario1_OutOfOrderDetailLoadDiscardsStaleScreenAndPreservesBackupPlan() async throws {
        let dispA = ExternalDisplay(
            name: "NoOverrideMonitor", vendorID: 0x1111, productID: 0x2222,
            nativeResolution: Resolution(3440, 1440), cgDisplayID: 10, instanceIndex: 0
        )
        let dispB = ExternalDisplay(
            name: "Test UltraWide", vendorID: 0x1a2b, productID: 0xbcd,
            nativeResolution: Resolution(3440, 1440), cgDisplayID: 11, instanceIndex: 1
        )

        // Create existing Override file ONLY for Display B
        let pathsB = OverrideStore.overridePaths(vendorID: 0x1a2b, productID: 0xbcd, root: overridesRoot)
        try FileManager.default.createDirectory(atPath: pathsB.vendorDir, withIntermediateDirectories: true)
        let entriesB = ScaleResolutionCodec.buildEntries(targets: [Resolution(3008, 1260)], native: Resolution(3440, 1440))
        let dataB = try ScaleResolutionCodec.serializeXMLPlist(
            ScaleResolutionCodec.buildPlistDictionary(display: dispB, entries: entriesB, targets: [Resolution(3008, 1260)])
        )
        try dataB.write(to: URL(fileURLWithPath: pathsB.filePath))

        let cg = StatefulMockGraphics(
            externals: [
                CGExternalDisplayInfo(id: 10, vendor: 0x1111, model: 0x2222),
                CGExternalDisplayInfo(id: 11, vendor: 0x1a2b, model: 0xbcd)
            ],
            modesByID: [10: [modeNative], 11: [mode3008, modeNative]],
            currentByID: [10: modeNative, 11: mode3008],
            nativeByID: [10: Resolution(3440, 1440), 11: Resolution(3440, 1440)]
        )

        // Delay Display A's detail load by 180ms; Display B finishes immediately
        let vm = AppViewModel(
            cgService: cg,
            detector: { _ in ([dispA, dispB], []) },
            overridesRoot: overridesRoot,
            systemOverridesRoot: tempDir.appendingPathComponent("Sys").path,
            backupRoot: backupRoot,
            checkKnownTools: false,
            userDefaults: defaults,
            autoRefreshOnInit: false,
            detailLoadHook: { d in
                if d.vendorID == 0x1111 {
                    try? await Task.sleep(nanoseconds: 180_000_000)
                }
            }
        )

        // Start refresh on A, then switch to B while A is still delayed
        let refreshTask = Task { await vm.refreshAll() }
        try? await Task.sleep(nanoseconds: 25_000_000)
        vm.selectDisplay(id: dispB.id)

        // Immediately after switching to B, writes must be locked until B's detail snapshot finishes
        XCTAssertFalse(vm.canApply)

        // Wait past both B (fast) and A (180ms slow) completion
        _ = await refreshTask.value
        try? await Task.sleep(nanoseconds: 220_000_000)

        XCTAssertEqual(vm.selectedDisplay?.id, dispB.id)
        XCTAssertEqual(vm.existingOverride?.exists, true)
        XCTAssertTrue(vm.canApply)
        XCTAssertTrue(vm.previewCommandLines.contains { $0.contains("/bin/cp -p") }, "Backup command must NOT disappear!")
        XCTAssertTrue(vm.previewCommandLines.contains { $0.contains("/usr/bin/cmp -s") })
    }

    func testScenario1_PreWriteDiskChangeAbortsAndBackupFailurePreventsInstall() throws {
        let disp = ExternalDisplay(name: "Test UltraWide", vendorID: 0x1a2b, productID: 0xbcd, nativeResolution: Resolution(3440, 1440))
        let paths = OverrideStore.overridePaths(vendorID: 0x1a2b, productID: 0xbcd, root: overridesRoot)
        let staleSnapshot = OverrideStore.loadExisting(at: paths.filePath) // exists == false

        // Another process writes an Override file AFTER UI took staleSnapshot
        try FileManager.default.createDirectory(atPath: paths.vendorDir, withIntermediateDirectories: true)
        let entries = ScaleResolutionCodec.buildEntries(targets: [Resolution(3008, 1260)], native: Resolution(3440, 1440))
        let existingBytes = try ScaleResolutionCodec.serializeXMLPlist([
            "DisplayVendorID": 6699,
            "DisplayProductID": 3021,
            "scale-resolutions": entries
        ])
        try existingBytes.write(to: URL(fileURLWithPath: paths.filePath))

        var runnerCalled = false
        let newBytes = try ScaleResolutionCodec.serializeXMLPlist(
            ScaleResolutionCodec.buildPlistDictionary(display: disp, entries: entries, targets: [Resolution(3008, 1260)])
        )
        let aborted = PrivilegedExecutor.applyOverride(
            plistData: newBytes,
            display: disp,
            expectedExisting: staleSnapshot,
            allowForce: true,
            overridesRoot: overridesRoot,
            backupRoot: backupRoot,
            adminRunner: { _ in
                runnerCalled = true
                return PrivilegedResult(succeeded: true, exitCode: 0, message: "should not run")
            }
        )
        XCTAssertFalse(aborted.succeeded)
        XCTAssertEqual(aborted.exitCode, 4)
        XCTAssertFalse(runnerCalled, "Must abort BEFORE running admin commands when disk state changed!")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: paths.filePath)), existingBytes)

        // Now verify real sandbox apply preserves backup byte-for-byte and installs new file
        let freshSnapshot = OverrideStore.loadExisting(at: paths.filePath)
        let applied = PrivilegedExecutor.applyOverride(
            plistData: newBytes,
            display: disp,
            expectedExisting: freshSnapshot,
            allowForce: true,
            overridesRoot: overridesRoot,
            backupRoot: backupRoot,
            adminRunner: runPlanInTempSandbox
        )
        XCTAssertTrue(applied.succeeded)
        let backupPath = try XCTUnwrap(applied.backupFilePath)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: backupPath)), existingBytes)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: paths.filePath)), newBytes)
    }

    // MARK: - Scenario 2: Wrong-Model & Corrupt Backup Rejection + Markerless Valid Backup Acceptance

    func testScenario2_RejectsWrongModelAndCorruptBackupsAndAcceptsMarkerlessValidBackup() throws {
        let pathsB = OverrideStore.overridePaths(vendorID: 0x1a2b, productID: 0x0999, root: overridesRoot)
        let pathsA = OverrideStore.overridePaths(vendorID: 0x1a2b, productID: 0x0bcd, root: overridesRoot)
        let bkDirA = "\(backupRoot!)/DisplayVendorID-1a2b"
        try FileManager.default.createDirectory(atPath: pathsB.vendorDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: pathsA.vendorDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(atPath: bkDirA, withIntermediateDirectories: true)

        let entries = ScaleResolutionCodec.buildEntries(targets: [Resolution(3008, 1260)], native: Resolution(3440, 1440))
        let validMarkerlessA: [String: Any] = [
            "DisplayVendorID": 0x1a2b,
            "DisplayProductID": 0x0bcd,
            "scale-resolutions": entries
        ]
        let backupFileA = "\(bkDirA)/DisplayProductID-bcd.20240101-094820.plist"
        let validBytesA = try ScaleResolutionCodec.serializeXMLPlist(validMarkerlessA)
        try validBytesA.write(to: URL(fileURLWithPath: backupFileA))

        // 1) Passing Model A's backup path to Model B's override path MUST throw
        XCTAssertThrowsError(
            try PrivilegedExecutor.buildRestoreBackupPlan(
                backupFilePath: backupFileA,
                vendorDir: pathsB.vendorDir,
                overridePath: pathsB.filePath,
                existing: ExistingOverrideInfo(path: pathsB.filePath, exists: false),
                overridesRoot: overridesRoot,
                backupRoot: backupRoot
            )
        )

        // 2) Backup renamed to match Model B filename, but internal plist has Model A's DisplayProductID -> MUST throw
        let spoofedFileB = "\(bkDirA)/DisplayProductID-999.20240101-094820.plist"
        try validBytesA.write(to: URL(fileURLWithPath: spoofedFileB))
        XCTAssertThrowsError(
            try PrivilegedExecutor.buildRestoreBackupPlan(
                backupFilePath: spoofedFileB,
                vendorDir: pathsB.vendorDir,
                overridePath: pathsB.filePath,
                existing: ExistingOverrideInfo(path: pathsB.filePath, exists: false),
                overridesRoot: overridesRoot,
                backupRoot: backupRoot
            )
        )

        // 3) Corrupt non-plist backup file -> MUST throw
        let corruptFileA = "\(bkDirA)/DisplayProductID-bcd.20240101-095959.plist"
        try Data("corrupted-not-xml".utf8).write(to: URL(fileURLWithPath: corruptFileA))
        XCTAssertThrowsError(
            try PrivilegedExecutor.buildRestoreBackupPlan(
                backupFilePath: corruptFileA,
                vendorDir: pathsA.vendorDir,
                overridePath: pathsA.filePath,
                existing: ExistingOverrideInfo(path: pathsA.filePath, exists: false),
                overridesRoot: overridesRoot,
                backupRoot: backupRoot
            )
        )

        // 4) Markerless valid backup for Model A -> succeeds end-to-end and matches bytes
        let dispA = ExternalDisplay(name: "Test UltraWide", vendorID: 0x1a2b, productID: 0x0bcd)
        let snapA = OverrideStore.loadExisting(at: pathsA.filePath)
        let restored = PrivilegedExecutor.restoreBackup(
            backupFilePath: backupFileA,
            display: dispA,
            expectedExisting: snapA,
            allowForce: false,
            overridesRoot: overridesRoot,
            backupRoot: backupRoot,
            adminRunner: runPlanInTempSandbox
        )
        XCTAssertTrue(restored.succeeded, restored.message)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: pathsA.filePath)), validBytesA)

        // 5) Synthetic multi-entry markerless backup (mirrors third-party 3-key plist without host dependency)
        let syntheticEntries = (0..<51).flatMap { idx -> [Data] in
            let w = 1720 + idx * 32
            let h = 720 + idx * 14
            return [
                ScaleResolutionCodec.encodePlain(width: w * 2, height: h * 2),
                ScaleResolutionCodec.encodeHiDPI(backingWidth: w * 2, backingHeight: h * 2)
            ]
        }
        let syntheticMarkerless = try ScaleResolutionCodec.serializeXMLPlist([
            "DisplayVendorID": 0x1a2b,
            "DisplayProductID": 0x0bcd,
            "scale-resolutions": syntheticEntries
        ])
        XCTAssertNoThrow(
            try OverrideStore.validateBackupPlistData(syntheticMarkerless, expectedVendorID: 0x1a2b, expectedProductID: 0x0bcd)
        )
    }

    // MARK: - Scenario 3: Dual Same-Model Monitors (120 & 121)

    @MainActor
    func testScenario3_DualSameModelMonitorsDistinctIDsAndAmbiguityGuard() {
        let sp = [
            ExternalDisplay(name: "Test UltraWide", vendorID: 0x1a2b, productID: 0xbcd),
            ExternalDisplay(name: "Test UltraWide", vendorID: 0x1a2b, productID: 0xbcd)
        ]

        // Case A: No serial numbers -> distinct CG IDs (120, 121), distinct SwiftUI IDs, marked ambiguous -> blocks live switch
        let cgNoSerial = StatefulMockGraphics(
            externals: [
                CGExternalDisplayInfo(id: 120, vendor: 0x1a2b, model: 0xbcd, serialNumber: 0),
                CGExternalDisplayInfo(id: 121, vendor: 0x1a2b, model: 0xbcd, serialNumber: 0)
            ],
            modesByID: [120: [mode2752, mode3008], 121: [mode2752, mode3008]],
            currentByID: [120: mode2752, 121: mode2752]
        )
        let mergedAmbiguous = DisplayDetector.mergeDisplays(
            sp: sp, io: [], cgExternals: cgNoSerial.externals, cgService: cgNoSerial, connectionMappingProvider: { [:] }
        )
        XCTAssertEqual(mergedAmbiguous.count, 2)
        XCTAssertEqual(Set(mergedAmbiguous.compactMap(\.cgDisplayID)), Set([120, 121]))
        XCTAssertNotEqual(mergedAmbiguous[0].id, mergedAmbiguous[1].id)
        XCTAssertTrue(mergedAmbiguous.allSatisfy(\.sharesModelWithSibling))
        XCTAssertTrue(mergedAmbiguous.allSatisfy(\.isCGMappingAmbiguous))

        let vm = AppViewModel(
            cgService: cgNoSerial,
            detector: { _ in (mergedAmbiguous, []) },
            overridesRoot: overridesRoot,
            backupRoot: backupRoot,
            checkKnownTools: false,
            userDefaults: defaults,
            autoRefreshOnInit: false
        )
        vm.displays = mergedAmbiguous
        vm.selectedDisplayID = mergedAmbiguous[0].id
        vm.switchToMode(mode3008)
        XCTAssertTrue(cgNoSerial.switchCalls.isEmpty, "Must block live switch when multi-monitor mapping is ambiguous!")
        XCTAssertNotNil(vm.errorBanner)

        // Case B: Distinct serial numbers -> exact 1:1 match, NOT ambiguous, switches target screen cleanly
        let spWithSerials = [
            ExternalDisplay(name: "Test UltraWide", vendorID: 0x1a2b, productID: 0xbcd, serialNumber: 2002),
            ExternalDisplay(name: "Test UltraWide", vendorID: 0x1a2b, productID: 0xbcd, serialNumber: 1001)
        ]
        let cgWithSerials = StatefulMockGraphics(
            externals: [
                CGExternalDisplayInfo(id: 120, vendor: 0x1a2b, model: 0xbcd, serialNumber: 1001),
                CGExternalDisplayInfo(id: 121, vendor: 0x1a2b, model: 0xbcd, serialNumber: 2002)
            ],
            modesByID: [120: [mode2752, mode3008], 121: [mode2752, mode3008]],
            currentByID: [120: mode2752, 121: mode2752]
        )
        let mergedExact = DisplayDetector.mergeDisplays(
            sp: spWithSerials, io: [], cgExternals: cgWithSerials.externals, cgService: cgWithSerials, connectionMappingProvider: { [:] }
        )
        XCTAssertEqual(mergedExact[0].cgDisplayID, 121) // serial 2002 -> ID 121
        XCTAssertEqual(mergedExact[1].cgDisplayID, 120) // serial 1001 -> ID 120
        XCTAssertTrue(mergedExact.allSatisfy { !$0.isCGMappingAmbiguous })
    }

    // MARK: - Scenario 4: .forAppOnly Trial, Missing Previous Abort, .permanently Only on Confirm, Timeout/Cancel/Quit Revert

    @MainActor
    func testScenario4_TrialForAppOnlyConfirmPermanentAndTimeoutCancelQuitReverts() async {
        let disp = ExternalDisplay(name: "Test UltraWide", vendorID: 0x1a2b, productID: 0xbcd, cgDisplayID: 3)
        let cg = StatefulMockGraphics(
            externals: [CGExternalDisplayInfo(id: 3, vendor: 0x1a2b, model: 0xbcd)],
            modesByID: [3: [mode2752, mode3008]],
            currentByID: [3: nil] // Start with nil currentMode to verify abort!
        )

        let vm = AppViewModel(
            cgService: cg,
            detector: { _ in ([disp], []) },
            overridesRoot: overridesRoot,
            backupRoot: backupRoot,
            checkKnownTools: false,
            userDefaults: defaults,
            autoRefreshOnInit: false,
            revertCountdownSeconds: 2,
            revertTickNanoseconds: 35_000_000
        )
        vm.displays = [disp]
        vm.selectedDisplayID = disp.id

        // 1) Missing previous mode -> MUST abort without calling switchMode
        vm.switchToMode(mode3008)
        XCTAssertTrue(cg.switchCalls.isEmpty)
        XCTAssertNil(vm.pendingRevert)
        XCTAssertNotNil(vm.errorBanner)

        // 2) Trial switch uses .forAppOnly, confirm uses .permanently
        cg.withLock { $0.currentByID[3] = mode2752 }
        vm.switchToMode(mode3008)
        XCTAssertEqual(cg.switchCalls.count, 1)
        XCTAssertEqual(cg.switchCalls.last?.persistence, .forAppOnly)
        XCTAssertNotNil(vm.pendingRevert)

        vm.confirmPendingSwitch()
        XCTAssertEqual(cg.switchCalls.count, 2)
        XCTAssertEqual(cg.switchCalls.last?.persistence, .permanently)
        XCTAssertEqual(cg.switchCalls.last?.target, mode3008)
        XCTAssertNil(vm.pendingRevert)

        // 3) Unanswered timeout reverts back to previous mode
        vm.switchToMode(mode2752)
        XCTAssertEqual(vm.pendingRevert?.previousMode, mode3008)
        try? await Task.sleep(nanoseconds: 140_000_000)
        XCTAssertNil(vm.pendingRevert)
        XCTAssertEqual(cg.currentMode(for: 3), mode3008)

        // 4) Quit before confirmation synchronously reverts back to previous mode
        vm.switchToMode(mode2752)
        XCTAssertEqual(cg.currentMode(for: 3), mode2752)
        vm.prepareForTermination()
        XCTAssertNil(vm.pendingRevert)
        XCTAssertEqual(cg.currentMode(for: 3), mode3008)
    }

    // MARK: - Scenario 5: Revert Failure Preserves Recovery Info Across Refresh & Hotplug Reconnect Retry

    @MainActor
    func testScenario5_RevertFailurePreservesBannerAndHotplugUpdatesDisplayIDForRetry() async {
        let center = NotificationCenter()
        let notifName = Notification.Name("TestScreenParamsChanged")
        let dispInitial = ExternalDisplay(
            name: "Test UltraWide", vendorID: 0x1a2b, productID: 0xbcd,
            nativeResolution: Resolution(3440, 1440), cgDisplayID: 3
        )
        let cg = StatefulMockGraphics(
            externals: [CGExternalDisplayInfo(id: 3, vendor: 0x1a2b, model: 0xbcd)],
            modesByID: [3: [mode2752, mode3008], 7: [mode2752, mode3008]],
            currentByID: [3: mode2752, 7: mode3008],
            nativeByID: [3: Resolution(3440, 1440), 7: Resolution(3440, 1440)]
        )

        final class DetectorBox: @unchecked Sendable {
            let lock = NSLock()
            var list: [ExternalDisplay]
            init(_ list: [ExternalDisplay]) { self.list = list }
        }
        let box = DetectorBox([dispInitial])

        let vm = AppViewModel(
            cgService: cg,
            detector: { _ in
                box.lock.lock()
                defer { box.lock.unlock() }
                return (box.list, [])
            },
            overridesRoot: overridesRoot,
            backupRoot: backupRoot,
            checkKnownTools: false,
            userDefaults: defaults,
            notificationCenter: center,
            screenChangeNotificationName: notifName,
            autoRefreshOnInit: false,
            revertCountdownSeconds: 10,
            revertTickNanoseconds: 1_000_000_000,
            hotplugDebounceNanoseconds: 15_000_000
        )
        await vm.refreshAll()

        // Switch 2752 -> 3008, then inject failure into revert
        vm.switchToMode(mode3008)
        XCTAssertNotNil(vm.pendingRevert)
        cg.withLock { $0.failNextSwitchError = DisplaySwitchError.configurationFailed(stage: "complete", code: -1000) }

        vm.revertPendingSwitch()

        // Wait for background refreshAll triggered on revert failure
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(vm.pendingRevert?.revertFailed, true, "Pending recovery state MUST NOT be cleared on failure!")
        XCTAssertEqual(vm.pendingRevert?.previousMode, mode2752)
        XCTAssertNotNil(vm.errorBanner, "Error banner MUST NOT be wiped by refreshAll!")

        // Simulate monitor unplug + reconnect under new CGDirectDisplayID = 7 while pendingRevert is active
        let dispReconnected = ExternalDisplay(
            name: "Test UltraWide", vendorID: 0x1a2b, productID: 0xbcd,
            nativeResolution: Resolution(3440, 1440), cgDisplayID: 7
        )
        box.lock.withLock {
            box.list = [dispReconnected]
        }
        cg.withLock {
            $0.externals = [CGExternalDisplayInfo(id: 7, vendor: 0x1a2b, model: 0xbcd)]
        }
        center.post(name: notifName, object: nil)
        try? await Task.sleep(nanoseconds: 80_000_000)

        XCTAssertEqual(vm.pendingRevert?.displayID, 7, "Hotplug during pendingRevert must update target CGDirectDisplayID!")

        // Retry revert -> now succeeds on new displayID 7!
        vm.revertPendingSwitch()
        XCTAssertNil(vm.pendingRevert)
        XCTAssertNil(vm.errorBanner)
        XCTAssertEqual(cg.currentMode(for: 7), mode2752)
    }

    // MARK: - Scenario 6: Disabled Targets Excluded from VerifyReport

    @MainActor
    func testScenario6_UncheckedTargetExcludedFromVerifySuccessAndTrackedAsDisabled() async throws {
        let disp = ExternalDisplay(
            name: "Test UltraWide", vendorID: 0x1a2b, productID: 0xbcd,
            nativeResolution: Resolution(3440, 1440), cgDisplayID: 3
        )
        let mode2560 = DisplayModeInfo(
            width: 2560, height: 1080, pixelWidth: 5120, pixelHeight: 2160,
            refreshRate: 100, ioFlags: 3, isUsableForDesktopGUI: true
        )

        // Installed file on disk has 3 targets (2560, 2752, 3008)
        let paths = OverrideStore.overridePaths(vendorID: 0x1a2b, productID: 0xbcd, root: overridesRoot)
        try FileManager.default.createDirectory(atPath: paths.vendorDir, withIntermediateDirectories: true)
        let installedTargets = [Resolution(2560, 1080), Resolution(2752, 1152), Resolution(3008, 1260)]
        let entries = ScaleResolutionCodec.buildEntries(targets: installedTargets, native: Resolution(3440, 1440))
        try ScaleResolutionCodec.serializeXMLPlist(
            ScaleResolutionCodec.buildPlistDictionary(display: disp, entries: entries, targets: installedTargets)
        ).write(to: URL(fileURLWithPath: paths.filePath))

        let cg = StatefulMockGraphics(
            externals: [CGExternalDisplayInfo(id: 3, vendor: 0x1a2b, model: 0xbcd)],
            modesByID: [3: [mode2560, mode2752, mode3008, modeNative]],
            currentByID: [3: mode3008],
            nativeByID: [3: Resolution(3440, 1440)]
        )

        let vm = AppViewModel(
            cgService: cg,
            detector: { _ in ([disp], []) },
            overridesRoot: overridesRoot,
            backupRoot: backupRoot,
            checkKnownTools: false,
            userDefaults: defaults,
            autoRefreshOnInit: false
        )
        await vm.refreshAll()

        // Initially 4 targets enabled -> 3328x1392 is MISS, installedMatchesSelected is false
        XCTAssertEqual(vm.verifyReport?.targetResults.count, 4)
        XCTAssertEqual(vm.verifyReport?.allTargetsExposed, false)
        XCTAssertEqual(vm.verifyReport?.installedMatchesSelected, false)

        // Uncheck 3328x1392 -> VerifyReport immediately updates to 3 enabled targets (all OK!) + 1 disabled
        let idx3328 = try XCTUnwrap(vm.targets.firstIndex { $0.resolution == Resolution(3328, 1392) })
        vm.targets[idx3328].isEnabled = false

        XCTAssertEqual(vm.enabledTargetResolutions.count, 3)
        XCTAssertEqual(vm.verifyReport?.targetResults.count, 3)
        XCTAssertEqual(vm.verifyReport?.allTargetsExposed, true)
        XCTAssertEqual(vm.verifyReport?.disabledTargets, [Resolution(3328, 1392)])
        XCTAssertEqual(vm.verifyReport?.installedMatchesSelected, true)
    }

    @MainActor
    private func trial(_ serial: UInt32 = 0) -> (AppViewModel, StatefulMockGraphics) {
        let d = ExternalDisplay(name: "Trial", vendorID: 1, productID: 2, cgDisplayID: 3,
                                serialNumber: serial == 0 ? nil : serial)
        let cg = StatefulMockGraphics(
            externals: [.init(id: 3, vendor: 1, model: 2, serialNumber: serial)],
            currentByID: [3: modeNative]
        )
        let vm = AppViewModel(cgService: cg, detector: { _ in ([d], []) },
            overridesRoot: overridesRoot, backupRoot: backupRoot, checkKnownTools: false,
            userDefaults: defaults, autoRefreshOnInit: false)
        vm.displays = [d]
        vm.selectedDisplayID = d.id
        return (vm, cg)
    }

    @MainActor
    func testFailedSecondTrialClearsFirstConfirmation() {
        let (vm, cg) = trial()
        vm.switchToMode(mode2752)
        cg.withLock { $0.skipNextSwitch = true }
        vm.switchToMode(mode3008)
        XCTAssertEqual(cg.currentMode(for: 3), modeNative)
        XCTAssertNil(vm.pendingRevert)
        vm.confirmPendingSwitch()
        XCTAssertFalse(cg.switchCalls.contains { $0.persistence == .permanently })
    }

    @MainActor
    func testRollbackMismatchKeepsRecoveryOnly() {
        let (vm, cg) = trial()
        vm.switchToMode(mode2752)
        cg.withLock { $0.skipApplyingModeOnSwitch = true }
        vm.switchToMode(mode3008)
        XCTAssertEqual(vm.pendingRevert?.previousMode, modeNative)
        XCTAssertEqual(vm.pendingRevert?.revertFailed, true)
        vm.confirmPendingSwitch()
        XCTAssertFalse(cg.switchCalls.contains { $0.persistence == .permanently })
    }

    @MainActor
    func testReusedIDCannotConfirmRestoreOrTerminateOnAnotherDisplay() {
        for other in [
            CGExternalDisplayInfo(id: 3, vendor: 9, model: 2, serialNumber: 88),
            CGExternalDisplayInfo(id: 3, vendor: 1, model: 2, serialNumber: 99),
            CGExternalDisplayInfo(id: 3, vendor: 1, model: 2)
        ] {
            let (vm, cg) = trial(88)
            vm.switchToMode(mode2752)
            cg.withLock { $0.externals = [other] }
            vm.confirmPendingSwitch()
            vm.revertPendingSwitch()
            XCTAssertEqual(vm.pendingRevert?.revertFailed, true)
            vm.prepareForTermination()
            XCTAssertEqual(cg.switchCalls.count, 1)
        }
    }

    @MainActor
    func testNoSwitchWhileApplyingOrUnknownIdentity() {
        let (vm, cg) = trial()
        vm.isApplying = true
        vm.switchToMode(mode2752)
        vm.isApplying = false
        vm.displays = [ExternalDisplay(name: "unknown", cgDisplayID: 3)]
        vm.switchToMode(mode3008)
        XCTAssertTrue(cg.switchCalls.isEmpty)
    }

    @MainActor
    func testRefreshReadsEachModeOnceAndUsesSnapshotForTargetChanges() async throws {
        let (vm, cg) = trial()
        await vm.refreshAll()
        let path = try XCTUnwrap(vm.existingOverride?.path)
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: path).deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("changed".utf8).write(to: URL(fileURLWithPath: path))
        vm.targets[0].isEnabled.toggle()
        XCTAssertEqual(vm.verifyReport?.existing, vm.existingOverride)
        XCTAssertEqual(cg.modeReads, 1)
        XCTAssertEqual(cg.currentReads, 1)
    }

    @MainActor
    func testNotificationBurstProducesOneRefresh() async throws {
        let center = NotificationCenter()
        let name = Notification.Name("Burst")
        let cg = StatefulMockGraphics()
        let vm = AppViewModel(cgService: cg, detector: { _ in
            cg.withLock { $0.detections += 1 }
            return ([], [])
        }, userDefaults: defaults, notificationCenter: center, screenChangeNotificationName: name,
            autoRefreshOnInit: false, hotplugDebounceNanoseconds: 40_000_000)
        await Task.yield()
        for _ in 0..<6 {
            center.post(name: name, object: nil)
            try await Task.sleep(for: .milliseconds(4))
        }
        try await Task.sleep(for: .milliseconds(310))
        XCTAssertEqual(cg.withLock { $0.detections }, 1)
        XCTAssertFalse(vm.isLoading)
    }

    @MainActor
    func testSettingsDeduplicateAndRejectUnsupportedFlag() throws {
        let item = TargetResolutionItem(resolution: Resolution(3008, 1260), isEnabled: false)
        let bad = TargetResolutionItem(resolution: Resolution(Int.max, -1))
        defaults.set(try JSONEncoder().encode([item, item, bad]), forKey: "hidpi.override.targets.v1")
        defaults.set(88, forKey: "hidpi.override.flag1.v1")
        let (vm, _) = trial()
        XCTAssertEqual(vm.targets, [item])
        XCTAssertEqual(vm.flag1, HiDPIConstants.defaultFlag1)
    }

    func testBackupPathsCannotCollideWithinOneSecond() throws {
        let file = OverrideStore.overridePaths(vendorID: 1, productID: 2, root: overridesRoot).filePath
        let date = Date()
        let first = OverrideStore.backupPaths(for: file, backupRoot: backupRoot, date: date)
        let second = OverrideStore.backupPaths(for: file, backupRoot: backupRoot, date: date)
        XCTAssertNotEqual(first.backupFile, second.backupFile)
    }

    func testSerialFormatsAndUnmatchedSiblings() throws {
        let rows: [[String: Any]] = ["1234", "0x4d2", 1234, "4d2"].map {
            ["_name":"Test", "_spdisplays_display-serial-number": $0]
        }
        let json = try JSONSerialization.data(withJSONObject: ["SPDisplaysDataType": [["spdisplays_ndrvs":rows]]])
        let sp = try DisplayDetector.parseSystemProfilerJSON(json)
        XCTAssertEqual(sp.compactMap(\.serialNumber), [1234, 1234, 1234, 1234])
        let a = ExternalDisplay(name: "Test", vendorID: 1, productID: 2, serialNumber: 11)
        let b = ExternalDisplay(name: "Test", vendorID: 1, productID: 2, serialNumber: 22)
        let io = DisplayDetector.mergeDisplays(sp: [a], io: [a,b], cgExternals: [], cgService: nil) { [:] }
        XCTAssertEqual(io.compactMap(\.serialNumber), [11,22])
        let merged = DisplayDetector.mergeDisplays(sp: [a], io: [], cgExternals: [
            .init(id: 4, vendor: 1, model: 2, serialNumber: 22),
            .init(id: 3, vendor: 1, model: 2, serialNumber: 11)
        ], cgService: nil) { [:] }
        XCTAssertEqual(merged.compactMap(\.cgDisplayID), [3,4])
        XCTAssertTrue(merged.allSatisfy { !$0.isCGMappingAmbiguous })
    }

    @MainActor
    func testCorruptAndValidDefaults() throws {
        let key = "hidpi.override.flag1.v1"
        let valid = TargetResolutionItem(resolution: Resolution(2752, 1152))
        defaults.set(try JSONEncoder().encode([valid]), forKey: "hidpi.override.targets.v1")
        for value: Any in [-1, Int(UInt32.max) + 1, true, 1.5, "invalid"] {
            defaults.set(value, forKey: key)
            let (vm, _) = trial()
            XCTAssertEqual(vm.flag1, HiDPIConstants.defaultFlag1)
            XCTAssertEqual(vm.targets, [valid])
        }
        defaults.set(1, forKey: key)
        let (vm, _) = trial()
        XCTAssertEqual(vm.flag1, 1)
    }

    func testNumericOnlyHexSerialResolvesAgainstLiveHardware() throws {
        let json = """
        {"SPDisplaysDataType":[{"spdisplays_ndrvs":[{"_name":"Test","_spdisplays_display-serial-number":"1234"}]}]}
        """
        let sp = try DisplayDetector.parseSystemProfilerJSON(Data(json.utf8))
        for serial: UInt32 in [0x1234, 1234] {
            let rows = DisplayDetector.mergeDisplays(
                sp: sp, io: [.init(name: "Test", vendorID: 1, productID: 2, serialNumber: serial)],
                cgExternals: [.init(id: 7, vendor: 1, model: 2, serialNumber: serial)], cgService: nil
            ) { [:] }
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows.first?.serialNumber, serial)
            XCTAssertEqual(rows.first?.cgDisplayID, 7)
            XCTAssertEqual(rows.first?.isCGMappingAmbiguous, false)
        }
    }

    func testPreferredModesPreserveFlagsAndSelectDeterministically() {
        func plain(_ rate: Double, flags: UInt32) -> DisplayModeInfo {
            .init(width: 3440, height: 1440, pixelWidth: 3440, pixelHeight: 1440,
                  refreshRate: rate, ioFlags: flags, isUsableForDesktopGUI: true)
        }
        let other = plain(100, flags: 3)
        let slow = plain(50, flags: 3)
        XCTAssertFalse(modeNative.matches(other))
        XCTAssertTrue(other.matches(plain(100.02, flags: 3)))
        XCTAssertFalse(other.matches(plain(100.1, flags: 3)))
        for list in [[other, slow, modeNative], [modeNative, other, slow]] {
            XCTAssertEqual(DisplayModeInfo.preferredModes(list, current: nil), [modeNative, slow])
            XCTAssertEqual(DisplayModeInfo.preferredModes(list, current: other), [other, slow])
        }
    }

    @MainActor
    func testPreviewTracksExposedModesAndPlistChanges() async {
        let (vm, cg) = trial()
        let large = DisplayModeInfo(width: 3328, height: 1392, pixelWidth: 6656, pixelHeight: 2784,
                                    refreshRate: 100, ioFlags: 3, isUsableForDesktopGUI: true)
        cg.withLock { $0.modesByID[3] = [large] }
        await vm.refreshAll()
        XCTAssertEqual(vm.targetValidations[large.logicalResolution]?.isOK, true)
        let commands = vm.previewCommandLines
        let xml = vm.previewPlistXML
        vm.targets[0].isEnabled = false
        XCTAssertEqual(vm.previewDecodedEntries.count, 6)
        XCTAssertNotEqual(xml, vm.previewPlistXML)
        XCTAssertEqual(vm.previewCommandLines, commands)
        cg.withLock { $0.modesByID[3] = [] }
        await vm.refreshAll()
        XCTAssertEqual(vm.targetValidations[large.logicalResolution]?.isOK, false)
    }

    func testBackupCollisionAndUnexpectedSiblingDuringRevert() throws {
        let disp = ExternalDisplay(name: "Test", vendorID: 1, productID: 2)
        let paths = OverrideStore.overridePaths(vendorID: 1, productID: 2, root: overridesRoot)
        let file = URL(fileURLWithPath: paths.filePath)
        let sibling = file.deletingLastPathComponent().appendingPathComponent(".DS_Store")
        try FileManager.default.createDirectory(atPath: paths.vendorDir, withIntermediateDirectories: true)
        let original = Data("original".utf8)
        let other = Data("unrelated".utf8)
        try original.write(to: file)
        let existing = OverrideStore.loadExisting(at: file.path)
        let rejected = PrivilegedExecutor.revertOverride(
            display: disp, expectedExisting: existing, allowForce: true,
            overridesRoot: overridesRoot, backupRoot: backupRoot
        ) { plan in
            let target = URL(fileURLWithPath: plan.backupFilePath!)
            do {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try other.write(to: target)
            } catch { XCTFail("\(error)") }
            return runPlanInTempSandbox(plan)
        }
        XCTAssertFalse(rejected.succeeded)
        XCTAssertEqual(try Data(contentsOf: file), original)
        let collision = try XCTUnwrap(rejected.backupFilePath)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: collision)), other)

        let result = PrivilegedExecutor.revertOverride(
            display: disp, expectedExisting: existing, allowForce: true,
            overridesRoot: overridesRoot, backupRoot: backupRoot
        ) { plan in
            do { try other.write(to: sibling) } catch { XCTFail("\(error)") }
            return runPlanInTempSandbox(plan)
        }
        XCTAssertTrue(result.succeeded, result.message)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(try Data(contentsOf: sibling), other)
        let backup = try XCTUnwrap(result.backupFilePath)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: backup)), original)
    }

    func testDiskChangedWhileWaitingForAuthentication() throws {
        let display = ExternalDisplay(name: "Test", vendorID: 1, productID: 2)
        let paths = OverrideStore.overridePaths(vendorID: 1, productID: 2, root: overridesRoot)
        let file = URL(fileURLWithPath: paths.filePath)
        try FileManager.default.createDirectory(atPath: paths.vendorDir, withIntermediateDirectories: true)
        try Data("before".utf8).write(to: file)
        let replacement = Data("after".utf8)
        let result = PrivilegedExecutor.revertOverride(
            display: display, expectedExisting: OverrideStore.loadExisting(at: file.path),
            allowForce: true, overridesRoot: overridesRoot, backupRoot: backupRoot
        ) { plan in
            do { try replacement.write(to: file) } catch { XCTFail("\(error)") }
            return runPlanInTempSandbox(plan)
        }
        XCTAssertFalse(result.succeeded)
        XCTAssertEqual(try Data(contentsOf: file), replacement)
    }

    func testProcessRunnerLargeOutputAndTimeout() {
        let data = Data(repeating: 97, count: 512 * 1024)
        let echo = ProcessRunner.run(executable: "/bin/cat", arguments: [], stdin: data, timeout: 4)
        XCTAssertEqual(echo.exitCode, 0)
        XCTAssertEqual(echo.stdout, data)
        let slow = ProcessRunner.run(executable: "/bin/sleep", arguments: ["3"], timeout: 0.08)
        XCTAssertTrue(slow.timedOut)
        XCTAssertEqual(slow.exitCode, 124)
    }

    func testBooleanVendorIDCannotPassAsIntegerOne() throws {
        let bytes = try ScaleResolutionCodec.serializeXMLPlist([
            "DisplayVendorID": true, "DisplayProductID": 2, "scale-resolutions": [Data(repeating: 0, count: 8)]
        ])
        XCTAssertThrowsError(try OverrideStore.validateBackupPlistData(bytes, expectedVendorID: 1, expectedProductID: 2))
    }

    @MainActor
    func testRefreshLosingSerialPausesTrialEvenOnSameCGID() async {
        let cg = StatefulMockGraphics(
            externals: [.init(id: 3, vendor: 1, model: 2, serialNumber: 88)],
            currentByID: [3: modeNative]
        )
        let updated = ExternalDisplay(name: "Test", vendorID: 1, productID: 2, cgDisplayID: 3)
        let vm = AppViewModel(cgService: cg, detector: { _ in ([updated], []) },
            overridesRoot: overridesRoot, backupRoot: backupRoot, checkKnownTools: false,
            userDefaults: defaults, autoRefreshOnInit: false)
        vm.displays = [ExternalDisplay(name: "Test", vendorID: 1, productID: 2, cgDisplayID: 3, serialNumber: 88)]
        vm.switchToMode(mode2752)
        cg.withLock { $0.externals = [.init(id: 3, vendor: 1, model: 2)] }
        await vm.refreshAll()
        XCTAssertEqual(vm.pendingRevert?.isDeviceDisconnected, true)
        XCTAssertEqual(vm.pendingRevert?.revertFailed, true)
        XCTAssertFalse(vm.canApply)
        vm.confirmPendingSwitch()
        vm.prepareForTermination()
        XCTAssertEqual(cg.switchCalls.count, 1)
    }

    @MainActor
    func testChangedFlagsPreventStaleConfirmation() {
        let (vm, cg) = trial()
        vm.switchToMode(mode2752)
        let replacement = DisplayModeInfo(width: 2752, height: 1152, pixelWidth: 5504, pixelHeight: 2304,
                                          refreshRate: 100, ioFlags: 1, isUsableForDesktopGUI: true)
        cg.withLock { $0.currentByID[3] = replacement }
        vm.confirmPendingSwitch()
        XCTAssertFalse(cg.switchCalls.contains { $0.persistence == .permanently })
        XCTAssertNotNil(vm.errorBanner)
        vm.revertPendingSwitch()
        XCTAssertEqual(cg.currentMode(for: 3), modeNative)
    }

    func testRestoreUsesValidatedBytesAfterSourceChanges() throws {
        let display = ExternalDisplay(name: "Test", vendorID: 1, productID: 2)
        let path = OverrideStore.overridePaths(vendorID: 1, productID: 2, root: overridesRoot).filePath
        let backup = OverrideStore.backupPaths(for: path, backupRoot: backupRoot)
        try FileManager.default.createDirectory(atPath: backup.backupDir, withIntermediateDirectories: true)
        let source = URL(fileURLWithPath: backup.backupFile)
        let bytes = try ScaleResolutionCodec.serializeXMLPlist([
            "DisplayVendorID": 1, "DisplayProductID": 2,
            "scale-resolutions": [ScaleResolutionCodec.encodePlain(width: 3440, height: 1440)]
        ])
        try bytes.write(to: source)
        var stagingPath: String?
        let result = PrivilegedExecutor.restoreBackup(
            backupFilePath: source.path, display: display, expectedExisting: OverrideStore.loadExisting(at: path),
            overridesRoot: overridesRoot, backupRoot: backupRoot
        ) { plan in
            stagingPath = plan.commands.last?.dropLast().last
            do { try Data("not a plist".utf8).write(to: source) } catch { XCTFail("\(error)") }
            return runPlanInTempSandbox(plan)
        }
        XCTAssertTrue(result.succeeded, result.message)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), bytes)
        let staged = try XCTUnwrap(stagingPath)
        XCTAssertNotEqual(staged, source.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staged))
    }
}
