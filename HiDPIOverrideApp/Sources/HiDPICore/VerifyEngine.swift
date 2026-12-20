// HiDPI Override — Native Apple Silicon External Display HiDPI Utility
// Copyright © 2026 HiDPI Override contributors.
// Licensed under the Apache License, Version 2.0 (see LICENSE and NOTICE).

import Foundation

public enum VerifyEngine {
    public static func systemBootTime() -> Date? {
        let out = ProcessRunner.run(executable: "/usr/sbin/sysctl", arguments: ["-n", "kern.boottime"], timeout: 5)
        guard out.exitCode == 0 else { return nil }
        return parseBootTime(out.stdoutString)
    }

    public static func parseBootTime(_ text: String) -> Date? {
        guard let regex = try? NSRegularExpression(pattern: #"sec\s*=\s*(\d+)"#),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text),
              let sec = TimeInterval(text[range])
        else {
            return nil
        }
        return Date(timeIntervalSince1970: sec)
    }

    public static func verify(
        display: ExternalDisplay,
        targets: [Resolution],
        disabledTargets: [Resolution] = [],
        cgService: DisplayGraphicsProviding = CoreGraphicsService(),
        spDisplays: [ExternalDisplay]? = nil,
        overridesRoot: String = HiDPIConstants.overridesRoot,
        bootTime: Date? = systemBootTime()
    ) -> VerifyReport {
        let existing: ExistingOverrideInfo
        if let vid = display.vendorID, let pid = display.productID {
            let path = OverrideStore.overridePaths(vendorID: vid, productID: pid, root: overridesRoot).filePath
            existing = OverrideStore.loadExisting(at: path)
        } else {
            existing = ExistingOverrideInfo(path: "", exists: false, errorMessage: "Vendor/Product ID 미확인")
        }

        let sp = spDisplays.map { (displays: $0, warning: Optional<String>.none) }
            ?? DisplayDetector.fetchSystemProfilerDisplays()
        let hit = sp.displays.first { $0.cgDisplayID != nil && $0.cgDisplayID == display.cgDisplayID }
            ?? sp.displays.first {
                ($0.vendorID == display.vendorID && $0.productID == display.productID || $0.name == display.name)
                    && (!display.sharesModelWithSibling || (display.serialNumber != nil && $0.serialNumber == display.serialNumber))
            }
        return report(
            display: display, targets: targets, disabledTargets: disabledTargets,
            modes: display.cgDisplayID.map { cgService.modes(for: $0) } ?? [],
            currentMode: display.cgDisplayID.flatMap { cgService.currentMode(for: $0) },
            existing: existing, bootTime: bootTime, spHit: hit, warning: sp.warning
        )
    }

    // Pure evaluation. A missing reading is still a snapshot and must not trigger another scan.
    static func report(
        display: ExternalDisplay, targets: [Resolution], disabledTargets: [Resolution],
        modes: [DisplayModeInfo], currentMode: DisplayModeInfo?, existing: ExistingOverrideInfo?,
        bootTime: Date?, spHit: ExternalDisplay?, warning: String? = nil
    ) -> VerifyReport {
        var warnings = [String]()
        if let warning { warnings.append(warning) }
        let existing = existing ?? ExistingOverrideInfo(path: "", exists: false, errorMessage: "Vendor/Product ID 미확인")
        let isStale: Bool
        if let mtime = existing.modifiedAt, let bootTime {
            isStale = mtime > bootTime
        } else {
            isStale = false
        }
        if isStale {
            warnings.append("Override가 마지막 부팅 이후에 수정되었습니다. 재부팅/재연결 전이면 아래 결과에 아직 반영되지 않았을 수 있습니다.")
        }

        var totalModes = 0
        var usableHiDPICount = 0
        var maxObservedBackingWidth = 0
        var targetResults: [TargetVerifyItem] = []

        if display.cgDisplayID != nil {
            totalModes = modes.count

            var hiDPIGrouped: [Resolution: [DisplayModeInfo]] = [:]
            var plainSet = Set<Resolution>()
            for mode in modes {
                if mode.pixelWidth == mode.width {
                    plainSet.insert(mode.logicalResolution)
                }
                if mode.isHiDPI && mode.isUsableForDesktopGUI {
                    hiDPIGrouped[mode.logicalResolution, default: []].append(mode)
                }
            }
            usableHiDPICount = hiDPIGrouped.count
            maxObservedBackingWidth = hiDPIGrouped.values
                .flatMap { $0 }
                .map(\.pixelWidth)
                .max() ?? 0

            let exposedKeys = Array(hiDPIGrouped.keys)
            for target in targets {
                if let list = hiDPIGrouped[target], !list.isEmpty {
                    let sorted = DisplayModeInfo.preferredModes(list, current: currentMode)
                    let rates = sorted.map(\.refreshRate)
                    let sample = sorted[0]
                    targetResults.append(
                        TargetVerifyItem(
                            target: target,
                            isExposed: true,
                            backingResolution: sample.backingResolution,
                            refreshRates: rates,
                            ioFlags: sample.ioFlags,
                            reason: "노출됨",
                            nearestHiDPI: []
                        )
                    )
                } else {
                    var parts: [String] = [plainSet.contains(target) ? "1x 모드만 존재" : "모드 없음"]
                    if maxObservedBackingWidth > 0 && target.width * 2 > maxObservedBackingWidth {
                        parts.append("요구 백킹 폭 \(target.width * 2)px > 관측 최대 \(maxObservedBackingWidth)px (프레임버퍼 폭 제한 가능성)")
                    }
                    let nearest = exposedKeys
                        .sorted {
                            let d1 = abs($0.width - target.width) + abs($0.height - target.height)
                            let d2 = abs($1.width - target.width) + abs($1.height - target.height)
                            return d1 < d2
                        }
                        .prefix(2)
                    targetResults.append(
                        TargetVerifyItem(
                            target: target,
                            isExposed: false,
                            backingResolution: nil,
                            refreshRates: [],
                            ioFlags: nil,
                            reason: parts.joined(separator: "; "),
                            nearestHiDPI: Array(nearest)
                        )
                    )
                }
            }
        } else {
            warnings.append("CoreGraphics에서 해당 디스플레이를 찾지 못했습니다(연결 상태/GUI 세션 확인).")
            for target in targets {
                targetResults.append(
                    TargetVerifyItem(
                        target: target,
                        isExposed: false,
                        backingResolution: nil,
                        refreshRates: [],
                        ioFlags: nil,
                        reason: "CoreGraphics 디스플레이 미연결",
                        nearestHiDPI: []
                    )
                )
            }
        }

        let spResText = spHit?.spResolution
        let spPixels = spHit?.spPixels
        var spLooksHiDPI = false
        if let spResText,
           let parsed = Resolution.extractFirst(from: spResText),
           let spPixels,
           abs(spPixels.width - 2 * parsed.width) <= 2 {
            spLooksHiDPI = true
        }

        return VerifyReport(
            display: display,
            existing: existing,
            isStaleSinceBoot: isStale,
            totalModes: totalModes,
            usableHiDPICount: usableHiDPICount,
            maxObservedBackingWidth: maxObservedBackingWidth,
            targetResults: targetResults,
            disabledTargets: disabledTargets,
            currentMode: currentMode,
            spResolutionText: spResText,
            spPixels: spPixels,
            spLooksHiDPI: spLooksHiDPI,
            warnings: warnings
        )
    }
}
