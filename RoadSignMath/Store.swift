import CoreLocation
import Foundation
import Network
import Observation
import RoadSignMathAPI

/// What the screens show, read from the server. Nothing here posts,
/// solves, reports or signs in; signed in, the reads carry your token so
/// they say which signs you hearted, and hearts go through `Account`.
@MainActor @Observable
final class Store {
  enum Tab: Hashable { case home, capture, map }

  enum Load: Equatable {
    case idle, loading, loaded
    case failed(String)
  }

  let client: APIClient
  /// Who's signed in, for reads that say which signs you hearted, and for
  /// hearting. Set once at launch.
  var account: Account?
  var tab: Tab = .home
  /// The pin the Map should show next ("Show on the map" from a sign).
  var mapFocus: String?
  /// Each tab's open signs, by id or slug, so a link or a second tap on
  /// the tab can move them.
  var homePath: [String] = []
  var mapPath: [String] = []
  /// Bumped when Home is tapped while showing: back to the newest sign.
  var homeToTop = 0

  // Latest: the newest signs, a page at a time.
  private(set) var latest: [Sign] = []
  private(set) var latestLoad: Load = .idle
  /// When the signs in Latest were read, and by whom (whose hearts they
  /// show): kept with them, so a sign removed later is removed from the
  /// copy on the phone as the same read.
  private(set) var latestReadAt: Date?
  private var latestReader: String?
  /// Latest's signs are the ones kept on the phone, not read yet this time.
  private(set) var latestKept = false
  /// The last read of Latest failed while it had signs to show: Home says
  /// so over them, with when they were read.
  private(set) var latestTrouble: Trouble?
  enum Trouble: Equatable { case noSignal, notAnswering }
  private var nextCursor: String?
  /// Bumped each time the feed is read afresh.
  private var feedGeneration = 0
  private(set) var loadingMore = false
  /// The last try at Latest's next page failed: Home says so, with Try again.
  private(set) var moreFailed: String?

  // Near you.
  private(set) var near: [Sign] = []
  private(set) var nearLoad: Load = .idle
  private(set) var locationDenied = false

  // Popular: the most hearted signs.
  private(set) var popular: [Sign] = []
  private(set) var popularLoad: Load = .idle

  // Complexity: the most complex math first.
  private(set) var complex: [Sign] = []
  private(set) var complexLoad: Load = .idle

  private(set) var pins: [Pin] = []
  private(set) var years: [Int] = []
  private(set) var mapLoad: Load = .idle

  private(set) var players: [String: Player] = [:]
  /// The players list couldn't be read: Post it says an `@handle` may not
  /// link yet, with Try again.
  private(set) var playersFailed = false
  private(set) var details: [String: SignDetail] = [:]


  /// The app's screen views, counted on the phone and sent straight to
  /// the app's App Analytics site in Tinylytics (`AppAnalytics`).
  let views: ViewCounter
  /// Latest's first page as last read, for opening with no signal.
  @ObservationIgnored private let keptFeed: KeptFeedFile?
  @ObservationIgnored private let monitor = NWPathMonitor()

  init(client: APIClient = APIClient(base: Store.server)) {
    self.client = client
    views = ViewCounter(send: AppAnalytics.sender())
    keptFeed = KeptFeedFile.standard(server: client.base)
    // Signal back while Home is showing old signs: read them again.
    monitor.pathUpdateHandler = { [weak self] path in
      guard path.status == .satisfied else { return }
      Task { @MainActor in
        guard let self, self.latestTrouble != nil else { return }
        await self.loadLatest()
      }
    }
    monitor.start(queue: DispatchQueue(label: "xyz.roadsignmath.store.network"))
    #if DEBUG
      // For screenshots and UI checks: `-RSMTab map`, `-RSMOpen /signs/<slug>`,
      // `-RSMFocus <sign id>` as launch arguments.
      let defaults = UserDefaults.standard
      if defaults.string(forKey: "RSMTab") == "map" { tab = .map }
      if let path = defaults.string(forKey: "RSMOpen"), let url = URL(string: "https://roadsignmath.xyz" + path) { open(url) }
      if let id = defaults.string(forKey: "RSMFocus") { mapFocus = id; tab = .map }
    #endif
  }

