import CoordSys
import Foundation
import GisIO
import Observation
import Survey

/// 項目(專案)屬性,存在項目資料夾的 project.json。
/// 目前項目的控制點校正開關以 `AppSettings` 為準,切換到別的項目時才寫回這裡;座標系統一律存在這裡。
struct ProjectInfo: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    let createdAt: Date
    var operatorName = ""
    var instrument = ""
    var projectDescription = ""
    var coordinates = ProjectCoordinateSettings()
    var useLocalization = false

    init(id: UUID, name: String, createdAt: Date, operatorName: String = "", instrument: String = "",
         projectDescription: String = "", coordinates: ProjectCoordinateSettings = ProjectCoordinateSettings(),
         useLocalization: Bool = false) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.operatorName = operatorName
        self.instrument = instrument
        self.projectDescription = projectDescription
        self.coordinates = coordinates
        self.useLocalization = useLocalization
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, createdAt, operatorName, instrument, projectDescription, coordinates, useLocalization
        /// 舊版:WGS84 / TWD97 / TWD67 字串。
        case coordSystem
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        operatorName = try c.decodeIfPresent(String.self, forKey: .operatorName) ?? ""
        instrument = try c.decodeIfPresent(String.self, forKey: .instrument) ?? ""
        projectDescription = try c.decodeIfPresent(String.self, forKey: .projectDescription) ?? ""
        coordinates = try c.decodeIfPresent(ProjectCoordinateSettings.self, forKey: .coordinates)
            ?? ProjectCoordinateSettings(legacy: try c.decodeIfPresent(String.self, forKey: .coordSystem))
        useLocalization = try c.decodeIfPresent(Bool.self, forKey: .useLocalization) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(operatorName, forKey: .operatorName)
        try c.encode(instrument, forKey: .instrument)
        try c.encode(projectDescription, forKey: .projectDescription)
        try c.encode(coordinates, forKey: .coordinates)
        try c.encode(useLocalization, forKey: .useLocalization)
    }
}

/// 項目清單的一列:屬性 + 點數 + 最後修改時間(資料夾內檔案的最新修改時間,與建立時間分開)。
struct ProjectSummary: Identifiable, Equatable {
    var info: ProjectInfo
    var pointCount: Int
    var modifiedAt: Date
    var id: UUID { info.id }
}

enum ProjectError: LocalizedError, Equatable {
    case emptyName, duplicateName, deletingCurrent

    var errorDescription: String? {
        switch self {
        case .emptyName: String(localized: "請輸入項目名稱。")
        case .duplicateName: String(localized: "已有同名的項目。")
        case .deletingCurrent: String(localized: "不能刪除目前開啟的項目,請先打開別的項目。")
        }
    }
}

/// 所有項目的存放與清單。每個項目一個資料夾 Documents/Projects/<項目名稱>/(比照 Cube-a 的 Project/<名稱>/,
/// 「檔案」App 看得到),內含 project.json、survey-points.json、survey-deleted.json、localization.json、layers.json(疊圖)、
/// cad-layers.json(測量圖層)、features.json(點線面圖徵)、<名稱>.SP。
/// 項目以 project.json 裡的 id 辨識,使用者在「檔案」App 改資料夾名稱也認得;在 App 裡改名會一併改資料夾名稱。
/// 匯入的圖資與相片仍在 Documents(路徑以 UUID 區分,不會撞名),刪除項目時一併清掉它用到的。
@MainActor
@Observable
final class ProjectStore {
    static let surveyFile = "survey-points.json"
    static let localizationFile = "localization.json"
    static let layersFile = "layers.json"
    static let cadLayersFile = "cad-layers.json"
    static let featuresFile = "features.json"
    private static let infoFile = "project.json"
    private static let currentKey = "current_project_id"

    private(set) var projects: [ProjectSummary] = []
    private(set) var current: ProjectInfo

