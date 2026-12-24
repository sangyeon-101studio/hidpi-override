// HiDPI Override — Native Apple Silicon External Display HiDPI Utility
// Copyright © 2026 sangyeon.
// Licensed under the Apache License, Version 2.0 (see LICENSE and NOTICE).

import Foundation

public enum OverrideStore {
    public static func vendorDirectoryName(_ vendorID: Int) -> String {
        "DisplayVendorID-\(String(vendorID, radix: 16))"
    }

    public static func overridePaths(
        vendorID: Int,
        productID: Int,
        root: String = HiDPIConstants.overridesRoot
    ) -> (vendorDir: String, filePath: String) {
        let vDirName = vendorDirectoryName(vendorID)
        let pFileName = "DisplayProductID-\(String(productID, radix: 16))"
        let vendorDir = (root as NSString).appendingPathComponent(vDirName)
        let filePath = (vendorDir as NSString).appendingPathComponent(pFileName)
        return (vendorDir, filePath)
    }

    public static func backupPaths(
        for overrideFilePath: String,
        backupRoot: String = HiDPIConstants.backupRoot,
        date: Date = Date()
    ) -> (backupDir: String, backupFile: String) {
        let nsPath = overrideFilePath as NSString
        let vendorName = (nsPath.deletingLastPathComponent as NSString).lastPathComponent
        let baseName = nsPath.lastPathComponent
        let stamp = backupTimestamp(date)
        let backupDir = (backupRoot as NSString).appendingPathComponent(vendorName)
        let backupFile = (backupDir as NSString).appendingPathComponent("\(baseName).\(stamp)-\(UUID().uuidString).plist")
        return (backupDir, backupFile)
    }

