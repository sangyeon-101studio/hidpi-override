// HiDPI Override — Native Apple Silicon External Display HiDPI Utility
// Copyright © 2026 sangyeon.
// Licensed under the Apache License, Version 2.0 (see LICENSE and NOTICE).

import Foundation

// NSNumber bridges a Boolean to Int(0/1) unless the CF type is checked first.
func nonBoolInt(_ value: Any?) -> Int? {
    guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
    return Int(exactly: n)
}

public enum HiDPIConstants {
    public static let appName = "HiDPI Override"
    public static let author = "sangyeon"
    public static let copyright = "Copyright © 2026 sangyeon. All rights reserved."
    public static let licenseName = "Apache-2.0"
    public static let defaultBundleIdentifier = "org.hidpioverride.HiDPIOverride"
    public static let toolVersion = "1.0.1"
    public static let markerKey = "x-hidpi-override-tool"
    public static let overridesRoot = "/Library/Displays/Contents/Resources/Overrides"
    public static let systemOverridesRoot = "/System/Library/Displays/Contents/Resources/Overrides"
    public static let backupRoot = "/Library/Displays/HiDPIOverrideBackups"
    public static let defaultFlag1: UInt32 = 0x00000009
    public static let flag2HiDPI: UInt32 = 0x00200000
    public static let defaultMaxBackingWidth = 6144
    public static let nativeModeFlag: UInt32 = 0x02000000
    public static let appleVendorID = 0x0610

    public static let defaultTargets: [Resolution] = [
        Resolution(width: 2560, height: 1080),
        Resolution(width: 2752, height: 1152),
        Resolution(width: 3008, height: 1260),
        Resolution(width: 3328, height: 1392)
    ]

    public static let knownTools: [(name: String, paths: [String], processNames: [String])] = [
        ("BetterDisplay", ["/Applications/BetterDisplay.app"], ["BetterDisplay"]),
        ("SwitchResX", ["/Applications/SwitchResX.app", "/Library/PreferencePanes/SwitchResX.prefPane"], ["SwitchResX Daemon"]),
        ("RDM", ["/Applications/RDM.app"], ["RDM"])
    ]
}

public struct Resolution: Sendable, Hashable, Codable, Comparable, CustomStringConvertible {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public init(_ width: Int, _ height: Int) {
        self.width = width
        self.height = height
    }

    public var formatted: String {
        "\(width)x\(height)"
    }

    public var description: String {
        formatted
    }

    public var aspectRatio: Double {
        guard height > 0 else { return 0 }
        return Double(width) / Double(height)
    }

    public static func < (lhs: Resolution, rhs: Resolution) -> Bool {
        if lhs.width != rhs.width { return lhs.width < rhs.width }
        return lhs.height < rhs.height
    }

    var isValidTarget: Bool {
        (1...16384).contains(width) && (1...16384).contains(height)
    }

    public static func parse(_ text: String) -> Resolution? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = try? NSRegularExpression(pattern: #"^(\d+)\s*[xX×*]\s*(\d+)$"#),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              let wRange = Range(match.range(at: 1), in: trimmed),
              let hRange = Range(match.range(at: 2), in: trimmed),
              let w = Int(trimmed[wRange]),
              let h = Int(trimmed[hRange]),
              Resolution(w, h).isValidTarget
        else {
            return nil
        }
        return Resolution(width: w, height: h)
    }

    public static func extractFirst(from text: String) -> Resolution? {
        guard let regex = try? NSRegularExpression(pattern: #"(\d+)\s*[xX×]\s*(\d+)"#),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let wRange = Range(match.range(at: 1), in: text),
              let hRange = Range(match.range(at: 2), in: text),
              let w = Int(text[wRange]),
              let h = Int(text[hRange]),
              w > 0, h > 0
        else {
            return nil
        }
        return Resolution(width: w, height: h)
    }
}

public enum DisplayModePersistence: Sendable, Equatable {
    case forAppOnly
    case permanently
}

public struct CGExternalDisplayInfo: Sendable, Hashable {
    public let id: UInt32
    public let vendor: Int
    public let model: Int
    public let serialNumber: UInt32

    public init(
        id: UInt32,
        vendor: Int,
        model: Int,
        serialNumber: UInt32 = 0
    ) {
        self.id = id
        self.vendor = vendor
        self.model = model
        self.serialNumber = serialNumber
    }
}

public struct TargetResolutionItem: Sendable, Identifiable, Hashable, Codable {
    public let id: String
    public let resolution: Resolution
    public var isEnabled: Bool

    public init(resolution: Resolution, isEnabled: Bool = true) {
        self.id = resolution.formatted
        self.resolution = resolution
        self.isEnabled = isEnabled
    }
}

public struct DisplayModeInfo: Sendable, Hashable, Identifiable {
    public let width: Int
    public let height: Int
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let refreshRate: Double
    public let ioFlags: UInt32
    public let isUsableForDesktopGUI: Bool

