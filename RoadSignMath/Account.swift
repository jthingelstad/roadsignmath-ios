import Foundation
import Observation
import Posting
import RoadSignMathAPI

/// Who's signed in, and the sign-in in progress.
///
/// The token lives in the Keychain (`KeychainTokenStore`), one per server.
/// What the app last knew about you (`Me`, nothing secret) is kept in
/// UserDefaults so your avatar shows the moment the app opens; the server
/// is asked again in the background. Any signed-in call the server answers
/// with 401 signs you out, quietly, with a word about why.
@MainActor @Observable
final class Account {
  /// The sign-in screen's steps.
  enum Step: Equatable {
    case email
    case code
    /// Signed in for the first time: give a name.
    case name
    /// The moment you're in.
    case welcome
  }

  /// A sign-in waiting for its code: each email sent this time, newest
  /// first, since a code from an earlier email still works.
  struct Pending: Codable, Equatable {
    var email: String
    var logins: [String]
    var expires: Date
  }

  let client: APIClient
  private let tokens: any TokenStore
  private let defaults: UserDefaults
  private let key: String

  private(set) var me: Me?
  private var token: String?
  var signedIn: Bool { token != nil }

  /// The sign-in screen is showing, and on which step.
  var signingIn = false
  var step: Step = .email
  private(set) var pending: Pending?
  /// Bumped whenever the sign-in in progress is over or replaced (signed
  /// in, another email, signed out), so a late answer to an email sent
  /// before then is dropped.
  private var attempt = 0
  /// A word for the person after something happened on its own: signed
  /// out by the server, account deleted.
  var notice: String?
  /// Called with the handle once its account is deleted on the server:
  /// the outbox and Drafts drop what they kept for it.
  @ObservationIgnored var onDeleted: ((String) -> Void)?
  /// The badges you've seen on this phone, per handle, so a new one gets
  /// a dot until it's looked at. Nil until your badges are first read.
  private(set) var seenBadges: SeenBadges?
  /// What's new on your signs (`GET /me/activity`), read with `refresh`.
  /// Nil until read, and from a server before API 1.10.0.
  private(set) var activity: MyActivity?
  /// How far "On your signs" has been looked at on this phone, per
  /// handle. Nil before the first read here, which arrives seen.
  private(set) var activitySeen: Date?

  init(client: APIClient, tokens: (any TokenStore)? = nil, defaults: UserDefaults = .standard) {
    self.client = client
    self.tokens = tokens ?? KeychainTokenStore(server: client.base)
    self.defaults = defaults
    key = "account:" + client.base.absoluteString
    // The Keychain outlives the app: a token left from before it was
    // deleted and installed again is forgotten, so deleting the app signs
    // you out, as people expect.
    if !defaults.bool(forKey: key + ":installed") {
      try? self.tokens.clear()
      defaults.set(true, forKey: key + ":installed")
    }
    token = try? self.tokens.read()
    if token != nil, let saved = defaults.data(forKey: key + ":me") {
      me = try? JSONDecoder().decode(Me.self, from: saved)
    }
    loadSeenBadges()
    loadActivitySeen()
    if let saved = defaults.data(forKey: key + ":pending"),
      let pending = try? JSONDecoder().decode(Pending.self, from: saved), pending.expires > .now
    {
      self.pending = pending
    }
  }

  // MARK: Signing in

  /// Signed in, but the app closed before you gave a name (and you didn't
  /// say "Not now"): back to the name.
  func resumeNaming() {
    guard signedIn, me?.needsName == true, !defaults.bool(forKey: key + ":nameLater") else { return }
    step = .name
    signingIn = true
  }

  /// "Not now" on the name: Me asks again, the launch doesn't.
  func nameLater() {
    defaults.set(true, forKey: key + ":nameLater")
    step = .welcome
  }

  /// Opens the sign-in screen, at the code when an email is still waiting.
  func beginSignIn() {
    if prepareSignIn() { signingIn = true }
  }

