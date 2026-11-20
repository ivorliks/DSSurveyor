import Combine
import Foundation

/// 儀器傳輸層通用介面(BLE / TCP / 內建定位 ...),只負責原始位元組收送,協定解析在上層。
/// `incoming` 為多播(多個訂閱者各自收到完整資料)。實作端需自行保證於單一序列化情境下送出資料。
public protocol ReceiverLink: AnyObject {
    var state: LinkState { get }
    var statePublisher: AnyPublisher<LinkState, Never> { get }

    /// 收到的原始位元組流。
    var incoming: AnyPublisher<Data, Never> { get }

    /// 建立連線並開始接收;失敗時 state 會轉為 `.failed`。
    func connect() async

    /// 寫入資料,需先連線成功。
    func write(_ data: Data)

    func disconnect()
}