  /// Release builds read the live server. A Debug build in the simulator
  /// reads `npm run dev` on this Mac; on a phone, the live server. The
  /// scheme's RSM_API environment variable picks any other, as does an
  /// `RSM_API` default (a launch argument, or `defaults write`, which also
  /// holds when a link opens the app cold).
  static var server: URL {
    #if DEBUG
      let named = ProcessInfo.processInfo.environment["RSM_API"] ?? UserDefaults.standard.string(forKey: "RSM_API")
      if let named, let url = URL(string: named) { return url }
      #if targetEnvironment(simulator)
        return APIClient.local
      #else
        return APIClient.live
      #endif
    #else
      return APIClient.live
    #endif
  }

  var hasMore: Bool { nextCursor != nil }

  /// Each read of Latest's first page, numbered, so a slow one can't land
  /// over a newer one; and the newest shown.
  @ObservationIgnored private var latestReads = 0
  @ObservationIgnored private var latestShown = 0
  /// The same for the map.
  @ObservationIgnored private var mapReads = 0
  @ObservationIgnored private var mapShown = 0

  func loadLatest() async {
    if latestLoad == .loading { return }
    // Opening: the signs kept from last time show while the server is read.
    if latest.isEmpty, let kept = keptFeed?.load(reader: reader) {
      latest = kept.signs
      latestReadAt = kept.readAt
      latestReader = kept.reader
      latestKept = true
    }
    if latest.isEmpty { latestLoad = .loading }
    latestReads += 1
    let mine = latestReads
    let started = Date()
    do {
      #if DEBUG
        // `-RSMNoSignal YES`: Latest's reads fail as if there's no signal.
        if Script.flag("RSMNoSignal") { throw URLError(.notConnectedToInternet) }
      #endif
      let page = try await read { try await self.client.signs(limit: 20, token: $0) }
      // A read begun after this one has answered already.
      guard mine > latestShown else { return }
      latestShown = mine
      latest = page.signs.filter { !gone.contains($0.id) }
      settleHearts(page.signs, readAt: started)
      nextCursor = page.nextCursor
      // A later page still being read belongs to the feed this replaced.
      feedGeneration += 1
      latestLoad = .loaded
      latestReadAt = started
      // `read` answers as whoever is signed in now.
      latestReader = reader
      latestKept = false
      latestTrouble = nil
      moreFailed = nil
      keepLatest()
    } catch {
      guard mine > latestShown else { return }
      if Self.cancelled(error) {
        // Read again when Home next shows, even over the kept signs.
        latestLoad = latest.isEmpty || latestKept ? .idle : .loaded
      } else if latest.isEmpty {
        latestLoad = .failed(Self.say(error))
      } else {
        latestLoad = .loaded
        latestTrouble = Self.offline(error) ? .noSignal : .notAnswering
      }
    }
    if players.isEmpty { await loadPlayers() }
  }

  /// Whose hearts a read carries: the signed-in player's handle.
  private var reader: String? {
    account?.signedIn == true ? account?.me?.handle : nil
  }

  /// Latest's first page, as now shown, kept on the phone for next time:
  /// after a read, and after a sign leaves it (deleted, taken down, its
  /// player blocked), even while it shows the signs kept from last time.
  private func keepLatest() {
    guard let keptFeed, let latestReadAt else { return }
    keptFeed.save(KeptFeed(readAt: latestReadAt, reader: latestReader, signs: latest))
  }

  func loadMore() async {
    guard let cursor = nextCursor, !loadingMore else { return }
    let generation = feedGeneration
    loadingMore = true
    moreFailed = nil
    defer { loadingMore = false }
    let started = Date()
    do {
      #if DEBUG
        // `-RSMMoreFails YES`: Latest's next page fails as if offline.
        if Script.flag("RSMMoreFails") { throw URLError(.notConnectedToInternet) }
      #endif
      let page = try await read { try await self.client.signs(cursor: cursor, limit: 20, token: $0) }
      guard generation == feedGeneration else { return }
      settleHearts(page.signs, readAt: started)
      let seen = Set(latest.map(\.id))
      latest += page.signs.filter { !seen.contains($0.id) && !gone.contains($0.id) }
      nextCursor = page.nextCursor
    } catch {
      // A read Home gave up on (it went away) tries again when it's back.
      if !Self.cancelled(error), generation == feedGeneration { moreFailed = Self.say(error) }
    }
  }

