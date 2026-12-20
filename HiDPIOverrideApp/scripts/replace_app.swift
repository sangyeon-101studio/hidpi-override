// HiDPI Override — Native Apple Silicon External Display HiDPI Utility
// Copyright © 2026 HiDPI Override contributors.
// Licensed under the Apache License, Version 2.0 (see LICENSE and NOTICE).

import Darwin
import Foundation

// Stage on the destination volume. Never remove a working app before verification.
private func verify(_ bundle: URL) throws {
    let verifier = Process()
    verifier.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    verifier.arguments = ["--verify", "--deep", "--strict", bundle.path]
    try verifier.run()
    verifier.waitUntilExit()
    guard verifier.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
}

private func replace(_ source: URL, at destination: URL) throws {
    let fm = FileManager.default
    let parent = destination.deletingLastPathComponent()
    let stage = parent.appendingPathComponent(".hidpi-stage-\(UUID().uuidString)")
    let next = stage.appendingPathComponent(source.lastPathComponent)
    guard source.lastPathComponent == "HiDPIOverride.app", destination.lastPathComponent == source.lastPathComponent,
          let identifier = Bundle(url: source)?.bundleIdentifier else { throw CocoaError(.fileReadCorruptFile) }
    try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    var keepStage = false
    defer { if !keepStage { try? fm.removeItem(at: stage) } }
    try fm.copyItem(at: source, to: next)
    try verify(next)
    let replacing = fm.fileExists(atPath: destination.path)
    if replacing {
        let attrs = try fm.attributesOfItem(atPath: destination.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory,
              Bundle(url: destination)?.bundleIdentifier == identifier else {
            throw CocoaError(.fileWriteFileExists)
        }
    }
    let flags = UInt32(replacing ? RENAME_SWAP : RENAME_EXCL)
    guard renamex_np(next.path, destination.path, flags) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    do {
        try verify(destination)
    } catch {
        if renamex_np(destination.path, next.path, flags) != 0 {
            keepStage = true
            print("Rollback failed. Preserved staging directory: \(stage.path)")
        }
        throw error
    }
}

do {
    guard CommandLine.arguments.count == 3 else { exit(2) }
    try replace(URL(fileURLWithPath: CommandLine.arguments[1]), at: URL(fileURLWithPath: CommandLine.arguments[2]))
} catch {
    print("App replacement failed: \(error)")
    exit(1)
}
