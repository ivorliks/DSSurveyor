import CoreBluetooth

/// BLE 透傳(UART over GATT)規格:一個 notify 特徵值收接收機資料、一個 write 特徵值送資料給接收機。
struct BleUartProfile {
    let name: String
    let service: CBUUID
    /// 接收機 → 手機(NMEA)。
    let rx: CBUUID
    /// 手機 → 接收機(RTCM 差分資料)。
    let tx: CBUUID

    /// 已知規格。DataSurpass 為 2026-09-20 以實機 `DATASURPASS_BT_C2C3F6` 探測所得:
    /// ABF2(read,notify)輸出 NMEA;ABF1(read,writeNoResponse)為寫入通道。
    static let known: [BleUartProfile] = [
        BleUartProfile(name: "DataSurpass", service: CBUUID(string: "ABF0"), rx: CBUUID(string: "ABF2"), tx: CBUUID(string: "ABF1")),
        BleUartProfile(name: "Nordic UART", service: CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"),
                       rx: CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"), tx: CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")),
        BleUartProfile(name: "HM-10 / FFE0", service: CBUUID(string: "FFE0"), rx: CBUUID(string: "FFE1"), tx: CBUUID(string: "FFE1")),
    ]

    /// 標準 GATT 服務(GAP/GATT/裝置資訊/電池...),自動偵測時略過。
    static func isStandardService(_ uuid: CBUUID) -> Bool {
        uuid.data.count == 2 && (uuid.data.first ?? 0) == 0x18 || uuid == CBUUID(string: "180A") || uuid == CBUUID(string: "180F")
    }
}
