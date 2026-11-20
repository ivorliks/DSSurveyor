import AVFoundation

/// 接近提示音:在記憶體合成一段短促的正弦波嗶聲,不依賴外部音檔。
/// 使用 playback 類別,即使靜音開關開啟也會發聲(現場放樣依賴聽覺提示),並與其他音訊混音。
final class BeepPlayer {
    private var player: AVAudioPlayer?

    init(frequency: Double = 1400, durationMs: Int = 45) {
        let sampleRate = 22_050.0
        let count = Int(sampleRate * Double(durationMs) / 1000)
        var pcm = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            // 兩端淡入淡出,避免爆音
            let envelope = min(1, Double(i) / 200, Double(count - i) / 200)
            pcm[i] = Int16(sin(2 * .pi * frequency * Double(i) / sampleRate) * envelope * 0.8 * Double(Int16.max))
        }
        player = try? AVAudioPlayer(data: Self.wav(pcm, sampleRate: Int(sampleRate)))
        player?.prepareToPlay()
    }

    func activate() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func beep() {
        player?.currentTime = 0
        player?.play()
    }

    private static func wav(_ samples: [Int16], sampleRate: Int) -> Data {
        var d = Data()
        func le32(_ v: Int) { d.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]) }
        func le16(_ v: Int) { d.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)]) }
        let dataBytes = samples.count * 2
        d.append(contentsOf: Array("RIFF".utf8)); le32(36 + dataBytes)
        d.append(contentsOf: Array("WAVEfmt ".utf8)); le32(16); le16(1); le16(1)
        le32(sampleRate); le32(sampleRate * 2); le16(2); le16(16)
        d.append(contentsOf: Array("data".utf8)); le32(dataBytes)
        for s in samples { le16(Int(UInt16(bitPattern: s))) }
        return d
    }
}
