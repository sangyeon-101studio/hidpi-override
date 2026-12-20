// HiDPI Override — Native Apple Silicon External Display HiDPI Utility
// Copyright © 2026 HiDPI Override contributors.
// Licensed under the Apache License, Version 2.0 (see LICENSE and NOTICE).

import CoreGraphics
import Foundation

public protocol DisplayGraphicsProviding: Sendable {
    func onlineExternalDisplayInfos() -> [CGExternalDisplayInfo]
    func modes(for displayID: UInt32) -> [DisplayModeInfo]
    func currentMode(for displayID: UInt32) -> DisplayModeInfo?
    func nativeResolution(for displayID: UInt32) -> Resolution?
    func switchMode(displayID: UInt32, to target: DisplayModeInfo, persistence: DisplayModePersistence) throws
}

public final class CoreGraphicsService: DisplayGraphicsProviding {
    public init() {}

    public func onlineExternalDisplayInfos() -> [CGExternalDisplayInfo] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(32, &ids, &count) == .success else {
            return []
        }
        var result: [CGExternalDisplayInfo] = []
        for idx in 0..<Int(count) {
            let did = ids[idx]
            if CGDisplayIsBuiltin(did) == 0 {
                result.append(
                    CGExternalDisplayInfo(
                        id: did,
                        vendor: Int(CGDisplayVendorNumber(did)),
                        model: Int(CGDisplayModelNumber(did)),
                        serialNumber: CGDisplaySerialNumber(did)
                    )
                )
            }
        }
        return result
    }

    public func modes(for displayID: UInt32) -> [DisplayModeInfo] {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue!] as CFDictionary
        guard let rawModes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] else {
            return []
        }
        return rawModes.map(Self.convertMode)
    }

    public func currentMode(for displayID: UInt32) -> DisplayModeInfo? {
        guard let mode = CGDisplayCopyDisplayMode(displayID) else {
            return nil
        }
        return Self.convertMode(mode)
    }

    public func nativeResolution(for displayID: UInt32) -> Resolution? {
        var best: Resolution?
        for mode in modes(for: displayID) {
            if mode.isNative {
                if let currentBest = best {
                    if mode.width * mode.height > currentBest.width * currentBest.height {
                        best = Resolution(width: mode.width, height: mode.height)
                    }
                } else {
                    best = Resolution(width: mode.width, height: mode.height)
                }
            }
        }
        return best
    }

    public func switchMode(
        displayID: UInt32,
        to target: DisplayModeInfo,
        persistence: DisplayModePersistence
    ) throws {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue!] as CFDictionary
        guard let rawModes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] else {
            throw DisplaySwitchError.modeNotFound("\(target.logicalResolution.formatted) @ \(target.formattedRefresh)")
        }

        guard let matched = rawModes.first(where: { candidate in
            target.matches(Self.convertMode(candidate))
        }) else {
            let kind = target.isHiDPI ? "HiDPI" : "1x"
            throw DisplaySwitchError.modeNotFound("\(target.logicalResolution.formatted) (\(kind), \(target.formattedRefresh))")
        }

        var configRef: CGDisplayConfigRef?
        let beginErr = CGBeginDisplayConfiguration(&configRef)
        guard beginErr == .success, let configRef else {
            throw DisplaySwitchError.configurationFailed(stage: "begin", code: beginErr.rawValue)
        }

        let configureErr = CGConfigureDisplayWithDisplayMode(configRef, displayID, matched, nil)
        guard configureErr == .success else {
            CGCancelDisplayConfiguration(configRef)
            throw DisplaySwitchError.configurationFailed(stage: "configure", code: configureErr.rawValue)
        }

        let cgOption: CGConfigureOption = (persistence == .permanently) ? .permanently : .forAppOnly
        let completeErr = CGCompleteDisplayConfiguration(configRef, cgOption)
        guard completeErr == .success else {
            throw DisplaySwitchError.configurationFailed(stage: "complete", code: completeErr.rawValue)
        }
    }

    private static func convertMode(_ mode: CGDisplayMode) -> DisplayModeInfo {
        DisplayModeInfo(
            width: mode.width,
            height: mode.height,
            pixelWidth: mode.pixelWidth,
            pixelHeight: mode.pixelHeight,
            refreshRate: mode.refreshRate,
            ioFlags: mode.ioFlags,
            isUsableForDesktopGUI: mode.isUsableForDesktopGUI()
        )
    }
}
