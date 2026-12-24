import Foundation
import Posting
import RoadSignMathAPI
import SignCapture
import Testing

@testable import RoadSignMath

@MainActor
struct DraftOutboxTests {
  @Test func sendingANewShotKeepsBothPhotosAcrossRelaunch() async throws {
    let files = try Handoff()
    let flow = files.flow
    flow.take(files.original, from: .sample)
    try await files.waitForPhoto()
    flow.numbers = files.numbers
    flow.form.title = files.post.title
    flow.form.caption = try #require(files.post.caption)
    flow.draft = WayDraft(tiles: flow.numbers.kept, text: try #require(files.post.way))
    flow.path = [.check, .post]
    flow.way = files.post.way

    let id = try files.send()
    #expect(flow.drafts.listed.isEmpty)
    let items = files.queue.load()
    #expect(items.map(\.id) == [id])
    let item = try #require(items.first)
    #expect(item.post == files.post)
    #expect(item.state == .waiting(problem: nil))
    #expect(item.handle == "sam")
    #expect(files.queue.photo(id) == files.upload)

    let shelf = DraftShelf(folder: files.folder)
    shelf.follow(items)
    #expect(shelf.listed.isEmpty)
    let draft = try #require(shelf.draft(for: item))
    #expect(draft.post?.title == files.post.title)
    #expect(draft.post?.caption == files.post.caption)
    #expect(draft.post?.way == files.post.way)
    #expect(draft.post?.onPost == true)
    #expect(draft.numbers == files.numbers)
    #expect(draft.way == flow.draft)
    #expect(shelf.photo(of: draft.id) == files.original)
  }

  @Test func aFailedReplacementKeepsTheRefusalAndTheEditedDraft() async throws {
    let files = try Handoff(refused: true)
    let old = try await files.openRefusal()
    let draftID = try #require(files.flow.draftID)
    files.flow.form.title = "Edited title"

    // Block the index write after the new upload photo has been written.
    // Put the real index back before checking what a relaunch would read.
    let index = files.queue.url.appending(path: "outbox.json")
    let kept = files.queue.url.appending(path: "saved-index")
    try FileManager.default.moveItem(at: index, to: kept)
    try FileManager.default.createDirectory(at: index, withIntermediateDirectories: false)
    try Data([0]).write(to: index.appending(path: "block-replacement"))
    #expect(throws: (any Error).self) { try files.send() }
    try FileManager.default.removeItem(at: index)
    try FileManager.default.moveItem(at: kept, to: index)

    #expect(files.flow.fixing == old.id)
    #expect(files.flow.shot != nil)
    #expect(files.outbox.items == [old])
    #expect(files.queue.load() == [old])
    let photos = try FileManager.default.contentsOfDirectory(atPath: files.queue.url.path).filter { $0.hasSuffix(".jpg") }
    #expect(photos == [files.queue.photoURL(old.id).lastPathComponent])
    #expect(files.queue.photo(old.id) == files.upload)
    #expect(files.flow.drafts.inOutbox == [old.id])
    let shelf = DraftShelf(folder: files.folder)
    shelf.follow(files.queue.load())
    #expect(shelf.listed.isEmpty)
    let draft = try #require(shelf.draft(for: old))
    #expect(draft.id == draftID)
    #expect(draft.post?.title == "Edited title")
    #expect(shelf.photo(of: draft.id) == files.original)
  }

  @Test func savingARefusedPostForLaterRestoresItToDrafts() async throws {
    let files = try Handoff(refused: true)
    let old = try await files.openRefusal()
    let draftID = try #require(files.flow.draftID)
    files.flow.form.caption = "Save this edit"
    #expect(files.flow.saveDraft())

    #expect(files.outbox.items.isEmpty)
    #expect(files.queue.load().isEmpty)
    #expect(files.queue.photo(old.id) == nil)
    let shelf = DraftShelf(folder: files.folder)
    shelf.follow(files.queue.load())
    #expect(shelf.listed.map(\.id) == [draftID])
    let draft = try #require(shelf.listed.first)
    #expect(draft.post?.outbox == nil)
    #expect(draft.post?.caption == "Save this edit")
    #expect(draft.post?.way == files.post.way)
    #expect(shelf.photo(of: draftID) == files.original)
  }

  @Test func aDeletedAccountsPostsAndTheirDraftsLeaveThePhone() throws {
    let files = try Handoff(refused: true)
    let old = try #require(files.outbox.items.first)
    let draft = try #require(files.flow.drafts.draft(for: old))
    let other = try files.outbox.add(files.post, photo: files.upload, picture: nil, handle: "kit")

    let gone = files.outbox.forget(handle: "sam")
    files.flow.drafts.forget(posts: gone)

    #expect(gone == [old.id])
    #expect(files.outbox.items.map(\.id) == [other])
    #expect(files.queue.load().map(\.id) == [other])
    #expect(files.queue.photo(old.id) == nil)
    #expect(files.queue.photo(other) == files.upload)
    let shelf = DraftShelf(folder: files.folder)
    shelf.follow(files.queue.load())
    #expect(shelf.listed.isEmpty)
    #expect(shelf.photo(of: draft.id) == nil)
    #expect(files.outbox.forget(handle: "sam").isEmpty)
  }
}

/// Real files and the app's queue. A signed-out account keeps all posts
/// waiting so the test can inspect exactly what would survive a relaunch.
@MainActor
private final class Handoff {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let folder: DraftFolder
  let queue: OutboxFolder
  let original: Data
  let upload: Data
  let numbers: NumberList
  let post: SignPost
  let flow: CaptureFlow
  let outbox: Outbox

