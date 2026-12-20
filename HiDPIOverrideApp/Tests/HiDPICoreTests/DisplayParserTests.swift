import Foundation
import XCTest
@testable import HiDPICore

private final class MockGraphicsService: DisplayGraphicsProviding {
    let externals: [CGExternalDisplayInfo]
    let nativeByID: [UInt32: Resolution]
    let modesByID: [UInt32: [DisplayModeInfo]]
    let currentByID: [UInt32: DisplayModeInfo]

    init(
        externals: [(id: UInt32, vendor: Int, model: Int)],
        nativeByID: [UInt32: Resolution] = [:],
        modesByID: [UInt32: [DisplayModeInfo]] = [:],
        currentByID: [UInt32: DisplayModeInfo] = [:]
    ) {
        self.externals = externals.map { CGExternalDisplayInfo(id: $0.id, vendor: $0.vendor, model: $0.model) }
        self.nativeByID = nativeByID
        self.modesByID = modesByID
        self.currentByID = currentByID
    }

    func onlineExternalDisplayInfos() -> [CGExternalDisplayInfo] { externals }
    func modes(for displayID: UInt32) -> [DisplayModeInfo] { modesByID[displayID] ?? [] }
    func currentMode(for displayID: UInt32) -> DisplayModeInfo? { currentByID[displayID] }
    func nativeResolution(for displayID: UInt32) -> Resolution? { nativeByID[displayID] }
    func switchMode(displayID: UInt32, to target: DisplayModeInfo, persistence: DisplayModePersistence) throws {}
}

final class DisplayParserTests: XCTestCase {
    func testParseSystemProfilerFiltersBuiltInAndHandlesMissingIDs() throws {
        let json = """
        {
          "SPDisplaysDataType": [
            {
              "spdisplays_ndrvs": [
                {
                  "_name": "Color LCD",
                  "spdisplays_connection_type": "spdisplays_internal",
                  "_spdisplays_display-vendor-id": "610",
                  "_spdisplays_display-product-id": "a050"
                },
                {
                  "_name": "Test UltraWide",
                  "_spdisplays_pixels": "6016 x 2520",
                  "_spdisplays_resolution": "3008 x 1260 @ 100.00Hz"
                }
              ]
            }
          ]
        }
        """
        let displays = try DisplayDetector.parseSystemProfilerJSON(Data(json.utf8))
        XCTAssertEqual(displays.count, 1)
        XCTAssertEqual(displays[0].name, "Test UltraWide")
        XCTAssertNil(displays[0].vendorID)
        XCTAssertNil(displays[0].productID)
        XCTAssertEqual(displays[0].spPixels, Resolution(6016, 2520))
        XCTAssertEqual(displays[0].spResolution, "3008 x 1260 @ 100.00Hz")
    }

