import Foundation
import XCTest
@testable import HiDPICore

final class CodecParityTests: XCTestCase {
    func testScaleResolutionsExactByteParityWithPythonCLI() throws {
        let targets = [
            Resolution(2560, 1080),
            Resolution(2752, 1152),
            Resolution(3008, 1260),
            Resolution(3328, 1392)
        ]
        let entries = ScaleResolutionCodec.buildEntries(
            targets: targets,
            native: Resolution(3440, 1440),
            flag1: HiDPIConstants.defaultFlag1,
            includeNative: true
        )

        let expectedBase64 = [
            "AAANcAAABaA=",
            "AAAUAAAACHA=",
            "AAAUAAAACHAAAAAJACAAAA==",
            "AAAVgAAACQA=",
            "AAAVgAAACQAAAAAJACAAAA==",
            "AAAXgAAACdg=",
            "AAAXgAAACdgAAAAJACAAAA==",
            "AAAaAAAACuA=",
            "AAAaAAAACuAAAAAJACAAAA=="
        ]
        let expectedHex = [
            "00000d70000005a0",
            "0000140000000870",
            "00001400000008700000000900200000",
            "0000158000000900",
            "00001580000009000000000900200000",
            "00001780000009d8",
            "00001780000009d80000000900200000",
            "00001a0000000ae0",
            "00001a0000000ae00000000900200000"
        ]

        XCTAssertEqual(entries.count, 9)
        XCTAssertEqual(entries.map { $0.base64EncodedString() }, expectedBase64)
        XCTAssertEqual(entries.map { ScaleResolutionCodec.decodeEntry($0).hexString }, expectedHex)
    }

    func testDecodeRoundTripAndHiDPILogicals() {
        let entries = ScaleResolutionCodec.buildEntries(
            targets: [Resolution(3008, 1260), Resolution(2560, 1080)],
            native: Resolution(3440, 1440),
            flag1: 0x00000009,
            includeNative: true
        )
        let decoded = entries.map(ScaleResolutionCodec.decodeEntry)
        XCTAssertFalse(decoded[0].isHiDPI)
        XCTAssertEqual(decoded[0].pixelWidth, 3440)
        XCTAssertEqual(decoded[0].pixelHeight, 1440)

        XCTAssertTrue(decoded[2].isHiDPI)
        XCTAssertEqual(decoded[2].logicalResolution, Resolution(3008, 1260))
        XCTAssertEqual(decoded[2].flags, [0x00000009, 0x00200000])

        let logicals = ScaleResolutionCodec.extractHiDPILogicals(from: entries)
        XCTAssertEqual(logicals, [Resolution(2560, 1080), Resolution(3008, 1260)])
    }

    func testDeduplicationAndNoNativeOption() {
        let entries = ScaleResolutionCodec.buildEntries(
            targets: [Resolution(2560, 1080), Resolution(2560, 1080)],
            native: Resolution(3440, 1440),
            flag1: 0x00000001,
            includeNative: false
        )
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(ScaleResolutionCodec.decodeEntry(entries[1]).flags, [0x00000001, 0x00200000])
    }

    func testXMLPlistSerializationContainsExpectedKeysAndMarker() throws {
        let display = ExternalDisplay(name: "Test UltraWide", vendorID: 0x1a2b, productID: 0xbcd, nativeResolution: Resolution(3440, 1440))
        let targets = [Resolution(2560, 1080), Resolution(3008, 1260)]
        let entries = ScaleResolutionCodec.buildEntries(targets: targets, native: display.nativeResolution)
        let dict = ScaleResolutionCodec.buildPlistDictionary(
            display: display,
            entries: entries,
            targets: targets,
            flag1: HiDPIConstants.defaultFlag1,
            generatedAt: Date(timeIntervalSince1970: 1_766_191_700)
        )
        let xml = try ScaleResolutionCodec.serializeXMLPlist(dict)
        let parsed = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: xml, options: [], format: nil) as? [String: Any]
        )

        XCTAssertEqual(parsed["DisplayProductName"] as? String, "Test UltraWide")
        XCTAssertEqual(parsed["DisplayVendorID"] as? Int, 6699)
        XCTAssertEqual(parsed["DisplayProductID"] as? Int, 3021)
        XCTAssertEqual((parsed["scale-resolutions"] as? [Data])?.count, 5)

        let marker = try XCTUnwrap(parsed[HiDPIConstants.markerKey] as? [String: Any])
        XCTAssertEqual(marker["version"] as? String, HiDPIConstants.toolVersion)
        XCTAssertEqual(marker["flag1"] as? String, "0x00000009")
        XCTAssertEqual(marker["targets"] as? [String], ["2560x1080", "3008x1260"])
        XCTAssertNotNil(marker["generated"] as? String)
    }

    func testResolutionParsing() {
        XCTAssertEqual(Resolution.parse("2560x1080"), Resolution(2560, 1080))
        XCTAssertEqual(Resolution.parse(" 3328 × 1392 "), Resolution(3328, 1392))
        XCTAssertEqual(Resolution.parse("2752*1152"), Resolution(2752, 1152))
        XCTAssertNil(Resolution.parse("0x1080"))
        XCTAssertNil(Resolution.parse("20000x1000"))
        XCTAssertNil(Resolution.parse("invalid"))
    }
}
