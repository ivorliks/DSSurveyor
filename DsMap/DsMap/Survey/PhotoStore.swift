import UIKit

/// 測量點隨附相片。檔案放在 Documents/survey-photos,`SurveyPoint.photoPath` 存相對於 Documents 的路徑
/// (App 更新或重裝後容器絕對路徑會改變,不能存絕對路徑)。
enum PhotoStore {
    static let folder = "survey-photos"

    static var documents: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    /// 將相對路徑(或既有的絕對路徑)解析成檔案位置;檔案不存在回傳 nil。
    static func url(for path: String?) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        let candidate = path.hasPrefix("/") ? URL(fileURLWithPath: path) : documents.appendingPathComponent(path)
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }

    /// 存 JPEG(長邊縮到 2048 px 內),回傳相對路徑。
    static func save(_ image: UIImage) throws -> String {
        let dir = documents.appendingPathComponent(folder)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = "photo_\(Int(Date().timeIntervalSince1970 * 1000)).jpg"
        guard let data = resized(image, maxSide: 2048).jpegData(compressionQuality: 0.85) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try data.write(to: dir.appendingPathComponent(name))
        return "\(folder)/\(name)"
    }

    static func delete(_ path: String?) {
        if let url = url(for: path) { try? FileManager.default.removeItem(at: url) }
    }

    private static func resized(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        guard longest > maxSide else { return image }
        let scale = maxSide / longest
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }
}
