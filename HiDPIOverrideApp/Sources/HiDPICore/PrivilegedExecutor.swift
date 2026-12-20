// HiDPI Override — Native Apple Silicon External Display HiDPI Utility
// Copyright © 2026 HiDPI Override contributors.
// Licensed under the Apache License, Version 2.0 (see LICENSE and NOTICE).

import Darwin
import Foundation

public protocol PrivilegedExecuting: Sendable {
    func applyOverride(
        plistData: Data,
        display: ExternalDisplay,
        expectedExisting: ExistingOverrideInfo,
        allowForce: Bool
    ) -> PrivilegedResult

    func revertOverride(
        display: ExternalDisplay,
        expectedExisting: ExistingOverrideInfo,
        allowForce: Bool
    ) -> PrivilegedResult

    func restoreBackup(
        backupFilePath: String,
        display: ExternalDisplay,
        expectedExisting: ExistingOverrideInfo,
        allowForce: Bool
    ) -> PrivilegedResult
}

public struct LivePrivilegedExecutor: PrivilegedExecuting {
    public let overridesRoot: String
    public let backupRoot: String

    public init(
        overridesRoot: String = HiDPIConstants.overridesRoot,
        backupRoot: String = HiDPIConstants.backupRoot
    ) {
        self.overridesRoot = overridesRoot
        self.backupRoot = backupRoot
    }

    public func applyOverride(
        plistData: Data,
        display: ExternalDisplay,
        expectedExisting: ExistingOverrideInfo,
        allowForce: Bool
    ) -> PrivilegedResult {
        PrivilegedExecutor.applyOverride(
            plistData: plistData,
            display: display,
            expectedExisting: expectedExisting,
            allowForce: allowForce,
            overridesRoot: overridesRoot,
            backupRoot: backupRoot
        )
    }

    public func revertOverride(
        display: ExternalDisplay,
        expectedExisting: ExistingOverrideInfo,
        allowForce: Bool
    ) -> PrivilegedResult {
        PrivilegedExecutor.revertOverride(
            display: display,
            expectedExisting: expectedExisting,
            allowForce: allowForce,
            overridesRoot: overridesRoot,
            backupRoot: backupRoot
        )
    }

    public func restoreBackup(
        backupFilePath: String,
        display: ExternalDisplay,
        expectedExisting: ExistingOverrideInfo,
        allowForce: Bool
    ) -> PrivilegedResult {
        PrivilegedExecutor.restoreBackup(
            backupFilePath: backupFilePath,
            display: display,
            expectedExisting: expectedExisting,
            allowForce: allowForce,
            overridesRoot: overridesRoot,
            backupRoot: backupRoot
        )
    }
}

