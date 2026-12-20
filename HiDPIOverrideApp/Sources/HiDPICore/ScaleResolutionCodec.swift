// HiDPI Override — Native Apple Silicon External Display HiDPI Utility
// Copyright © 2026 HiDPI Override contributors.
// Licensed under the Apache License, Version 2.0 (see LICENSE and NOTICE).

import Foundation

public enum ScaleResolutionCodec {
    public static func encodePlain(width: Int, height: Int) -> Data {
        var data = Data(capacity: 8)
        appendBigEndianUInt32(UInt32(clamping: width), to: &data)
        appendBigEndianUInt32(UInt32(clamping: height), to: &data)
        return data
    }

    public static func encodeHiDPI(
        backingWidth: Int,
        backingHeight: Int,
        flag1: UInt32 = HiDPIConstants.defaultFlag1
    ) -> Data {
        var data = Data(capacity: 16)
        appendBigEndianUInt32(UInt32(clamping: backingWidth), to: &data)
        appendBigEndianUInt32(UInt32(clamping: backingHeight), to: &data)
        appendBigEndianUInt32(flag1, to: &data)
        appendBigEndianUInt32(HiDPIConstants.flag2HiDPI, to: &data)
        return data
    }

    public static func decodeEntry(_ data: Data) -> DecodedScaleEntry {
        let hex = data.map { String(format: "%02x", $0) }.joined()
        if data.count == 8 {
            let w = Int(readBigEndianUInt32(data, offset: 0))
            let h = Int(readBigEndianUInt32(data, offset: 4))
            let desc = "\(padLeft(w, 5))x\(padRight(h, 5)) px   8B  기본 엔트리(스케일 후보)  [\(hex)]"
            return DecodedScaleEntry(
                hexString: hex,
                pixelWidth: w,
                pixelHeight: h,
                flags: [],
                isHiDPI: false,
                logicalResolution: nil,
                descriptionText: desc
            )
        }
        if data.count == 12 || data.count == 16 {
            let wordCount = data.count / 4
            let w = Int(readBigEndianUInt32(data, offset: 0))
            let h = Int(readBigEndianUInt32(data, offset: 4))
            var flags: [UInt32] = []
            for idx in 2..<wordCount {
                flags.append(readBigEndianUInt32(data, offset: idx * 4))
            }
            let logical = Resolution(width: w / 2, height: h / 2)
            let flagText = flags.map { String(format: "0x%08x", $0) }.joined(separator: " ")
            let desc = "\(padLeft(w, 5))x\(padRight(h, 5)) px  \(data.count)B  HiDPI → 논리 \(logical.formatted)  flags=\(flagText)  [\(hex)]"
            return DecodedScaleEntry(
                hexString: hex,
                pixelWidth: w,
                pixelHeight: h,
                flags: flags,
                isHiDPI: true,
                logicalResolution: logical,
                descriptionText: desc
            )
        }
        return DecodedScaleEntry(
            hexString: hex,
            pixelWidth: nil,
            pixelHeight: nil,
            flags: [],
            isHiDPI: false,
            logicalResolution: nil,
            descriptionText: "알 수 없는 형식 \(data.count)B [\(hex)]"
        )
    }

    public static func extractHiDPILogicals(from entries: [Data]) -> [Resolution] {
        var found = Set<Resolution>()
        for entry in entries {
            if entry.count == 12 || entry.count == 16 {
                let w = Int(readBigEndianUInt32(entry, offset: 0))
                let h = Int(readBigEndianUInt32(entry, offset: 4))
                found.insert(Resolution(width: w / 2, height: h / 2))
            }
        }
        return found.sorted()
    }

    public static func buildEntries(
        targets: [Resolution],
        native: Resolution?,
        flag1: UInt32 = HiDPIConstants.defaultFlag1,
        includeNative: Bool = true
    ) -> [Data] {
        var entries: [Data] = []
        var seen = Set<Data>()

        func appendUnique(_ data: Data) {
            if seen.insert(data).inserted {
                entries.append(data)
            }
        }

        if includeNative, let native {
            appendUnique(encodePlain(width: native.width, height: native.height))
        }
        for target in targets where target.isValidTarget {
            let bw = target.width * 2
            let bh = target.height * 2
            appendUnique(encodePlain(width: bw, height: bh))
            appendUnique(encodeHiDPI(backingWidth: bw, backingHeight: bh, flag1: flag1))
        }
        return entries
    }

    public static func buildPlistDictionary(
        display: ExternalDisplay,
        entries: [Data],
        targets: [Resolution],
        flag1: UInt32 = HiDPIConstants.defaultFlag1,
        generatedAt: Date = Date()
    ) -> [String: Any] {
        let vendorID = display.vendorID ?? 0
        let productID = display.productID ?? 0
        return [
            "DisplayProductName": display.name,
            "DisplayVendorID": vendorID,
            "DisplayProductID": productID,
            "scale-resolutions": entries,
            HiDPIConstants.markerKey: [
                "version": HiDPIConstants.toolVersion,
                "generated": isoTimestamp(generatedAt),
                "targets": targets.map(\.formatted),
                "flag1": String(format: "0x%08x", flag1)
            ] as [String: Any]
        ]
    }

    public static func serializeXMLPlist(_ dictionary: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: dictionary,
            format: .xml,
            options: 0
        )
    }

    public static func isoTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter.string(from: date)
    }

    private static func appendBigEndianUInt32(_ value: UInt32, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { bytes in
            data.append(contentsOf: bytes)
        }
    }

    private static func readBigEndianUInt32(_ data: Data, offset: Int) -> UInt32 {
        let start = data.index(data.startIndex, offsetBy: offset)
        let b0 = UInt32(data[start]) << 24
        let b1 = UInt32(data[data.index(after: start)]) << 16
        let b2 = UInt32(data[data.index(start, offsetBy: 2)]) << 8
        let b3 = UInt32(data[data.index(start, offsetBy: 3)])
        return b0 | b1 | b2 | b3
    }

    private static func padLeft(_ value: Int, _ width: Int) -> String {
        let s = String(value)
        if s.count >= width { return s }
        return String(repeating: " ", count: width - s.count) + s
    }

    private static func padRight(_ value: Int, _ width: Int) -> String {
        let s = String(value)
        if s.count >= width { return s }
        return s + String(repeating: " ", count: width - s.count)
    }
}