  /// Sets the sign-in screen at its first step without opening it, for a
  /// screen that shows its own: Capture, which is already over the app,
  /// opens sign-in over itself so the photo waits underneath. False when
  /// already signed in.
  @discardableResult
  func prepareSignIn() -> Bool {
    guard !signedIn else { return false }
    if let pending, pending.expires > .now { step = .code } else { step = .email; pending = nil }
    return true
  }

  /// Emails a link and a code. `again` keeps the earlier emails' codes
  /// working alongside the new one.
  func start(email raw: String, again: Bool = false) async throws {
    let email = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let sent = attempt
    let started = try await client.startSignIn(email: email)
    // Signed in by a code or the link meanwhile, or gone back for another
    // email: this answer is no longer wanted.
    guard sent == attempt, !signedIn else { return }
    let expires = Date.now.addingTimeInterval(TimeInterval(started.expiresIn))
    var logins = again && pending?.email == email ? pending?.logins ?? [] : []
    logins.insert(started.loginId, at: 0)
    setPending(Pending(email: email, logins: Array(logins.prefix(5)), expires: expires))
    step = .code
  }

  /// The code from any email sent this time. A wrong code says so; when
  /// every sign-in has said no, the newest one's answer is the one shown.
  func verify(code: String) async throws {
    guard let pending else { throw SignInProblem.noEmail }
    let typed = attempt
    var first: (any Error)?
    for login in pending.logins {
      do {
        accept(try await client.finishSignIn(loginId: login, code: code), from: typed)
        return
      } catch let error as APIError where error.isUnauthorized {
        first = first ?? error
        // Only an older email's sign-in is worth a try after a no.
        if typed != attempt { break }
        continue
      }
    }
    throw first ?? SignInProblem.noEmail
  }

  /// The link in the email, opened on this phone.
  func open(_ link: SignInLink) async {
    if signedIn {
      notice = "You’re already signed in" + (me.map { $0.name.isEmpty ? "." : " as \($0.name)." } ?? ".")
      return
    }
    signingIn = true
    let tapped = attempt
    do {
      accept(try await client.finishSignIn(link), from: tapped)
    } catch {
      // Signed in by a code meanwhile: the link's no doesn't matter.
      guard !signedIn else { return }
      linkProblem = Account.say(error, link: true)
      if pending != nil { step = .code } else { step = .email }
    }
  }

  /// What went wrong with a link, shown on the sign-in screen.
  var linkProblem: String?

  /// A sign-in the server said yes to, kept only if it still answers the
  /// sign-in in progress: gone back for another email, or signed in some
  /// other way meanwhile, it's let go and its session ended on the server.
  private func accept(_ done: SignedIn, from started: Int) {
    guard started == attempt, !signedIn else {
      Task { [client] in try? await client.signOut(token: done.token) }
      return
    }
    signedIn(done)
  }

  private func signedIn(_ done: SignedIn) {
    do { try tokens.save(done.token) } catch {
      // Still signed in for now; the next launch asks again, so say so.
      notice = Account.unkeptSignIn
    }
    attempt += 1
    token = done.token
    remember(done.me)
    Task { await readActivity() }
    setPending(nil)
    linkProblem = nil
    step = done.me.needsName ? .name : .welcome
  }

  /// Gives a name. The first one also makes your page's address for good.
  func setName(_ name: String) async throws {
    let me = try await authorized { try await client.updateMe(token: $0, name: name) }
    remember(me)
  }

  /// Sets your profile photo: a square JPEG, which the server checks with
  /// its moderator first. A refusal's message says why, for the person.
  func setPhoto(_ jpeg: Data) async throws {
    let me = try await authorized { try await client.setAvatar(jpeg, token: $0) }
    remember(me)
  }

  /// Takes your profile photo down; your first letter shows again.
  func removePhoto() async throws {
    let me = try await authorized { try await client.removeAvatar(token: $0) }
    remember(me)
  }

  /// Your bio: a line about you on your page, at most 160 characters.
  /// Empty takes it away.
  func setBio(_ bio: String) async throws {
    let me = try await authorized { try await client.updateMe(token: $0, bio: bio) }
    remember(me)
  }

  /// Your website (API 1.15.0); without `https://` the server adds it.
  /// Empty takes it away.
  func setWebsite(_ website: String) async throws {
    let me = try await authorized { try await client.updateMe(token: $0, website: website) }
    remember(me)
  }

