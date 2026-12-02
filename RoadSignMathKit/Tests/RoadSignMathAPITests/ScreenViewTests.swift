import Foundation
import Synchronization
import Testing

@testable import RoadSignMathAPI

struct ScreenViewTests {
  @Test func pathsAreWhatTheServerTakes() {
    #expect(ViewPath.isValid("/"))
    #expect(ViewPath.isValid("/map"))
    #expect(ViewPath.isValid("/signs/i-35w-at-82nd-street"))
    #expect(ViewPath.sign("i-35w-at-82nd-street") == "/signs/i-35w-at-82nd-street")
    #expect(ViewPath.player("jamie") == "/players/jamie")
    #expect(!ViewPath.isValid(""))
    #expect(!ViewPath.isValid("map"))
    #expect(!ViewPath.isValid("/Map"))
    #expect(!ViewPath.isValid("/signs/"))
    #expect(!ViewPath.isValid("/a/b/c"))
    #expect(!ViewPath.isValid("/signs/a_b"))
    #expect(!ViewPath.isValid("/" + String(repeating: "a", count: 81)))
    #expect(ViewPath.sign("Not A Slug") == nil)
    // Ids are uppercase, which the server's VIEW_PATH refuses: a page
    // opened from an id link counts by its slug or handle.
    #expect(ViewPath.sign("01JS0000000000000000000001") == nil)
    #expect(ViewPath.player("01JS0000000000000000000001") == nil)
  }

  @Test func pageKeysFromLinks() {
    let id = "01JS0000000000000000000001"
    #expect(PageKey.isID(id))
    #expect(PageKey.normalized(id) == id)
    #expect(PageKey.normalized(id.lowercased()) == id)
    #expect(PageKey.normalized("i-35w-at-82nd-street") == "i-35w-at-82nd-street")
    #expect(PageKey.normalized("jamie") == "jamie")
    // Not a ULID: too short, an I, or a first character past 7.
    #expect(!PageKey.isID("01JS000000000000000000001"))
    #expect(!PageKey.isID("01JS000000000000000000000I"))
    #expect(!PageKey.isID("81JS0000000000000000000001"))
    #expect(PageKey.normalized("81js0000000000000000000001") == "81js0000000000000000000001")
  }

  @Test func platformIsTheDeviceItRunsOn() {
    #expect(AppPlatform.of(onMac: false, model: "iPhone", systemName: "iOS") == "iOS")
    // An iPhone-only app on an iPad runs in compatibility mode: the idiom
    // says phone, but the device says iPad.
    #expect(AppPlatform.of(onMac: false, model: "iPad", systemName: "iPadOS") == "iPadOS")
    #expect(AppPlatform.of(onMac: false, model: "iPad", systemName: "iOS") == "iPadOS")
    #expect(AppPlatform.of(onMac: true, model: "iPad", systemName: "iPadOS") == "macOS")
    #expect(AppPlatform.of(onMac: false, model: "RealityDevice", systemName: "xrOS") == "visionOS")
    #expect(AppPlatform.of(onMac: false, model: "Apple Vision Pro", systemName: "visionOS") == "visionOS")
  }

  @Test func theDailyKeyLastsOneUTCDay() {
    let kept = Mutex<(day: String, key: String)?>(nil)
    let now = Mutex(Date(timeIntervalSince1970: 1_796_169_600))  // 2026-12-02 00:00 UTC
    let key = DailyKey(
      load: { kept.withLock { $0 } },
      save: { day, key in kept.withLock { $0 = (day, key) } },
      now: { now.withLock { $0 } })
    let first = key.current()
    #expect(UUID(uuidString: first) != nil)
    #expect(kept.withLock { $0?.day } == "2026-12-02")
    now.withLock { $0 = $0.addingTimeInterval(86_399) }  // 23:59:59 UTC
    #expect(key.current() == first)
    now.withLock { $0 = $0.addingTimeInterval(1) }  // midnight UTC
    let second = key.current()
    #expect(second != first)
    #expect(kept.withLock { $0?.day } == "2026-12-03")
  }