    @ObservationIgnored private let root: URL
    /// 項目 id → 資料夾(`refresh` 時掃描 project.json 建立)。
    @ObservationIgnored private var folders: [UUID: URL] = [:]
    /// 目前項目的資料夾被改名(搬移)後呼叫,讓各資料庫改用新路徑。
    @ObservationIgnored var onCurrentDirectoryMoved: (() -> Void)?
    /// 目前項目的資料夾搬移前呼叫:先讓各資料庫寫完排隊中的存檔,免得寫到舊路徑又長出舊資料夾。
    @ObservationIgnored var onWillMoveCurrentDirectory: (() -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let documentsRoot: URL

    /// - Parameters:
    ///   - baseDirectory: 舊版單一資料所在(Application Support/DsMap);第一次啟動時把裡面的資料轉成第一個項目。
    init(settings: AppSettings, baseDirectory: URL? = nil, documentsRoot: URL? = nil, defaults: UserDefaults = .standard,
         now: Date = Date()) {
        let base = baseDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DsMap")
        self.defaults = defaults
        self.documentsRoot = documentsRoot ?? PhotoStore.documents
        root = self.documentsRoot.appendingPathComponent("Projects")
        current = ProjectInfo(id: UUID(), name: "", createdAt: now)

        let fm = FileManager.default
        let oldRoot = base.appendingPathComponent("Projects")
        if !fm.fileExists(atPath: root.path) {
            try? fm.createDirectory(at: root, withIntermediateDirectories: true)
            if fm.fileExists(atPath: oldRoot.path) {
                migrateFromApplicationSupport(oldRoot)
            } else {
                migrateLegacy(from: base, settings: settings, now: now)
            }
        }
        refresh()
        let savedID = defaults.string(forKey: Self.currentKey).flatMap(UUID.init(uuidString:))
        if let p = projects.first(where: { $0.id == savedID }) ?? projects.first {
            current = p.info
        } else {
            current = ProjectInfo(id: UUID(), name: Self.defaultName(existing: [], now: now), createdAt: now,
                                  coordinates: ProjectCoordinateSettings(legacy: settings.legacyCoordSystem),
                                  useLocalization: settings.useLocalization)
            folders[current.id] = freshFolder(for: current.name, id: current.id)
            write(current)
            refresh()
        }
        defaults.set(current.id.uuidString, forKey: Self.currentKey)
    }

    // MARK: - 路徑

    func directory(of id: UUID) -> URL {
        folders[id] ?? root.appendingPathComponent(id.uuidString)
    }

    /// 項目名稱 → 資料夾名稱:去掉檔名不能用的字元,開頭的「.」改成「_」(否則會變隱藏資料夾)。
    static func folderName(_ name: String) -> String {
        var s = String(name.map { "/:\\\0".contains($0) ? "_" : $0 })
        if s.hasPrefix(".") { s = "_" + s.dropFirst() }
        return s.isEmpty ? "_" : s
    }

    /// 新資料夾的位置:名稱已被別的資料夾(非本項目)占用就加 (2)、(3)…。
    private func freshFolder(for name: String, id: UUID) -> URL {
        let fm = FileManager.default
        let base = Self.folderName(name)
        var candidate = root.appendingPathComponent(base)
        var n = 2
        while fm.fileExists(atPath: candidate.path), folders[id]?.standardizedFileURL != candidate.standardizedFileURL {
            candidate = root.appendingPathComponent("\(base) (\(n))")
            n += 1
        }
        return candidate
    }

    func fileURL(_ name: String, of id: UUID? = nil) -> URL { directory(of: id ?? current.id).appendingPathComponent(name) }

    // MARK: - 清單

    func refresh() {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        var found: [UUID: URL] = [:]
        projects = dirs.compactMap { dir in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(Self.infoFile)),
                  let info = try? JSONDecoder().decode(ProjectInfo.self, from: data),
                  found[info.id] == nil else { return nil }  // 使用者複製資料夾造成重複 id:只認第一個
            found[info.id] = dir
            let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            let modified = files.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
                .max() ?? info.createdAt
            let count = SurveyRepository.read(dir.appendingPathComponent(Self.surveyFile)).count
            return ProjectSummary(info: info, pointCount: count, modifiedAt: modified)
        }
        .sorted { $0.modifiedAt > $1.modifiedAt }
        folders = found
    }

    /// 預設項目名稱:今天的 yyyyMMdd;已存在就依序加 -1、-2…。
    static func defaultName(existing: [String], now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd"
        let base = f.string(from: now)
        let taken = Set(existing.map { $0.lowercased() })
        guard taken.contains(base.lowercased()) else { return base }
        var n = 1
        while taken.contains("\(base)-\(n)".lowercased()) { n += 1 }
        return "\(base)-\(n)"
    }

    func defaultName(now: Date = Date()) -> String { Self.defaultName(existing: projects.map(\.info.name), now: now) }

    // MARK: - 新建 / 修改 / 切換 / 刪除