    func testParseIOMobileFramebufferIgnoresBuiltInAndNativeFormatTrap() throws {
        let plist: [[String: Any]] = [
            [
                "external": false,
                "DisplayAttributes": [
                    "ProductAttributes": [
                        "LegacyManufacturerID": 0x0610,
                        "ProductID": 0xa050,
                        "ProductName": "Color LCD"
                    ]
                ]
            ],
            [
                "external": true,
                "DisplayAttributes": [
                    "NativeFormatHorizontalPixels": 1920,
                    "NativeFormatVerticalPixels": 1080,
                    "ProductAttributes": [
                        "LegacyManufacturerID": 6699,
                        "ProductID": 3021,
                        "ProductName": "Test UltraWide"
                    ]
                ]
            ]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let displays = DisplayDetector.parseIOMobileFramebufferPlist(data)

        XCTAssertEqual(displays.count, 1)
        XCTAssertEqual(displays[0].name, "Test UltraWide")
        XCTAssertEqual(displays[0].vendorID, 0x1a2b)
        XCTAssertEqual(displays[0].productID, 0xbcd)
        XCTAssertNil(displays[0].nativeResolution) // Must NOT adopt misleading 1920x1080
    }

    func testParseIODisplayConnectIntelFallbackSkipsBacklight() throws {
        let plist: [[String: Any]] = [
            [
                "IOObjectClass": "AppleBacklightDisplay",
                "DisplayVendorID": 1552,
                "DisplayProductID": 41000,
                "DisplayProductName": ["en_US": "Internal"]
            ],
            [
                "IOObjectClass": "AppleDisplay",
                "DisplayVendorID": 6699,
                "DisplayProductID": 3021,
                "DisplayProductName": ["en_US": "Test UltraWide"]
            ]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let displays = DisplayDetector.parseIODisplayConnectPlist(data)
        XCTAssertEqual(displays.count, 1)
        XCTAssertEqual(displays[0].name, "Test UltraWide")
        XCTAssertEqual(displays[0].vendorID, 6699)
        XCTAssertEqual(displays[0].productID, 3021)
    }

    func testConnectionMappingExtractsOnlyMaxWMaxHAndIgnoresSwappedProductID() {
        let text = """
        | |   "ConnectionMapping" = ({"ProductID"=52491,"ProductName"="Test UltraWide","MaxW"=3440,"MaxH"=1440})
        """
        let map = DisplayDetector.parseConnectionMappingText(text)
        XCTAssertEqual(map["Test UltraWide"], Resolution(3440, 1440))
    }

    func testMergeDisplaysIORegFallbackAndNativePriority() {
        let sp = [
            ExternalDisplay(name: "Test UltraWide", vendorID: nil, productID: nil, spPixels: Resolution(6016, 2520), spResolution: "3008 x 1260 @ 100.00Hz")
        ]
        let io = [
            ExternalDisplay(name: "Test UltraWide", vendorID: 6699, productID: 3021, idSource: "ioreg IOMobileFramebufferShim.DisplayAttributes")
        ]
        let mockCG = MockGraphicsService(
            externals: [(id: 3, vendor: 6699, model: 3021)],
            nativeByID: [3: Resolution(3440, 1440)]
        )
        let merged = DisplayDetector.mergeDisplays(
            sp: sp,
            io: io,
            cgExternals: mockCG.externals,
            cgService: mockCG,
            connectionMappingProvider: { ["Test UltraWide": Resolution(2560, 1080)] }
        )

        XCTAssertEqual(merged.count, 1)
        XCTAssertEqual(merged[0].vendorID, 6699)
        XCTAssertEqual(merged[0].productID, 3021)
        XCTAssertEqual(merged[0].cgDisplayID, 3)
        XCTAssertTrue(merged[0].idSource.contains("ioreg fallback"))
        XCTAssertEqual(merged[0].nativeResolution, Resolution(3440, 1440))
        XCTAssertEqual(merged[0].nativeSource, "CoreGraphics (kDisplayModeNativeFlag)")
    }

    func testVerifyEngineReportsExposedAndMissingModes() {
        let display = ExternalDisplay(name: "Test UltraWide", vendorID: 0x1a2b, productID: 0xbcd, nativeResolution: Resolution(3440, 1440), cgDisplayID: 3)
        let mockCG = MockGraphicsService(
            externals: [(id: 3, vendor: 0x1a2b, model: 0xbcd)],
            modesByID: [
                3: [
                    DisplayModeInfo(width: 3008, height: 1260, pixelWidth: 6016, pixelHeight: 2520, refreshRate: 50, ioFlags: 3, isUsableForDesktopGUI: true),
                    DisplayModeInfo(width: 3008, height: 1260, pixelWidth: 6016, pixelHeight: 2520, refreshRate: 100, ioFlags: 3, isUsableForDesktopGUI: true),
                    DisplayModeInfo(width: 3440, height: 1440, pixelWidth: 3440, pixelHeight: 1440, refreshRate: 100, ioFlags: 0x02000000, isUsableForDesktopGUI: true)
                ]
            ],
            currentByID: [
                3: DisplayModeInfo(width: 3008, height: 1260, pixelWidth: 6016, pixelHeight: 2520, refreshRate: 100, ioFlags: 3, isUsableForDesktopGUI: true)
            ]
        )

        let report = VerifyEngine.verify(
            display: display,
            targets: [Resolution(3008, 1260), Resolution(3328, 1392)],
            cgService: mockCG,
            spDisplays: [ExternalDisplay(name: "Test UltraWide", vendorID: 0x1a2b, productID: 0xbcd, spPixels: Resolution(6016, 2520), spResolution: "3008 x 1260 @ 100.00Hz")],
            overridesRoot: "/nonexistent/overrides",
            bootTime: nil
        )

        XCTAssertFalse(report.allTargetsExposed)
        XCTAssertEqual(report.maxObservedBackingWidth, 6016)
        XCTAssertTrue(report.spLooksHiDPI)
        XCTAssertTrue(report.targetResults[0].isExposed)
        XCTAssertEqual(report.targetResults[0].refreshRates, [100, 50])
        XCTAssertFalse(report.targetResults[1].isExposed)
        XCTAssertTrue(report.targetResults[1].reason.contains("6656px > 관측 최대 6016px"))
    }
}