  /// Where you call home, a town or a state (API 1.15.0). Empty takes it
  /// away.
  func setHome(_ home: String) async throws {
    let me = try await authorized { try await client.updateMe(token: $0, home: home) }
    remember(me)
  }

  func finishSignIn() {
    signingIn = false
    step = .email
  }

  /// Back to the email field, forgetting the emails sent.
  func useAnotherEmail() {
    attempt += 1
    linkProblem = nil
    setPending(nil)
    step = .email
  }

  // MARK: Signed in

  /// Asks the server who you are, now and then; a 401 signs you out.
  func refresh() async {
    guard signedIn else { return }
    // An answer asked for before something newer was heard (a name just
    // saved, say) would put the old back, so it's asked for again.
    for _ in 0..<2 {
      meHeard += 1
      let asked = meHeard
      guard let me = try? await authorized({ try await client.me(token: $0) }) else { break }
      if asked > meShown {
        remember(me, asked: asked)
        break
      }
    }
    await readActivity()
  }

  // MARK: On your signs

  /// Something on your signs since you last looked: the dot on your avatar.
  var newActivity: Bool { activity?.hasNew(since: activitySeen) ?? false }

  /// Each read of what's new, numbered, so a slow one can't land over a
  /// newer one (a block's read, say, with an older read still out).
  private var activityReads = 0

  /// Reads what's new on your signs. A failure keeps what was read before.
  private func readActivity() async {
    guard signedIn, let handle = me?.handle else { return }
    activityReads += 1
    let mine = activityReads
    guard let read = try? await authorized({ try await client.myActivity(token: $0) }),
          me?.handle == handle, mine == activityReads
    else { return }
    activity = read
    if activitySeen == nil {
      // The first read on this phone arrives seen: no dot for what came
      // before. With nothing yet, everything after counts as new.
      seeActivity(upTo: read.newest ?? .distantPast)
    }
  }

  /// Looked at on You, up to `date` (the newest shown). The first time
  /// it's kept even when it's `.distantPast` (nothing yet), so what comes
  /// next counts as new.
  func seeActivity(upTo date: Date?) {
    guard let date, let handle = me?.handle, activitySeen.map({ date > $0 }) ?? true else { return }
    activitySeen = date
    defaults.set(date.timeIntervalSince1970, forKey: activityKey(handle))
  }

  private func loadActivitySeen() {
    guard let handle = me?.handle, defaults.object(forKey: activityKey(handle)) != nil else { activitySeen = nil; return }
    activitySeen = Date(timeIntervalSince1970: defaults.double(forKey: activityKey(handle)))
  }

  private func activityKey(_ handle: String) -> String { key + ":activitySeen:" + handle }

  /// Your signs, newest first: the ones you found, and the ones only you
  /// see (held or hidden), since the read carries your token.
  func mySigns() async throws -> [Sign] {
    guard let handle = me?.handle else { return [] }
    do {
      return try await authorized { try await client.player(handle, token: $0) }.signs ?? []
    } catch let error as APIError where error.status == 404 {
      // A player the server doesn't list yet has no signs to show.
      return []
    }
  }

  /// Solves a sign: a new way goes on it, and the same math as a way
  /// another player found credits you on theirs. Answers with the sign, its
  /// ways, the badges a new way earned and the way; reads you again, so You
  /// has them too.
  func solve(_ text: String, on signId: String) async throws -> Solved {
    let solved = try await authorized { try await client.solveSign(text, on: signId, token: $0) }
    Task { await refresh() }
    return solved
  }

  /// The token for reads, so they say which signs you hearted. Nil when
  /// signed out.
  var readToken: String? { token }

  /// A read sent with `token` was refused: ask who you are, which signs
  /// out with a word why if the token has ended.
  func readRefused(_ token: String) {
    guard self.token == token else { return }
    Task { await refresh() }
  }

  /// Hearts a sign, or takes your heart back.
  func heart(_ signId: String, _ on: Bool) async throws -> HeartState {
    try await authorized { try await client.heart(signId, on, token: $0) }
  }

  // MARK: Feedback

