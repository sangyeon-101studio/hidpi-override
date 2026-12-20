// HiDPI Override — Native Apple Silicon External Display HiDPI Utility
// Copyright © 2026 HiDPI Override contributors.
// Licensed under the Apache License, Version 2.0 (see LICENSE and NOTICE).

import Foundation

public enum DisplayDetector {
    public static func detectExternalDisplays(
        cgService: DisplayGraphicsProviding = CoreGraphicsService()
    ) -> (displays: [ExternalDisplay], warnings: [String]) {
        var warnings: [String] = []
        let spResult = fetchSystemProfilerDisplays()
        if let warning = spResult.warning {
            warnings.append(warning)
        }
        let ioDisplays = fetchIORegDisplays()
        let cgExternals = cgService.onlineExternalDisplayInfos()

        let merged = mergeDisplays(
            sp: spResult.displays,
            io: ioDisplays,
            cgExternals: cgExternals,
            cgService: cgService,
            connectionMappingProvider: fetchConnectionMapping
        )
        return (merged, warnings)
    }

    public static func fetchSystemProfilerDisplays() -> (displays: [ExternalDisplay], warning: String?) {
        let out = ProcessRunner.run(
            executable: "/usr/sbin/system_profiler",
            arguments: ["SPDisplaysDataType", "-json"],
            timeout: 120
        )
        guard out.exitCode == 0 else {
            let msg = out.stderrString.trimmingCharacters(in: .whitespacesAndNewlines)
            return ([], "system_profiler 실패: \(msg)")
        }
        do {
            return (try parseSystemProfilerJSON(out.stdout), nil)
        } catch {
            return ([], "system_profiler JSON 파싱 실패: \(error.localizedDescription)")
        }
    }

    public static func parseSystemProfilerJSON(_ data: Data) throws -> [ExternalDisplay] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let gpus = root["SPDisplaysDataType"] as? [[String: Any]]
        else {
            return []
        }

