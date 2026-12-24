import Foundation

/// A sign saved for later: the photo of a sign that looked hopeful, and as
/// far as the player got with it (the numbers checked, the math begun), to
/// pick up and solve another day. Drafts stay on the phone.
public struct Draft: Codable, Sendable, Hashable, Identifiable {
  public enum Source: String, Codable, Sendable { case camera, library, sample }

  public let id: UUID
  public var savedAt: Date
  public var source: Source
  /// When the photo was taken: the shutter, or the library photo's clock.
  public var takenAt: Date?
  /// The day it was taken where it was taken, `2025-08-14`: a library
  /// photo's own day, the one posting uses, which the phone's time zone
  /// can't move. Nil for drafts saved before it was kept.
  public var takenOn: String?
  /// The numbers as checked. Nil when it was saved before its reading
  /// finished, so opening it reads the photo again.
  public var numbers: NumberList?
  /// The math as far as it got on Solve.
  public var way: WayDraft?
  /// The town at the photo's own GPS spot, `Twin Lakes, MN`, looked up
  /// once it was saved. Nil when the photo doesn't say where (the app's
  /// own camera never does) or it couldn't be looked up yet. Drafts saved
  /// before it was kept read as nil.
  public var place: String?
  /// What was written on Post it, once the player got there: the title,
  /// caption and spotters, and the post it went as while it's on its way.
  /// Nil before Post it, and for drafts saved before it was kept.
  public var post: DraftPost?

  public init(
    id: UUID = UUID(), savedAt: Date = .now, source: Source, takenAt: Date?, takenOn: String? = nil, numbers: NumberList?,
    way: WayDraft?, place: String? = nil, post: DraftPost? = nil
  ) {
    self.id = id
    self.savedAt = savedAt
    self.source = source
    self.takenAt = takenAt
    self.takenOn = takenOn
    self.numbers = numbers
    self.way = way.flatMap { $0.isEmpty ? nil : $0 }
    self.place = place
    self.post = post
  }

  /// A draft kept for a post in the outbox (`post.outbox`) while that post
  /// is still there: it isn't listed in Drafts, since Home's note about
  /// the post is where it's picked up ("Fix the post"). One whose post is
  /// no longer in the outbox (gone from a build that couldn't read it) is
  /// listed again, so nothing is lost.
  public func isListed(inOutbox: Set<UUID>) -> Bool {
    guard let outbox = post?.outbox else { return true }
    return !inOutbox.contains(outbox)
  }

  /// What the list calls it: where it was taken, else where it came from.
  public var heading: String {
    if let place, !place.isEmpty { return place }
    switch source {
    case .library: return "From your photos"
    case .camera: return "From the camera"
    case .sample: return "The sample sign"
    }
  }

  /// The line under it: when it was taken (or saved, when the photo
  /// doesn't say) and its numbers, "Taken Saturday ∙ 2, 5 and 1". A photo
  /// from the library with no place says so instead of numbers not read.
  public func details(now: Date = .now, calendar: Calendar = .current) -> String {
    let taken = takenOn.flatMap { Self.noon(of: $0, calendar: calendar) } ?? takenAt
    var parts = [taken.map { "Taken " + Self.day($0, now: now, calendar: calendar) }
      ?? "Saved " + Self.day(savedAt, now: now, calendar: calendar)]
    if let numbers, !numbers.kept.isEmpty {
      parts.append(numbersText)
    } else if place == nil, source == .library {
      parts.append("no place in the photo")
    }
    return parts.joined(separator: " \u{2219} ")
  }