    public static func backupTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: date)
    }

    public static func loadExisting(at path: String) -> ExistingOverrideInfo {
        let fm = FileManager.default
        let isLink = PrivilegedExecutor.isSymlink(path)
        guard fm.fileExists(atPath: path) || isLink else {
            return ExistingOverrideInfo(path: path, exists: false)
        }
        if isLink {
            return ExistingOverrideInfo(
                path: path,
                exists: true,
                errorMessage: "대상 경로가 심볼릭 링크입니다 (보안상 적용/복원 전 직접 확인 필요)"
            )
        }

        var modifiedAt: Date?
        var fileSize: Int64?
        if let attrs = try? fm.attributesOfItem(atPath: path) {
            guard attrs[.type] as? FileAttributeType == .typeRegular else {
                return ExistingOverrideInfo(path: path, exists: true, errorMessage: "일반 파일이 아닙니다.")
            }
            modifiedAt = attrs[.modificationDate] as? Date
            if let num = attrs[.size] as? NSNumber {
                fileSize = num.int64Value
            }
        }

        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            return ExistingOverrideInfo(
                path: path,
                exists: true,
                modifiedAt: modifiedAt,
                fileSize: fileSize,
                errorMessage: "읽기 오류: \(error.localizedDescription)"
            )
        }

        let obj: Any
        do {
            obj = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            return ExistingOverrideInfo(
                path: path,
                exists: true,
                fileData: data,
                modifiedAt: modifiedAt,
                fileSize: fileSize,
                errorMessage: "plist 파싱 실패: \(error.localizedDescription)"
            )
        }

        guard let dict = obj as? [String: Any] else {
            return ExistingOverrideInfo(
                path: path,
                exists: true,
                fileData: data,
                modifiedAt: modifiedAt,
                fileSize: fileSize,
                errorMessage: "plist 최상위가 dict가 아님"
            )
        }

        let marker = dict[HiDPIConstants.markerKey] as? [String: Any]
        let isOurs = dict[HiDPIConstants.markerKey] != nil
        let version = marker?["version"].map { "\($0)" }
        let rawEntries = (dict["scale-resolutions"] as? [Any])?.compactMap { $0 as? Data } ?? []
        let hiDPILogicals = ScaleResolutionCodec.extractHiDPILogicals(from: rawEntries)

        return ExistingOverrideInfo(
            path: path,
            exists: true,
            isOurs: isOurs,
            toolVersion: version,
            entryCount: rawEntries.count,
            hiDPILogicals: hiDPILogicals,
            fileData: data,
            modifiedAt: modifiedAt,
            fileSize: fileSize,
            errorMessage: nil
        )
    }

    public static func detectConflicts(
        display: ExternalDisplay,
        existing: ExistingOverrideInfo,
        overridesRoot: String = HiDPIConstants.overridesRoot,
        systemOverridesRoot: String = HiDPIConstants.systemOverridesRoot,
        checkTools: Bool = true
    ) -> ConflictReport {
        let hasForeign = existing.exists && !existing.isOurs
        var siblingFiles: [String] = []
        var systemPath: String?
        var otherConnectionFile: String?

        if let vid = display.vendorID, let pid = display.productID {
            let paths = overridePaths(vendorID: vid, productID: pid, root: overridesRoot)
            let targetBase = (paths.filePath as NSString).lastPathComponent
            if let items = try? FileManager.default.contentsOfDirectory(atPath: paths.vendorDir) {
                siblingFiles = items.filter { $0 != targetBase }.sorted()
            }
            if !existing.exists {
                otherConnectionFile = siblingFiles.first {
                    isOwnOverride(at: (paths.vendorDir as NSString).appendingPathComponent($0), forMonitorNamed: display.name)
                }
            }
            let sysCandidate = overridePaths(vendorID: vid, productID: pid, root: systemOverridesRoot).filePath
            if FileManager.default.fileExists(atPath: sysCandidate) {
                systemPath = sysCandidate
            }
        }

        var toolConflicts: [KnownToolConflict] = []
        if checkTools {
            let fm = FileManager.default
            for tool in HiDPIConstants.knownTools {
                let installed = tool.paths.contains { fm.fileExists(atPath: $0) }
                let running = tool.processNames.contains { procName in
                    ProcessRunner.run(executable: "/usr/bin/pgrep", arguments: ["-x", procName], timeout: 5).exitCode == 0
                }
                if installed || running {
                    toolConflicts.append(KnownToolConflict(name: tool.name, isRunning: running))
                }
            }
        }

        return ConflictReport(
            hasForeignOverride: hasForeign,
            siblingFiles: siblingFiles,
            systemOverridePath: systemPath,
            toolConflicts: toolConflicts,
            otherConnectionFile: otherConnectionFile
        )
    }

    /// True only for a readable `DisplayProductID-<hex>` file written by this tool for the same monitor name.
    private static func isOwnOverride(at path: String, forMonitorNamed name: String) -> Bool {
        let prefix = "DisplayProductID-"
        let fileName = (path as NSString).lastPathComponent
        guard !name.isEmpty, name != "Unknown",
              fileName.hasPrefix(prefix), Int(fileName.dropFirst(prefix.count), radix: 16) != nil
        else { return false }
        let info = loadExisting(at: path)
        guard info.isOurs, info.errorMessage == nil, let data = info.fileData,
              let dict = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        else { return false }
        return dict["DisplayProductName"] as? String == name
    }

    public static func validateTargets(
        _ targets: [Resolution],
        native: Resolution?,
        maxBackingWidth: Int = HiDPIConstants.defaultMaxBackingWidth,
        exposed: Set<Resolution> = []
    ) -> [TargetValidationResult] {
        targets.map { target in
            let backing = Resolution(width: target.width * 2, height: target.height * 2)
            var warnings: [String] = []

            if target.width % 2 != 0 || target.height % 2 != 0 {
                warnings.append("홀수 해상도(\(target.formatted)): 일부 스케일링에서 선명도가 떨어질 수 있음")
            }
            if backing.width > maxBackingWidth && !exposed.contains(target) {
                warnings.append("백킹 폭 \(backing.width)px > \(maxBackingWidth)px: Apple Silicon 프레임버퍼 폭 제한으로 무시될 수 있음")
            }
            if let native {
                if target.width > native.width || target.height > native.height {
                    warnings.append("논리 해상도가 네이티브 \(native.formatted)보다 큼(HiDPI 이점 없음)")
                }
                let arT = target.aspectRatio
                let arN = native.aspectRatio
                if arN > 0, abs(arT - arN) / arN > 0.02 {
                    let arTStr = String(format: "%.3f", arT)
                    let arNStr = String(format: "%.3f", arN)
                    warnings.append("화면비 \(arTStr) ≠ 네이티브 \(arNStr) (늘어남/레터박스 가능)")
                }
            }
            return TargetValidationResult(target: target, backing: backing, warnings: warnings)
        }
    }

    public static func listBackups(
        vendorID: Int,
        productID: Int,
        backupRoot: String = HiDPIConstants.backupRoot
    ) -> [BackupFileInfo] {
        let vendorDir = (backupRoot as NSString).appendingPathComponent(vendorDirectoryName(vendorID))
        let prefix = "DisplayProductID-\(String(productID, radix: 16))."
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: vendorDir) else {
            return []
        }

        let infos: [BackupFileInfo] = names
            .filter { $0.hasPrefix(prefix) && $0.hasSuffix(".plist") }
            .map { name in
                let fullPath = (vendorDir as NSString).appendingPathComponent(name)
                let attrs = try? fm.attributesOfItem(atPath: fullPath)
                let modified = attrs?[.modificationDate] as? Date
                let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                return BackupFileInfo(path: fullPath, fileName: name, modifiedAt: modified, fileSize: size)
            }

        return infos.sorted { lhs, rhs in
            let lDate = lhs.modifiedAt ?? .distantPast
            let rDate = rhs.modifiedAt ?? .distantPast
            if lDate != rDate { return lDate > rDate }
            return lhs.fileName > rhs.fileName
        }
    }

    /// Validates that a backup file is a well-formed Override plist whose `DisplayVendorID` and
    /// `DisplayProductID` match the target monitor and whose `scale-resolutions` array contains
    /// valid 8B/12B/16B binary entries. Markerless backups from prior tools are accepted as long
    /// as their model IDs and structure are valid.
    public static func validateBackupPlistData(
        _ data: Data,
        expectedVendorID: Int,
        expectedProductID: Int
    ) throws {
        guard !data.isEmpty else {
            throw PrivilegedPlanError.invalidBackupContent("백업 파일이 비어 있습니다.")
        }
        let obj: Any
        do {
            obj = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw PrivilegedPlanError.invalidBackupContent("plist 파싱 실패: \(error.localizedDescription)")
        }
        guard let dict = obj as? [String: Any] else {
            throw PrivilegedPlanError.invalidBackupContent("plist 최상위가 dict가 아닙니다.")
        }

        let actualVendor = nonBoolInt(dict["DisplayVendorID"])
        let actualProduct = nonBoolInt(dict["DisplayProductID"])
        guard actualVendor == expectedVendorID, actualProduct == expectedProductID else {
            let vStr = actualVendor.map { "0x\(String($0, radix: 16))" } ?? "없음"
            let pStr = actualProduct.map { "0x\(String($0, radix: 16))" } ?? "없음"
            let expV = "0x\(String(expectedVendorID, radix: 16))"
            let expP = "0x\(String(expectedProductID, radix: 16))"
            throw PrivilegedPlanError.invalidBackupContent(
                "모델 ID 불일치 (백업: \(vStr)/\(pStr), 대상: \(expV)/\(expP))"
            )
        }

        guard let rawList = dict["scale-resolutions"] as? [Any], !rawList.isEmpty else {
            throw PrivilegedPlanError.invalidBackupContent("유효한 scale-resolutions 배열이 없습니다.")
        }
        for element in rawList {
            guard let entryData = element as? Data,
                  entryData.count == 8 || entryData.count == 12 || entryData.count == 16
            else {
                throw PrivilegedPlanError.invalidBackupContent("scale-resolutions에 손상된 엔트리가 포함되어 있습니다.")
            }
        }
    }
}
