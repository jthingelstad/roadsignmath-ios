import Foundation
import RoadSignMathAPI
import Testing

@testable import RoadSignMath

/// What Post it sends for a name typed but not added, and what "Find
/// another way" says when it's done.
@MainActor
struct WordsTests {
  private func way(by: String?) throws -> Way {
    let who = by.map { #"{"handle":"pat","name":"\#($0)"}"# } ?? "null"
    let json = #"{"id":"w1","text":"7 + 12 = 19","tex":null,"value":"19","numbers":["7","12","19"],"by":\#(who),"also_found_by":[],"created_at":"2026-12-24T12:00:00Z"}"#
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return try decoder.decode(Way.self, from: Data(json.utf8))
  }

  @Test func aTypedSpotterIsAddedOnce() {
    var form = CaptureFlow.PostForm()
    let added = form.addSpotter("  Aunt Ada \n")
    #expect(added)
    #expect(form.spotters == ["Aunt Ada"])
    // Nothing typed, as after + or a second Post it, adds nothing.
    let blanks = [form.addSpotter(""), form.addSpotter("   ")]
    #expect(blanks == [false, false])
    #expect(form.spotters == ["Aunt Ada"])
  }

  @Test func aTypedSpotterIsCutToLengthAndStopsAtTheServersSix() {
    var form = CaptureFlow.PostForm()
    form.addSpotter(String(repeating: "a", count: APIClient.finderNameMax + 5))
    #expect(form.spotters.first?.count == APIClient.finderNameMax)
    for n in 2...APIClient.findersMax { form.addSpotter("Spotter \(n)") }
    #expect(form.spotters.count == APIClient.findersMax - 1)
  }

  @Test func aWayByAPlayerYouBlockedNamesNoOne() throws {
    let hidden = try way(by: nil)
    #expect(AnotherWayView.doneTitle(foundToo: true, way: hidden) == "That works!")
    #expect(AnotherWayView.foundTooWords(hidden, on: "Twin Lakes") == "Someone found this way before you.")
    let seen = try way(by: "Pat")
    #expect(AnotherWayView.doneTitle(foundToo: true, way: seen) == "You found it too.")
    #expect(AnotherWayView.foundTooWords(seen, on: "Twin Lakes") == "Same as Pat’s way on Twin Lakes. Your name is on it now.")
  }

  @Test func waysAreCountedInWords() {
    #expect(AnotherWayView.waysNow(1, on: "Twin Lakes") == "Twin Lakes has one way now.")
    #expect(AnotherWayView.waysNow(2, on: "Twin Lakes") == "Twin Lakes has two ways now.")
    #expect(AnotherWayView.waysNow(3, on: "Twin Lakes") == "Twin Lakes has 3 ways now.")
    #expect(AnotherWayView.doneTitle(foundToo: false, way: nil) == "Another way!")
  }
}
