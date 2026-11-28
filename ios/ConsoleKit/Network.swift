import Foundation
import CryptoKit

struct HTTPResult {
    let data: Data
    let status: Int
    let headers: [AnyHashable: Any]

    var isSuccess: Bool { (200..<300).contains(status) }

    func header(_ name: String) -> String? {
        for key in headers.keys {
            guard let key = key as? String, key.caseInsensitiveCompare(name) == .orderedSame else { continue }
            return headers[key] as? String
        }
        return nil
    }
}

final class RedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

final class HTTPClient: @unchecked Sendable {
    static let shared = HTTPClient()

    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 180
        session = URLSession(configuration: configuration, delegate: RedirectBlocker(), delegateQueue: nil)
    }

    func send(_ request: URLRequest, maxBytes: Int = 2_000_000) async throws -> HTTPResult {
        try await withCheckedThrowingContinuation { continuation in
            let task = session.dataTask(with: request) { data, response, error in
                if let error = error {
                    continuation.resume(throwing: ConsoleFailure.transport("网络请求失败：" + LogRedactor.shared.clean(error.localizedDescription, limit: 120)))
                    return
                }
                guard let http = response as? HTTPURLResponse else {
                    continuation.resume(throwing: ConsoleFailure.transport("未收到有效的网络响应。"))
                    return
                }
                let payload = data ?? Data()
                guard payload.count <= maxBytes else {
                    continuation.resume(throwing: ConsoleFailure.invalidSelection("响应内容超过允许的大小，已中止。"))
                    return
                }
                continuation.resume(returning: HTTPResult(data: payload, status: http.statusCode, headers: http.allHeaderFields))
            }
            task.resume()
        }
    }
}

struct APIErrorBody: Decodable {
    let code: FlexInt?
    let errCode: FlexInt?
    let message: String?
    let msg: String?
    let traceID: String?

    enum CodingKeys: String, CodingKey {
        case code
        case message
        case msg
        case errCode = "err_code"
        case traceID = "trace_id"
    }

    var errorCode: Int { errCode?.value ?? code?.value ?? 0 }

    var text: String {
        let reason = (message ?? msg ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let codeText = errorCode == 0 ? "" : "错误码 \(errorCode)"
        if reason.isEmpty { return codeText }
        return codeText.isEmpty ? reason : codeText + "：" + reason
    }
}

enum Payload {
    static func detail(_ data: Data) -> String {
        if let body = try? JSONDecoder().decode(APIErrorBody.self, from: data), !body.text.isEmpty {
            return LogRedactor.shared.clean(body.text, limit: 120)
        }
        let raw = String(decoding: data.prefix(300), as: UTF8.self)
        return LogRedactor.shared.clean(raw, limit: 120)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw ConsoleFailure.server(status: 0, detail: "响应格式无法解析。")
        }
    }
}

enum Retry {
    static func safe<T>(attempts: Int = 3, delay: Double = 1.5, _ operation: () async throws -> T) async throws -> T {
        var attempt = 1
        while true {
            do {
                return try await operation()
            } catch let failure as ConsoleFailure {
                guard failure.isRetryable, attempt < attempts else { throw failure }
                try await Task.sleep(nanoseconds: UInt64(delay * Double(attempt) * 1_000_000_000))
                attempt += 1
            }
        }
    }
}

extension Data {
    var md5Hex: String {
        Insecure.MD5.hash(data: self).map { String(format: "%02x", $0) }.joined()
    }

    var sha1Hex: String {
        Insecure.SHA1.hash(data: self).map { String(format: "%02x", $0) }.joined()
    }
}
