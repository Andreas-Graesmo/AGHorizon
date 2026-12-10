import XCTest
@testable import AGHorizonKit

final class RelayTests: XCTestCase {
    func testRelayAnswersLocally() async throws {
        let none = await LiveRelay.shared.url(for: "rtmp://x/y", ua: "")
        XCTAssertNil(none)
        let relayed = await LiveRelay.shared.url(for: "http://127.0.0.1:9/nothing.ts", ua: "VLC")
        let u = try XCTUnwrap(relayed)
        XCTAssertEqual(u.host, "127.0.0.1")
        // an unknown link: not found
        var bad = URLComponents(url: u, resolvingAgainstBaseURL: false)!
        bad.path = "/live/unknown.ts"
        let (_, r1) = try await URLSession.shared.data(from: bad.url!)
        XCTAssertEqual((r1 as? HTTPURLResponse)?.statusCode, 404)
        // a provider that can't be reached: a bad gateway, not a hang
        let (_, r2) = try await URLSession.shared.data(from: u)
        XCTAssertEqual((r2 as? HTTPURLResponse)?.statusCode, 502)
    }

    /// an MPEG-TS link the provider refuses: the player is sent on to the HLS one
    func testRelaySendsOnToTheFallback() async throws {
        let relayed = await LiveRelay.shared.url(for: "http://127.0.0.1:9/live/u/p/1.ts", ua: "VLC",
                                                 fallback: "http://127.0.0.1:9/live/u/p/1.m3u8")
        let u = try XCTUnwrap(relayed)
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
        let (_, r) = try await session.data(from: u)
        let h = try XCTUnwrap(r as? HTTPURLResponse)
        XCTAssertEqual(h.statusCode, 302)
        XCTAssertEqual(h.value(forHTTPHeaderField: "Location"), "http://127.0.0.1:9/live/u/p/1.m3u8")
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
