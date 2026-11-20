import Combine
import CoreBluetooth
import Foundation
import Gnss

/// BLE GNSS 接收機連線(對應 Android 的 `BtReceiverLink`,但傳輸層改為 BLE GATT 透傳)。
///
/// - 連線後掃描 GATT,依 `BleUartProfile.known` 比對規格;都不符時退回通用偵測
///   (第一個 notify 特徵值當接收、同服務的 write 特徵值當寫入)。
/// - `write` 依 MTU 切片並做流量控制(`canSendWriteWithoutResponse`);佇列過長時丟棄最舊資料
///   (過期的 RTCM 無意義)。
/// - 非使用者主動中斷時自動重連(指數退避,上限 10 秒)。
///
/// 所有 CoreBluetooth 回呼與內部狀態皆在專屬序列佇列;`incoming`/`statePublisher` 於該佇列送出。
final class BleReceiverLink: NSObject, ReceiverLink {
    private static let tag = "BLE"
    private static let maxQueuedChunks = 512
    private static let scanFallbackTimeout: TimeInterval = 10

    private let peripheralID: UUID
    private let queue = DispatchQueue(label: "dsmap.ble.link")
    private var central: CBCentralManager!

    private var peripheral: CBPeripheral?
    private var rxCharacteristic: CBCharacteristic?
    private var txCharacteristic: CBCharacteristic?
    private var wantConnected = false
    private var reconnectAttempt = 0
    private var pendingServiceCount = 0
    private var discovered: [(service: CBService, characteristic: CBCharacteristic)] = []
    private var writeQueue: [Data] = []
    private var awaitingWriteResponse = false
    private var scanTimeout: DispatchWorkItem?
    private var reconnectWork: DispatchWorkItem?

    private let stateSubject = CurrentValueSubject<LinkState, Never>(.disconnected)
    private let incomingSubject = PassthroughSubject<Data, Never>()

    /// 目前採用的規格名稱(除錯/顯示用)。
    private(set) var profileName: String?

    init(peripheralID: UUID) {
        self.peripheralID = peripheralID
        super.init()
    }

    var state: LinkState { stateSubject.value }
    var statePublisher: AnyPublisher<LinkState, Never> { stateSubject.eraseToAnyPublisher() }
    var incoming: AnyPublisher<Data, Never> { incomingSubject.eraseToAnyPublisher() }

    // MARK: - ReceiverLink

    func connect() async {
        queue.async { [self] in
            wantConnected = true
            reconnectAttempt = 0
            if central == nil {
                central = CBCentralManager(delegate: self, queue: queue, options: [CBCentralManagerOptionShowPowerAlertKey: true])
            } else {
                beginConnect()
            }
        }
    }

    func write(_ data: Data) {
        queue.async { [self] in
            guard let peripheral, let tx = txCharacteristic, state == .receiving || state == .sending else { return }
            let withResponse = !tx.properties.contains(.writeWithoutResponse)
            let maxLen = max(20, peripheral.maximumWriteValueLength(for: withResponse ? .withResponse : .withoutResponse))
            var offset = 0
            while offset < data.count {
                let end = min(offset + maxLen, data.count)
                writeQueue.append(data.subdata(in: offset..<end))
                offset = end
            }
            if writeQueue.count > Self.maxQueuedChunks {
                let drop = writeQueue.count - Self.maxQueuedChunks
                writeQueue.removeFirst(drop)
                dlog(Self.tag, "寫入佇列過長,丟棄最舊 \(drop) 片")
            }
            pumpWrites()
        }
    }

    func disconnect() {
        queue.async { [self] in
            wantConnected = false
            cancelTimers()
            central?.stopScan()
            if let peripheral, peripheral.state != .disconnected { central?.cancelPeripheralConnection(peripheral) }
            resetConnectionState()
            stateSubject.send(.disconnected)
        }
    }

    // MARK: - 連線流程(皆在 queue 上)

