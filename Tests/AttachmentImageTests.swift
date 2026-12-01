import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Partner

final class AttachmentImageTests: XCTestCase {
    private let files = AttachmentFiles(directory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    // Two 1×1 frames: black, then white.
    private let animatedGIF = Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAkQBACwAAAAAAQABAAACAkwBADs=")!

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: files.directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: files.directory)
    }

    func testImportedAnimatedGIFIsStoredAsAStill() throws {
        let attachment = try files.save(animatedGIF, name: "motion.gif", type: .gif)
        let data = try Data(contentsOf: files.url(for: attachment))
        let image = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(image), 1)
        XCTAssertEqual(attachment.mimeType, "image/jpeg")
    }

    func testResponsesCanReplayAnAnimatedGIFFromAnOlderLibrary() throws {
        let saved = ChatAttachment(id: UUID(), name: "motion.gif", mimeType: "image/gif")
        try animatedGIF.write(to: files.url(for: saved))
        let message = Message(role: "user", text: "", attachments: [saved])
        let input = try files.input(for: message, api: .responses)
        let blocks = try XCTUnwrap(input["content"] as? [Item])
        let uri = try XCTUnwrap(blocks.first?["image_url"] as? String)
        let parts = uri.components(separatedBy: ",")
        XCTAssertEqual(parts.first, "data:image/jpeg;base64")
        let bytes = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(parts.last)))
        let image = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(image), 1)
        XCTAssertEqual(CGImageSourceGetType(image) as String?, "public.jpeg")
        XCTAssertEqual(try Data(contentsOf: files.url(for: saved)), animatedGIF)
    }

    func testImportResizesACompressedImageAboveThePixelLimit() throws {
        let image = try XCTUnwrap(CGContext(data: nil, width: 16, height: 8001, bitsPerComponent: 8,
                                            bytesPerRow: 16, space: CGColorSpaceCreateDeviceGray(),
                                            bitmapInfo: CGImageAlphaInfo.none.rawValue)?.makeImage())
        let png = NSMutableData()
        let encoder = try XCTUnwrap(CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(encoder, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(encoder))
        let attachment = try files.save(png as Data, name: "screenshot.png", type: .png)
        let stored = try XCTUnwrap(CGImageSourceCreateWithURL(files.url(for: attachment) as CFURL, nil))
        let result = try XCTUnwrap(CGImageSourceCreateImageAtIndex(stored, 0, nil))
        XCTAssertLessThanOrEqual(result.height, 8000)
    }
}