  /// Emails your feedback to Jamie with your name and page and
  /// `feedbackApp`; your email goes along as the reply address only when
  /// `replyOK`.
  func sendFeedback(_ message: String, replyOK: Bool) async throws {
    try await authorized { try await client.sendFeedback(message, replyOK: replyOK, app: Account.feedbackApp, token: $0) }
  }

  /// "Road Sign Math 0.9.0 · build 61 · 1a2b3c4 · iOS 26.1 · iPhone18,2":
  /// what a problem might need to be found.
  static var feedbackApp: String {
    let os = ProcessInfo.processInfo.operatingSystemVersion
    let version = [os.majorVersion, os.minorVersion] + (os.patchVersion > 0 ? [os.patchVersion] : [])
    return [BuildInfo.line, "iOS " + version.map(String.init).joined(separator: "."), model].joined(separator: .dot)
  }

  /// The phone's model identifier ("iPhone18,2"); the simulator says
  /// which phone it plays.
  private static var model: String {
    if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] { return simulated }
    var system = utsname()
    uname(&system)
    return withUnsafeBytes(of: system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
  }

  // MARK: Keeping it pleasant

  /// Reports a sign as inappropriate, the one reason there is, with your
  /// note when you add one. The moderator looks again and answers.
  func report(_ signId: String, note: String) async throws -> ReportOutcome {
    try await authorized { try await client.report(signId, reason: Account.reportReason(note), token: $0) }
  }

  /// "Inappropriate", or "Inappropriate: " and your note.
  static func reportReason(_ note: String) -> String {
    let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
    return note.isEmpty ? "Inappropriate" : "Inappropriate: " + note
  }

  /// The longest note a report takes after "Inappropriate: ".
  static let reportNoteMax = APIClient.reportMax - "Inappropriate: ".serverLength

  /// Says a sign is the same road sign as another one (API 1.12.0). It's
  /// kept for later and changes nothing now.
  func reportDuplicate(_ signId: String, sameAs: String, note: String) async throws -> DuplicateReceived {
    try await authorized { try await client.reportDuplicate(signId, sameAs: sameAs, note: note, token: $0) }
  }

  /// Reports a player (API 1.15.0) as inappropriate, with your note when
  /// you add one, the same reason a sign's report sends. It goes to Jamie
  /// with your name; nothing is hidden.
  func reportPlayer(_ handle: String, note: String) async throws {
    try await authorized { try await client.reportPlayer(handle, reason: Account.reportReason(note), token: $0) }
  }

  /// Takes you off a sign's finders (API 1.15.0); reads you again, so You
  /// counts it no more. A 409 means another finder is leaving it just now.
  func leaveSign(_ signId: String) async throws {
    try await authorized { try await client.leaveSign(signId, token: $0) }
    Task { await refresh() }
  }

  /// Blocks a player; reads what's new on your signs again, which leaves
  /// them out.
  func block(_ handle: String) async throws {
    try await authorized { try await client.block(handle, token: $0) }
    Task { await readActivity() }
  }

  func unblock(_ handle: String) async throws {
    try await authorized { try await client.unblock(handle, token: $0) }
    Task { await readActivity() }
  }

  func blockedPlayers() async throws -> [BlockedPlayer] {
    try await authorized { try await client.blocks(token: $0) }
  }

  /// Deletes a sign you posted; reads you again, so You counts one fewer.
  /// One that's gone already (deleted on another phone) counts as deleted.
  func deleteSign(_ signId: String) async throws {
    do {
      try await authorized { try await client.deleteSign(signId, token: $0) }
    } catch let error as APIError where error.status == 404 {}
    Task { await refresh() }
  }

  /// Signs out here at once, then tells the server to end that token, so
  /// a slow answer can't sign out whoever signs in next.
  func signOut() async {
    let ending = token
    forget()
    if let ending { try? await client.signOut(token: ending) }
  }

