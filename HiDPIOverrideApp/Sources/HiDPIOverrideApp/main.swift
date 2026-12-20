// HiDPI Override — Native Apple Silicon External Display HiDPI Utility
// Copyright © 2026 HiDPI Override contributors.
// Licensed under the Apache License, Version 2.0 (see LICENSE and NOTICE).

import Foundation
import HiDPICore

private func runDiagnostics() -> Int32 {
    print("\(HiDPIConstants.appName) v\(HiDPIConstants.toolVersion) — Created by \(HiDPIConstants.author) (\(HiDPIConstants.licenseName))\n")
    let cg = CoreGraphicsService()
    let detected = DisplayDetector.detectExternalDisplays(cgService: cg)
    for warning in detected.warnings {
        print("[!] \(warning)")
    }
    guard let display = detected.displays.first else {
        print("[x] 감지된 외장 디스플레이가 없습니다.")
        return 1
    }

    print("[대상 디스플레이]")
    for (idx, item) in detected.displays.enumerated() {
        print("[\(idx + 1)] \(item.name)")
        print("    DisplayVendorID  : \(item.vendorHex) (\(item.vendorID.map(String.init) ?? "?"))")
        print("    DisplayProductID : \(item.productHex) (\(item.productID.map(String.init) ?? "?"))   (출처: \(item.idSource.isEmpty ? "미확인" : item.idSource))")
        print("    네이티브 해상도   : \(item.nativeResolution?.formatted ?? "?")   (출처: \(item.nativeSource.isEmpty ? "미확인" : item.nativeSource))")
        if let cgID = item.cgDisplayID {
            print("    CGDirectDisplayID: \(cgID)")
        }
        if !item.spResolution.isEmpty {
            print("    현재 모드(SP)    : \(item.spResolution)")
        }
    }

    let report = VerifyEngine.verify(
        display: display,
        targets: HiDPIConstants.defaultTargets,
        cgService: cg,
        spDisplays: detected.displays
    )

    print("\n[1] Override 파일")
    if report.existing.exists {
        print("    경로   : \(report.existing.path)")
        if let errMsg = report.existing.errorMessage {
            print("[!] 읽기 오류: \(errMsg)")
        } else {
            let creator = report.existing.isOurs
                ? "이 도구(\(report.existing.toolVersion ?? "?"))"
                : "다른 도구/수동 (마커 없음)"
            print("    생성자 : \(creator)")
            print("    엔트리 : \(report.existing.entryCount)개 (HiDPI \(report.existing.hiDPILogicals.count)개)")
            if !report.existing.hiDPILogicals.isEmpty {
                let preview = report.existing.hiDPILogicals.prefix(12).map(\.formatted).joined(separator: ", ")
                let suffix = report.existing.hiDPILogicals.count > 12 ? " ..." : ""
                print("    HiDPI  : \(preview)\(suffix)")
            }
            if let size = report.existing.fileSize {
                print("    크기   : \(size) bytes")
            }
        }
        if report.isStaleSinceBoot {
            print("[!] Override가 마지막 부팅 이후에 수정되었습니다.")
        }
    } else if let errMsg = report.existing.errorMessage {
        print("[!] 상태   : \(errMsg)")
    } else {
        print("    Override 없음: \(report.existing.path)")
    }

    for warning in report.warnings where !warning.contains("마지막 부팅") {
        print("[!] \(warning)")
    }

    print("\n[2] CoreGraphics 모드 검증")
    print("    전체 모드 \(report.totalModes)개, GUI 사용 가능 HiDPI \(report.usableHiDPICount)종, 관측 최대 백킹 폭 \(report.maxObservedBackingWidth)px")
    for item in report.targetResults {
        if item.isExposed {
            let rates = item.refreshRates.map(DisplayModeInfo.formatRefresh).joined(separator: ", ")
            let flags = item.ioFlags.map { String(format: "0x%x", $0) } ?? "?"
            print("    [OK]   \(item.target.formatted) HiDPI (백킹 \(item.backingResolution?.formatted ?? "?"), \(rates), flags=\(flags))")
        } else {
            let near = item.nearestHiDPI.isEmpty ? "" : " | 근접: \(item.nearestHiDPI.map(\.formatted).joined(separator: ", "))"
            print("    [MISS] \(item.target.formatted) (\(item.reason)\(near))")
        }
    }
    if let cur = report.currentMode {
        let kind = cur.isHiDPI ? "HiDPI" : "1x"
        print("    현재 모드: \(cur.logicalResolution.formatted) (\(kind), 백킹 \(cur.backingResolution.formatted), \(cur.formattedRefresh))")
    }

    print("\n[3] system_profiler")
    print("    resolution=\(report.spResolutionText ?? "?")  pixels=\(report.spPixels?.formatted ?? "?")  HiDPI추정=\(report.spLooksHiDPI ? "예" : "아니오")")

    let entries = ScaleResolutionCodec.buildEntries(
        targets: HiDPIConstants.defaultTargets,
        native: display.nativeResolution,
        flag1: HiDPIConstants.defaultFlag1,
        includeNative: true
    )
    print("\n[4] scale-resolutions 프리뷰 (기본 4종)")
    for b in entries {
        print("    " + ScaleResolutionCodec.decodeEntry(b).descriptionText)
    }

    print("\n진단 완료: \(report.allTargetsExposed ? "모든 기본 목표 노출됨" : "일부 기본 목표 미노출 (읽기 전용 진단)")")
    return 0
}

if CommandLine.arguments.contains("--diagnostics") {
    exit(runDiagnostics())
} else {
    HiDPIOverrideAppMain.main()
}
