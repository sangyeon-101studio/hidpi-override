// HiDPI Override — Native Apple Silicon External Display HiDPI Utility
// Copyright © 2026 HiDPI Override contributors.
// Licensed under the Apache License, Version 2.0 (see LICENSE and NOTICE).

import Darwin
import Foundation

public struct ProcessOutput: Sendable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data
    public let timedOut: Bool

    public init(exitCode: Int32, stdout: Data, stderr: Data, timedOut: Bool = false) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
        self.timedOut = timedOut
    }

    public var stdoutString: String {
        String(data: stdout, encoding: .utf8) ?? String(decoding: stdout, as: UTF8.self)
    }

    public var stderrString: String {
        String(data: stderr, encoding: .utf8) ?? String(decoding: stderr, as: UTF8.self)
    }
}

private final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func set() {
        lock.lock()
        flag = true
        lock.unlock()
    }

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }
}

public enum ProcessRunner {
    /// Reads stdout/stderr and writes stdin concurrently via a single-owner non-blocking `poll()` loop.
    /// Avoids 64KB pipe deadlocks, cross-thread `FileHandle.close()` races, and leaked reader threads
    /// even when a descendant keeps a pipe open past timeout.
    public static func run(
        executable: String,
        arguments: [String],
        stdin: Data? = nil,
        timeout: TimeInterval = 30
    ) -> ProcessOutput {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdinPipe: Pipe?
        if stdin != nil {
            let pipe = Pipe()
            process.standardInput = pipe
            stdinPipe = pipe
        } else {
            stdinPipe = nil
        }

        let doneSemaphore = DispatchSemaphore(value: 0)
        let exitedFlag = AtomicFlag()
        process.terminationHandler = { _ in
            exitedFlag.set()
            doneSemaphore.signal()
        }

        do {
            try process.run()
        } catch {
            try? stdoutPipe.fileHandleForReading.close()
            try? stdoutPipe.fileHandleForWriting.close()
            try? stderrPipe.fileHandleForReading.close()
            try? stderrPipe.fileHandleForWriting.close()
            try? stdinPipe?.fileHandleForReading.close()
            try? stdinPipe?.fileHandleForWriting.close()
            return ProcessOutput(
                exitCode: 127,
                stdout: Data(),
                stderr: Data(error.localizedDescription.utf8),
                timedOut: false
            )
        }

        let stdoutReader = stdoutPipe.fileHandleForReading
        let stderrReader = stderrPipe.fileHandleForReading
        let stdinWriter = stdinPipe?.fileHandleForWriting

        var stdoutOpen = true
        var stderrOpen = true
        var stdinOpen = false
        var stdinOffset = 0
        let stdinBytes = stdin ?? Data()

        setNonBlocking(stdoutReader.fileDescriptor)
        setNonBlocking(stderrReader.fileDescriptor)
        if let stdinWriter {
            _ = fcntl(stdinWriter.fileDescriptor, F_SETNOSIGPIPE, 1)
            if stdinBytes.isEmpty {
                try? stdinWriter.close()
            } else {
                setNonBlocking(stdinWriter.fileDescriptor)
                stdinOpen = true
            }
        }

        defer {
            if stdoutOpen { try? stdoutReader.close() }
            if stderrOpen { try? stderrReader.close() }
            if stdinOpen { try? stdinWriter?.close() }
        }

        var stdoutData = Data()
        var stderrData = Data()
        var readFailed = false
        var timedOut = false
        var drainTimeout = false
        var readBuffer = [UInt8](repeating: 0, count: 16_384)

        let startUptime = ProcessInfo.processInfo.systemUptime
        let processDeadline = startUptime + max(0.001, timeout)
        var drainDeadline: TimeInterval?

        while stdoutOpen || stderrOpen || stdinOpen || !exitedFlag.value {
            let now = ProcessInfo.processInfo.systemUptime

            if exitedFlag.value && drainDeadline == nil {
                drainDeadline = now + (timedOut ? 0.25 : 2.0)
            }

            if !timedOut && !exitedFlag.value && now >= processDeadline {
                timedOut = true
                if stdinOpen {
                    try? stdinWriter?.close()
                    stdinOpen = false
                }
                if process.isRunning {
                    process.terminate()
                }
                if doneSemaphore.wait(timeout: .now() + 2.0) == .timedOut, process.isRunning {
                    kill(process.processIdentifier, SIGKILL)
                    _ = doneSemaphore.wait(timeout: .now() + 2.0)
                }
                drainDeadline = ProcessInfo.processInfo.systemUptime + 0.25
            }

            if let drainDeadline, ProcessInfo.processInfo.systemUptime >= drainDeadline {
                drainTimeout = true
                break
            }

            // Build poll list from currently open handles owned exclusively by this thread
            var pollFDs: [pollfd] = []
            var fdKinds: [Int] = [] // 0 = stdout, 1 = stderr, 2 = stdin
            if stdoutOpen {
                pollFDs.append(pollfd(fd: stdoutReader.fileDescriptor, events: Int16(POLLIN), revents: 0))
                fdKinds.append(0)
            }
            if stderrOpen {
                pollFDs.append(pollfd(fd: stderrReader.fileDescriptor, events: Int16(POLLIN), revents: 0))
                fdKinds.append(1)
            }
            if stdinOpen, let stdinWriter {
                pollFDs.append(pollfd(fd: stdinWriter.fileDescriptor, events: Int16(POLLOUT), revents: 0))
                fdKinds.append(2)
            }

            let targetDeadline = drainDeadline ?? processDeadline
            let remainingSec = max(0.0, targetDeadline - ProcessInfo.processInfo.systemUptime)

            if pollFDs.isEmpty {
                if exitedFlag.value { break }
                let waitSlice = min(remainingSec, 0.05)
                if doneSemaphore.wait(timeout: .now() + waitSlice) == .success {
                    break
                }
                continue
            }

            let timeoutMs = Int32(max(1, min(50, Int((remainingSec * 1000.0).rounded(.up)))))
            let ready = pollFDs.withUnsafeMutableBufferPointer { ptr in
                Darwin.poll(ptr.baseAddress, nfds_t(ptr.count), timeoutMs)
            }
            if ready < 0 {
                if errno == EINTR { continue }
                readFailed = true
                break
            }
            if ready == 0 {
                continue
            }

            for idx in 0..<pollFDs.count {
                let revents = pollFDs[idx].revents
                if revents == 0 { continue }

                switch fdKinds[idx] {
                case 0:
                    if (revents & Int16(POLLNVAL)) != 0 {
                        readFailed = true
                        try? stdoutReader.close()
                        stdoutOpen = false
                    } else if (revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 {
                        let result = drainNonBlocking(fd: stdoutReader.fileDescriptor, buffer: &readBuffer, into: &stdoutData)
                        if result == .eof {
                            try? stdoutReader.close()
                            stdoutOpen = false
                        } else if result == .error {
                            readFailed = true
                            try? stdoutReader.close()
                            stdoutOpen = false
                        }
                    }
                case 1:
                    if (revents & Int16(POLLNVAL)) != 0 {
                        readFailed = true
                        try? stderrReader.close()
                        stderrOpen = false
                    } else if (revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 {
                        let result = drainNonBlocking(fd: stderrReader.fileDescriptor, buffer: &readBuffer, into: &stderrData)
                        if result == .eof {
                            try? stderrReader.close()
                            stderrOpen = false
                        } else if result == .error {
                            readFailed = true
                            try? stderrReader.close()
                            stderrOpen = false
                        }
                    }
                case 2:
                    guard let stdinWriter else {
                        stdinOpen = false
                        continue
                    }
                    if (revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 {
                        try? stdinWriter.close()
                        stdinOpen = false
                    } else if (revents & Int16(POLLOUT)) != 0 {
                        let writeResult = writeNonBlocking(
                            fd: stdinWriter.fileDescriptor,
                            data: stdinBytes,
                            offset: &stdinOffset
                        )
                        if writeResult == .done || writeResult == .error {
                            try? stdinWriter.close()
                            stdinOpen = false
                        }
                    }
                default:
                    break
                }
            }
        }

        let expired = timedOut || drainTimeout
        let code: Int32 = expired ? 124 : process.terminationStatus
        let effectiveCode: Int32 = (code == 0 && readFailed) ? 1 : code
        let finalStderr = (readFailed && stderrData.isEmpty)
            ? Data("프로세스 출력 읽기 실패".utf8)
            : stderrData
        return ProcessOutput(
            exitCode: effectiveCode,
            stdout: stdoutData,
            stderr: finalStderr,
            timedOut: expired
        )
    }

    private enum ReadDrainState {
        case wouldBlock
        case eof
        case error
    }

    private enum WriteState {
        case wouldBlock
        case done
        case error
    }

    private static func setNonBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
    }

    private static func drainNonBlocking(fd: Int32, buffer: inout [UInt8], into output: inout Data) -> ReadDrainState {
        while true {
            let n = buffer.withUnsafeMutableBytes { raw in
                Darwin.read(fd, raw.baseAddress, raw.count)
            }
            if n > 0 {
                output.append(buffer, count: n)
            } else if n == 0 {
                return .eof
            } else {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { return .wouldBlock }
                return .error
            }
        }
    }

    private static func writeNonBlocking(fd: Int32, data: Data, offset: inout Int) -> WriteState {
        while offset < data.count {
            let written: Int = data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return 0 }
                return Darwin.write(fd, base.advanced(by: offset), data.count - offset)
            }
            if written > 0 {
                offset += written
            } else if written < 0 {
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK { return .wouldBlock }
                return .error
            } else {
                return .error
            }
        }
        return .done
    }
}
