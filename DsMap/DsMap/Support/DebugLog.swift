import Foundation

/// 除錯輸出(僅 DEBUG):以 `devicectl device process launch --console` 可在 Mac 端看到。
/// 不得輸出帳號、密碼等機敏資料。
func dlog(_ tag: String, _ message: @autoclosure () -> String) {
    #if DEBUG
    let f = DateFormatter()
    f.dateFormat = "HH:mm:ss.SSS"
    print("[\(f.string(from: Date()))] [\(tag)] \(message())")
    // 接 devicectl --console 時 stdout 是管線,預設整塊緩衝:不立刻送出,實測時 log 會晚好幾分鐘才出現
    fflush(stdout)
    #endif
}
