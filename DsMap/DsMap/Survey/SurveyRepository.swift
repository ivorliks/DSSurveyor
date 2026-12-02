import Foundation
import Observation
import Survey

/// 目前項目的測量點清單,自動存檔(JSON,存在項目資料夾)。
/// Android 版只存記憶體;iOS 容易在背景被回收,所以每次變動都寫檔,避免現場資料遺失。
@Observable
final class SurveyRepository {
    private(set) var points: [SurveyPoint]
    /// 刪除的點(雲端同步要把刪除送出去),存在同一資料夾的 survey-deleted.json。
    private(set) var deleted: [Tombstone]
    /// 新增的點沒有指定圖層時,決定它的圖層(依編碼庫;由 App 設定)。
    @ObservationIgnored var layerResolver: ((SurveyPoint) -> String)?

    @ObservationIgnored private var fileURL: URL
    @ObservationIgnored private let saveQueue = DispatchQueue(label: "dsmap.survey.save")
    @ObservationIgnored private let pendingLock = NSLock()
    @ObservationIgnored private var pendingSave: ([SurveyPoint], URL)?

    init(fileURL: URL? = nil) {
        let url = fileURL ?? Self.defaultFileURL()
        self.fileURL = url
        points = Self.read(url)
        deleted = Self.readDeleted(Self.deletedURL(url))
    }

    /// 切換項目:先等尚未寫完的存檔完成,再改讀新項目的檔案。
    /// 等排隊中的存檔寫完(項目資料夾搬移前呼叫)。
    func flush() { saveQueue.sync {} }

    func load(from url: URL) {
        saveQueue.sync {}
        fileURL = url
        points = Self.read(url)
        deleted = Self.readDeleted(Self.deletedURL(url))
        dlog("SURVEY", "載入 \(url.deletingLastPathComponent().lastPathComponent),共 \(points.count) 點")
    }

    static func read(_ url: URL) -> [SurveyPoint] {
        ProjectFileGuard.decode([SurveyPoint].self, from: url) ?? []
    }

    static let deletedFile = "survey-deleted.json"

    private static func deletedURL(_ pointsURL: URL) -> URL {
        pointsURL.deletingLastPathComponent().appendingPathComponent(deletedFile)
    }

    private static func readDeleted(_ url: URL) -> [Tombstone] {
        ProjectFileGuard.decode([Tombstone].self, from: url) ?? []
    }

    /// 新增前補上圖層與修改時間。
    private func stamped(_ point: SurveyPoint, now: Int64) -> SurveyPoint {
        var p = point
        if p.layer == nil { p.layer = layerResolver?(p) }
        if p.updatedAtMillis == nil { p.updatedAtMillis = now }
        return p
    }

    private static func nowMillis() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    private static func defaultFileURL() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("DsMap")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("survey-points.json")
    }

    func add(_ point: SurveyPoint) {
        let point = stamped(point, now: Self.nowMillis())
        points.append(point)
        dlog("SURVEY", "新增 \(point.name) fix=\(point.fixQuality) 共 \(points.count) 點")
        persist()
    }

    func add(contentsOf newPoints: [SurveyPoint]) {
        let now = Self.nowMillis()
        points.append(contentsOf: newPoints.map { stamped($0, now: now) })
        dlog("SURVEY", "新增 \(newPoints.count) 點,共 \(points.count) 點")
        persist()
    }

    func remove(ids: Set<UUID>) {
        let removedPhotos = Set(points.filter { ids.contains($0.id) }.compactMap(\.photoPath))
        recordDeleted(points.filter { ids.contains($0.id) }.map(\.id))
        points.removeAll { ids.contains($0.id) }
        deleteUnreferencedPhotos(among: removedPhotos)
        dlog("SURVEY", "刪除 \(ids.count) 點,剩 \(points.count) 點")
        persist()
    }

    func clear() {
        let removedPhotos = Set(points.compactMap(\.photoPath))
        recordDeleted(points.map(\.id))
        points.removeAll()
        deleteUnreferencedPhotos(among: removedPhotos)
        dlog("SURVEY", "已清除全部")
        persist()
    }

    private func recordDeleted(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let now = Self.nowMillis()
        deleted.append(contentsOf: ids.map { Tombstone(id: $0, deletedAtMillis: now) })
        let snapshot = deleted
        let url = Self.deletedURL(fileURL)
        saveQueue.async { SaveHealth.write(snapshot, to: url) }
    }

    /// 重寫測量點與刪除紀錄(存檔失敗後使用者按「重試」)。
    func resave() {
        persist()
        let snapshot = deleted
        let url = Self.deletedURL(fileURL)
        saveQueue.async { SaveHealth.write(snapshot, to: url) }
    }

    /// 刪點後,不再被任何點使用的相片才刪除(單點多紀錄的多個點共用同一張相片)。
    private func deleteUnreferencedPhotos(among candidates: Set<String>) {
        let stillUsed = Set(points.compactMap(\.photoPath))
        for path in candidates.subtracting(stillUsed) { PhotoStore.delete(path) }
    }

    /// 下一個自動點名:`prefix` + 序號,若已存在就往後找。
    func nextAutoName(prefix: String = "P") -> String {
        let existing = Set(points.map(\.name))
        var n = points.count + 1
        while existing.contains("\(prefix)\(n)") { n += 1 }
        return "\(prefix)\(n)"
    }

    /// 每次修改都立即排入存檔(不延遲,避免 App 被關掉時掉點);但前一次還沒寫完時不再多排一個,
    /// 由排隊中的那次寫入最新內容。連續紀錄、點數多時不會累積一串整檔重寫。
    private func persist() {
        let job = (points, fileURL)
        let needsSchedule = pendingLock.withLock { () -> Bool in
            defer { pendingSave = job }
            return pendingSave == nil
        }
        guard needsSchedule else { return }
        saveQueue.async { [pendingLock, weak self] in
            guard let self else { return }
            guard let (snapshot, url) = pendingLock.withLock({ () -> ([SurveyPoint], URL)? in
                defer { self.pendingSave = nil }
                return self.pendingSave
            }) else { return }
            SaveHealth.write(snapshot, to: url)
        }
    }
}