  /// Deletes the account and everything it made, then signs out. What
  /// this phone kept for the handle goes too: its posts that hadn't gone
  /// (through `onDeleted`) and what it had seen, so nothing of the
  /// account is left here for whoever takes the handle next.
  func deleteAccount() async throws {
    let handle = me?.handle
    try await authorized { try await client.deleteMe(token: $0) }
    if let handle {
      defaults.removeObject(forKey: seenKey(handle))
      defaults.removeObject(forKey: activityKey(handle))
      onDeleted?(handle)
    }
    forget()
    notice = "Your account is deleted. Thanks for playing."
  }

  /// A signed-in call for the outbox: as `authorized`, with signed out
  /// said as the outbox's `SignedOut`, so the post waits for its poster.
  func call<T: Sendable>(_ work: @escaping @Sendable (String) async throws -> T) async throws -> T {
    do {
      return try await authorized(work)
    } catch SignInProblem.signedOut {
      throw SignedOut()
    }
  }

  /// A call with the token. A 401 means the token has ended: sign out and
  /// say so, then pass the error on. An answer that arrives after a sign
  /// out (or a sign-in as someone else) is for a session that's over, so
  /// it's dropped the same way.
  private func authorized<T>(_ call: (String) async throws -> T) async throws -> T {
    guard let token else { throw SignInProblem.signedOut }
    do {
      let answer = try await call(token)
      guard self.token == token else { throw SignInProblem.signedOut }
      return answer
    } catch let error as APIError where error.isUnauthorized {
      if self.token == token {
        forget()
        notice = "You’ve been signed out. Sign in again whenever you like."
      }
      throw SignInProblem.signedOut
    }
  }

  /// Each word of who you are, numbered: a read when it's asked for, a
  /// change when it's answered.
  @ObservationIgnored private var meHeard = 0
  /// The number of the one shown.
  @ObservationIgnored private var meShown = 0

  private func remember(_ me: Me, asked: Int? = nil) {
    if asked == nil { meHeard += 1 }
    meShown = asked ?? meHeard
    let someoneElse = self.me?.handle != me.handle
    self.me = me
    defaults.set(try? JSONEncoder().encode(me), forKey: key + ":me")
    loadSeenBadges()
    if someoneElse {
      activity = nil
      loadActivitySeen()
    }
  }

  // MARK: Badges seen

  /// Your earned badges not seen on this phone yet.
  var newBadges: [EarnedBadge] {
    guard let seenBadges, let badges = me?.badges else { return [] }
    return seenBadges.unseen(badges)
  }

  /// Looked at: on the Badges page, or as they flipped in on "Posted!".
  /// Before your badges were first read here, there's nothing to keep:
  /// that first read counts everything earned as seen.
  func seeBadges(_ badges: [EarnedBadge]) {
    guard var seen = seenBadges, let handle = me?.handle, !seen.unseen(badges).isEmpty else { return }
    seen.see(badges)
    seenBadges = seen
    defaults.set(try? JSONEncoder().encode(seen), forKey: seenKey(handle))
  }

  /// This player's seen badges, or, the first time their badges are read
  /// on this phone (this version, or a new install), all of them: no fuss
  /// on day one about badges earned before.
  private func loadSeenBadges() {
    guard let me else { seenBadges = nil; return }
    if let saved = defaults.data(forKey: seenKey(me.handle)), let seen = try? JSONDecoder().decode(SeenBadges.self, from: saved) {
      seenBadges = seen
    } else if let badges = me.badges {
      let seen = SeenBadges(arriving: badges)
      seenBadges = seen
      defaults.set(try? JSONEncoder().encode(seen), forKey: seenKey(me.handle))
    } else {
      seenBadges = nil
    }
  }

  private func seenKey(_ handle: String) -> String { key + ":badgesSeen:" + handle }

  private func forget() {
    attempt += 1
    defaults.removeObject(forKey: key + ":nameLater")
    do { try tokens.clear() } catch {
      // Signed out for now, but the phone may still hold the sign-in.
      notice = Account.unclearedSignIn
    }
    token = nil
    me = nil
    defaults.removeObject(forKey: key + ":me")
    seenBadges = nil
    activity = nil
    activitySeen = nil
  }

  private func setPending(_ pending: Pending?) {
    self.pending = pending
    if let pending {
      defaults.set(try? JSONEncoder().encode(pending), forKey: key + ":pending")
    } else {
      defaults.removeObject(forKey: key + ":pending")
    }
  }

