import AppKit
import Foundation
import XCTest
@testable import NeoY

final class NeoSpriteFaceFitTests: XCTestCase {
    private let png = Data([137, 80, 78, 71, 13, 10, 26, 10])

    func testFaceFitIsAnExactOwnerOnlyNoStoreOperation() {
        let path = NeoSpriteStudioWeb.faceFit
        let headers = ["origin": NeoPersonalBrowser.origin, "sec-fetch-site": "same-origin",
                       "x-neo-sprite-processing": "face-fit-v1", "content-type": "image/png"]
        func result(_ method: String, _ target: String, _ requestHeaders: [String: String],
                    body: Data? = nil, enabled: Bool = true, auth: Bool = true) -> NeoSpriteStudioWeb.Reply? {
            NeoSpriteStudioWeb.stillRejection(method: method, target: target, headers: requestHeaders,
                                              body: body ?? png, enabled: enabled, authenticate: { auth })
        }
        XCTAssertFalse(NeoSpriteStudioWeb.processesStill(path + "?via=other"))
        XCTAssertEqual(result("GET", path, headers)?.status, 405)
        XCTAssertEqual(result("POST", path + "/", headers)?.status, 404)
        XCTAssertEqual(result("POST", path + "?other=1", headers)?.status, 404)
        XCTAssertEqual(result("POST", path, headers, enabled: false)?.status, 404)
        XCTAssertEqual(result("POST", path, headers, auth: false)?.status, 401)
        XCTAssertEqual(result("POST", path, headers, body: .init())?.status, 400)
        XCTAssertEqual(result("POST", path, headers, body: Data(count: NeoSpriteStill.maxBytes + 1))?.status, 413)
        XCTAssertEqual(result("POST", path, headers.merging(["origin": "https://elsewhere.invalid"]) { _, b in b })?.status, 403)
        XCTAssertEqual(result("POST", path, headers.merging(["sec-fetch-site": "same-site"]) { _, b in b })?.status, 403)
        XCTAssertEqual(result("POST", path, headers.merging(["x-neo-sprite-processing": "cutout-v1"]) { _, b in b })?.status, 403)
        XCTAssertEqual(result("POST", path, headers.merging(["service-worker": "script"]) { _, b in b })?.status, 403)
        XCTAssertEqual(result("POST", path, headers.merging(["content-type": "image/jpeg"]) { _, b in b })?.status, 415)
        XCTAssertEqual(result("POST", path, headers, auth: false)?.headers["Cache-Control"], "no-store")
        XCTAssertNil(result("POST", path, headers))
        XCTAssertNil(result("POST", NeoSpriteStudioWeb.cutout,
                            headers.merging(["x-neo-sprite-processing": "cutout-v1"]) { _, b in b }))
    }

    func testRealVisionRejectsInvalidPNGAndBlankStill() throws {
        XCTAssertThrowsError(try NeoSpriteFaceFitter.shared.fit(png)) {
            guard case NeoSpriteFaceFitter.Failure.invalid = $0 else { return XCTFail("invalid image expected") }
        }
        let size = NeoSpriteStill.side
        let bmp = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: size * 4, bitsPerPixel: 32))
        let data = try XCTUnwrap(bmp.bitmapData)
        data.initialize(repeating: 255, count: size * size * 4)
        let blankPNG = try XCTUnwrap(bmp.representation(using: .png, properties: [:]))
        XCTAssertNotNil(NeoSpriteStill.image(blankPNG))
        XCTAssertThrowsError(try NeoSpriteFaceFitter.shared.fit(blankPNG)) {
            guard case NeoSpriteFaceFitter.Failure.noFrontalFace = $0 else { return XCTFail("no face expected: \($0)") }
        }
    }

    @MainActor
    func testVisualFitIsBoundedAndChangesNativeWirePartsWithoutPrivateInput() throws {
        let fit = NeoSpriteChibiProfile.fit(.init(observedAspect: 0.92, eyeSpacing: 0.48, eyeWidth: 0.19,
                                                  lowerFaceWidth: 0.56, noseWidth: 0.18, mouthWidth: 0.39))
        XCTAssertGreaterThan(fit.headWidth, 1)
        XCTAssertGreaterThan(fit.eyeSpacing, 1)
        XCTAssertLessThan(fit.lowerFace, 1)
        XCTAssertNotEqual(NeoSpriteChibiWire.model(fit).root.children.count, 0)
        func search(_ part: NeoSpriteChibiWire.Part, _ name: String) -> NeoSpriteChibiWire.Part? {
            if part.name == name { return part }
            for child in part.children { if let found = search(child, name) { return found } }
            return nil
        }
        let standard = NeoSpriteChibiWire.model().root, custom = NeoSpriteChibiWire.model(fit).root
        XCTAssertNotEqual(search(standard, "NeoSpriteHead")?.scale, search(custom, "NeoSpriteHead")?.scale)
        XCTAssertNotEqual(search(standard, "ChibiEyeL")?.position, search(custom, "ChibiEyeL")?.position)
        XCTAssertNotEqual(search(standard, "ChibiNose")?.scale, search(custom, "ChibiNose")?.scale)
        XCTAssertNotEqual(search(standard, "ChibiLips")?.scale, search(custom, "ChibiLips")?.scale)
        let wire = try JSONDecoder().decode(NeoSpriteChibiWire.Model.self, from: NeoSpriteChibiWire.data(fit))
        XCTAssertEqual(wire.version, 1)
        let over = NeoSpriteChibiProfile.fit(.init(observedAspect: .infinity, eyeSpacing: 900, eyeWidth: 900,
                                                   lowerFaceWidth: 900, noseWidth: 900, mouthWidth: 900))
        XCTAssertEqual(over.headWidth, 1)
        XCTAssertEqual(over.eyeSpacing, 1.18, accuracy: 0.00001)
        XCTAssertEqual(over.noseWidth, 1.20, accuracy: 0.00001)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: NeoSpriteChibiWire.data(fit)) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["root", "version"])
    }
}
