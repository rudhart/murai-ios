import UIKit
import XCTest
@testable import MagpieRemote

func rgbaPixels(_ image: UIImage, width: Int, height: Int) throws -> [UInt8] {
    let cgImage = try XCTUnwrap(image.cgImage)
    let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    try pixels.withUnsafeMutableBytes { bytes in
        let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: width, height: height,
                                              bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: format))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
    }
    return pixels
}

final class ProviderIconTests: XCTestCase {
    func testRoutes() {
        XCTAssertEqual(ProviderIcon.route("file:pic_7.webp"), "/api/icons/pic_7.webp")
        XCTAssertEqual(ProviderIcon.route("cloud-9"), "/icons/cloud-9.svg")
        XCTAssertEqual(ProviderIcon.route("kimi-code-desktop"), "/icons/kimi-code-desktop.png")
        XCTAssertNil(ProviderIcon.route(nil))
        for name in ["generic", "", "file:", "../x", "file:../x", "a/b", "a:b", "file:a:b",
                     ".", "..", "file:..", "a b", "x?y", "%2F", "a\\b", "file:a/b"] {
            XCTAssertNil(ProviderIcon.route(name), name)
        }
    }

    func testOnlyProvidersAndQuotaCardsKeepIcons() throws {
        let row: MagpieJSON = .object(["id": .string("cloud"), "name": .string("Cloud"), "icon": .string("cloud-9")])
        let providers = try ManageCatalog.project(.object(["providers": .array([row])]), area: .providers)
        let agents = try ManageCatalog.project(.object(["agents": .array([row])]), area: .agents)
        XCTAssertEqual(providers.first?.icon, "cloud-9")
        XCTAssertEqual(QuotaCard(row, index: 0).icon, "cloud-9")
        XCTAssertNil(try XCTUnwrap(agents.first).icon)
    }

    func testSVGTransparencyAndVisibleContent() async throws {
        let fixtures = [
            #"<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 16"><circle cx="16" cy="8" r="7"/></svg>"#,
            #"<svg xmlns="http://www.w3.org/2000/svg" width="1em" height="1em" viewBox="0 0 8 8"><path fill="currentColor" d="M4 0L8 4L4 8L0 4Z"/></svg>"#
        ]
        for svg in fixtures {
            let image = await ProviderIcon.decode(Data(svg.utf8), mime: "image/svg+xml")
            let pixels = try rgbaPixels(XCTUnwrap(image), width: 96, height: 96)
            XCTAssertGreaterThan(pixels[(48 * 96 + 48) * 4 + 3], 200)
            for index in [0, 95, 95 * 96, 96 * 96 - 1] {
                XCTAssertEqual(pixels[index * 4 + 3], 0)
            }
        }
    }

    func testBrokenSVG() async {
        let image = await ProviderIcon.decode(Data("<svg><broken".utf8), mime: "image/svg+xml")
        XCTAssertNil(image)
    }
}