  init(refused: Bool = false) throws {
    folder = DraftFolder(folder: root.appending(path: "Drafts"))
    queue = OutboxFolder(url: root.appending(path: "Outbox"))
    let file = try #require(SampleSign.photo())
    original = file.data
    upload = try #require(PostParts.photo(file))
    var checked = NumberList()
    for value in ["90", "82", "8"] { _ = try checked.add(value) }
    numbers = checked
    let way = "90 − 82 = 8"
    let caption = "From the passenger seat"
    post = SignPost(title: "Exit signs", numbers: PostParts.numbers(checked.kept),
                    place: PostPlace(label: "Bloomington, MN", approximate: true), foundOn: "2026-10-30",
                    way: way, caption: caption)

    if refused {
      var item = OutboxItem(handle: "sam", post: post)
      item.state = .refused("Try a different title.")
      try queue.savePhoto(upload, for: item.id)
      try queue.save([item])
      let draft = Draft(source: .sample, takenAt: nil, numbers: checked, way: WayDraft(tiles: checked.kept, text: way),
                        place: post.place.label,
                        post: DraftPost(title: post.title, caption: caption, way: post.way, onPost: true, outbox: item.id))
      try folder.save(draft, photo: original)
    }

    let defaults = try #require(UserDefaults(suiteName: "DraftOutboxTests"))
    let account = Account(client: APIClient(base: APIClient.local), tokens: MemoryTokenStore(), defaults: defaults)
    outbox = Outbox(account: account, folder: queue)
    flow = CaptureFlow(drafts: DraftShelf(folder: folder))
    flow.outbox = outbox
    flow.drafts.follow(outbox.items)
  }

  deinit { try? FileManager.default.removeItem(at: root) }

  func openRefusal() async throws -> OutboxItem {
    let item = try #require(outbox.items.first)
    try #require(flow.fix(item))
    try await waitForPhoto()
    return item
  }

  func waitForPhoto() async throws {
    let deadline = ContinuousClock.now + .seconds(30)
    while (flow.opening || flow.reading == .reading), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(!flow.opening && flow.reading != .reading && flow.shot != nil)
  }

  func send() throws -> UUID {
    var edited = post
    edited.title = flow.form.title
    edited.caption = flow.form.caption
    return try flow.send(edited, photo: upload, picture: flow.shot?.picture, handle: "sam")
  }
}