    public init(
        width: Int,
        height: Int,
        pixelWidth: Int,
        pixelHeight: Int,
        refreshRate: Double,
        ioFlags: UInt32,
        isUsableForDesktopGUI: Bool
    ) {
        self.width = width
        self.height = height
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate
        self.ioFlags = ioFlags
        self.isUsableForDesktopGUI = isUsableForDesktopGUI
    }

    public var id: String {
        let hz = String(format: "%.2f", refreshRate)
        return "\(width)x\(height)-\(pixelWidth)x\(pixelHeight)-\(hz)-\(ioFlags)-\(isUsableForDesktopGUI ? 1 : 0)"
    }

    public var isHiDPI: Bool {
        width > 0 && abs(pixelWidth - 2 * width) <= 2
    }

    public var isNative: Bool {
        (ioFlags & HiDPIConstants.nativeModeFlag) != 0 && pixelWidth == width
    }

    public var logicalResolution: Resolution {
        Resolution(width: width, height: height)
    }

    public var backingResolution: Resolution {
        Resolution(width: pixelWidth, height: pixelHeight)
    }

    public func matches(_ other: DisplayModeInfo?) -> Bool {
        guard let other else { return false }
        return logicalResolution == other.logicalResolution && backingResolution == other.backingResolution
            && ioFlags == other.ioFlags && Self.sameRate(refreshRate, other.refreshRate)
    }

    static func sameRate(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.05 }

    /// Input is a single resolution group. Keep the active variant selectable when rates overlap.
    public static func preferredModes(_ modes: [Self], current: Self?) -> [Self] {
        let sorted = modes.sorted {
            if $0.refreshRate != $1.refreshRate { return $0.refreshRate > $1.refreshRate }
            if $0.isNative != $1.isNative { return $0.isNative }
            return $0.ioFlags < $1.ioFlags
        }
        var result: [Self] = []
        for mode in sorted {
            if let last = result.last, sameRate(mode.refreshRate, last.refreshRate) {
                if !last.matches(current) && (mode.matches(current) || (mode.isNative && !last.isNative)) {
                    result[result.count - 1] = mode
                }
            } else {
                result.append(mode)
            }
        }
        return result
    }

    public static func formatRefresh(_ rate: Double) -> String {
        if sameRate(rate, rate.rounded()), let hz = Int(exactly: rate.rounded()) { return "\(hz)Hz" }
        return String(format: "%.2fHz", rate)
    }

    public var formattedRefresh: String { Self.formatRefresh(refreshRate) }
}

public struct ExternalDisplay: Sendable, Hashable, Identifiable {
    public var name: String
    public var vendorID: Int?
    public var productID: Int?
    public var idSource: String
    public var nativeResolution: Resolution?
    public var nativeSource: String
    public var cgDisplayID: UInt32?
    public var spPixels: Resolution?
    public var spResolution: String
    public var instanceIndex: Int
    public var serialNumber: UInt32?
    // A digits-only system_profiler string can encode a hex serial on Apple Silicon.
    var alternateSerial: UInt32?
    public var isCGMappingAmbiguous: Bool
    public var sharesModelWithSibling: Bool

    public init(
        name: String,
        vendorID: Int? = nil,
        productID: Int? = nil,
        idSource: String = "",
        nativeResolution: Resolution? = nil,
        nativeSource: String = "",
        cgDisplayID: UInt32? = nil,
        spPixels: Resolution? = nil,
        spResolution: String = "",
        instanceIndex: Int = 0,
        serialNumber: UInt32? = nil,
        isCGMappingAmbiguous: Bool = false,
        sharesModelWithSibling: Bool = false
    ) {
        self.name = name
        self.vendorID = vendorID
        self.productID = productID
        self.idSource = idSource
        self.nativeResolution = nativeResolution
        self.nativeSource = nativeSource
        self.cgDisplayID = cgDisplayID
        self.spPixels = spPixels
        self.spResolution = spResolution
        self.instanceIndex = instanceIndex
        self.serialNumber = serialNumber
        self.isCGMappingAmbiguous = isCGMappingAmbiguous
        self.sharesModelWithSibling = sharesModelWithSibling
    }

    public var id: String {
        let vid = vendorID.map { String($0, radix: 16) } ?? "nil"
        let pid = productID.map { String($0, radix: 16) } ?? "nil"
        let cg = cgDisplayID.map(String.init) ?? "nil"
        return "\(vid)-\(pid)-\(cg)-\(instanceIndex)-\(name)"
    }

