import Foundation

final class DiaryAutoExportTransport: NSObject, URLSessionDataDelegate {
    struct Result: Sendable {
        let status: Int?
        let failure: DiaryAutoExportError?
    }

    private let response: AsyncStream<Result>.Continuation

    init(response: AsyncStream<Result>.Continuation) {
        self.response = response
    }

    private static let reservedHeaders: Set<String> = [
        "content-type", "idempotency-key", "host", "cookie", "cookie2", "content-length",
        "connection", "keep-alive", "proxy-connection", "proxy-authenticate", "proxy-authorization",
        "te", "trailer", "transfer-encoding", "upgrade",
    ]

    static func validateHeaders(_ headers: [String: String], hasToken: Bool) throws {
        let punctuation = Set("!#$%&'*+-.^_`|~".utf8)
        var names: Set<String> = []
        for (name, value) in headers {
            let lowercased = name.lowercased()
            guard !name.isEmpty, name.utf8.allSatisfy({
                      (65 ... 90).contains($0) || (97 ... 122).contains($0) || (48 ... 57).contains($0)
                          || punctuation.contains($0)
                  }), names.insert(lowercased).inserted,
                  !reservedHeaders.contains(lowercased), !lowercased.hasPrefix("x-malysh-"),
                  !(hasToken && lowercased == "authorization"),
                  value.utf8.allSatisfy({ (32 ... 126).contains($0) }),
                  value.utf8.contains(where: { $0 != 32 })
            else { throw DiaryAutoExportError.invalidHeaders }
        }
    }

    static func configuration(protocolClasses: [AnyClass]?) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        if let protocolClasses {
            configuration.protocolClasses = protocolClasses
        }

        return configuration
    }

    func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        willPerformHTTPRedirection redirect: HTTPURLResponse,
        newRequest _: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        response.yield(Result(status: redirect.statusCode, failure: .redirect))
        response.finish()
        completionHandler(nil)
    }

    func urlSession(
        _: URLSession,
        dataTask _: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        if let status = (response as? HTTPURLResponse)?.statusCode {
            let failure: DiaryAutoExportError? = switch status {
            case 200 ..< 300: nil
            case 300 ..< 400: .redirect
            case 400: .badRequest
            case 401, 403: .unauthorized
            case 404: .receiverNotFound
            case 413: .payloadTooLarge
            case 429: .rateLimited
            case 500 ..< 600: .serverError
            default: .http
            }
            self.response.yield(Result(status: status, failure: failure))
        } else {
            self.response.yield(Result(status: nil, failure: .network))
        }
        self.response.finish()
        completionHandler(.cancel)
    }

    func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let failure: DiaryAutoExportError = switch (error as? URLError)?.code {
        case .notConnectedToInternet: .offline
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
             .clientCertificateRequired: .tls
        case .timedOut: .timedOut
        case .cancelled: .cancelled
        default: .network
        }
        response.yield(Result(status: nil, failure: failure))
        response.finish()
    }
}
