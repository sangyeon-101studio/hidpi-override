import Foundation
import XCTest
@testable import HiDPICore

final class PrivilegedCommandTests: XCTestCase {
    func testShellQuoteAndAppleScriptEscaping() {
        XCTAssertEqual(PrivilegedExecutor.shellQuote("/Library/Displays"), "/Library/Displays")
        XCTAssertEqual(PrivilegedExecutor.shellQuote("a'b c"), "'a'\\''b c'")
        XCTAssertEqual(PrivilegedExecutor.shellQuote("$HOME`id`"), "'$HOME`id`'")
        XCTAssertEqual(PrivilegedExecutor.shellQuote(""), "''")

        let escaped = PrivilegedExecutor.escapeForAppleScriptString("echo \"hi\\there\"\nnext")
        XCTAssertEqual(escaped, "echo \\\"hi\\\\there\\\"\\nnext")
    }

    func testValidateOverridePathRejectsOutsideAndTraversal() {
        XCTAssertNoThrow(
            try PrivilegedExecutor.validateOverridePath(
                "/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-1a2b/DisplayProductID-bcd"
            )
        )
        XCTAssertThrowsError(
            try PrivilegedExecutor.validateOverridePath("/System/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-1a2b/DisplayProductID-bcd")
        )
        XCTAssertThrowsError(
            try PrivilegedExecutor.validateOverridePath("/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-1a2b/../../evil")
        )
        XCTAssertThrowsError(
            try PrivilegedExecutor.validateOverridePath("/tmp/DisplayProductID-bcd")
        )
        // Bare vendor directory, trailing slash, empty component, non-hex ID, extra depth
        XCTAssertThrowsError(
            try PrivilegedExecutor.validateOverridePath("/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-1a2b")
        )
        XCTAssertThrowsError(
            try PrivilegedExecutor.validateOverridePath("/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-1a2b/DisplayProductID-bcd/")
        )
        XCTAssertThrowsError(
            try PrivilegedExecutor.validateOverridePath("/Library/Displays/Contents/Resources/Overrides//DisplayVendorID-1a2b/DisplayProductID-bcd")
        )
        XCTAssertThrowsError(
            try PrivilegedExecutor.validateOverridePath("/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-1a2b/DisplayProductID-xyz")
        )
        XCTAssertThrowsError(
            try PrivilegedExecutor.validateOverridePath("/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-1a2b/DisplayProductID-bcd/extra")
        )
        XCTAssertThrowsError(
            try PrivilegedExecutor.validateOverridePath("/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-1a2b/DisplayProductID-bcd\0")
        )
    }

    func testValidateVendorDirBackupPathAndSymlinkRejection() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("HiDPIPrivTest-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        let ovRoot = tmp.appendingPathComponent("Overrides").path
        let bkRoot = tmp.appendingPathComponent("Backups").path
        let vDir = "\(ovRoot)/DisplayVendorID-1a2b"
        let ovPath = "\(vDir)/DisplayProductID-bcd"
        try fm.createDirectory(atPath: vDir, withIntermediateDirectories: true)

        // Mismatched vendorDir must fail
        XCTAssertThrowsError(
            try PrivilegedExecutor.validateVendorDir("/tmp/other", matchesOverridePath: ovPath, overridesRoot: ovRoot)
        )
        XCTAssertNoThrow(
            try PrivilegedExecutor.validateVendorDir(vDir, matchesOverridePath: ovPath, overridesRoot: ovRoot)
        )

        // Backup path validation
        let goodBackup = "\(bkRoot)/DisplayVendorID-1a2b/DisplayProductID-bcd.20240101-094820.plist"
        XCTAssertNoThrow(try PrivilegedExecutor.validateBackupPath(goodBackup, backupRoot: bkRoot))
        XCTAssertThrowsError(try PrivilegedExecutor.validateBackupPath("/tmp/evil.plist", backupRoot: bkRoot))
        XCTAssertThrowsError(try PrivilegedExecutor.validateBackupPath("\(bkRoot)/DisplayVendorID-1a2b/../evil.plist", backupRoot: bkRoot))

        // Symlink overridePath must fail
        let realFile = tmp.appendingPathComponent("real").path
        try Data("x".utf8).write(to: URL(fileURLWithPath: realFile))
        try fm.createSymbolicLink(atPath: ovPath, withDestinationPath: realFile)
        XCTAssertThrowsError(try PrivilegedExecutor.validateOverridePath(ovPath, overridesRoot: ovRoot))

        // Symlink tempPlistPath must fail
        let linkTmp = tmp.appendingPathComponent("link.plist").path
        try fm.createSymbolicLink(atPath: linkTmp, withDestinationPath: realFile)
        XCTAssertThrowsError(try PrivilegedExecutor.validateTempPlistPath(linkTmp))
    }