  func loadNear(locate: @MainActor () async -> Here.Answer = Here.find) async {
    if nearLoad == .loading { return }
    nearLoad = .loading
    switch await locate() {
    case .denied:
      locationDenied = true
      // Asked again when Near you is next looked at, in case it's allowed.
      nearLoad = .idle
    case .unavailable:
      nearLoad = .failed("Couldn’t tell where you are just now.")
    case .found(let place):
      locationDenied = false
      let started = Date()
      do {
        near = try await read {
          try await self.client.signs(nearLatitude: place.coordinate.latitude, longitude: place.coordinate.longitude, token: $0)
        }.filter { !gone.contains($0.id) }
        settleHearts(near, readAt: started)
        nearLoad = .loaded
      } catch {
        nearLoad = Self.cancelled(error) ? .idle : .failed(Self.say(error))
      }
    }
  }

  func loadMap() async {
    if mapLoad == .loading { return }
    if pins.isEmpty { mapLoad = .loading }
    mapReads += 1
    let mine = mapReads
    do {
      let map = try await read { try await self.client.map(token: $0) }
      guard mine > mapShown else { return }
      mapShown = mine
      pins = map.pins.filter { !gone.contains($0.id) }
      years = map.years
      mapLoad = .loaded
    } catch {
      guard mine > mapShown else { return }
      mapLoad = !pins.isEmpty ? .loaded : Self.cancelled(error) ? .idle : .failed(Self.say(error))
    }
  }

  func loadPlayers() async {
    do {
      #if DEBUG
        // `-RSMPlayersFail YES`: the players list fails as if offline.
        if Script.flag("RSMPlayersFail") { throw URLError(.notConnectedToInternet) }
      #endif
      let list = try await client.players()
      players = Dictionary(list.map { ($0.handle, $0) }, uniquingKeysWith: { a, _ in a })
      playersFailed = false
    } catch {
      if !Self.cancelled(error) { playersFailed = true }
    }
  }

  /// Your new (or removed) profile photo, on your cards at once: the
  /// players list may be cached a while yet.
  func showPhoto(of me: Me) {
    guard var player = players[me.handle] else { return }
    player.avatarUrl = me.avatarUrl
    player.avatarThumbUrl = me.avatarThumbUrl
    players[me.handle] = player
  }

  /// A sign as last read, to show while it's read again.
  func keptDetail(_ id: String) -> SignDetail? { details[id] }

  /// A sign with its ways, kept once read.
  func detail(_ id: String, fresh: Bool = false) async throws -> SignDetail {
    if !fresh, let kept = details[id] { return kept }
    let started = Date()
    let detail = try await read { try await self.client.sign(id, token: $0) }
    details[id] = detail
    settleHearts([detail.sign], readAt: started)
    if withNewWays[detail.sign.id] != nil { withNewWays[detail.sign.id] = detail.sign }
    return detail
  }

  func loadPopular() async {
    if popularLoad == .loading { return }
    popularLoad = .loading
    let started = Date()
    do {
      popular = try await read { try await self.client.popularSigns(token: $0) }.filter { !gone.contains($0.id) }
      settleHearts(popular, readAt: started)
      popularLoad = .loaded
    } catch {
      popularLoad = Self.cancelled(error) ? (popular.isEmpty ? .idle : .loaded) : (popular.isEmpty ? .failed(Self.say(error)) : .loaded)
    }
  }

  func loadComplex() async {
    if complexLoad == .loading { return }
    complexLoad = .loading
    let started = Date()
    do {
      complex = try await read { try await self.client.complexSigns(token: $0) }.filter { !gone.contains($0.id) }
      settleHearts(complex, readAt: started)
      complexLoad = .loaded
    } catch {
      complexLoad = Self.cancelled(error) ? (complex.isEmpty ? .idle : .loaded) : (complex.isEmpty ? .failed(Self.say(error)) : .loaded)
    }
  }

