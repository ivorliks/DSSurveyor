import Foundation

/// DWG → DXF 轉換伺服器(DSSurveyor/DwgServer,ACadSharp)的用戶端。
/// DWG 是封閉格式,App 不直接讀;上傳到伺服器換回 ASCII DXF,再走原本的 DXF 匯入。
struct DwgConverterClient {
    let baseURL: URL
    let apiKey: String?

    enum Failure: LocalizedError {
        case server(Int, String)
        case invalidResponse

        var errorDescription: String? {
            switch self {
            case .server(let status, let detail): detail.isEmpty ? String(localized: "伺服器回應錯誤(\(status))") : detail
            case .invalidResponse: String(localized: "伺服器回應格式不正確")
            }
        }
    }

    /// 網址沒寫 http:// 或 https:// 時補 http://;空白回傳 nil。
    init?(urlString: String, apiKey: String) {
        var text = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), url.host != nil else { return nil }
        baseURL = url
        self.apiKey = apiKey.isEmpty ? nil : apiKey
    }

    /// 連線測試,回傳伺服器使用的 ACadSharp 版本。
    func health() async throws -> String {
        var req = URLRequest(url: baseURL.appendingPathComponent("health"), timeoutInterval: 8)
        authorize(&req)
        let (data, response) = try await URLSession.shared.data(for: req)
        try check(response, data)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return json?["acadSharp"] as? String ?? "?"
    }

    /// 上傳 DWG,回傳轉換後的 DXF 內容。大圖檔轉換可能要數十秒。
    func convert(_ file: URL) async throws -> Data {
        var req = URLRequest(url: baseURL.appendingPathComponent("convert"), timeoutInterval: 180)
        req.httpMethod = "POST"
        req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        authorize(&req)
        let (data, response) = try await URLSession.shared.upload(for: req, fromFile: file)
        try check(response, data)
        return data
    }

    private func authorize(_ req: inout URLRequest) {
        if let apiKey { req.setValue(apiKey, forHTTPHeaderField: "X-Api-Key") }
    }

    /// 非 2xx 時取伺服器回的 ProblemDetails `detail` 當錯誤訊息。
    private func check(_ response: URLResponse, _ data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            throw Failure.server(http.statusCode, json?["detail"] as? String ?? "")
        }
    }
}
