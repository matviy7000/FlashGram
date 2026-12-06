import Foundation
import UIKit
import XCTest
@testable import GGInterface

final class GGBadgePackageTests: XCTestCase {
    private func json(_ object: [String: Any]) throws -> Data {
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func textPackage() -> [String: Any] {
        return [
            "format": "ggbadge",
            "version": 1,
            "document": ["layers": [["type": "text", "string": "Привіт 👋"]]],
            "assets": [String: Any]()
        ]
    }

    private func picture() throws -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let image = UIGraphicsImageRenderer(size: CGSize(width: 2.0, height: 2.0), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0.0, y: 0.0, width: 2.0, height: 2.0))
        }
        return try XCTUnwrap(image.pngData())
    }

    func testTextRoundTripKeepsAllSixteenLayers() throws {
        var document = GGBadgeDocument.new(name: "Перевірка", text: "")
        document.background = .gradient
        document.gradientAngle = 45.0
        document.layers = (0 ..< GGBadgeDocument.maxLayers).map { index in
            var layer = GGBadgeDocument.Layer.makeText("Текст \(index) 👋")
            layer.isHidden = index == 3
            layer.fontName = "Helvetica"
            layer.strokeWidth = 0.5
            return layer
        }
        let data = try XCTUnwrap(GGBadgePackage.encode(document, assets: [:]))
        let decoded = try XCTUnwrap(GGBadgePackage.decode(data))
        XCTAssertEqual(decoded.document.name, document.name)
        XCTAssertEqual(decoded.document.layers, document.layers)
        XCTAssertEqual(decoded.document.background, document.background)
        XCTAssertEqual(decoded.document.gradientAngle, document.gradientAngle)
        XCTAssertTrue(decoded.assets.isEmpty)
    }

    func testImageRoundTripKeepsHiddenAndSharedImageLayers() throws {
        let png = try self.picture()
        var document = GGBadgeDocument.new(name: "Image", text: "")
        var hidden = GGBadgeDocument.Layer.makeImage("picture.png", fitMode: .fill)
        hidden.isHidden = true
        document.layers = [hidden, .makeImage("picture.png", fitMode: .fit)]
        let data = try XCTUnwrap(GGBadgePackage.encode(document, assets: ["picture.png": png]))
        let decoded = try XCTUnwrap(GGBadgePackage.decode(data))
        XCTAssertEqual(decoded.document.layers, document.layers)
        XCTAssertEqual(decoded.assets.count, 1)
        XCTAssertEqual(decoded.assets.first?.0, "picture.png")
        XCTAssertEqual(decoded.assets.first?.1.size, CGSize(width: 2.0, height: 2.0))
    }

    func testMalformedEnvelopeFieldsAreNotIgnored() throws {
        for field in ["format", "version", "document", "assets"] {
            for invalid in [NSNull(), true, "invalid", [1, 2]] as [Any] {
                var package = self.textPackage()
                package[field] = invalid
                XCTAssertNil(GGBadgePackage.decode(try self.json(package)), "\(field): \(invalid)")
            }
        }
        var package = self.textPackage()
        package["format"] = 1
        XCTAssertNil(GGBadgePackage.decode(try self.json(package)))
        package = self.textPackage()
        // An invalid document must not fall back to the otherwise valid bare legacy layers.
        package["document"] = NSNull()
        package["layers"] = [["type": "text", "string": "fallback"]]
        XCTAssertNil(GGBadgePackage.decode(try self.json(package)))
    }

    func testBareLegacyTextBadgeMayOmitEnvelopeAndAssets() throws {
        let bare: [String: Any] = ["layers": [["type": "text", "string": "Legacy"]]]
        let decoded = try XCTUnwrap(GGBadgePackage.decode(try self.json(bare)))
        XCTAssertEqual(decoded.document.layers.first?.text, "Legacy")
        XCTAssertTrue(decoded.assets.isEmpty)
    }

    func testOwnModelDoesNotFallBackAfterDecodingFailure() throws {
        let document = GGBadgeDocument.new(name: "Own", text: "Text")
        let ownData = try JSONEncoder().encode(document)
        var own = try XCTUnwrap(JSONSerialization.jsonObject(with: ownData) as? [String: Any])
        XCTAssertNotNil(GGBadgePackage.decode(ownData))
        var layers = try XCTUnwrap(own["layers"] as? [[String: Any]])
        layers[0]["kind"] = "invalid"
        layers[0]["type"] = "text"
        layers[0]["string"] = "fallback"
        own["layers"] = layers
        XCTAssertNil(GGBadgePackage.decode(try self.json(own)))
    }

    func testMissingCorruptAndUnexpectedAssetsRefuseTheWholePackage() throws {
        let png = try self.picture()
        var document = GGBadgeDocument.new(name: "Image", text: "")
        var image = GGBadgeDocument.Layer.makeImage("picture.png", fitMode: .fit)
        image.isHidden = true
        document.layers = [image]
        XCTAssertNil(GGBadgePackage.encode(document, assets: [:]))
        XCTAssertNil(GGBadgePackage.encode(document, assets: ["picture.png": Data([1])]))
        XCTAssertNil(GGBadgePackage.encode(document, assets: ["picture.png": png, "extra.png": png]))
        let valid = try XCTUnwrap(GGBadgePackage.encode(document, assets: ["picture.png": png]))
        var package = try XCTUnwrap(JSONSerialization.jsonObject(with: valid) as? [String: Any])
        for invalidAssets in [
            [String: String](),
            ["picture.png": Data([1]).base64EncodedString()],
            ["picture.png": png.base64EncodedString(), "extra.png": "not-base64"]
        ] {
            package["assets"] = invalidAssets
            XCTAssertNil(GGBadgePackage.decode(try self.json(package)))
        }
    }

    func testTraversalAndCaseOrUnicodeCollisionsAreRejected() throws {
        let base64 = try self.picture().base64EncodedString()
        for names in [["../a.png"], ["a.png", "A.png"], ["é.png", "É.png"]] {
            var package = self.textPackage()
            package["assets"] = Dictionary(uniqueKeysWithValues: names.map { ($0, base64) })
            XCTAssertNil(GGBadgePackage.decode(try self.json(package)))
        }
    }

    func testPackageAssetAndLayerLimitsAreEnforced() throws {
        XCTAssertNil(GGBadgePackage.decode(Data(repeating: 0, count: GGBadgePackage.maxPackageBytes + 1)))
        var package = self.textPackage()
        package["assets"] = ["large.png": Data(repeating: 0, count: GGBadgePackage.maxAssetBytes + 1).base64EncodedString()]
        XCTAssertNil(GGBadgePackage.decode(try self.json(package)))
        package = self.textPackage()
        package["document"] = ["layers": Array(repeating: ["type": "text", "string": "Text"], count: GGBadgeDocument.maxLayers + 1)]
        XCTAssertNil(GGBadgePackage.decode(try self.json(package)))
        var document = GGBadgeDocument.new(name: "Too many", text: "")
        document.layers = Array(repeating: .makeText("Text"), count: GGBadgeDocument.maxLayers + 1)
        XCTAssertNil(GGBadgePackage.encode(document, assets: [:]))
    }
}