  /// Signs a way was just added to, as the server answered (or read again
  /// since), for the lists the store doesn't hold (You's and a player's
  /// timelines).
  private(set) var withNewWays: [String: Sign] = [:]

  /// A way just added: the sign as the server now has it, everywhere it's
  /// shown, so its page lists the new way and the feeds count it.
  func wayAdded(_ detail: SignDetail) {
    let sign = detail.sign
    withNewWays[sign.id] = sign
    replaceCachedSign(with: detail)
  }

  /// Bumped when you come off a sign's finders, so the timelines the
  /// store doesn't hold (You's, a player's page) read again.
  private(set) var finderChanges = 0

  /// You came off a sign's finders (API 1.15.0): the sign as the server
  /// now has it on its page and in every list, you off its map pin (the
  /// Mine chip reads the pins' finders), and You and players' pages read
  /// again.
  func leftSign(_ detail: SignDetail, handle: String) {
    let sign = detail.sign
    if withNewWays[sign.id] != nil { withNewWays[sign.id] = sign }
    replaceCachedSign(with: detail)
    if let at = pins.firstIndex(where: { $0.id == sign.id }) { pins[at].finders?.removeAll { $0.handle == handle } }
    finderChanges += 1
  }

  /// Refreshes every cached detail for this sign (including slug lookups)
  /// and its existing row in each feed. Near You keeps its distance.
  private func replaceCachedSign(with detail: SignDetail) {
    let sign = detail.sign
    for key in details.keys where details[key]?.sign.id == sign.id { details[key] = detail }
    details[sign.id] = detail
    if let at = latest.firstIndex(where: { $0.id == sign.id }) { latest[at] = sign.keepingMiles(of: latest[at]) }
    if let at = near.firstIndex(where: { $0.id == sign.id }) { near[at] = sign.keepingMiles(of: near[at]) }
    if let at = popular.firstIndex(where: { $0.id == sign.id }) { popular[at] = sign.keepingMiles(of: popular[at]) }
    if let at = complex.firstIndex(where: { $0.id == sign.id }) { complex[at] = sign.keepingMiles(of: complex[at]) }
  }

  /// A sign from a list read before a way was added to it, or a heart
  /// given, as it is now. A list read since, with as many ways or more,
  /// is newer and wins. Hearts always come from `heartsGiven`, which
  /// holds the newest word on each sign you've hearted on this phone.
  func current(_ sign: Sign) -> Sign {
    var now = sign
    if let added = withNewWays[sign.id], added.wayCount > sign.wayCount {
      now = added
      now.miles = sign.miles
    }
    if let given = heartsGiven[sign.id] {
      now.hearted = given.state.hearted
      now.hearts = given.state.hearts ?? now.hearts
    }
    return now
  }

  /// One player and their signs, by handle or (API 1.14.0, from an id link
  /// to their page) by id; signed in, it says which you hearted.
  func player(_ key: String) async throws -> Player {
    let started = Date()
    let player = try await read { try await self.client.player(key, token: $0) }
    settleHearts(player.signs ?? [], readAt: started)
    return player
  }

  // MARK: Hearts

  struct GivenHeart: Equatable {
    var state: HeartState
    /// When this was known: the heart's answer, or a read begun later.
    var at: Date
    var sending: Bool
  }

  /// Signs you've hearted or taken back on this phone, as last known,
  /// laid over every copy of them: Home's list, a sign page kept from
  /// before and a player's timeline all show the same. Kept until you sign
  /// in or out.
  private(set) var heartsGiven: [String: GivenHeart] = [:]

  func isSendingHeart(_ id: String) -> Bool { heartsGiven[id]?.sending == true }

  /// Gives your heart to a sign or takes it back: shown at once, then put
  /// back as it was if the server says no.
  func heart(_ sign: Sign, _ on: Bool) async throws {
    guard let account, !isSendingHeart(sign.id) else { return }
    let before = current(sign)
    let kept = heartsGiven[sign.id]
    let count = before.hearted == on ? before.hearts : before.hearts.map { max(0, $0 + (on ? 1 : -1)) }
    heartsGiven[sign.id] = GivenHeart(state: HeartState(hearted: on, hearts: count), at: Date(), sending: true)
    do {
      let state = try await account.heart(sign.id, on)
      heartsGiven[sign.id] = GivenHeart(state: state, at: Date(), sending: false)
    } catch {
      heartsGiven[sign.id] = kept
      throw error
    }
  }