        var result: [ExternalDisplay] = []
        for gpu in gpus {
            guard let ndrvs = gpu["spdisplays_ndrvs"] as? [[String: Any]] else { continue }
            for entry in ndrvs {
                if isSystemProfilerBuiltIn(entry) { continue }
                let name = (entry["_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Unknown"
                let vid = parseHexOrNil(entry["_spdisplays_display-vendor-id"])
                let pid = parseHexOrNil(entry["_spdisplays_display-product-id"])
                let serial = serialCandidates(entry["_spdisplays_display-serial-number"])
                let pixels = Resolution.extractFirst(from: "\(entry["_spdisplays_pixels"] ?? "")")
                let resolutionText = (entry["_spdisplays_resolution"] as? String)
                    ?? (entry["spdisplays_resolution"] as? String)
                    ?? ""
                let idSource = (vid != nil && pid != nil) ? "system_profiler" : ""
                result.append(
                    ExternalDisplay(
                        name: name,
                        vendorID: vid,
                        productID: pid,
                        idSource: idSource,
                        nativeResolution: nil,
                        nativeSource: "",
                        cgDisplayID: nil,
                        spPixels: pixels,
                        spResolution: resolutionText,
                        instanceIndex: result.count,
                        serialNumber: serial.primary
                    )
                )
                result[result.count - 1].alternateSerial = serial.alternate
            }
        }
        return result
    }

    public static func fetchIORegDisplays() -> [ExternalDisplay] {
        let fbOut = ProcessRunner.run(
            executable: "/usr/sbin/ioreg",
            arguments: ["-a", "-l", "-r", "-c", "IOMobileFramebuffer"],
            timeout: 45
        )
        if fbOut.exitCode == 0, !fbOut.stdout.isEmpty {
            let found = parseIOMobileFramebufferPlist(fbOut.stdout)
            if !found.isEmpty {
                return found
            }
        }

        let legacyOut = ProcessRunner.run(
            executable: "/usr/sbin/ioreg",
            arguments: ["-a", "-l", "-r", "-c", "IODisplayConnect"],
            timeout: 45
        )
        if legacyOut.exitCode == 0, !legacyOut.stdout.isEmpty {
            return parseIODisplayConnectPlist(legacyOut.stdout)
        }
        return []
    }

    /// Apple Silicon: `IOMobileFramebufferShim(external=Yes).DisplayAttributes.ProductAttributes`.
    /// Note: Never use `NativeFormatHorizontalPixels`/`NativeFormatVerticalPixels` because HDMI
    /// connections can misreport `1920x1080`.
    public static func parseIOMobileFramebufferPlist(_ data: Data) -> [ExternalDisplay] {
        guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else {
            return []
        }
        var found: [ExternalDisplay] = []
        var seenEntryIDs = Set<Int>()

        walkIOReg(obj) { node in
            guard let attrs = node["DisplayAttributes"] as? [String: Any],
                  let pa = attrs["ProductAttributes"] as? [String: Any],
                  let vid = nonBoolInt(pa["LegacyManufacturerID"]),
                  let pid = nonBoolInt(pa["ProductID"])
            else {
                return
            }
            let external = node["external"] as? Bool
            if external == false || (external == nil && vid == HiDPIConstants.appleVendorID) {
                return
            }
            if let entryID = nonBoolInt(node["IORegistryEntryID"]), !seenEntryIDs.insert(entryID).inserted {
                return
            }
            let name = (pa["ProductName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Unknown"
            let serial: UInt32? = {
                if let raw = nonBoolInt(pa["SerialNumber"]), raw > 0, raw <= Int(UInt32.max) {
                    return UInt32(raw)
                }
                return nil
            }()
            found.append(
                ExternalDisplay(
                    name: name,
                    vendorID: vid,
                    productID: pid,
                    idSource: "ioreg IOMobileFramebufferShim.DisplayAttributes",
                    instanceIndex: found.count,
                    serialNumber: serial
                )
            )
        }
        return found
    }

    /// Intel Mac fallback: `IODisplayConnect` nodes (excluding `AppleBacklightDisplay`).
    public static func parseIODisplayConnectPlist(_ data: Data) -> [ExternalDisplay] {
        guard let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else {
            return []
        }
        var found: [ExternalDisplay] = []
        var seenEntryIDs = Set<Int>()

        walkIOReg(obj) { node in
            guard let vid = nonBoolInt(node["DisplayVendorID"]),
                  let pid = nonBoolInt(node["DisplayProductID"])
            else {
                return
            }
            if (node["IOObjectClass"] as? String) == "AppleBacklightDisplay" {
                return
            }
            if let entryID = nonBoolInt(node["IORegistryEntryID"]), !seenEntryIDs.insert(entryID).inserted {
                return
            }
            let name: String
            if let names = node["DisplayProductName"] as? [String: Any],
               let firstKey = names.keys.sorted().first,
               let firstVal = names[firstKey] {
                name = "\(firstVal)"
            } else {
                name = "Unknown"
            }
            let serial: UInt32? = {
                if let raw = nonBoolInt(node["DisplaySerialNumber"]), raw > 0, raw <= Int(UInt32.max) {
                    return UInt32(raw)
                }
                return nil
            }()
            found.append(
                ExternalDisplay(
                    name: name,
                    vendorID: vid,
                    productID: pid,
                    idSource: "ioreg IODisplayConnect",
                    instanceIndex: found.count,
                    serialNumber: serial
                )
            )
        }
        return found
    }

    public static func fetchConnectionMapping() -> [String: Resolution] {
        let out = ProcessRunner.run(
            executable: "/usr/sbin/ioreg",
            arguments: ["-l", "-w0"],
            timeout: 45
        )
        guard out.exitCode == 0 else { return [:] }
        return parseConnectionMappingText(out.stdoutString)
    }

    /// Extracts only `ProductName`, `MaxW`, `MaxH` from `ConnectionMapping`.
    /// Note: Never read `ProductID` from here because it can be byte-swapped (e.g. `0x0bcd` -> `0xcd0b`).
    public static func parseConnectionMappingText(_ text: String) -> [String: Resolution] {
        guard let chunkRegex = try? NSRegularExpression(pattern: #"\{[^{}]*\}"#),
              let nameRegex = try? NSRegularExpression(pattern: #""ProductName"="([^"]*)""#),
              let maxWRegex = try? NSRegularExpression(pattern: #""MaxW"=(\d+)"#),
              let maxHRegex = try? NSRegularExpression(pattern: #""MaxH"=(\d+)"#)
        else {
            return [:]
        }

        var result: [String: Resolution] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard line.contains("\"ConnectionMapping\"") else { continue }
            let lineStr = String(line)
            let fullRange = NSRange(lineStr.startIndex..., in: lineStr)
            for match in chunkRegex.matches(in: lineStr, range: fullRange) {
                guard let chunkRange = Range(match.range, in: lineStr) else { continue }
                let chunk = String(lineStr[chunkRange])
                guard let name = firstCapture(nameRegex, in: chunk),
                      let maxWStr = firstCapture(maxWRegex, in: chunk),
                      let maxHStr = firstCapture(maxHRegex, in: chunk),
                      let maxW = Int(maxWStr),
                      let maxH = Int(maxHStr),
                      maxW > 0, maxH > 0
                else {
                    continue
                }
                if result[name] == nil {
                    result[name] = Resolution(width: maxW, height: maxH)
                }
            }
        }
        return result
    }

    public static func mergeDisplays(
        sp: [ExternalDisplay],
        io: [ExternalDisplay],
        cgExternals: [CGExternalDisplayInfo],
        cgService: DisplayGraphicsProviding?,
        connectionMappingProvider: () -> [String: Resolution]
    ) -> [ExternalDisplay] {
        var displays = sp
        var usedIOIndices = Set<Int>()

        // Resolve digits-only strings against hardware before pairing rows by serial.
        for idx in displays.indices {
            let row = displays[idx]
            guard let alternate = row.alternateSerial else { continue }
            let matches: (Int?, Int?) -> Bool = { vid, pid in
                (row.vendorID == nil || row.vendorID == vid) && (row.productID == nil || row.productID == pid)
            }
            let cgSerials = cgExternals.filter { matches($0.vendor, $0.model) }.map(\.serialNumber)
            let ioSerials = io.filter { matches($0.vendorID, $0.productID) && (row.vendorID != nil || row.name == $0.name) }
                .compactMap(\.serialNumber)
            let known = Set(cgSerials + ioSerials)
            if known.contains(alternate) {
                if let primary = row.serialNumber, known.contains(primary) {
                    displays[idx].isCGMappingAmbiguous = true
                } else {
                    displays[idx].serialNumber = alternate
                }
            }
            displays[idx].alternateSerial = nil
        }

        // Reserve exact matches first. Never consume a second sibling for a row already matched.
        let ordered = displays.indices.sorted { displays[$0].serialNumber != nil && displays[$1].serialNumber == nil }
        for idx in ordered {
            let row = displays[idx]
            let missingModel = row.vendorID == nil || row.productID == nil
            let candidates = io.indices.filter { i in
                let item = io[i]
                return !usedIOIndices.contains(i)
                    && (row.vendorID == nil || row.vendorID == item.vendorID)
                    && (row.productID == nil || row.productID == item.productID)
                    && (!missingModel || row.name == item.name || (io.count == 1 && sp.count == 1))
                    && (row.serialNumber == nil || item.serialNumber == nil || row.serialNumber == item.serialNumber)
            }
            let exact = candidates.filter { row.serialNumber != nil && io[$0].serialNumber == row.serialNumber }
            guard let index = exact.first ?? candidates.first else { continue }
            let picked = io[index]
            if missingModel {
                guard exact.count == 1 || candidates.allSatisfy({
                    io[$0].vendorID == picked.vendorID && io[$0].productID == picked.productID
                }) else { continue }
                displays[idx].vendorID = picked.vendorID
                displays[idx].productID = picked.productID
                displays[idx].idSource = "\(picked.idSource) (system_profiler 누락 → ioreg fallback)"
            }
            usedIOIndices.insert(index)
            // Unidentified profiler siblings cannot be paired by array position.
            if row.serialNumber == nil && candidates.count == 1 {
                let unknown = sp.filter {
                    $0.serialNumber == nil && ($0.vendorID == nil ? $0.name == row.name :
                        ($0.vendorID == row.vendorID && $0.productID == row.productID))
                }
                if unknown.count == 1 { displays[idx].serialNumber = picked.serialNumber }
            }
        }
        for i in io.indices where !usedIOIndices.contains(i) { displays.append(io[i]) }

        var groups: [String: [Int]] = [:]
        for idx in displays.indices {
            if let vid = displays[idx].vendorID, let pid = displays[idx].productID {
                groups["\(vid):\(pid)", default: []].append(idx)
            }
        }
        let cgGroups = Dictionary(grouping: cgExternals) { "\($0.vendor):\($0.model)" }
        for key in Set(groups.keys).union(cgGroups.keys).sorted() {
            var indices = groups[key] ?? []
            let online = cgGroups[key] ?? []
            let template = indices.first.map { displays[$0] }
            var remaining = online
            for idx in indices {
                if let serial = displays[idx].serialNumber, serial > 0,
                   let position = remaining.firstIndex(where: { $0.serialNumber == serial }) {
                    displays[idx].cgDisplayID = remaining.remove(at: position).id
                } else {
                    displays[idx].cgDisplayID = nil
                }
            }
            let unpaired = indices.filter { displays[$0].cgDisplayID == nil }
            for idx in unpaired where !remaining.isEmpty {
                let ext = remaining.removeFirst()
                displays[idx].cgDisplayID = ext.id
                if displays[idx].serialNumber == nil && unpaired.count == 1 && indices.count == online.count && ext.serialNumber > 0 {
                    displays[idx].serialNumber = ext.serialNumber
                }
            }
            for ext in remaining {
                indices.append(displays.count)
                displays.append(ExternalDisplay(
                    name: template?.name ?? "Display-\(ext.id)", vendorID: ext.vendor, productID: ext.model,
                    idSource: "CoreGraphics", cgDisplayID: ext.id, serialNumber: ext.serialNumber > 0 ? ext.serialNumber : nil
                ))
            }
            let serials = indices.compactMap { displays[$0].serialNumber }.filter { $0 > 0 }
            let multiple = indices.count > 1
            let ambiguous = indices.contains { displays[$0].isCGMappingAmbiguous }
                || (multiple && (Set(serials).count != indices.count || online.count != indices.count))
                || indices.contains { idx in
                    let d = displays[idx]
                    guard let serial = d.serialNumber, let id = d.cgDisplayID else { return false }
                    return !online.contains { $0.id == id && $0.serialNumber == serial }
                }
            for idx in indices {
                displays[idx].sharesModelWithSibling = multiple
                displays[idx].isCGMappingAmbiguous = ambiguous
            }
        }

        // 5) Assign deterministic unique instanceIndex and resolve native resolution
        var mapping: [String: Resolution]?
        for idx in displays.indices {
            displays[idx].instanceIndex = idx

            if let cgService,
               let did = displays[idx].cgDisplayID,
               let native = cgService.nativeResolution(for: did) {
                displays[idx].nativeResolution = native
                displays[idx].nativeSource = "CoreGraphics (kDisplayModeNativeFlag)"
            }

            if displays[idx].nativeResolution == nil {
                if mapping == nil {
                    mapping = connectionMappingProvider()
                }
                if let mapped = mapping?[displays[idx].name] {
                    displays[idx].nativeResolution = mapped
                    displays[idx].nativeSource = "ioreg ConnectionMapping MaxW/MaxH"
                }
            }

            if displays[idx].nativeResolution == nil, let spPixels = displays[idx].spPixels {
                displays[idx].nativeResolution = spPixels
                displays[idx].nativeSource = "system_profiler _spdisplays_pixels (현재 HiDPI 모드면 백킹 크기일 수 있음)"
            }
        }

        return displays
    }

    private static func isSystemProfilerBuiltIn(_ entry: [String: Any]) -> Bool {
        if (entry["spdisplays_connection_type"] as? String) == "spdisplays_internal" {
            return true
        }
        let dtype = "\(entry["spdisplays_display_type"] ?? "")".lowercased()
        if dtype.contains("built-in") || dtype.contains("builtin") {
            return true
        }
        let name = "\(entry["_name"] ?? "")".lowercased()
        return name == "color lcd" || name.contains("built-in")
    }

    private static func parseHexOrNil(_ value: Any?) -> Int? {
        if let number = nonBoolInt(value) { return number }
        guard let value = value as? String else { return nil }
        var text = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { return nil }
        if text.hasPrefix("0x") {
            text.removeFirst(2)
        }
        return Int(text, radix: 16)
    }

    private static func serialCandidates(_ value: Any?) -> (primary: UInt32?, alternate: UInt32?) {
        if let number = nonBoolInt(value), number > 0 { return (UInt32(exactly: number), nil) }
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        else { return (nil, nil) }
        let hex = UInt32(text.hasPrefix("0x") ? String(text.dropFirst(2)) : text, radix: 16)
        if let decimal = UInt32(text), decimal > 0 {
            return (decimal, hex == decimal ? nil : hex)
        }
        return (hex == 0 ? nil : hex, nil)
    }

    private static func walkIOReg(_ node: Any, visitor: ([String: Any]) -> Void) {
        if let list = node as? [Any] {
            for item in list {
                walkIOReg(item, visitor: visitor)
            }
        } else if let dict = node as? [String: Any] {
            visitor(dict)
            if let children = dict["IORegistryEntryChildren"] {
                walkIOReg(children, visitor: visitor)
            }
        }
    }

    private static func firstCapture(_ regex: NSRegularExpression, in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges >= 2,
              let captureRange = Range(match.range(at: 1), in: text)
        else {
            return nil
        }
        return String(text[captureRange])
    }
}