  /// Midday of `2025-08-14`, a Gregorian day, in `calendar`'s time zone, so
  /// the day reads as itself wherever the phone is and whichever calendar
  /// it keeps.
  static func noon(of day: String, calendar: Calendar) -> Date? {
    let parts = day.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return nil }
    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = calendar.timeZone
    return gregorian.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
  }

  /// "today", "yesterday", the weekday within the week ("Saturday"), the
  /// day this year ("Aug 14") and the day with its year before that.
  public static func day(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
    let start = calendar.startOfDay(for: now)
    let then = calendar.startOfDay(for: date)
    let days = calendar.dateComponents([.day], from: then, to: start).day ?? 0
    var style = Date.FormatStyle(date: .omitted, time: .omitted, locale: calendar.locale ?? .current, calendar: calendar,
                                 timeZone: calendar.timeZone)
    switch days {
    case 0: return "today"
    case 1: return "yesterday"
    case 2...6:
      style = style.weekday(.wide)
    default:
      style = style.month(.abbreviated).day()
      if calendar.component(.year, from: date) != calendar.component(.year, from: now) { style = style.year() }
    }
    return date.formatted(style)
  }

  /// The math works.
  public var solved: Bool { way?.status.works == true }

  /// The kept numbers in a few words: "8, 82 and 90", "8, 82, 90 and 3
  /// more", "No numbers yet", "Not read yet".
  public var numbersText: String {
    guard let numbers else { return "Not read yet" }
    let shown = numbers.kept.map(\.text)
    switch shown.count {
    case 0: return "No numbers yet"
    case 1: return shown[0]
    case 2...4: return shown.dropLast().joined(separator: ", ") + " and " + shown.last!
    default: return shown.prefix(3).joined(separator: ", ") + " and \(shown.count - 3) more"
    }
  }
}

/// Post it as far as the player got: kept with a draft, so "Save for
/// later" on Post it, a post refused by the server ("Fix the post") and a
/// shot kept safe while the app is away all come back with what was
/// written.
public struct DraftPost: Codable, Sendable, Hashable {
  public var title: String
  public var caption: String
  /// Who spotted it, as typed: a name, or a player's `@handle`.
  public var spotters: [String]
  /// The day found, `2025-09-01`, when the player set it.
  public var foundOn: String?
  /// The place picked, or the one the post went with.
  public var place: DraftPlace?
  /// The way posted, a working equation's canonical text; nil to post the
  /// sign unsolved.
  public var way: String?
  /// The player was on Post it: picking the draft up goes back there.
  public var onPost: Bool
  /// The post in the outbox this draft went as, while it's on its way. The
  /// draft goes once that post is up (posted or held); refused, it's what
  /// "Fix the post" opens.
  public var outbox: UUID?

  public init(
    title: String = "", caption: String = "", spotters: [String] = [], foundOn: String? = nil, place: DraftPlace? = nil,
    way: String? = nil, onPost: Bool = false, outbox: UUID? = nil
  ) {
    self.title = title
    self.caption = caption
    self.spotters = spotters
    self.foundOn = foundOn
    self.place = place
    self.way = way
    self.onPost = onPost
    self.outbox = outbox
  }

  /// Nothing written yet.
  public var isEmpty: Bool {
    title.isEmpty && caption.isEmpty && spotters.isEmpty && foundOn == nil && place == nil && !onPost && outbox == nil
  }
}

/// A post's place as a draft keeps it: the shape of the API's `PostPlace`,
/// which this package doesn't know.
public struct DraftPlace: Codable, Sendable, Hashable {
  public var label: String
  public var state: String?
  public var lat: Double?
  public var lng: Double?
  public var approximate: Bool

  public init(label: String, state: String? = nil, lat: Double? = nil, lng: Double? = nil, approximate: Bool) {
    self.label = label
    self.state = state
    self.lat = lat
    self.lng = lng
    self.approximate = approximate
  }
}

/// The drafts on this phone, a folder each: `draft.json`, the photo as it
/// was taken (with its own day and place, for posting) and a small
/// `thumb.jpg` for the list. Kept in Application Support, so they go with
/// the phone's backup.
public struct DraftFolder: Sendable {
  public let folder: URL

  public init(folder: URL) {
    self.folder = folder
  }

  /// `Application Support/Drafts`.
  public static var standard: DraftFolder {
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return DraftFolder(folder: support.appending(path: "Drafts", directoryHint: .isDirectory))
  }

