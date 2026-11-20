// BLE 探測工具(macOS):掃描名稱尾數符合的裝置,列出 GATT 服務/特徵值,並訂閱 notify 特徵值顯示資料。
// 用法: ble_probe <名稱尾數> [秒數]
import CoreBluetooth
import Foundation

final class Probe: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    let suffix: String
    var central: CBCentralManager!
    var target: CBPeripheral?
    var seen = Set<UUID>()
    var received: [CBUUID: Int] = [:]
    var samples: [CBUUID: Data] = [:]

    init(suffix: String) {
        self.suffix = suffix.lowercased()
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        print("central state:", c.state.rawValue, "(5=poweredOn, 3=unauthorized)")
        if c.state == .poweredOn { c.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]) }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData ad: [String: Any], rssi: NSNumber) {
        let name = (ad[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? ""
        if seen.insert(p.identifier).inserted, !name.isEmpty { print("  seen: \(name)  rssi=\(rssi)") }
        guard name.lowercased().hasSuffix(suffix), target == nil else { return }
        print(">>> FOUND \(name) id=\(p.identifier) rssi=\(rssi)")
        print("    advertisement:", ad)
        target = p
        c.stopScan()
        p.delegate = self
        c.connect(p)
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        print(">>> connected")
        p.discoverServices(nil)
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        print("connect failed:", error?.localizedDescription ?? "?")
        exit(2)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        for s in p.services ?? [] {
            print("SERVICE \(s.uuid)")
            p.discoverCharacteristics(nil, for: s)
        }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        for ch in s.characteristics ?? [] {
            var props: [String] = []
            let pr = ch.properties
            if pr.contains(.read) { props.append("read") }
            if pr.contains(.write) { props.append("write") }
            if pr.contains(.writeWithoutResponse) { props.append("writeNoResp") }
            if pr.contains(.notify) { props.append("notify") }
            if pr.contains(.indicate) { props.append("indicate") }
            print("  CHAR \(ch.uuid)  [\(props.joined(separator: ","))]  in service \(s.uuid)")
            if pr.contains(.notify) || pr.contains(.indicate) { p.setNotifyValue(true, for: ch) }
            if pr.contains(.read) { p.readValue(for: ch) }
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        guard let d = ch.value else { return }
        received[ch.uuid, default: 0] += d.count
        if samples[ch.uuid] == nil || samples[ch.uuid]!.count < 400 { samples[ch.uuid, default: Data()].append(d) }
    }

    func report() {
        print("\n=== 收到資料摘要 ===")
        for (uuid, n) in received {
            let s = String(decoding: samples[uuid] ?? Data(), as: UTF8.self)
            print("char \(uuid): \(n) bytes")
            print("  ASCII 樣本:", s.prefix(400).replacingOccurrences(of: "\r\n", with: "⏎\n    "))
            print("  HEX 樣本:", (samples[uuid] ?? Data()).prefix(48).map { String(format: "%02X", $0) }.joined(separator: " "))
        }
        if received.isEmpty { print("(未收到任何 notify 資料)") }
    }
}

let args = CommandLine.arguments
let probe = Probe(suffix: args.count > 1 ? args[1] : "")
let duration = args.count > 2 ? Double(args[2]) ?? 15 : 15
DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
    if probe.target == nil { print("逾時:沒有找到名稱以 \(args.count > 1 ? args[1] : "") 結尾的裝置") }
    probe.report()
    exit(0)
}
RunLoop.main.run()
