import CoreLocation
import Foundation
import RoadSignMathAPI
import Synchronization
import Testing

@testable import RoadSignMath

@MainActor
struct StoreFeedTests {
  @Test func nearYouAsksAgainAfterLocationWasOff() async throws {
    let base = try #require(URL(string: "https://\(UUID().uuidString).invalid/api/v1"))
    let store = Store(client: APIClient(base: base))
    await store.loadNear { .denied }
    #expect(store.locationDenied)
    #expect(store.nearLoad == .idle)
  }

  /// A read of Latest that comes back after a newer one doesn't put the
  /// older signs back.
  @Test func aSlowReadOfLatestDoesNotReplaceANewerOne() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [SlowSecondRead.self]
    let session = URLSession(configuration: config)
    let base = try #require(URL(string: "https://\(UUID().uuidString).invalid/api/v1"))
    defer {
      session.invalidateAndCancel()
      KeptFeedFile.standard(server: base)?.clear()
    }
    let store = Store(client: APIClient(base: base, session: session))
    await store.loadLatest()
    #expect(store.latest.map(\.id) == ["read-1"])
    let slow = Task { await store.loadLatest() }
    let deadline = ContinuousClock.now + .seconds(10)
    while SlowSecondRead.reads.withLock({ $0 }) < 2, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    await store.loadLatest()
    #expect(store.latest.map(\.id) == ["read-3"])
    await slow.value
    #expect(store.latest.map(\.id) == ["read-3"])
  }

  @Test func changedSignsUpdateEveryCachedCopy() async throws {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [FeedResponses.self]
    let session = URLSession(configuration: config)
    let base = try #require(URL(string: "https://\(UUID().uuidString).invalid/api/v1"))
    defer {
      session.invalidateAndCancel()
      KeptFeedFile.standard(server: base)?.clear()
    }
    let store = Store(client: APIClient(base: base, session: session))
    await store.loadLatest()
    await store.loadNear { .found(CLLocation(latitude: 44, longitude: -93)) }
    await store.loadPopular()
    await store.loadComplex()
    await store.loadMap()
    var detail = try await store.detail("sign-1")
    let slug = detail.sign.slug
    let bySlug = try await store.detail(slug)
    #expect(bySlug == detail)
    #expect(store.near.first?.miles == 2.5)

    // Leaving before anyone adds a way updates the pin and timelines.
    detail.sign.finders.removeAll { $0.handle == "sam" }
    store.leftSign(detail, handle: "sam")
    expectCopies(in: store, match: detail, nearMiles: 2.5)
    #expect(store.withNewWays.isEmpty)
    #expect(store.pins.first?.finders?.compactMap(\.handle) == ["pat"])
    #expect(store.finderChanges == 1)

    let way = #"{"id":"way-1","text":"3 + 4 = 7","value":"7","numbers":["3","4","7"],"created_at":"2026-10-30T12:01:00Z"}"#
    detail.ways = [try APIClient.decoder.decode(Way.self, from: Data(way.utf8))]
    detail.sign.wayCount = detail.ways.count
    store.wayAdded(detail)
    expectCopies(in: store, match: detail, nearMiles: 2.5)
    #expect(store.withNewWays[detail.id] == detail.sign)
    #expect(store.finderChanges == 1)

    // A further finder change updates an existing way overlay. When the
    // reply supplies a distance, it takes precedence over the cached one.
    detail.sign.finders = []
    detail.sign.miles = 1.25
    store.leftSign(detail, handle: "pat")
    expectCopies(in: store, match: detail, nearMiles: 1.25)
    #expect(store.withNewWays[detail.id] == detail.sign)
    #expect(store.pins.first?.finders?.isEmpty == true)
    #expect(store.finderChanges == 2)
  }

  private func expectCopies(in store: Store, match detail: SignDetail, nearMiles: Double) {
    #expect(store.details[detail.id] == detail)
    #expect(store.details[detail.sign.slug] == detail)
    for feed in [store.latest, store.popular, store.complex] {
      #expect(feed.first == detail.sign)
      #expect(feed.map(\.id) == [detail.id, "sign-2"])
    }
    var near = detail.sign
    near.miles = nearMiles
    #expect(store.near.first == near)
    #expect(store.near.map(\.id) == [detail.id, "sign-2"])
  }
}

/// Fixed responses for the app's normal feed and detail reads.
private final class FeedResponses: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url else { return }
    let finders = #"[{"name":"Sam","handle":"sam","role":"found"},{"name":"Pat","handle":"pat","role":"spotted"}]"#
    func sign(_ id: Int, slug: String, miles: Double? = nil) -> String {
      """
      {"id":"sign-\(id)","slug":"\(slug)","title":"Exit sign","url":"https://example.invalid/signs/\(slug)",
       "found_on":"2026-10-30","posted_at":"2026-10-30T12:00:00Z","place":{"label":"Ames","approximate":true},
       "photos":[],"finders":\(finders),"way_count":0,"visibility":"shown","ways":[],"miles":\(miles.map { String($0) } ?? "null")}
      """
    }
    let first = sign(1, slug: "exit-eight")
    let other = sign(2, slug: "exit-nine")
    let body: String
    switch url.path {
    case "/api/v1/signs/near":
      let near = sign(1, slug: "exit-eight", miles: 2.5)
      body = #"{"signs":[\#(near),\#(other)]}"#
    case "/api/v1/signs", "/api/v1/signs/popular", "/api/v1/signs/complex":
      body = #"{"signs":[\#(first),\#(other)]}"#
    case "/api/v1/signs/sign-1", "/api/v1/signs/exit-eight":
      body = first
    case "/api/v1/map":
      body = """
        {"pins":[{"id":"sign-1","slug":"exit-eight","title":"Exit Eight","url":"https://example.invalid/signs/exit-eight",
                  "found_on":"2026-10-30","approximate":true,"finders":\(finders)}],"years":[2026]}
        """
    case "/api/v1/players":
      body = #"{"players":[]}"#
    default:
      client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
      return
    }
    let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

/// Latest answered with a sign named for the read's number, the second read
/// half a second late. Only one test may use it.
private final class SlowSecondRead: URLProtocol, @unchecked Sendable {
  static let reads = Mutex(0)

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, url.path == "/api/v1/signs" else {
      client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
      return
    }
    let read = Self.reads.withLock {
      $0 += 1
      return $0
    }
    let answer = {
      let body = """
        {"signs":[{"id":"read-\(read)","slug":"read-\(read)","title":"Exit sign","url":"https://example.invalid/signs/read-\(read)",
         "found_on":"2026-10-30","posted_at":"2026-10-30T12:00:00Z","place":{"label":"Ames","approximate":true},
         "photos":[],"finders":[],"way_count":0,"visibility":"shown","ways":[]}]}
        """
      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
      self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      self.client?.urlProtocol(self, didLoad: Data(body.utf8))
      self.client?.urlProtocolDidFinishLoading(self)
    }
    if read == 2 {
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { answer() }
    } else {
      answer()
    }
  }

  override func stopLoading() {}
}
