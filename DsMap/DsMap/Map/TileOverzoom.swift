import MapKit
import UIKit

/// 過度縮放:要求的圖磚層級超過來源最高層級時,改取最高層級的上層圖磚,裁出對應的子區塊並放大。
///
/// 為什麼需要:3x 螢幕上 MapKit 在地圖 N 級時會要 N+1 級圖磚(實測 18 級畫面要 z19)。
/// `MKTileOverlay.maximumZ` 只要小於這個層級,MapKit **不會**退回放大,而是直接留白。
/// 所以把 `maximumZ` 設得夠大,超出來源實際提供的層級由這裡補。
enum TileOverzoom {
    /// 對應到來源最高層級的上層圖磚位置與子區塊索引。
    static func parent(of path: MKTileOverlayPath, nativeMaxZ: Int) -> (parent: MKTileOverlayPath, dz: Int, subX: Int, subY: Int) {
        let dz = path.z - nativeMaxZ
        let mask = (1 << dz) - 1
        let parentPath = MKTileOverlayPath(x: path.x >> dz, y: path.y >> dz, z: nativeMaxZ, contentScaleFactor: path.contentScaleFactor)
        return (parentPath, dz, path.x & mask, path.y & mask)
    }

    /// 從上層圖磚裁出 (subX, subY) 子區塊並放大成 256×256。
    static func crop(_ parentData: Data, dz: Int, subX: Int, subY: Int) -> Data? {
        guard let image = UIImage(data: parentData), let cg = image.cgImage else { return nil }
        let parts = CGFloat(1 << dz)
        let w = CGFloat(cg.width) / parts, h = CGFloat(cg.height) / parts
        guard let piece = cg.cropping(to: CGRect(x: CGFloat(subX) * w, y: CGFloat(subY) * h, width: w, height: h)) else { return nil }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: 256, height: 256)
        let out = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            ctx.cgContext.interpolationQuality = .high
            UIImage(cgImage: piece).draw(in: CGRect(origin: .zero, size: size))
        }
        return out.jpegData(compressionQuality: 0.9)
    }
}
