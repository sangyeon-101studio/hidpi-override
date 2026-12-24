import Foundation
import XCTest
@testable import HiDPICore

final class OverrideStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HiDPICoreTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    func testOverridePathsLowercaseHexWithoutLeadingZeros() {
        let paths = OverrideStore.overridePaths(vendorID: 0x1a2b, productID: 0x0bcd, root: "/Library/Displays/Contents/Resources/Overrides")
        XCTAssertEqual(paths.vendorDir, "/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-1a2b")
        XCTAssertEqual(paths.filePath, "/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-1a2b/DisplayProductID-bcd")
    }

    func testLoadExistingMissingOursForeignAndCorrupt() throws {
        let root = tempDir.appendingPathComponent("Overrides").path
        let paths = OverrideStore.overridePaths(vendorID: 0x1a2b, productID: 0xbcd, root: root)
        try FileManager.default.createDirectory(atPath: paths.vendorDir, withIntermediateDirectories: true)

        // Missing
        let missing = OverrideStore.loadExisting(at: paths.filePath)
        XCTAssertFalse(missing.exists)

        // Our file
        let display = ExternalDisplay(name: "Test UltraWide", vendorID: 0x1a2b, productID: 0xbcd)
        let entries = ScaleResolutionCodec.buildEntries(targets: [Resolution(3008, 1260)], native: Resolution(3440, 1440))
        let oursData = try ScaleResolutionCodec.serializeXMLPlist(
            ScaleResolutionCodec.buildPlistDictionary(display: display, entries: entries, targets: [Resolution(3008, 1260)])
        )
        try oursData.write(to: URL(fileURLWithPath: paths.filePath))
        let ours = OverrideStore.loadExisting(at: paths.filePath)
        XCTAssertTrue(ours.exists)
        XCTAssertTrue(ours.isOurs)
        XCTAssertEqual(ours.toolVersion, "1.0.1")
        XCTAssertEqual(ours.entryCount, 3)
        XCTAssertEqual(ours.hiDPILogicals, [Resolution(3008, 1260)])

        // Foreign file (no marker)
        let foreignDict: [String: Any] = [
            "DisplayVendorID": 6699,
            "DisplayProductID": 3021,
            "scale-resolutions": entries
        ]
        let foreignData = try ScaleResolutionCodec.serializeXMLPlist(foreignDict)
        try foreignData.write(to: URL(fileURLWithPath: paths.filePath))
        let foreign = OverrideStore.loadExisting(at: paths.filePath)
        XCTAssertTrue(foreign.exists)
        XCTAssertFalse(foreign.isOurs)
        XCTAssertNil(foreign.errorMessage)

        // Conflict report flags foreign and detects sibling file
        let siblingPath = (paths.vendorDir as NSString).appendingPathComponent("DisplayProductID-999")
        try Data().write(to: URL(fileURLWithPath: siblingPath))
        let conflict = OverrideStore.detectConflicts(
            display: display,
            existing: foreign,
            overridesRoot: root,
            systemOverridesRoot: tempDir.appendingPathComponent("Sys").path,
            checkTools: false
        )
        XCTAssertTrue(conflict.hasForeignOverride)
        XCTAssertEqual(conflict.siblingFiles, ["DisplayProductID-999"])

        // Corrupt plist
        try Data("not a valid plist".utf8).write(to: URL(fileURLWithPath: paths.filePath))
        let corrupt = OverrideStore.loadExisting(at: paths.filePath)
        XCTAssertTrue(corrupt.exists)
        XCTAssertNotNil(corrupt.errorMessage)
    }

    /// Same monitor moved from HDMI (e26) to USB-C (e25): only this tool's file for the same name counts.
    func testDetectsOwnOverrideSavedForAnotherConnection() throws {
        let root = tempDir.appendingPathComponent("Overrides").path
        let current = ExternalDisplay(name: "Test UltraWide", vendorID: 0x1a2b, productID: 0xe25)
        let other = OverrideStore.overridePaths(vendorID: 0x1a2b, productID: 0xe26, root: root)
        try FileManager.default.createDirectory(atPath: other.vendorDir, withIntermediateDirectories: true)
        let entries = ScaleResolutionCodec.buildEntries(targets: [Resolution(3008, 1260)], native: Resolution(3440, 1440))

        func write(name: String, marked: Bool, to path: String) throws {
            var dict = ScaleResolutionCodec.buildPlistDictionary(
                display: ExternalDisplay(name: name, vendorID: 0x1a2b, productID: 0xe26),
                entries: entries, targets: [Resolution(3008, 1260)]
            )
            if !marked { dict[HiDPIConstants.markerKey] = nil }
            try ScaleResolutionCodec.serializeXMLPlist(dict).write(to: URL(fileURLWithPath: path))
        }
        func detected() -> String? {
            let path = OverrideStore.overridePaths(vendorID: 0x1a2b, productID: 0xe25, root: root).filePath
            return OverrideStore.detectConflicts(
                display: current, existing: OverrideStore.loadExisting(at: path), overridesRoot: root,
                systemOverridesRoot: tempDir.appendingPathComponent("Sys").path, checkTools: false
            ).otherConnectionFile
        }

        XCTAssertNil(detected())
        try write(name: "Another Monitor", marked: true, to: other.filePath)
        XCTAssertNil(detected(), "A different monitor of the same maker must not trigger the notice")
        try write(name: "Test UltraWide", marked: false, to: other.filePath)
        XCTAssertNil(detected(), "Another tool's file must not trigger the notice")
        try write(name: "Test UltraWide", marked: true, to: other.filePath)
        XCTAssertEqual(detected(), "DisplayProductID-e26")

        // Once the current connection has its own file, the notice goes away.
        try write(name: "Test UltraWide", marked: true,
                  to: OverrideStore.overridePaths(vendorID: 0x1a2b, productID: 0xe25, root: root).filePath)
        XCTAssertNil(detected())
    }

    func testValidateTargetsWarnings() {
        let results = OverrideStore.validateTargets(
            [
                Resolution(2560, 1080),
                Resolution(3328, 1392),
                Resolution(3840, 1600),
                Resolution(2560, 1440),
                Resolution(2561, 1080)
            ],
            native: Resolution(3440, 1440),
            maxBackingWidth: 6144
        )

        XCTAssertTrue(results[0].isOK)
        XCTAssertTrue(results[1].warnings.contains { $0.contains("6656px > 6144px") })
        XCTAssertTrue(results[2].warnings.contains { $0.contains("네이티브 3440x1440보다 큼") })
        XCTAssertTrue(results[3].warnings.contains { $0.contains("화면비") })
        XCTAssertTrue(results[4].warnings.contains { $0.contains("홀수") })
    }

    func testListBackupsSortedNewestFirst() throws {
        let backupRoot = tempDir.appendingPathComponent("Backups").path
        let vDir = (backupRoot as NSString).appendingPathComponent("DisplayVendorID-1a2b")
        try FileManager.default.createDirectory(atPath: vDir, withIntermediateDirectories: true)

        let older = URL(fileURLWithPath: vDir).appendingPathComponent("DisplayProductID-bcd.20240101-001000.plist")
        let newer = URL(fileURLWithPath: vDir).appendingPathComponent("DisplayProductID-bcd.20240101-094820.plist")
        let other = URL(fileURLWithPath: vDir).appendingPathComponent("DisplayProductID-999.20240101-120000.plist")

        try Data("old".utf8).write(to: older)
        try Data("new".utf8).write(to: newer)
        try Data("other".utf8).write(to: other)

        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: older.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 200)], ofItemAtPath: newer.path)

        let list = OverrideStore.listBackups(vendorID: 0x1a2b, productID: 0xbcd, backupRoot: backupRoot)
        XCTAssertEqual(list.map(\.fileName), [
            "DisplayProductID-bcd.20240101-094820.plist",
            "DisplayProductID-bcd.20240101-001000.plist"
        ])
    }
}