    func testBuildApplyPlanWithAndWithoutExisting() throws {
        let vDir = "/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-1a2b"
        let path = "\(vDir)/DisplayProductID-bcd"
        let fixedDate = Date(timeIntervalSince1970: 1_766_191_700)

        let fresh = try PrivilegedExecutor.buildApplyPlan(
            tempPlistPath: "/tmp/test.plist",
            vendorDir: vDir,
            overridePath: path,
            existing: ExistingOverrideInfo(path: path, exists: false),
            date: fixedDate
        )
        XCTAssertNil(fresh.backupFilePath)
        XCTAssertEqual(fresh.commands.count, 5)
        XCTAssertEqual(fresh.commands[0], ["/bin/test", "!", "-e", path])
        XCTAssertEqual(fresh.commands[1], ["/bin/test", "!", "-L", path])
        XCTAssertEqual(fresh.commands.last?.first, "/usr/bin/install")

        let overwrite = try PrivilegedExecutor.buildApplyPlan(
            tempPlistPath: "/tmp/test.plist",
            vendorDir: vDir,
            overridePath: path,
            existing: ExistingOverrideInfo(path: path, exists: true),
            date: fixedDate
        )
        XCTAssertNotNil(overwrite.backupFilePath)
        XCTAssertEqual(overwrite.commands.count, 8)
        XCTAssertEqual(overwrite.commands[0][0], "/bin/mkdir")
        let backup = try XCTUnwrap(overwrite.backupFilePath)
        XCTAssertEqual(overwrite.commands[1], ["/bin/test", "!", "-e", backup])
        XCTAssertEqual(overwrite.commands[2], ["/bin/test", "!", "-L", backup])
        XCTAssertEqual(overwrite.commands[3], ["/bin/cp", "-p", "-n", path, backup])
        XCTAssertEqual(overwrite.commands[4], ["/usr/bin/cmp", "-s", path, backup])

        let script = PrivilegedExecutor.buildAppleScript(for: overwrite)
        XCTAssertTrue(script.hasPrefix("do shell script \""))
        XCTAssertTrue(script.hasSuffix("\" with administrator privileges"))
        XCTAssertTrue(script.contains(" && "))
    }

    func testBuildRevertPlanRmdirOnlyWhenSoleFile() throws {
        let vDir = "/Library/Displays/Contents/Resources/Overrides/DisplayVendorID-1a2b"
        let path = "\(vDir)/DisplayProductID-bcd"

        let sole = try PrivilegedExecutor.buildRevertPlan(
            vendorDir: vDir,
            overridePath: path,
            vendorDirContents: ["DisplayProductID-bcd"]
        )
        XCTAssertEqual(sole.commands.last?.last, vDir)
        XCTAssertTrue(sole.commands.last?.contains { $0.contains("/bin/rmdir") } == true)

        let shared = try PrivilegedExecutor.buildRevertPlan(
            vendorDir: vDir,
            overridePath: path,
            vendorDirContents: ["DisplayProductID-bcd", "DisplayProductID-123"]
        )
        XCTAssertFalse(shared.commands.joined().contains { $0.contains("/bin/rmdir") })
    }

    func testBuildRestoreBackupPlanIncludesBackupStep() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("HiDPIRestorePlanTest-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        let ovRoot = tmp.appendingPathComponent("Overrides").path
        let bkRoot = tmp.appendingPathComponent("Backups").path
        let vDir = "\(ovRoot)/DisplayVendorID-1a2b"
        let path = "\(vDir)/DisplayProductID-bcd"
        let bkVendorDir = "\(bkRoot)/DisplayVendorID-1a2b"
        try fm.createDirectory(atPath: vDir, withIntermediateDirectories: true)
        try fm.createDirectory(atPath: bkVendorDir, withIntermediateDirectories: true)

        // Markerless valid backup (mirrors real pre-existing 3-key backup)
        let entries = ScaleResolutionCodec.buildEntries(targets: [Resolution(3008, 1260)], native: Resolution(3440, 1440))
        let markerlessDict: [String: Any] = [
            "DisplayVendorID": 6699,
            "DisplayProductID": 3021,
            "scale-resolutions": entries
        ]
        let backup = "\(bkVendorDir)/DisplayProductID-bcd.20240101-001800.plist"
        try ScaleResolutionCodec.serializeXMLPlist(markerlessDict).write(to: URL(fileURLWithPath: backup))

        let plan = try PrivilegedExecutor.buildRestoreBackupPlan(
            backupFilePath: backup,
            vendorDir: vDir,
            overridePath: path,
            existing: ExistingOverrideInfo(path: path, exists: true),
            overridesRoot: ovRoot,
            backupRoot: bkRoot
        )
        XCTAssertEqual(plan.commands.count, 8)
        XCTAssertEqual(plan.commands[4][0], "/usr/bin/cmp")
        XCTAssertEqual(plan.commands.last?.dropLast().last, backup)
    }
}
