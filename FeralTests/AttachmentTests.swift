import Foundation
import Testing
import UIKit

@testable import Feral

@Suite("图片读取")
struct ImageLoaderTests {
    @Test("长边压到 2048 以内并转成 JPEG")
    func downscale() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 3000, height: 2000))
        let image = renderer.image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 3000, height: 2000))
        }
        let source = try #require(image.pngData())

        let attachment = try ImageLoader.load(data: source)
        guard case .image(_, let jpeg, let mimeType) = attachment else {
            Issue.record("应当读成图片附件")
            return
        }
        let decoded = try #require(UIImage(data: jpeg))
        #expect(mimeType == "image/jpeg")
        #expect(max(decoded.size.width, decoded.size.height) <= ImageLoader.maxDimension)
    }

    @Test("粘贴板拿到的 UIImage 走同一条压缩链路")
    func loadsPastedImage() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 32))
        let image = renderer.image { context in
            UIColor.systemGreen.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
        }

        let attachment = try ImageLoader.load(image: image)
        guard case .image(_, let jpeg, let mimeType) = attachment else {
            Issue.record("应当读成图片附件")
            return
        }

        #expect(mimeType == "image/jpeg")
        let decoded = try #require(UIImage(data: jpeg))
        #expect(abs(decoded.size.width / decoded.size.height - 2) < 0.05)
    }
}