public enum PrivilegedExecutor {
    public static func shellQuote(_ value: String) -> String {
        if value.isEmpty { return "''" }
        let safeSet = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_@%+=:,./-")
        if value.unicodeScalars.allSatisfy({ safeSet.contains($0) }) {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func escapeForAppleScriptString(_ value: String) -> String {
        var result = value.replacingOccurrences(of: "\\", with: "\\\\")
        result = result.replacingOccurrences(of: "\"", with: "\\\"")
        result = result.replacingOccurrences(of: "\r", with: "\\r")
        result = result.replacingOccurrences(of: "\n", with: "\\n")
        return result
    }

    public static func isSymlink(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
    }

    @discardableResult
    public static func validateOverridePath(
        _ overridePath: String,
        overridesRoot: String = HiDPIConstants.overridesRoot
    ) throws -> (vendorID: Int, productID: Int) {
        guard !overridePath.contains("\0"),
              !overridesRoot.contains("\0"),
              !overridePath.hasSuffix("/"),
              !overridePath.contains("//")
        else {
            throw PrivilegedPlanError.invalidOverridePath(overridePath)
        }

        let normalizedRoot = overridesRoot.hasSuffix("/")
            ? String(overridesRoot.dropLast())
            : overridesRoot
        let prefix = normalizedRoot + "/"
        guard overridePath.hasPrefix(prefix) else {
            throw PrivilegedPlanError.invalidOverridePath(overridePath)
        }

        let relative = String(overridePath.dropFirst(prefix.count))
        let relParts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard relParts.count == 2,
              !relParts.contains(""),
              !relParts.contains("."),
              !relParts.contains(".."),
              matchesRegex(relParts[0], pattern: #"^DisplayVendorID-[0-9a-f]+$"#),
              matchesRegex(relParts[1], pattern: #"^DisplayProductID-[0-9a-f]+$"#)
        else {
            throw PrivilegedPlanError.invalidOverridePath(overridePath)
        }

        let vidHex = String(relParts[0].dropFirst("DisplayVendorID-".count))
        let pidHex = String(relParts[1].dropFirst("DisplayProductID-".count))
        guard let vid = Int(vidHex, radix: 16),
              let pid = Int(pidHex, radix: 16)
        else {
            throw PrivilegedPlanError.invalidOverridePath(overridePath)
        }

        let vendorDir = (normalizedRoot as NSString).appendingPathComponent(relParts[0])
        if isSymlink(normalizedRoot) || isSymlink(vendorDir) || isSymlink(overridePath) {
            throw PrivilegedPlanError.invalidOverridePath("\(overridePath) (symlink 거부)")
        }
        return (vid, pid)
    }

    @discardableResult
    public static func validateVendorDir(
        _ vendorDir: String,
        matchesOverridePath overridePath: String,
        overridesRoot: String = HiDPIConstants.overridesRoot
    ) throws -> (vendorID: Int, productID: Int) {
        let ids = try validateOverridePath(overridePath, overridesRoot: overridesRoot)
        let expectedVendorDir = (overridePath as NSString).deletingLastPathComponent
        guard !vendorDir.contains("\0"),
              !vendorDir.hasSuffix("/"),
              vendorDir == expectedVendorDir,
              !isSymlink(vendorDir)
        else {
            throw PrivilegedPlanError.invalidOverridePath("vendorDir 불일치: \(vendorDir)")
        }
        return ids
    }

    public static func validateBackupPath(
        _ backupFilePath: String,
        expectedVendorID: Int? = nil,
        expectedProductID: Int? = nil,
        backupRoot: String = HiDPIConstants.backupRoot
    ) throws {
        guard !backupFilePath.contains("\0"),
              !backupRoot.contains("\0"),
              !backupFilePath.hasSuffix("/"),
              !backupFilePath.contains("//")
        else {
            throw PrivilegedPlanError.invalidOverridePath("허용되지 않은 백업 경로: \(backupFilePath)")
        }

        let normalizedRoot = backupRoot.hasSuffix("/")
            ? String(backupRoot.dropLast())
            : backupRoot
        let prefix = normalizedRoot + "/"
        guard backupFilePath.hasPrefix(prefix) else {
            throw PrivilegedPlanError.invalidOverridePath("허용되지 않은 백업 경로: \(backupFilePath)")
        }

        let relative = String(backupFilePath.dropFirst(prefix.count))
        let relParts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard relParts.count == 2,
              !relParts.contains(""),
              !relParts.contains("."),
              !relParts.contains(".."),
              matchesRegex(relParts[0], pattern: #"^DisplayVendorID-[0-9a-f]+$"#),
              matchesRegex(relParts[1], pattern: #"^DisplayProductID-[0-9a-f]+\.[A-Za-z0-9._-]+\.plist$"#)
        else {
            throw PrivilegedPlanError.invalidOverridePath("허용되지 않은 백업 경로: \(backupFilePath)")
        }

        if let expectedVendorID {
            let expectedVendorComp = OverrideStore.vendorDirectoryName(expectedVendorID)
            guard relParts[0] == expectedVendorComp else {
                throw PrivilegedPlanError.invalidOverridePath(
                    "백업 VendorID 불일치 (\(relParts[0]) ≠ \(expectedVendorComp))"
                )
            }
        }

        if let expectedProductID {
            let expectedProdPrefix = "DisplayProductID-\(String(expectedProductID, radix: 16))."
            guard relParts[1].hasPrefix(expectedProdPrefix) else {
                throw PrivilegedPlanError.invalidOverridePath(
                    "백업 ProductID 불일치 (\(relParts[1]) !~ \(expectedProdPrefix)*)"
                )
            }
        }

        let backupDir = (normalizedRoot as NSString).appendingPathComponent(relParts[0])
        if isSymlink(normalizedRoot) || isSymlink(backupDir) || isSymlink(backupFilePath) {
            throw PrivilegedPlanError.invalidOverridePath("허용되지 않은 백업 경로(symlink 거부): \(backupFilePath)")
        }
    }

    public static func validateTempPlistPath(_ path: String) throws {
        guard !path.isEmpty,
              !path.contains("\0"),
              !path.hasSuffix("/"),
              !path.split(separator: "/", omittingEmptySubsequences: false).contains(".."),
              !isSymlink(path)
        else {
            throw PrivilegedPlanError.invalidOverridePath("허용되지 않은 임시 plist 경로: \(path)")
        }
    }

    private static func matchesRegex(_ value: String, pattern: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let range = NSRange(value.startIndex..., in: value)
        return regex.firstMatch(in: value, range: range)?.range == range
    }

    private static func backupPlan(
        _ path: String, ids: (vendorID: Int, productID: Int), root: String, date: Date
    ) throws -> (commands: [[String]], file: String) {
        let bp = OverrideStore.backupPaths(for: path, backupRoot: root, date: date)
        let file = bp.backupFile
        try validateBackupPath(file, expectedVendorID: ids.vendorID, expectedProductID: ids.productID, backupRoot: root)
        return ([
            ["/bin/mkdir", "-p", bp.backupDir],
            ["/bin/test", "!", "-e", file],
            ["/bin/test", "!", "-L", file],
            ["/bin/cp", "-p", "-n", path, file],
            ["/usr/bin/cmp", "-s", path, file]
        ], file)
    }

    public static func buildApplyPlan(
        tempPlistPath: String,
        vendorDir: String,
        overridePath: String,
        existing: ExistingOverrideInfo,
        overridesRoot: String = HiDPIConstants.overridesRoot,
        backupRoot: String = HiDPIConstants.backupRoot,
        date: Date = Date()
    ) throws -> PrivilegedCommandPlan {
        let ids = try validateVendorDir(vendorDir, matchesOverridePath: overridePath, overridesRoot: overridesRoot)
        try validateTempPlistPath(tempPlistPath)
        var cmds: [[String]] = []
        var backupFile: String?

        if existing.exists {
            let backup = try backupPlan(overridePath, ids: ids, root: backupRoot, date: date)
            backupFile = backup.file
            cmds = backup.commands
        } else {
            // Prevent overwriting a file that appeared unexpectedly after snapshot
            cmds.append(["/bin/test", "!", "-e", overridePath])
            cmds.append(["/bin/test", "!", "-L", overridePath])
        }

        cmds.append(["/bin/mkdir", "-p", vendorDir])
        cmds.append(["/bin/chmod", "755", vendorDir])
        cmds.append(["/usr/bin/install", "-m", "0644", "-o", "root", "-g", "wheel", tempPlistPath, overridePath])

        return PrivilegedCommandPlan(commands: cmds, backupFilePath: backupFile, targetOverridePath: overridePath)
    }

    public static func buildRevertPlan(
        vendorDir: String,
        overridePath: String,
        vendorDirContents: [String]? = nil,
        overridesRoot: String = HiDPIConstants.overridesRoot,
        backupRoot: String = HiDPIConstants.backupRoot,
        date: Date = Date()
    ) throws -> PrivilegedCommandPlan {
        let ids = try validateVendorDir(vendorDir, matchesOverridePath: overridePath, overridesRoot: overridesRoot)
        let backup = try backupPlan(overridePath, ids: ids, root: backupRoot, date: date)
        var cmds = backup.commands
        cmds.append(["/bin/rm", "-f", overridePath])

        let contents = vendorDirContents ?? (try? FileManager.default.contentsOfDirectory(atPath: vendorDir))
        let targetBase = (overridePath as NSString).lastPathComponent
        if contents == [targetBase] {
            // A sibling can appear during authentication. Directory cleanup is optional.
            cmds.append(["/bin/sh", "-c", #"/bin/rmdir "$1" 2>/dev/null || /bin/test -d "$1""#, "cleanup", vendorDir])
        }

        return PrivilegedCommandPlan(commands: cmds, backupFilePath: backup.file, targetOverridePath: overridePath)
    }

    public static func buildRestoreBackupPlan(
        backupFilePath: String,
        vendorDir: String,
        overridePath: String,
        existing: ExistingOverrideInfo,
        overridesRoot: String = HiDPIConstants.overridesRoot,
        backupRoot: String = HiDPIConstants.backupRoot,
        date: Date = Date()
    ) throws -> PrivilegedCommandPlan {
        let ids = try validateVendorDir(vendorDir, matchesOverridePath: overridePath, overridesRoot: overridesRoot)
        _ = try readBackup(backupFilePath, vendor: ids.vendorID, product: ids.productID, root: backupRoot)
        return try buildApplyPlan(
            tempPlistPath: backupFilePath, vendorDir: vendorDir, overridePath: overridePath, existing: existing,
            overridesRoot: overridesRoot, backupRoot: backupRoot, date: date
        )
    }

    private static func readBackup(_ path: String, vendor: Int, product: Int, root: String) throws -> Data {
        try validateBackupPath(path, expectedVendorID: vendor, expectedProductID: product, backupRoot: root)
        let attrs = try FileManager.default.attributesOfItem(atPath: path)
        guard attrs[.type] as? FileAttributeType == .typeRegular else {
            throw PrivilegedPlanError.invalidBackupContent("일반 파일이 아닙니다.")
        }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        try OverrideStore.validateBackupPlistData(data, expectedVendorID: vendor, expectedProductID: product)
        return data
    }

    public static func buildAppleScript(for plan: PrivilegedCommandPlan) -> String {
        let joined = plan.formattedShellLines.joined(separator: " && ")
        let escaped = escapeForAppleScriptString(joined)
        return "do shell script \"\(escaped)\" with administrator privileges"
    }

    public static func executeWithAdminPrompt(_ plan: PrivilegedCommandPlan) -> PrivilegedResult {
        let script = buildAppleScript(for: plan)
        let out = ProcessRunner.run(
            executable: "/usr/bin/osascript",
            arguments: ["-"],
            stdin: Data(script.utf8),
            timeout: 180
        )

        if out.exitCode == 0 {
            return PrivilegedResult(
                succeeded: true,
                cancelled: false,
                exitCode: 0,
                message: "관리자 명령 실행 완료",
                backupFilePath: plan.backupFilePath
            )
        }

        let errText = out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = errText.lowercased()
        let cancelled = lower.contains("user canceled") || lower.contains("-128")
        return PrivilegedResult(
            succeeded: false,
            cancelled: cancelled,
            exitCode: out.exitCode,
            message: cancelled ? "관리자 인증이 취소되었습니다." : (errText.isEmpty ? "실행 실패 (code \(out.exitCode))" : errText),
            backupFilePath: plan.backupFilePath
        )
    }

    public static func applyOverride(
        plistData: Data,
        display: ExternalDisplay,
        expectedExisting: ExistingOverrideInfo,
        allowForce: Bool = false,
        overridesRoot: String = HiDPIConstants.overridesRoot,
        backupRoot: String = HiDPIConstants.backupRoot,
        adminRunner: (PrivilegedCommandPlan) -> PrivilegedResult = executeWithAdminPrompt
    ) -> PrivilegedResult {
        perform(.install(plistData), display: display, expected: expectedExisting, allowForce: allowForce,
                overridesRoot: overridesRoot, backupRoot: backupRoot, adminRunner: adminRunner)
    }

    public static func revertOverride(
        display: ExternalDisplay,
        expectedExisting: ExistingOverrideInfo,
        allowForce: Bool = false,
        overridesRoot: String = HiDPIConstants.overridesRoot,
        backupRoot: String = HiDPIConstants.backupRoot,
        adminRunner: (PrivilegedCommandPlan) -> PrivilegedResult = executeWithAdminPrompt
    ) -> PrivilegedResult {
        perform(.remove, display: display, expected: expectedExisting, allowForce: allowForce,
                overridesRoot: overridesRoot, backupRoot: backupRoot, adminRunner: adminRunner)
    }

    public static func restoreBackup(
        backupFilePath: String,
        display: ExternalDisplay,
        expectedExisting: ExistingOverrideInfo,
        allowForce: Bool = false,
        overridesRoot: String = HiDPIConstants.overridesRoot,
        backupRoot: String = HiDPIConstants.backupRoot,
        adminRunner: (PrivilegedCommandPlan) -> PrivilegedResult = executeWithAdminPrompt
    ) -> PrivilegedResult {
        perform(.restore(backupFilePath), display: display, expected: expectedExisting, allowForce: allowForce,
                overridesRoot: overridesRoot, backupRoot: backupRoot, adminRunner: adminRunner)
    }

    private enum Action {
        case install(Data)
        case remove
        case restore(String)
    }

    private static func perform(
        _ action: Action, display: ExternalDisplay, expected: ExistingOverrideInfo, allowForce: Bool,
        overridesRoot: String, backupRoot: String, adminRunner: (PrivilegedCommandPlan) -> PrivilegedResult
    ) -> PrivilegedResult {
        func failure(_ code: Int32, _ message: String, backup: String? = nil) -> PrivilegedResult {
            PrivilegedResult(succeeded: false, exitCode: code, message: message, backupFilePath: backup)
        }
        guard let vid = display.vendorID, let pid = display.productID else {
            return failure(2, "Vendor/Product ID가 없습니다.")
        }
        let paths = OverrideStore.overridePaths(vendorID: vid, productID: pid, root: overridesRoot)
        let path = paths.filePath
        let fm = FileManager.default
        do {
            try validateOverridePath(path, overridesRoot: overridesRoot)
            let live = OverrideStore.loadExisting(at: path)
            guard live.matchesSnapshot(expected) else {
                return failure(4, "디스크의 Override가 변경되었습니다. 새로고침 후 다시 확인하세요.")
            }
            guard !live.requiresForce || allowForce else {
                return failure(3, "타 도구 또는 손상된 Override입니다. 강제 덮어쓰기 허용 여부를 확인하세요.")
            }
            guard !live.exists || live.fileData != nil else {
                return failure(1, "원본 파일을 확인할 수 없어 중단했습니다.")
            }
            let payload: Data?
            let operation: String
            switch action {
            case .install(let data):
                payload = data
                operation = "설치"
            case .restore(let source):
                payload = try readBackup(source, vendor: vid, product: pid, root: backupRoot)
                operation = "백업 복원"
            case .remove:
                guard live.exists else { return failure(1, "삭제할 Override 파일이 없습니다.") }
                payload = nil
                operation = "백업 후 삭제"
            }

            let temp = fm.temporaryDirectory.appendingPathComponent("hidpi-\(UUID().uuidString)")
            try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: temp) }
            let plan: PrivilegedCommandPlan
            if let payload {
                let staged = temp.appendingPathComponent("install.plist")
                try payload.write(to: staged, options: .withoutOverwriting)
                plan = try buildApplyPlan(
                    tempPlistPath: staged.path, vendorDir: paths.vendorDir, overridePath: path,
                    existing: live, overridesRoot: overridesRoot, backupRoot: backupRoot
                )
            } else {
                plan = try buildRevertPlan(
                    vendorDir: paths.vendorDir, overridePath: path,
                    overridesRoot: overridesRoot, backupRoot: backupRoot
                )
            }
            // Authentication may take minutes. Compare against the exact pre-prompt bytes again.
            var checks = [["/bin/test", "!", "-L", paths.vendorDir], ["/bin/test", "!", "-L", path]]
            if let original = live.fileData {
                let snapshot = temp.appendingPathComponent("original.plist")
                try original.write(to: snapshot, options: .withoutOverwriting)
                checks.append(["/usr/bin/cmp", "-s", path, snapshot.path])
            }
            let result = adminRunner(PrivilegedCommandPlan(
                commands: checks + plan.commands, backupFilePath: plan.backupFilePath, targetOverridePath: path
            ))
            guard result.succeeded else { return result }
            if let original = live.fileData {
                guard let backup = plan.backupFilePath,
                      (try? Data(contentsOf: URL(fileURLWithPath: backup))) == original else {
                    return failure(5, "백업 파일이 원본과 일치하지 않습니다.", backup: plan.backupFilePath)
                }
            }
            if let payload {
                guard (try? Data(contentsOf: URL(fileURLWithPath: path))) == payload else {
                    return failure(1, "\(operation) 후 바이트 검증 실패", backup: plan.backupFilePath)
                }
            } else if fm.fileExists(atPath: path) || isSymlink(path) {
                return failure(1, "Override 삭제를 확인하지 못했습니다.", backup: plan.backupFilePath)
            }
            return PrivilegedResult(
                succeeded: true, exitCode: 0, message: "\(operation) 및 검증 완료. 모니터 재연결 또는 재부팅 후 확인하세요.",
                backupFilePath: plan.backupFilePath
            )
        } catch {
            return failure(2, error.localizedDescription)
        }
    }
}