  /// Signs read afresh: a read begun after a heart's answer is newer, so
  /// its word (others' hearts too) becomes the one every copy shows.
  private func settleHearts(_ signs: [Sign], readAt started: Date) {
    for sign in signs {
      guard var given = heartsGiven[sign.id], !given.sending, given.at < started,
        let hearted = sign.hearted
      else { continue }
      given.state = HeartState(hearted: hearted, hearts: sign.hearts ?? given.state.hearts)
      given.at = started
      heartsGiven[sign.id] = given
    }
  }

  /// Signed in, out, or as someone else: whose hearts the signs show has
  /// changed, so the kept reads go and Home reads again.
  func signedInChanged() {
    heartsGiven = [:]
    blockedHandles = []
    readAgain()
  }

  /// The kept sign pages go, and Home's lists and the map read again.
  private func readAgain() {
    details = [:]
    Task {
      await loadLatest()
      if nearLoad == .loaded, !locationDenied { await loadNear() }
      if popularLoad == .loaded { await loadPopular() }
      if complexLoad == .loaded { await loadComplex() }
      if mapLoad == .loaded { await loadMap() }
    }
  }

  // MARK: Gone and blocked

  /// Signs gone since they were read: one you deleted, or one taken down
  /// after your report. Every list leaves them out, the timelines the
  /// store doesn't hold too.
  private(set) var gone: Set<String> = []

  /// A sign deleted or taken down: off every list and the map at once.
  func signGone(_ id: String) {
    gone.insert(id)
    latest.removeAll { $0.id == id }
    near.removeAll { $0.id == id }
    popular.removeAll { $0.id == id }
    complex.removeAll { $0.id == id }
    pins.removeAll { $0.id == id }
    for key in details.keys where details[key]?.sign.id == id { details[key] = nil }
    withNewWays[id] = nil
    keepLatest()
  }

  /// The players blocked or unblocked on this phone since signing in, by
  /// handle. A player's page kept from before leaves the blocked ones'
  /// signs out at once, and reads again when this changes.
  private(set) var blockedHandles: Set<String> = []
  private(set) var blockChanges = 0

  /// A player blocked: their signs leave the lists and the map at once,
  /// and every read after leaves their signs and ways out, so the lists
  /// and the map read again (the map with your token, which the server
  /// filters).
  func blocked(_ handle: String) {
    blockedHandles.insert(handle)
    blockChanges += 1
    let theirs = { (sign: Sign) in sign.postedBy == handle }
    var ids = Set((latest + near + popular + complex).filter(theirs).map(\.id))
    ids.formUnion(details.values.map(\.sign).filter(theirs).map(\.id))
    latest.removeAll(where: theirs)
    near.removeAll(where: theirs)
    popular.removeAll(where: theirs)
    complex.removeAll(where: theirs)
    pins.removeAll { ids.contains($0.id) }
    keepLatest()
    readAgain()
  }

  /// A player unblocked: their signs and ways come back with the next read.
  func unblocked(_ handle: String) {
    blockedHandles.remove(handle)
    blockChanges += 1
    readAgain()
  }

  /// A read with your token when signed in. A 401 tells `Account`, which
  /// checks and signs out if the token has ended, and reads again without.
  /// An answer read as someone who has since signed out (or in) would show
  /// their hearts, so it's read again as whoever is signed in now; one
  /// from before a player was blocked or unblocked is read again too, so a
  /// blocked player's signs don't come back with it.
  private func read<T>(_ work: (String?) async throws -> T) async throws -> T {
    for _ in 0..<3 {
      let token = account?.readToken
      let blocks = blockChanges
      let answer: T
      if let token {
        do {
          answer = try await work(token)
        } catch let error as APIError where error.isUnauthorized {
          account?.readRefused(token)
          return try await work(nil)
        }
      } else {
        answer = try await work(nil)
      }
      if account?.readToken == token, blockChanges == blocks { return answer }
    }
    throw CancellationError()
  }

