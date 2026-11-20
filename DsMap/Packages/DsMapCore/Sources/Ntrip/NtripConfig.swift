/// NTRIP caster 連線參數。
public struct NtripConfig: Equatable, Sendable {
    public var host: String
    public var port: Int
    public var mountpoint: String
    public var username: String
    public var password: String
    public var userAgent: String
    /// 不走 Wi-Fi(改走行動網路)。儀器以 Wi-Fi 熱點連線時使用:熱點本身沒有網際網路。
    public var avoidWifi = false

    public init(host: String, port: Int, mountpoint: String, username: String, password: String,
                userAgent: String = "NTRIP DSSurveyor/1.0") {
        self.host = host
        self.port = port
        self.mountpoint = mountpoint
        self.username = username
        self.password = password
        self.userAgent = userAgent
    }
}