  // MARK: Words

  enum SignInProblem: Error {
    case noEmail, signedOut
  }

  /// A friendly sentence for what went wrong. The server's own messages
  /// are written for people ("That code isn't right."), so they're used
  /// as they are; the rest is said here.
  /// Said when the Keychain wouldn't take the sign-in.
  static let unkeptSignIn = "This phone couldn’t keep your sign-in, so you’ll be asked to sign in again next time."
  /// Said when the Keychain wouldn't let the sign-in go.
  static let unclearedSignIn = "This phone couldn’t forget your sign-in. If you’re still signed in next time, sign out again."

  static func say(_ error: any Error, link: Bool = false) -> String {
    switch error {
    case SignInProblem.noEmail: return "That sign-in has ended. Ask for a new code."
    case SignInProblem.signedOut: return "You’ve been signed out. Sign in again whenever you like."
    case let error as APIError:
      switch error.code {
      case "internal", "unavailable": return "Road Sign Math isn’t answering just now. Try again in a minute."
      case "unauthorized" where link: return "That link has ended or was already used. Ask for a new code."
      // The server writes straight apostrophes; the app sets curly ones.
      default: return error.message.replacingOccurrences(of: "'", with: "’")
      }
    case let error as URLError:
      switch error.code {
      case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
        return "You’re offline. Try again when you have a signal."
      default: return "Road Sign Math isn’t answering just now. Try again in a minute."
      }
    default: return "Something went wrong. Try again."
    }
  }
}

extension Account {
  /// Where a sign-in link may come from: the live site, and in a Debug
  /// build the server it reads (`npm run dev` mails links to localhost).
  var linkHosts: Set<String> {
    var hosts: Set<String> = ["roadsignmath.xyz", "www.roadsignmath.xyz"]
    #if DEBUG
      if let host = client.base.host() { hosts.insert(host.lowercased()) }
    #endif
    return hosts
  }
}

/// Debug builds' launch arguments for screenshots and checks against
/// `npm run dev`: `-RSMSignIn <email>` opens sign-in and sends the email,
/// `-RSMCode <digits>` types into the code boxes, `-RSMName <name>` into
/// the name field (`-RSMNameSave YES` saves it), and `-RSMMe YES` opens Me
/// (`-RSMBadges YES` its Badges page, `-RSMBadge <id>` that badge's sheet).
/// `-RSMUnlocked <id,id>` shows "Posted!" with those badges flipping in.
/// `-RSMFindWay YES` with `-RSMOpen /signs/<slug>` opens "Find another way"
/// on that sign (`-RSMWay <math>` writes it, and `-RSMWayAdded <id,id>`
/// shows it gone on with those badges, never sent).
/// Capture's are in `CaptureFlow.script()`. Release builds ignore them.
enum Script {
  static func value(_ key: String) -> String? {
    #if DEBUG
      return UserDefaults.standard.string(forKey: key)
    #else
      return nil
    #endif
  }

  /// A launch argument's value exactly as given. UserDefaults reads a value
  /// as a property list first, so math starting with "(" would come back as
  /// an array, not the text.
  static func text(_ key: String) -> String? {
    #if DEBUG
      let arguments = ProcessInfo.processInfo.arguments
      guard let at = arguments.firstIndex(of: "-" + key), at + 1 < arguments.count else { return nil }
      return arguments[at + 1]
    #else
      return nil
    #endif
  }

  /// Any launch argument that sets up a screen, so the first-run sign-in
  /// stays out of the way.
  /// A YES/NO launch argument.
  static func flag(_ key: String) -> Bool {
    #if DEBUG
      return UserDefaults.standard.bool(forKey: key)
    #else
      return false
    #endif
  }

  static var scripted: Bool {
    ["RSMTab", "RSMFeed", "RSMOpen", "RSMFocus", "RSMSearch", "RSMCapture", "RSMBadge", "RSMUnlocked"].contains { value($0) != nil }
      || flag("RSMMe") || flag("RSMBadges")
  }
}

extension Me {
  /// The name to show, or a stand-in until there is one.
  var shownName: String { name.isEmpty ? "New player" : name }
}