    public var displayTitle: String {
        guard sharesModelWithSibling else { return name }
        if let cgDisplayID {
            return "\(name) #\(instanceIndex + 1) (ID \(cgDisplayID))"
        }
        return "\(name) #\(instanceIndex + 1)"
    }

    public var vendorHex: String {
        guard let vendorID else { return "?" }
        return "0x\(String(vendorID, radix: 16))"
    }

    public var productHex: String {
        guard let productID else { return "?" }
        return "0x\(String(productID, radix: 16))"
    }
}

public struct DecodedScaleEntry: Sendable, Hashable, Identifiable {
    public let hexString: String
    public let pixelWidth: Int?
    public let pixelHeight: Int?
    public let flags: [UInt32]
    public let isHiDPI: Bool
    public let logicalResolution: Resolution?
    public let descriptionText: String

    public var id: String { hexString }

    public init(
        hexString: String,
        pixelWidth: Int?,
        pixelHeight: Int?,
        flags: [UInt32],
        isHiDPI: Bool,
        logicalResolution: Resolution?,
        descriptionText: String
    ) {
        self.hexString = hexString
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.flags = flags
        self.isHiDPI = isHiDPI
        self.logicalResolution = logicalResolution
        self.descriptionText = descriptionText
    }
}

public struct ExistingOverrideInfo: Sendable, Hashable {
    public let path: String
    public let exists: Bool
    public let isOurs: Bool
    public let toolVersion: String?
    public let entryCount: Int
    public let hiDPILogicals: [Resolution]
    let fileData: Data?
    public let modifiedAt: Date?
    public let fileSize: Int64?
    public let errorMessage: String?

    public init(
        path: String,
        exists: Bool,
        isOurs: Bool = false,
        toolVersion: String? = nil,
        entryCount: Int = 0,
        hiDPILogicals: [Resolution] = [],
        fileData: Data? = nil,
        modifiedAt: Date? = nil,
        fileSize: Int64? = nil,
        errorMessage: String? = nil
    ) {
        self.path = path
        self.exists = exists
        self.isOurs = isOurs
        self.toolVersion = toolVersion
        self.entryCount = entryCount
        self.hiDPILogicals = hiDPILogicals
        self.fileData = fileData
        self.modifiedAt = modifiedAt
        self.fileSize = fileSize
        self.errorMessage = errorMessage
    }

    var requiresForce: Bool { exists && (!isOurs || errorMessage != nil) }

    public func matchesSnapshot(_ other: ExistingOverrideInfo) -> Bool {
        path == other.path
            && exists == other.exists
            && isOurs == other.isOurs
            && fileSize == other.fileSize
            && modifiedAt == other.modifiedAt
            && fileData == other.fileData
            && errorMessage == other.errorMessage
    }
}

public struct KnownToolConflict: Sendable, Hashable, Identifiable {
    public let name: String
    public let isRunning: Bool

    public var id: String { name }

    public init(name: String, isRunning: Bool) {
        self.name = name
        self.isRunning = isRunning
    }
}

public struct ConflictReport: Sendable, Hashable {
    public let hasForeignOverride: Bool
    public let siblingFiles: [String]
    public let systemOverridePath: String?
    public let toolConflicts: [KnownToolConflict]
    /// This tool's Override for a monitor of the same name under another product ID.
    /// One monitor can report a different product ID per input (e.g. HDMI and USB-C).
    public let otherConnectionFile: String?

    public init(
        hasForeignOverride: Bool,
        siblingFiles: [String],
        systemOverridePath: String?,
        toolConflicts: [KnownToolConflict],
        otherConnectionFile: String? = nil
    ) {
        self.hasForeignOverride = hasForeignOverride
        self.siblingFiles = siblingFiles
        self.systemOverridePath = systemOverridePath
        self.toolConflicts = toolConflicts
        self.otherConnectionFile = otherConnectionFile
    }
}

public struct TargetValidationResult: Sendable, Hashable, Identifiable {
    public let target: Resolution
    public let backing: Resolution
    public let warnings: [String]

    public var id: String { target.formatted }
    public var isOK: Bool { warnings.isEmpty }

    public init(target: Resolution, backing: Resolution, warnings: [String]) {
        self.target = target
        self.backing = backing
        self.warnings = warnings
    }
}

public struct BackupFileInfo: Sendable, Hashable, Identifiable {
    public let path: String
    public let fileName: String
    public let modifiedAt: Date?
    public let fileSize: Int64

    public var id: String { path }

    public init(path: String, fileName: String, modifiedAt: Date?, fileSize: Int64) {
        self.path = path
        self.fileName = fileName
        self.modifiedAt = modifiedAt
        self.fileSize = fileSize
    }
}

public struct TargetVerifyItem: Sendable, Hashable, Identifiable {
    public let target: Resolution
    public let isExposed: Bool
    public let backingResolution: Resolution?
    public let refreshRates: [Double]
    public let ioFlags: UInt32?
    public let reason: String
    public let nearestHiDPI: [Resolution]

