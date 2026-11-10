import Alamofire
import XCTest
@testable import SwiftyDropbox

/// An error answer whose body is not the JSON the API documents (an HTML or plain-text page from a proxy or
/// from Dropbox's own rate limiter) must become a `CallError`, not a crash.
final class ErrorResponseParsingTests: XCTestCase {

    private final class StubApiRequest: ApiRequest {
        func setProgressHandler(_ handler: @escaping Alamofire.Request.ProgressHandler) -> Self { return self }
        func setCompletionHandler(queue: DispatchQueue?, completionHandler: RequestCompletionHandler) -> Self { return self }
        func cancel() {}
        func setCleanupHandler(_ handler: @escaping () -> Void) {}
    }

    private func callError(status: Int, body: String?, headers: [String: String] = [:]) -> CallError<Void> {
        let request = Request(request: StubApiRequest(), responseSerializer: VoidSerializer(), errorSerializer: VoidSerializer())
        let response = HTTPURLResponse(url: URL(string: "https://api.dropboxapi.com/2/files/list_folder")!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
        return request.handleResponseError(response, data: body?.data(using: .utf8), error: nil)
    }

    func testRateLimitWithHTMLBodyIsARateLimitError() {
        let error = callError(status: 429, body: "<html><body>Too Many Requests</body></html>", headers: ["Retry-After": "30"])
        guard case let .rateLimitError(rateLimit, _, _, _) = error else { return XCTFail("got \(error)") }
        XCTAssertEqual(rateLimit.retryAfter, 30)
        guard case .tooManyRequests = rateLimit.reason else { return XCTFail("got \(rateLimit.reason)") }
    }

    func testRateLimitWithEmptyOrMissingBodyIsARateLimitError() {
        for body in [nil, ""] as [String?] {
            let error = callError(status: 429, body: body)
            guard case let .rateLimitError(rateLimit, _, _, _) = error else { return XCTFail("got \(error)") }
            XCTAssertEqual(rateLimit.retryAfter, 1)
        }
    }

    func testRateLimitWithJSONBodyStillReadsIt() {
        let json = #"{"error_summary": "too_many_write_operations/", "error": {"reason": {".tag": "too_many_write_operations"}, "retry_after": 7}}"#
        let error = callError(status: 429, body: json)
        guard case let .rateLimitError(rateLimit, _, summary, _) = error else { return XCTFail("got \(error)") }
        XCTAssertEqual(rateLimit.retryAfter, 7)
        XCTAssertEqual(summary, "too_many_write_operations/")
        guard case .tooManyWriteOperations = rateLimit.reason else { return XCTFail("got \(rateLimit.reason)") }
    }

    func testRetryAfterHeaderIsReadInAnyCaseAndOnlyAsSeconds() {
        for (headers, expected) in [(["retry-after": " 12 "], UInt64(12)), (["Retry-After": "Wed, 21 Oct 2026 07:28:00 GMT"], UInt64(1))] {
            let error = callError(status: 429, body: "Too Many Requests", headers: headers)
            guard case let .rateLimitError(rateLimit, _, _, _) = error else { return XCTFail("got \(error)") }
            XCTAssertEqual(rateLimit.retryAfter, expected, "\(headers)")
        }
    }

    /// A Latin-1 error page: these bytes are not UTF-8.
    func testErrorBodyThatIsNotUTF8IsAnHTTPError() {
        let request = Request(request: StubApiRequest(), responseSerializer: VoidSerializer(), errorSerializer: VoidSerializer())
        let body = Data([0x3C, 0xE9, 0xFF])
        for status in [400, 401, 403, 409, 503] {
            let response = HTTPURLResponse(url: URL(string: "https://api.dropboxapi.com/2/files/list_folder")!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])
            let error = request.handleResponseError(response, data: body, error: nil)
            switch error {
            case .httpError(let code, _, _): XCTAssertEqual(code, status)
            case .badInputError: XCTAssertEqual(status, 400)
            case .internalServerError(let code, _, _): XCTAssertEqual(code, status)
            default: XCTFail("\(status): got \(error)")
            }
        }
    }

    func testOtherErrorStatusesWithNonJSONBodyAreHTTPErrors() {
        for status in [401, 403, 409] {
            for body in [nil, "", "<html>Bad Gateway</html>", "[1, 2]", #"{"no_error_key": true}"#] as [String?] {
                let error = callError(status: status, body: body)
                guard case let .httpError(code, _, _) = error else { return XCTFail("\(status) \(String(describing: body)): got \(error)") }
                XCTAssertEqual(code, status)
            }
        }
    }
}
