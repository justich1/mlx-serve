import XCTest
import Foundation

final class CzechLocalizationTests: XCTestCase {
    func testCzechCatalogResolvesAndFormats() throws {
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/MLXServe/Resources")
        let url = resources.appendingPathComponent("cs.lproj")
        let data = try Data(contentsOf: url.appendingPathComponent("Localizable.strings"))
        let entries = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String])
        let bundle = try XCTUnwrap(Bundle(url: url))
        XCTAssertGreaterThan(entries.count, 1000)
        for (key, value) in entries {
            XCTAssertFalse(value.isEmpty, key)
            XCTAssertEqual(bundle.localizedString(forKey: key, value: nil, table: nil), value, key)
        }
        XCTAssertEqual(bundle.localizedString(forKey: "Settings", value: nil, table: nil), "Nastavení")
        XCTAssertEqual(bundle.localizedString(forKey: "unknown-key", value: nil, table: nil), "unknown-key")
        XCTAssertEqual(String(format: bundle.localizedString(forKey: "Download %@", value: nil, table: nil), "Qwen"), "Stáhnout Qwen")
        XCTAssertNotEqual(bundle.localizedString(forKey: "NSMicrophoneUsageDescription", value: nil, table: "InfoPlist"), "NSMicrophoneUsageDescription")
    }
}
