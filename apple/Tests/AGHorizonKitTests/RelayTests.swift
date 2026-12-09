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
}