    /// 建立新項目(不切換)。名稱去頭尾空白,不可空白或與既有項目同名(不分大小寫)。
    func create(_ info: ProjectInfo) throws -> ProjectInfo {
        var info = info
        info.name = try validatedName(info.name, excluding: nil)
        let dir = freshFolder(for: info.name, id: info.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        folders[info.id] = dir
        write(info)
        refresh()
        return info
    }

    func update(_ info: ProjectInfo) throws {
        var info = info
        info.name = try validatedName(info.name, excluding: info.id)
        var moved = false
        if let old = folders[info.id], projects.first(where: { $0.id == info.id })?.info.name != info.name,
           old.lastPathComponent != Self.folderName(info.name) {
            let target = freshFolder(for: info.name, id: info.id)
            if info.id == current.id { onWillMoveCurrentDirectory?() }
            do {
                try FileManager.default.moveItem(at: old, to: target)
                folders[info.id] = target
                moved = true
            } catch {
                dlog("PROJECT", "資料夾改名失敗,保留原名稱: \(error)")
            }
        }
        write(info)
        if info.id == current.id { current = info }
        refresh()
        if moved, info.id == current.id { onCurrentDirectoryMoved?() }
    }

    /// 設為目前項目(資料的重新載入由 `AppModel.openProject` 負責)。
    func setCurrent(_ id: UUID) {
        guard let p = projects.first(where: { $0.id == id }) else { return }
        current = p.info
        defaults.set(id.uuidString, forKey: Self.currentKey)
    }

    /// 刪除項目資料夾,以及它的相片與匯入圖資。不能刪目前項目。
    func delete(_ id: UUID) throws {
        guard id != current.id else { throw ProjectError.deletingCurrent }
        let fm = FileManager.default
        let usedElsewhere = Set(projects.filter { $0.id != id }.flatMap { p in
            SurveyRepository.read(fileURL(Self.surveyFile, of: p.id)).compactMap(\.photoPath)
        })
        for path in Set(SurveyRepository.read(fileURL(Self.surveyFile, of: id)).compactMap(\.photoPath)).subtracting(usedElsewhere) {
            PhotoStore.delete(path)
        }
        for dir in LayerRepository.sourceDirectories(stateURL: fileURL(Self.layersFile, of: id)) where !dir.isEmpty {
            try? fm.removeItem(at: documentsRoot.appendingPathComponent(dir))
            LayerCache.remove(directory: dir, root: LayerCache.defaultRoot)
        }
        try fm.removeItem(at: directory(of: id))
        refresh()
    }

    // MARK: - 內部

    private func validatedName(_ raw: String, excluding id: UUID?) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ProjectError.emptyName }
        if projects.contains(where: { $0.id != id && $0.info.name.caseInsensitiveCompare(name) == .orderedSame }) {
            throw ProjectError.duplicateName
        }
        return name
    }

    private func write(_ info: ProjectInfo) {
        let dir = directory(of: info.id)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        SaveHealth.write(info, to: dir.appendingPathComponent(Self.infoFile), encoder: enc)
        writeSp(info, in: dir)
    }

    /// 重寫目前項目的 project.json 與 .SP(存檔失敗後使用者按「重試」)。
    func resaveCurrent() { write(current) }

    /// 項目資料夾裡同時放一份 Cube-a 格式的座標系統檔 <名稱>.SP(使用者設定的系統;經緯度、TWD67 無法表示時不寫)。
    /// 已有的 SP 檔當樣板,保留 Cube-a 寫入、DSSurveyor 不認得的區塊。
    private func writeSp(_ info: ProjectInfo, in dir: URL) {
        let fm = FileManager.default
        let existing = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.uppercased() == "SP" }
        let template = existing.lazy.compactMap { try? CubeSpFile(data: Data(contentsOf: $0)) }.first ?? .blank
        var system = info.coordinates.manual
        system.name = info.name
        guard let sp = try? CubeSpFile(system, template: template) else { return }
        let target = dir.appendingPathComponent("\(info.name).SP")
        for url in existing where url.lastPathComponent != target.lastPathComponent { try? fm.removeItem(at: url) }
        if let data = try? sp.data() { SaveHealth.write(data, to: target) }
    }

    /// 1.0(10) 以前項目放在 Application Support/DsMap/Projects/<UUID>/:整個搬到 Documents/Projects/<名稱>/。
    private func migrateFromApplicationSupport(_ oldRoot: URL) {
        let fm = FileManager.default
        for dir in (try? fm.contentsOfDirectory(at: oldRoot, includingPropertiesForKeys: nil)) ?? [] {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(Self.infoFile)),
                  let info = try? JSONDecoder().decode(ProjectInfo.self, from: data) else { continue }
            let target = freshFolder(for: info.name, id: info.id)
            do {
                try fm.moveItem(at: dir, to: target)
                folders[info.id] = target
            } catch {
                dlog("PROJECT", "搬移項目 \(info.name) 失敗: \(error)")
            }
        }
        if ((try? fm.contentsOfDirectory(atPath: oldRoot.path)) ?? []).isEmpty { try? fm.removeItem(at: oldRoot) }
        dlog("PROJECT", "項目已搬到 Documents/Projects")
    }

    /// 舊版只有一份資料:搬進第一個項目,名稱用最早那個檔案的日期。
    private func migrateLegacy(from base: URL, settings: AppSettings, now: Date) {
        let fm = FileManager.default
        let legacy = [Self.surveyFile, Self.localizationFile, Self.layersFile].map { base.appendingPathComponent($0) }
            .filter { fm.fileExists(atPath: $0.path) }
        guard !legacy.isEmpty else { return }
        let created = legacy.compactMap { try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate }.min() ?? now
        let info = ProjectInfo(id: UUID(), name: Self.defaultName(existing: [], now: created), createdAt: created,
                               coordinates: ProjectCoordinateSettings(legacy: settings.legacyCoordSystem),
                                  useLocalization: settings.useLocalization)
        folders[info.id] = freshFolder(for: info.name, id: info.id)
        write(info)
        for file in legacy {
            do {
                try fm.moveItem(at: file, to: directory(of: info.id).appendingPathComponent(file.lastPathComponent))
            } catch {
                dlog("PROJECT", "搬移舊資料失敗 \(file.lastPathComponent): \(error)")
            }
        }
        defaults.set(info.id.uuidString, forKey: Self.currentKey)
        dlog("PROJECT", "舊資料已轉成項目 \(info.name)")
    }
}
