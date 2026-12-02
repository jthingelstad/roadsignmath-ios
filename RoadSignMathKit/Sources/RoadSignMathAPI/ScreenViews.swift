import Foundation

/// A screen's path for the app's analytics: the website page it matches
/// (`/`, `/map`, `/signs/<slug>`, `/players/<handle>`) or a short one of the
/// app's own (`/capture`, `/you`). Lowercase letters, digits and hyphens,
/// at most two parts and 100 characters, the paths the server's
/// `/app/views` took, so the series carries on. An id is uppercase, so it
/// is never a view path: a page opened from an id link counts by its slug
/// or handle.
public enum ViewPath {
  public static let home = "/"
  public static let map = "/map"
  public static let capture = "/capture"
  public static let you = "/you"

  public static func sign(_ slug: String) -> String? { checked("/signs/\(slug)") }
  public static func player(_ handle: String) -> String? { checked("/players/\(handle)") }

  /// `/`, or one or two parts of 1 to 80 lowercase letters, digits and
  /// hyphens.
  public static func isValid(_ path: String) -> Bool {
    guard path.count <= 100, path.first == "/" else { return false }
    if path == "/" { return true }
    let parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
    return (1...2).contains(parts.count) && parts.allSatisfy { part in
      (1...80).contains(part.count) && part.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }
  }

  private static func checked(_ path: String) -> String? { isValid(path) ? path : nil }
}

/// Which device the app runs on, as the App Analytics site's `platform`
/// names it, with the spellings Throwing Wood uses. The app is iPhone only,
/// so an iPad runs it in compatibility mode, where the interface idiom
/// still says phone: the device's own model and system name say iPad, and
/// that is the honest answer.
public enum AppPlatform {
  public static let iOS = "iOS"
  public static let iPadOS = "iPadOS"
  public static let macOS = "macOS"
  public static let visionOS = "visionOS"

  /// The one place the platform is decided, from what the device says of
  /// itself: `ProcessInfo.isiOSAppOnMac`, `UIDevice.model` and
  /// `UIDevice.systemName`.
  public static func of(onMac: Bool, model: String, systemName: String) -> String {
    if onMac { return macOS }
    let system = systemName.lowercased()
    if system == "visionos" || system == "xros" || model.lowercased().contains("vision") || model == "RealityDevice" {
      return visionOS
    }
    if system == "ipados" || model.hasPrefix("iPad") { return iPadOS }
    return iOS
  }
}

/// The random key Tinylytics counts daily actives by: a UUID made the
/// first time it's asked for on a UTC day, kept for that day only and
/// replaced by a new one after UTC midnight. It is never made from a
/// player, a token, an email or the device.
public struct DailyKey: Sendable {
  public typealias Load = @Sendable () -> (day: String, key: String)?
  public typealias Save = @Sendable (_ day: String, _ key: String) -> Void

  private let load: Load
  private let save: Save
  private let now: @Sendable () -> Date

  public init(load: @escaping Load, save: @escaping Save, now: @escaping @Sendable () -> Date = { Date() }) {
    self.load = load
    self.save = save
    self.now = now
  }

  /// Kept in UserDefaults (the day and the key, nothing else), so a
  /// relaunch the same day is the same active phone.
  public static func standard(_ defaults: UserDefaults = .standard) -> DailyKey {
    nonisolated(unsafe) let defaults = defaults
    return DailyKey(
      load: {
        guard let day = defaults.string(forKey: "analytics.day"), let key = defaults.string(forKey: "analytics.key") else { return nil }
        return (day, key)
      },
      save: { day, key in
        defaults.set(day, forKey: "analytics.day")
        defaults.set(key, forKey: "analytics.key")
      })
  }

  /// Today's key, a new one if the kept one is from another UTC day.
  public func current() -> String {
    let today = Self.utcDay(now())
    if let kept = load(), kept.day == today { return kept.key }
    let key = UUID().uuidString.lowercased()
    save(today, key)
    return key
  }

  static func utcDay(_ date: Date) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let parts = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
  }
}