  /// A screen came into view: added to its path's count, sent every few
  /// minutes.
  func saw(_ path: String) {
    Task { await views.saw(path) }
  }

  /// The screen at the root of the tab showing, when nothing is pushed
  /// on it: Home or the Map.
  var rootScreen: String? {
    switch tab {
    case .home: homePath.isEmpty ? ViewPath.home : nil
    case .map: mapPath.isEmpty ? ViewPath.map : nil
    case .capture: nil
    }
  }

  /// A sign already in hand, by id or slug, from either feed or a detail read.
  func knownSign(_ id: String) -> Sign? {
    if let sign = details[id]?.sign { return sign }
    for list in [latest, near, popular, complex] {
      if let sign = list.first(where: { $0.id == id || $0.slug == id }) { return sign }
    }
    return details.values.first { $0.sign.slug == id }?.sign
  }

  /// A tab chosen from the bar: a second tap on Home goes back to the top.
  func choose(_ next: Tab) {
    if next == tab, next == .home {
      if homePath.isEmpty { homeToTop += 1 } else { homePath.removeAll() }
    } else if next == tab, next == .map {
      mapPath.removeAll()
    }
    tab = next
  }

  /// A roadsignmath.xyz link the app was opened with (`AppLink`): a sign's
  /// page opens that sign, a player's page that player; anything else
  /// opens Home. Pages go by slug and handle. On 2026-11-12 the site
  /// addressed them by id for a day; it now redirects `/signs/<id>` and
  /// `/players/<id>`, but a universal link reaches the app without the
  /// redirect, so an id opens the sign or player too. `linksOpened` tells
  /// `RootView`, which moves Capture, the sign-in screen or a sheet out of
  /// the way (`AppLink.clearing`).
  func open(_ url: URL) {
    tab = .home
    if let path = AppLink(url).homePath { homePath = path }
    linksOpened += 1
  }

  /// Bumped by each link the app is opened with.
  private(set) var linksOpened = 0

  func showOnMap(_ sign: Sign) {
    mapFocus = sign.id
    mapPath.removeAll()
    tab = .map
  }

  /// The signs nearest a spot, nearest first: the choices when reporting a
  /// duplicate.
  func signs(nearLatitude lat: Double, longitude lng: Double) async throws -> [Sign] {
    try await read { try await self.client.signs(nearLatitude: lat, longitude: lng, token: $0) }
  }

  /// A read the screen gave up on (it went away), not one that failed.
  static func cancelled(_ error: any Error) -> Bool {
    error is CancellationError || (error as? URLError)?.code == .cancelled
  }

  /// A read that failed for want of a network, not the server's answer.
  static func offline(_ error: any Error) -> Bool {
    switch (error as? URLError)?.code {
    case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff: true
    default: false
    }
  }

  static func say(_ error: any Error) -> String {
    if let error = error as? APIError { return error.message }
    if let error = error as? URLError {
      switch error.code {
      case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
        return "You’re offline. The signs will be here when you’re back."
      case .cannotConnectToHost, .cannotFindHost, .timedOut:
        return "Road Sign Math isn’t answering just now."
      default: break
      }
    }
    return "Something went wrong reading the signs."
  }
}

/// Where the phone is, once, for Near you.
enum Here {
  enum Answer { case found(CLLocation), denied, unavailable }

  @MainActor static func find() async -> Answer {
    let session = CLServiceSession(authorization: .whenInUse)
    defer { session.invalidate() }
    do {
      for try await update in CLLocationUpdate.liveUpdates() {
        if let location = update.location { return .found(location) }
        if update.authorizationDenied || update.authorizationDeniedGlobally || update.authorizationRestricted {
          return .denied
        }
      }
    } catch {}
    return .unavailable
  }
}

private extension Sign {
  /// A sign read afresh keeps how far away it was, which only Near you knows.
  func keepingMiles(of old: Sign) -> Sign {
    var sign = self
    sign.miles = sign.miles ?? old.miles
    return sign
  }
}
