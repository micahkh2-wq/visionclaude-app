import UIKit

enum Pictures {
    /// Turns what the glasses sent (JPEG or HEIC, any rotation) into an upright JPEG no larger than `side` pixels.
    static func jpeg(from data: Data, side: CGFloat, quality: CGFloat = 0.82) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let shrink = min(1, side / max(pixels.width, pixels.height, 1))
        let size = CGSize(width: max(1, (pixels.width * shrink).rounded()), height: max(1, (pixels.height * shrink).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format)
            .jpegData(withCompressionQuality: quality) { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
}