/// One request to Tinylytics' App Analytics collector: screen counts with
/// the platform, the marketing version and today's key. No API key, no
/// token, nothing about the player.
public struct AppAnalyticsReport: Encodable, Equatable, Sendable {
  public struct Event: Encodable, Equatable, Sendable {
    public var kind = "screen"
    public var name: String
    public var count: Int

    public init(name: String, count: Int) {
      self.name = name
      self.count = count
    }
  }

  public var platform: String
  public var appVersion: String
  public var clientKey: String
  public var events: [Event]

  public init(platform: String, appVersion: String, clientKey: String, events: [Event]) {
    self.platform = platform
    self.appVersion = appVersion
    self.clientKey = clientKey
    self.events = events
  }

  enum CodingKeys: String, CodingKey {
    case platform, events
    case appVersion = "app_version"
    case clientKey = "client_key"
  }
}

/// Sends reports straight to the collector, `POST
/// https://tinylytics.app/collector/app/<uid>`, with a short timeout and
/// no cookies. Its answer is only checked for a 2xx.
public struct AppAnalyticsCollector: Sendable {
  /// The Road Sign Math iPhone app's App Analytics site (a public uid).
  public static let roadSignMath = URL(string: "https://tinylytics.app/collector/app/reruJEj4sFyy9199uXnD")!

  public let url: URL
  private let session: URLSession

  public init(url: URL = Self.roadSignMath, session: URLSession? = nil) {
    self.url = url
    if let session {
      self.session = session
    } else {
      let config = URLSessionConfiguration.ephemeral
      config.timeoutIntervalForRequest = 10
      config.timeoutIntervalForResource = 15
      config.httpCookieStorage = nil
      config.urlCache = nil
      self.session = URLSession(configuration: config)
    }
  }

  public func send(_ report: AppAnalyticsReport) async throws {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(report)
    let (_, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
      throw URLError(.badServerResponse)
    }
  }
}

/// Screen views added up in memory, a count per path, and sent to the
/// collector every `every` (three minutes) and when the app goes to the
/// background, at most 100 paths a request. A send that fails is let go:
/// losing a few counts is fine, and nothing is kept on the phone. Nothing
/// about who looked goes with them.
public actor ViewCounter {
  public typealias Send = @Sendable ([AppAnalyticsReport.Event]) async throws -> Void

  /// The collector's most events in one request.
  public static let eventsMax = 100
  /// Different paths kept between sends; past it a new path isn't counted.
  public static let pathsMax = 500

  private let send: Send
  private let every: Duration
  private var counts: [String: Int] = [:]
  private var order: [String] = []
  private var scheduled: Task<Void, Never>?

  public init(every: Duration = .seconds(180), send: @escaping Send) {
    self.send = send
    self.every = every
  }

  /// A screen seen. A path that isn't a view path is dropped here.
  public func saw(_ path: String) {
    guard ViewPath.isValid(path) else { return }
    if let count = counts[path] {
      counts[path] = min(count + 1, 10_000)
    } else {
      guard counts.count < Self.pathsMax else { return }
      counts[path] = 1
      order.append(path)
    }
    schedule()
  }

  /// The app going to the background: everything counted goes now.
  public func sendNow() async {
    scheduled?.cancel()
    scheduled = nil
    await flush()
  }

  /// What's counted and not yet sent, for tests.
  public var pending: [String: Int] { counts }

  private func schedule() {
    guard scheduled == nil else { return }
    let every = every
    scheduled = Task { [weak self] in
      do { try await Task.sleep(for: every) } catch { return }
      await self?.fire()
    }
  }

  private func fire() async {
    scheduled = nil
    await flush()
  }

  private func flush() async {
    let events = order.map { AppAnalyticsReport.Event(name: $0, count: counts[$0] ?? 1) }
    counts = [:]
    order = []
    var start = 0
    while start < events.count {
      let batch = Array(events[start..<min(start + Self.eventsMax, events.count)])
      start += batch.count
      try? await send(batch)
    }
  }
}
