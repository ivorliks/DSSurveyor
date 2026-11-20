/// 儀器連線狀態。
public enum LinkState: Sendable {
    case disconnected
    case connecting
    case receiving
    case sending
    case failed
}