  /// Saves a draft. `photo` is the photo's file, given the first time;
  /// nil keeps the one already saved. A new draft that can't be saved (the
  /// phone is full, most likely) leaves nothing behind.
  public func save(_ draft: Draft, photo: Data?) throws {
    let place = folder(of: draft.id)
    let new = !FileManager.default.fileExists(atPath: place.path(percentEncoded: false))
    do {
      try write(draft, photo: photo, in: place)
    } catch {
      if new { try? FileManager.default.removeItem(at: place) }
      throw error
    }
  }

  private func write(_ draft: Draft, photo: Data?, in place: URL) throws {
    try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
    if let photo {
      try photo.write(to: place.appending(path: "photo"), options: .atomic)
      if let file = PhotoFile(data: photo), let small = file.image(maxPixels: 360),
        let thumb = PhotoFile.jpeg(small, quality: 0.8)
      {
        // The list does without a small picture; the draft matters more.
        try? thumb.write(to: thumbnail(of: draft.id), options: .atomic)
      }
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    try encoder.encode(draft).write(to: place.appending(path: "draft.json"), options: .atomic)
  }

  /// Every draft with its photo, last saved first.
  public func all() -> [Draft] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
    let decoder = JSONDecoder()
    return names.compactMap { name -> Draft? in
      let place = folder.appending(path: name, directoryHint: .isDirectory)
      guard FileManager.default.fileExists(atPath: place.appending(path: "photo").path(percentEncoded: false)),
        let data = try? Data(contentsOf: place.appending(path: "draft.json"))
      else { return nil }
      return try? decoder.decode(Draft.self, from: data)
    }
    .sorted { $0.savedAt > $1.savedAt }
  }

  public func photo(of id: UUID) -> Data? {
    try? Data(contentsOf: folder(of: id).appending(path: "photo"))
  }

  /// One draft as it's kept, or nil when it isn't (or has no photo).
  public func draft(_ id: UUID) -> Draft? {
    let place = folder(of: id)
    guard FileManager.default.fileExists(atPath: place.appending(path: "photo").path(percentEncoded: false)),
      let data = try? Data(contentsOf: place.appending(path: "draft.json"))
    else { return nil }
    return try? JSONDecoder().decode(Draft.self, from: data)
  }

  public func thumbnail(of id: UUID) -> URL {
    folder(of: id).appending(path: "thumb.jpg")
  }

  public func remove(_ id: UUID) {
    try? FileManager.default.removeItem(at: folder(of: id))
  }

  private func folder(of id: UUID) -> URL {
    folder.appending(path: id.uuidString, directoryHint: .isDirectory)
  }
}

/// What `DraftFolder.keepSafe` put in Drafts as the app left the screen, so
/// it can be undone when the player is back with the shot still open.
public enum Safekept: Sendable, Hashable {
  /// A draft made for a shot that had none.
  case made(UUID)
  /// The draft the shot was opened from, as it was before.
  case updated(from: Draft)
}

extension DraftFolder {
  /// Keeps a shot that's open in Capture safe while the app is off the
  /// screen, where the system may end it: a photo taken at 70 mph can't be
  /// taken again. The shot goes to Drafts as it stands (`photo` for a shot
  /// with no draft yet; nil updates the draft it was opened from), so if
  /// the app is ended it's there to pick up. If the player comes back
  /// first, `takeBack` leaves Drafts as they were.
  public func keepSafe(_ draft: Draft, photo: Data?) throws -> Safekept {
    let before = photo == nil ? self.draft(draft.id) : nil
    try save(draft, photo: photo)
    return before.map { .updated(from: $0) } ?? .made(draft.id)
  }

  /// The player is back and the shot is still open: the draft made for it
  /// goes, and one it was opened from is as it was.
  public func takeBack(_ kept: Safekept) {
    switch kept {
    case .made(let id): remove(id)
    case .updated(let before): try? save(before, photo: nil)
    }
  }
}