    private func beginConnect() {
        guard wantConnected, let central, central.state == .poweredOn else { return }
        guard stateSubject.value != .receiving else { return }
        stateSubject.send(.connecting)
        if let p = central.retrievePeripherals(withIdentifiers: [peripheralID]).first {
            dlog(Self.tag, "connect \(p.name ?? p.identifier.uuidString)")
            attach(p)
            central.connect(p)
        } else {
            dlog(Self.tag, "找不到已知裝置,掃描中…")
            central.scanForPeripherals(withServices: nil, options: nil)
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.wantConnected else { return }
                self.central.stopScan()
                dlog(Self.tag, "掃描逾時")
                self.scheduleReconnect()
            }
            scanTimeout = work
            queue.asyncAfter(deadline: .now() + Self.scanFallbackTimeout, execute: work)
        }
    }

    private func attach(_ p: CBPeripheral) {
        peripheral = p
        p.delegate = self
    }

    private func resetConnectionState() {
        rxCharacteristic = nil
        txCharacteristic = nil
        discovered.removeAll()
        pendingServiceCount = 0
        writeQueue.removeAll()
        awaitingWriteResponse = false
        profileName = nil
    }

    private func cancelTimers() {
        scanTimeout?.cancel(); scanTimeout = nil
        reconnectWork?.cancel(); reconnectWork = nil
    }

    private func handleLost(_ reason: String) {
        dlog(Self.tag, "連線中斷:\(reason)")
        resetConnectionState()
        guard wantConnected else { stateSubject.send(.disconnected); return }
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard wantConnected else { return }
        stateSubject.send(.connecting)
        let delay = min(2.0 * pow(2.0, Double(reconnectAttempt)), 10)
        reconnectAttempt += 1
        dlog(Self.tag, "\(delay)s 後重連(第 \(reconnectAttempt) 次)")
        let work = DispatchWorkItem { [weak self] in self?.beginConnect() }
        reconnectWork = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// 服務/特徵值都探索完後挑選規格。
    private func selectProfile() {
        for profile in BleUartProfile.known {
            guard let rx = discovered.first(where: { $0.service.uuid == profile.service && $0.characteristic.uuid == profile.rx }),
                  let tx = discovered.first(where: { $0.service.uuid == profile.service && $0.characteristic.uuid == profile.tx }) else { continue }
            use(rx: rx.characteristic, tx: tx.characteristic, name: profile.name)
            return
        }
        // 通用偵測:第一個非標準服務裡的 notify 特徵值當接收,同服務的 write 特徵值當寫入。
        let custom = discovered.filter { !BleUartProfile.isStandardService($0.service.uuid) }
        if let rx = custom.first(where: { $0.characteristic.properties.contains(.notify) || $0.characteristic.properties.contains(.indicate) }) {
            let tx = custom.first {
                $0.service.uuid == rx.service.uuid && $0.characteristic.uuid != rx.characteristic.uuid
                    && ($0.characteristic.properties.contains(.writeWithoutResponse) || $0.characteristic.properties.contains(.write))
            } ?? custom.first {
                $0.service.uuid == rx.service.uuid
                    && ($0.characteristic.properties.contains(.writeWithoutResponse) || $0.characteristic.properties.contains(.write))
            }
            use(rx: rx.characteristic, tx: tx?.characteristic, name: "自動偵測(\(rx.service.uuid))")
            return
        }
        dlog(Self.tag, "找不到可用的資料特徵值")
        wantConnected = false
        if let peripheral { central.cancelPeripheralConnection(peripheral) }
        stateSubject.send(.failed)
    }

    private func use(rx: CBCharacteristic, tx: CBCharacteristic?, name: String) {
        dlog(Self.tag, "採用規格:\(name)  rx=\(rx.uuid) tx=\(tx?.uuid.uuidString ?? "無")")
        profileName = name
        rxCharacteristic = rx
        txCharacteristic = tx
        peripheral?.setNotifyValue(true, for: rx)
    }

    private func pumpWrites() {
        guard let peripheral, let tx = txCharacteristic else { return }
        if tx.properties.contains(.writeWithoutResponse) {
            while let chunk = writeQueue.first, peripheral.canSendWriteWithoutResponse {
                peripheral.writeValue(chunk, for: tx, type: .withoutResponse)
                writeQueue.removeFirst()
            }
        } else if !awaitingWriteResponse, let chunk = writeQueue.first {
            awaitingWriteResponse = true
            peripheral.writeValue(chunk, for: tx, type: .withResponse)
            writeQueue.removeFirst()
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension BleReceiverLink: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        dlog(Self.tag, "藍牙狀態:\(central.state.rawValue)")
        switch central.state {
        case .poweredOn:
            beginConnect()
        case .poweredOff, .unauthorized, .unsupported:
            // 清掉寫入狀態:否則關藍牙時若正等寫入回應,重開後 RTCM 永遠寫不出去。
            cancelTimers()
            resetConnectionState()
            if wantConnected { stateSubject.send(.failed) }
        default:
            break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard p.identifier == peripheralID else { return }
        scanTimeout?.cancel(); scanTimeout = nil
        central.stopScan()
        attach(p)
        central.connect(p)
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        dlog(Self.tag, "已連線,探索服務")
        p.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        handleLost("連線失敗 \(error?.localizedDescription ?? "")")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        handleLost(error?.localizedDescription ?? "已斷線")
    }
}

// MARK: - CBPeripheralDelegate

extension BleReceiverLink: CBPeripheralDelegate {
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil, let services = p.services, !services.isEmpty else {
            dropAndRetry(p, "探索服務失敗 \(error?.localizedDescription ?? "無服務")")
            return
        }
        pendingServiceCount = services.count
        discovered.removeAll()
        for s in services { p.discoverCharacteristics(nil, for: s) }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for c in service.characteristics ?? [] { discovered.append((service, c)) }
        pendingServiceCount -= 1
        if pendingServiceCount == 0 { selectProfile() }
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == rxCharacteristic?.uuid else { return }
        if let error {
            dropAndRetry(p, "訂閱失敗:\(error.localizedDescription)")
            return
        }
        guard characteristic.isNotifying else { return }
        reconnectAttempt = 0
        dlog(Self.tag, "已訂閱資料通道,開始接收")
        stateSubject.send(.receiving)
        pumpWrites()
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == rxCharacteristic?.uuid, let data = characteristic.value, !data.isEmpty else { return }
        incomingSubject.send(data)
    }

    /// GATT 階段失敗:斷開周邊,交給斷線回呼走自動重連(不然會一直停在「連線中」)。
    private func dropAndRetry(_ p: CBPeripheral, _ reason: String) {
        dlog(Self.tag, reason)
        if p.state == .disconnected { handleLost(reason) } else { central.cancelPeripheralConnection(p) }
    }

    func peripheralIsReady(toSendWriteWithoutResponse p: CBPeripheral) {
        pumpWrites()
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        awaitingWriteResponse = false
        if let error { dlog(Self.tag, "寫入失敗:\(error.localizedDescription)") }
        pumpWrites()
    }
}