    public var id: String { target.formatted }

    public init(
        target: Resolution,
        isExposed: Bool,
        backingResolution: Resolution?,
        refreshRates: [Double],
        ioFlags: UInt32?,
        reason: String,
        nearestHiDPI: [Resolution]
    ) {
        self.target = target
        self.isExposed = isExposed
        self.backingResolution = backingResolution
        self.refreshRates = refreshRates
        self.ioFlags = ioFlags
        self.reason = reason
        self.nearestHiDPI = nearestHiDPI
    }
}

public struct VerifyReport: Sendable, Hashable {
    public let display: ExternalDisplay
    public let existing: ExistingOverrideInfo
    public let isStaleSinceBoot: Bool
    public let totalModes: Int
    public let usableHiDPICount: Int
    public let maxObservedBackingWidth: Int
    public let targetResults: [TargetVerifyItem]
    public let disabledTargets: [Resolution]
    public let currentMode: DisplayModeInfo?
    public let spResolutionText: String?
    public let spPixels: Resolution?
    public let spLooksHiDPI: Bool
    public let warnings: [String]

    public var allTargetsExposed: Bool {
        !targetResults.isEmpty && targetResults.allSatisfy(\.isExposed)
    }

    public var installedMatchesSelected: Bool {
        guard existing.exists, existing.errorMessage == nil else { return false }
        return Set(existing.hiDPILogicals) == Set(targetResults.map(\.target))
    }

    public init(
        display: ExternalDisplay,
        existing: ExistingOverrideInfo,
        isStaleSinceBoot: Bool,
        totalModes: Int,
        usableHiDPICount: Int,
        maxObservedBackingWidth: Int,
        targetResults: [TargetVerifyItem],
        disabledTargets: [Resolution] = [],
        currentMode: DisplayModeInfo?,
        spResolutionText: String?,
        spPixels: Resolution?,
        spLooksHiDPI: Bool,
        warnings: [String]
    ) {
        self.display = display
        self.existing = existing
        self.isStaleSinceBoot = isStaleSinceBoot
        self.totalModes = totalModes
        self.usableHiDPICount = usableHiDPICount
        self.maxObservedBackingWidth = maxObservedBackingWidth
        self.targetResults = targetResults
        self.disabledTargets = disabledTargets
        self.currentMode = currentMode
        self.spResolutionText = spResolutionText
        self.spPixels = spPixels
        self.spLooksHiDPI = spLooksHiDPI
        self.warnings = warnings
    }
}

public struct PrivilegedCommandPlan: Sendable, Hashable {
    public let commands: [[String]]
    public let backupFilePath: String?
    public let targetOverridePath: String

    public init(commands: [[String]], backupFilePath: String?, targetOverridePath: String) {
        self.commands = commands
        self.backupFilePath = backupFilePath
        self.targetOverridePath = targetOverridePath
    }

    public var formattedShellLines: [String] {
        commands.map { args in
            args.map(PrivilegedExecutor.shellQuote).joined(separator: " ")
        }
    }

    public var formattedSudoLines: [String] {
        formattedShellLines.map { "/usr/bin/sudo " + $0 }
    }
}

public struct PrivilegedResult: Sendable, Hashable {
    public let succeeded: Bool
    public let cancelled: Bool
    public let exitCode: Int32
    public let message: String
    public let backupFilePath: String?

    public init(
        succeeded: Bool,
        cancelled: Bool = false,
        exitCode: Int32,
        message: String,
        backupFilePath: String? = nil
    ) {
        self.succeeded = succeeded
        self.cancelled = cancelled
        self.exitCode = exitCode
        self.message = message
        self.backupFilePath = backupFilePath
    }
}

public enum DisplaySwitchError: Error, LocalizedError, Sendable {
    case modeNotFound(String)
    case configurationFailed(stage: String, code: Int32)

    public var errorDescription: String? {
        switch self {
        case .modeNotFound(let desc):
            return "현재 디스플레이에서 일치하는 모드를 찾지 못했습니다: \(desc)"
        case .configurationFailed(let stage, let code):
            return "디스플레이 모드 전환 실패(\(stage), CGError=\(code))"
        }
    }
}

public enum PrivilegedPlanError: Error, LocalizedError, Sendable {
    case invalidOverridePath(String)
    case invalidBackupContent(String)

    public var errorDescription: String? {
        switch self {
        case .invalidOverridePath(let path):
            return "허용되지 않은 Override 경로입니다: \(path)"
        case .invalidBackupContent(let reason):
            return "백업 파일 검증 실패: \(reason)"
        }
    }
}
