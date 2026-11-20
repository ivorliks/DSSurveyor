import Combine

/// 已記錄測量點清單。畫面綁定 `pointsPublisher`。
/// (Android 版僅存記憶體;iOS 版持久化由 App 層的存檔器負責。)
public final class SurveyPointStore {
    private let subject = CurrentValueSubject<[SurveyPoint], Never>([])

    public init(points: [SurveyPoint] = []) {
        subject.send(points)
    }

    public var points: [SurveyPoint] { subject.value }
    public var pointsPublisher: AnyPublisher<[SurveyPoint], Never> { subject.eraseToAnyPublisher() }

    public func add(_ point: SurveyPoint) {
        subject.send(subject.value + [point])
    }

    public func removeAt(_ index: Int) {
        var current = subject.value
        guard current.indices.contains(index) else { return }
        current.remove(at: index)
        subject.send(current)
    }

    public func replaceAll(_ points: [SurveyPoint]) {
        subject.send(points)
    }

    public func clear() {
        subject.send([])
    }
}