  @Test func theCollectorGetsCountsWithNoKeyOrToken() async throws {
    let stub = Stub(status: 202, body: "")
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubProtocol.self]
    let collector = AppAnalyticsCollector(
      url: URL(string: "https://\(stub.host)/collector/app/test-uid")!, session: URLSession(configuration: config))
    try await collector.send(
      AppAnalyticsReport(
        platform: "iOS", appVersion: "1.1", clientKey: "k",
        events: [.init(name: "/map", count: 3), .init(name: "/signs/x", count: 1)]))
    let sent = try #require(stub.requests.first)
    #expect(sent.method == "POST")
    #expect(sent.path == "/collector/app/test-uid")
    #expect(sent.authorization == nil)
    #expect(sent.headers["Content-Type"] == "application/json")
    let data = try #require(sent.data)
    let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(body.keys.sorted() == ["app_version", "client_key", "events", "platform"])
    #expect(body["platform"] as? String == "iOS")
    #expect(body["app_version"] as? String == "1.1")
    #expect(body["client_key"] as? String == "k")
    let events = try #require(body["events"] as? [[String: Any]])
    #expect(events.count == 2)
    #expect(events[0]["kind"] as? String == "screen")
    #expect(events[0]["name"] as? String == "/map")
    #expect(events[0]["count"] as? Int == 3)
  }

  @Test func aRefusedReportThrows() async throws {
    let stub = Stub(status: 429, body: "")
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubProtocol.self]
    let collector = AppAnalyticsCollector(
      url: URL(string: "https://\(stub.host)/collector/app/test-uid")!, session: URLSession(configuration: config))
    await #expect(throws: (any Error).self) {
      try await collector.send(AppAnalyticsReport(platform: "iOS", appVersion: "1.1", clientKey: "k", events: []))
    }
  }

  @Test func countsAddUpPerPathAndGoTogether() async throws {
    let batches = Batches()
    let counter = ViewCounter(every: .milliseconds(30)) { batches.add($0) }
    await counter.saw("/Not Valid")
    await counter.saw("/map")
    await counter.saw("/")
    await counter.saw("/map")
    await counter.saw("/map")
    try await waitUntil { batches.count == 1 }
    #expect(batches.all[0] == [.init(name: "/map", count: 3), .init(name: "/", count: 1)])
    #expect(await counter.pending.isEmpty)
  }

  @Test func atMostOneHundredPathsARequest() async throws {
    let batches = Batches()
    let counter = ViewCounter(every: .seconds(60)) { batches.add($0) }
    for n in 0..<150 { await counter.saw("/signs/s\(n)") }
    await counter.sendNow()
    #expect(batches.all.map(\.count) == [100, 50])
  }

  @Test func aFailedSendIsLetGo() async throws {
    let tries = Mutex(0)
    let counter = ViewCounter(every: .milliseconds(10)) { _ in
      tries.withLock { $0 += 1 }
      throw URLError(.notConnectedToInternet)
    }
    await counter.saw("/map")
    try await waitUntil { tries.withLock { $0 } == 1 }
    try await Task.sleep(for: .milliseconds(60))
    #expect(tries.withLock { $0 } == 1)
    #expect(await counter.pending.isEmpty)
  }

  @Test func sendNowGoesWithoutWaiting() async throws {
    let batches = Batches()
    let counter = ViewCounter(every: .seconds(60)) { batches.add($0) }
    await counter.saw("/capture")
    await counter.sendNow()
    #expect(batches.all == [[.init(name: "/capture", count: 1)]])
  }

  @Test func nothingCountedSendsNothing() async {
    let batches = Batches()
    let counter = ViewCounter(every: .seconds(60)) { batches.add($0) }
    await counter.sendNow()
    #expect(batches.all.isEmpty)
  }
}

private final class Batches: Sendable {
  private let sent = Mutex<[[AppAnalyticsReport.Event]]>([])
  func add(_ events: [AppAnalyticsReport.Event]) { sent.withLock { $0.append(events) } }
  var all: [[AppAnalyticsReport.Event]] { sent.withLock { $0 } }
  var count: Int { all.count }
}

private func waitUntil(_ done: @Sendable () -> Bool) async throws {
  for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(10)) }
  #expect(done())
}
