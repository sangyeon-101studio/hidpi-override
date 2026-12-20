// HiDPI Override — Native Apple Silicon External Display HiDPI Utility
// Copyright © 2026 HiDPI Override contributors.
// Licensed under the Apache License, Version 2.0 (see LICENSE and NOTICE).

import AppKit
import Foundation
import HiDPICore

extension AppViewModel {
    func copyCommandsToClipboard() {
        let text = previewCommandLines.joined(separator: "\n")
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        statusMessage = "sudo 명령을 클립보드에 복사했습니다."
        appendLog("실행 명령 클립보드 복사")
    }

    func revealBackupsInFinder() {
        guard let display = selectedDisplay,
              let vid = display.vendorID
        else {
            return
        }
        let dir = (backupRoot as NSString)
            .appendingPathComponent(OverrideStore.vendorDirectoryName(vid))
        if FileManager.default.fileExists(atPath: dir) {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: dir)
        } else {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: backupRoot)
        }
    }

    func revealOverrideInFinder() {
        guard let existingOverride, existingOverride.exists else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: existingOverride.path)])
    }
}
