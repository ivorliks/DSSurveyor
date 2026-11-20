import CoreBluetooth
import Observation

/// 掃描附近的 BLE 裝置供使用者挑選儀器。只列出有名稱的裝置。
@Observable
final class BleScanner: NSObject, CBCentralManagerDelegate {
    struct Device: Identifiable, Equatable {
        let id: UUID
        var name: String
        var rssi: Int
    }

    private(set) var devices: [Device] = []
    private(set) var bluetoothState: CBManagerState = .unknown
    private(set) var isScanning = false

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var wantScan = false

    func start() {
        wantScan = true
        if central == nil {
            central = CBCentralManager(delegate: self, queue: .main)
        } else {
            beginScanIfPossible()
        }
    }

    func stop() {
        wantScan = false
        central?.stopScan()
        isScanning = false
    }

    private func beginScanIfPossible() {
        guard wantScan, let central, central.state == .poweredOn, !central.isScanning else { return }
        devices.removeAll()
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        isScanning = true
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        bluetoothState = central.state
        if central.state == .poweredOn { beginScanIfPossible() } else { isScanning = false }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        guard !name.isEmpty, RSSI.intValue != 127 else { return }
        let rssi = RSSI.intValue
        if let i = devices.firstIndex(where: { $0.id == peripheral.identifier }) {
            // 訊號強度只在變化明顯時更新,避免清單不停重排。
            if abs(devices[i].rssi - rssi) >= 4 { devices[i].rssi = rssi }
            devices[i].name = name
        } else {
            devices.append(Device(id: peripheral.identifier, name: name, rssi: rssi))
        }
        devices.sort { ($0.rssi, $0.name) > ($1.rssi, $1.name) }
    }
}
