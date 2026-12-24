# Road Sign Math for iPhone: agent guide

Road Sign Math is a road trip game: find a road sign whose numbers make a true
equation, photograph it, write the math, post it. This repo is the iPhone app.
The website and the server behind it are in
[roadsignmath.xyz](https://github.com/jthingelstad/roadsignmath.xyz).
`README.md` is the overview for people; this file is the working rules.

`CLAUDE.md` is a symlink to this file. Do not fork them.

## Layout

- `RoadSignMathKit/` is a Swift package for everything that isn't a screen.
  - `SignReading`: Vision text recognition (`TextRecognizer`), the number rules
    (`NumberExtractor`: letters dropped, `7B` read as 7, times split in two,
    fractions) and `SignReader`, which reads a photo in passes and merges them.
    It builds for macOS too, so it runs headless on a Mac.
  - `Equation`: the equation checker, a port of the server's
    `src/domain/equation.ts` (tokenizer, parser, checker, `numbersNotOnSign`
    and `tex`). It must agree with the server exactly: the same canonical
    text, the same value text (JavaScript's number printing, ported in
    `JSNumber`), the same error codes and the same LaTeX, byte for byte.
    `SameWay.swift` ports the server's `sameWayKey`: two ways are the same
    when they differ only in the order of what is added or multiplied, in
    brackets where they change nothing, or in which side of the = is which
    (the `same_way` cases in the vectors). Since API 1.15.0 it also takes
    out identities that do nothing before keying (the server's `plain`):
    the literal 2! and 1!, √1, x^1 and −(−x), at any depth; x × 1, x + 0,
    x^0 and √4 stay new ways. "Find another way" shows such a
    way as already on the sign, before the server's 409 says so.
    Exact arithmetic uses a small `BigInt` of its own, since the server's
    uses JavaScript's. Its tests run every case in
    `Tests/EquationTests/Resources/equation-vectors.json`, a byte-for-byte
    copy of the server's `contracts/equation-vectors.json`;
    `scripts/check-vectors.sh` (in CI) fails when they differ. Change the
    server first, copy the file, then make the port pass. A case it can't
    pass is a bug to fix, never one to skip. Text longer than 64
    characters is checked on a thread with a 16 MB stack, since a Debug
    build's recursion overflows 512 KB about 100 brackets deep.
  - `SignReadingEval` and `sign-reading-eval`: the number-reading spike, which
    scores `SignReading` against signs with known numbers. See `docs/SPIKE.md`.
  - `SignCapture`: Capture's logic around `SignReading`. `NumberList`
    is the numbers a player checks (read in reading order: rows top to
    bottom, then left to right; every one ticked to start; fixed, unticked,
    removed or added, up to 30 kept); `values` is what Solve may use.
    `NumberEntry` parses a typed number with the same rules as reading.
    `PhotoFacts` reads a photo's own day, time and place (EXIF and GPS)
    for posting's "place from the photo". `SpotReading` reads the part of
    a photo around a tap again, close up. `SampleSign` draws a made-up
    gantry (EXIT 8, 82nd St, EXIT 7B, 90th St, 1 MILE) with a made-up date
    and place, so the simulator, which has no camera, can run Capture and
    the tests can read a sign without a real photo. Never add real photos
    as fixtures. `WayDraft` is the math written on Solve: tiles (each kept
    number goes in once, so a number shown twice goes in twice) and keys,
    the text the checker reads, the LaTeX to draw with a box where the next
    piece goes, and a status from the checker's own answer. Since
    2026-11-12 a new way uses every number (Jamie: "require every number
    in new ways, keep the first-era ways"): true math that leaves a tile
    out is `.leftOut`, not `.works`, and `EquationChecker.numbersLeftOut`
    matches the server's (vectors in `numbers_left_out`).
    `WayDraft.tiles(onSign:)` makes the tiles from a posted sign's numbers,
    for "Find another way". `Draft` and `DraftFolder` (`Drafts.swift`)
    are Drafts: a sign saved for later, its photo as taken, its numbers
    as checked (nil when saved before they were read, so opening it
    reads again), the math so far (`WayDraft` is `Codable`) and its
    place, the town the photo's own GPS was taken in (nil for the
    camera's shots, which have none), a folder
    each in Application Support (`Drafts/`, which the phone's backup
    keeps, unlike the outbox) with a small `thumb.jpg` for the list.
    `DraftFolder.keepSafe` and `takeBack` (with `Safekept`) are the
    safekeeping of an open shot while the app is off the screen: see
    Drafts below.
  - `MathArt`: draws a way's LaTeX (the `tex` the server and `Equation`
    write) as an image with SwiftMath in Latin Modern, the look of a math
    book, and caches each picture by text, size and color so feeds scroll
    smoothly. `fittingSize` shrinks a long equation to its width instead of
    clipping it.
  - `RoadSignMathAPI`: the client for the server's `/api/v1` and its
    models: the reads (latest, sign, map pins) and the account
    (`auth/start`, `auth/verify` with a code or the email's link,
    `auth/signout`, `GET`/`PATCH`/`DELETE /me`, `PUT`/`DELETE /me/avatar`
    (API 1.7.0: `setAvatar` sends the photo's bytes and answers with `Me`;
    a 422 `refused` carries the moderator's reason, for the player;
    `avatarUrl` and `avatarThumbUrl` on `Player` and `Me`), the token as a Bearer
    header, which `player(_:token:)` also sends so your own page carries
    your held and hidden signs), and posting (`Posting.swift`:
    `uploadPhoto` sends `POST /photos` the photo's bytes, `postSign` sends
    `POST /signs` a `SignPost` with its `Idempotency-Key`, `addWay` sends
    `POST /signs/{id}/ways` a way's text (201 is the sign with its ways and
    `unlocked`; 409 `conflict` is a way someone already found), `solveSign`
    (API 1.13.0) sends `POST /signs/{id}/solve` a way's text and answers
    with `Solved`: the sign, its ways, `unlocked`, `result` (`newWay`, or
    `alsoFound`: the same math as another player's way, which credits you
    on theirs and earns nothing; a result it doesn't know reads as
    `other`) and the `way` made or found too; a way's `alsoFoundBy` (nil
    from an older server) is who found it too, `Way.alsoFound` the
    "Also found by Pat" line; and
    `similarSigns` reads `GET /signs/similar`), `popularSigns` reads
    `GET /signs/popular` (API 1.8.0) for Home's Popular tab, `complexSigns`
    reads `GET /signs/complex` (API 1.9.0) for Complexity, hearts (`heart(_:_:token:)`
    sends `PUT` or `DELETE /signs/{id}/heart` and answers with `HeartState`;
    `hearts` and `hearted` on `Sign`; the sign reads take an optional
    token, so a signed-in read says which signs you hearted and is never
    cached for anyone else), keeping it pleasant (`Safety.swift`: `report`
    sends `POST /signs/{id}/report` a reason of at most 300 characters and
    answers with `ReportOutcome`, hidden or kept with the moderator's note;
    `block` and `unblock` send `POST` and `DELETE /players/{handle}/block`;
    `blocks` reads `GET /me/blocks`; `deleteSign` sends `DELETE
    /signs/{id}`, a 503 meaning the sign is still there; API 1.12.0:
    `reportDuplicate` sends `POST /signs/{id}/duplicate` the sign it is the
    same as and an optional note, answering with `DuplicateReceived`; API
    1.15.0: `reportPlayer` sends `POST /players/{handle}/report` a reason,
    answered `{"received":true}`, sharing the 20-a-day report limit, and
    `leaveSign` sends `DELETE /signs/{id}/finders/me`, 204, a 409
    `conflict` meaning another finder is leaving at the same moment),
    your website and home (`Profile.swift`, API 1.15.0:
    `updateMe(token:website:)` and `updateMe(token:home:)` send `PATCH /me`
    at most 200 and 60, empty taking it off; `ProfileWebsite` opens only an
    http or https address and labels it by its host without `www.`),
    feedback and
    the bio (`Feedback.swift`, API 1.10.0: `sendFeedback` sends `POST
    /feedback` a message of at most 2000 characters, `reply_ok` and an
    app line of at most 120, answered 202, ten a day; `updateMe(token:bio:)`
    sends `PATCH /me` a bio of at most 160, empty taking it away), what's
    new on your signs (`Activity.swift`, API 1.10.0: `myActivity` reads
    `GET /me/activity`, the ways other players found (and, since 1.13.0,
    found too: `also_found`) and the hearts they gave on your signs in the
    last 30 days; `ActivityRow.rows` makes each way, and each way found
    too, a row and gathers a sign's hearts into one, new ones apart from
    the ones seen, "Pat and 2 others"; `ActivityRow.when` says "2h",
    "Yesterday", "Oct 27"; a kind it doesn't know is left out), screen views (`ScreenViews.swift`, straight to
    Tinylytics since 2026-12-02, Jamie: "natively report App Analytics
    instead of routing through the server": `ViewPath` makes and checks a
    screen's path, the same paths the server's `/app/views` forwarded, so
    the series carries on (templating `/signs/<slug>` is a dashboard rule
    Jamie hasn't decided, so the app sends the path as it is);
    `ViewCounter` adds them up in memory, a count per path, and sends them
    every three minutes and when the app goes to the background, at most
    100 paths a request, letting a failed send go and keeping nothing on
    the phone; `AppAnalyticsCollector` posts an `AppAnalyticsReport` to the
    App Analytics site's keyless collector (`POST
    https://tinylytics.app/collector/app/<uid>`, the app's public uid,
    10 s timeout, no cookies): `platform`, `app_version` (the marketing
    version), `client_key` and `screen` events, never an action;
    `AppPlatform.of` decides the platform once, from the device's own
    words, with Throwing Wood's spellings: `iOS`, `iPadOS` (an iPad
    running this iPhone app in compatibility mode, where the idiom still
    says phone; checked on an iPad simulator), `macOS`
    (`isiOSAppOnMac`) and `visionOS`; `DailyKey` is the client key, a
    random UUID made the first time it's asked for on a UTC day and
    replaced after UTC midnight, kept in UserDefaults with its day so a
    relaunch is the same phone, and never made from a player, token,
    email or device id. The app no longer calls `POST /app/views`, which
    the server keeps for builds before this one: a view is counted by one
    route, never both), and badges (API 1.6.0,
    `Badges.swift`: `badges()` reads the `GET /badges` catalog, secret
    ones only an id and shelf; `badges` on `Player` and `Me`; `unlocked`
    on a post's answer; `Badges.shelves` puts the catalog and the earned
    ones on the shelves, `Badges.newest` orders the few on You,
    `Badges.years` and `Badges.others` split off the year badges (API
    1.11.0, ids `year-YYYY` on the `years` shelf, oldest first), and
    `SeenBadges` is which ones this phone has shown, per step).
    A word a newer server adds to a closed list never fails a read:
    `Visibility` and `Finder.Role` read one they don't know as `other`,
    as `BadgeShelf` does, so one sign with a new word doesn't empty a
    feed. The app treats a sign as on the map for everyone only when its
    visibility is `shown`, so `other` reads as held, never as public.
    `SignInLink` reads the email's link, `Handle.preview` ports
    the server's handle slug so the name step can show the address a name
    makes, and `TokenStore` keeps the token: `KeychainTokenStore` (this
    device only, after first unlock, one item per server address) and
    `MemoryTokenStore` for tests. Its tests decode fixtures shaped like
    the server's contract and check each request against a stub
    `URLProtocol`, never a server. The Keychain test needs an app's
    entitlements, so a plain `swift test` on a Mac skips it.
  - `Posting`: what posting needs off the screen. `OutboxItem` is one
    post on its way (its own `Idempotency-Key`, its upload, its state:
    waiting with a reason, needs sign-in, posted, held with the
    moderator's note, or refused in the server's words), and
    `Delivery.attempt` takes it one step: upload the photo (again if the
    upload is 20 hours old or the server lost it), then post with the
    same key, so a retry is one sign. No connection waits ("Waiting for a
    connection. It'll post on its own."), a busy server backs off (5 s to
    30 min), a rate limit waits an hour, a 401 waits for sign-in, any
    other 4xx is a refusal. A post that left the phone with no answer back
    (a timeout, a dropped connection, a gateway error, or the app closed
    while it was out: the item is saved as unsure just before it goes) may
    have made the sign, so the next try first looks on the poster's own page for a sign
    whose photo is its upload (a sign keeps its upload's id): found, the
    post is done; not there, it goes again with the same key. However long
    the phone waited, a post is never made twice and the player never has
    to look. `OutboxFolder` keeps the queue and its photos
    in Application Support (`Outbox/`, not backed up), so a post survives
    a relaunch. `load` reads `outbox.json` post by post: one this build
    can't read (written by a newer build, or damaged) is set aside as it
    was written in `unreadable.json` beside the list, its photo left in
    place, while the rest still go, and every load tries those again, so
    a build that can read one sends it. A file that isn't a list at all
    is moved aside whole (`outbox-damaged-<unix time>.json`), never
    overwritten. Nothing is dropped, and the player isn't told yet.
    `Tests/PostingTests/Resources/outbox-build-39.json` pins the shape
    builds through 39 wrote, a post in every state: a change to
    `OutboxItem` must still read it. `hasPostDue(for:within:)` says
    whether a post is about to go. `BackgroundTime` runs work in the time
    the system gives an app leaving the screen (the asking and the
    handing back are passed in, so it's tested without UIKit): the time
    is handed back exactly once, when the work finishes or when it runs
    out, which cancels the work. `PostParts` makes the upload (JPEG,
    upright, no metadata, under 4 MB), the numbers (with their text, why and box), the finders
    (none when you found it alone, so the server names you; with others,
    you took the photo and they spotted it, an `@handle` that matches a
    player linking to them), the state from a place, and the title
    suggestion ("Ames Math"). A posted item keeps the badges its post
    unlocked (`PostedSign.unlocked`), so Posted! or Home's note can show
    them later; one found on the poster's page after a lost answer has
    none. Its tests drive the outbox with a fake sender, never a server.
- `RoadSignMath.xcodeproj` and `RoadSignMath/`: the app. SwiftUI, one
  target, the project's folders synchronized, so a new Swift file needs no
  project edit. `Store.swift` holds what the screens share (signed in, its
  reads and a player's page carry your token so they say which signs you
  hearted; Home's four tabs are Latest, Near you, Popular (the most
  hearted first as the server orders them; Jamie, 2026-10-31: "all-time
  hearts, newest breaks ties, unhearted signs last, app first") and
  Complexity (the most complex math first, scored by the server's
  `src/domain/complexity.ts`; the score orders the list and is never
  shown), in a row that slides sideways on a narrow phone, each read
  when first chosen; a 401 there reads again without it and lets `Account` check,
  and an answer read as someone since signed out is read again;
  `Store.heart` shows a heart at once and puts it back if the server
  says no; `heartsGiven` keeps the newest word on each sign hearted on
  this phone (a read begun after the heart's answer updates it) and
  `current(_:)` lays it, and ways added, over every copy of the sign, so
  Home, a kept sign page and a player's timeline agree). Latest's first
  page is kept on the phone too (`KeptFeed` in `RoadSignMathAPI`: one file
  in Caches per server, with when it was read and whose read it was, so
  only the same player gets their hearts back): Home opens with those
  signs while the server is read, and when a read fails over signs it
  can show, `NoSignalBar` says "No signal" (or "Can't reach the signs")
  with the time they were read, and goes once a read works, which Store
  tries as soon as the network comes back. `URLCache` is sized for the
  feed's photos, which never change, so kept signs show their pictures.
  `Views/` holds
  Home (the feed, and for a new player the How to play card: shown until
  it's closed or its camera opened, or they've posted a sign; then it
  lives in Settings' Help), the sign page, the Map (MapKit through
  `UIViewRepresentable`, since SwiftUI's `Map` can't cluster pins; its
  search reads the pins' own place, finders and numbers, from API 1.4.0,
  and its Mine chip, shown once you're signed in with a sign, keeps the
  pins whose finders carry your handle), and the tab bar with the raised
  Capture button. `Account.swift` is who's signed
  in and the sign-in in progress (an email waiting for its code survives a
  relaunch; after "Send the email again" a code from any of them works; a
  401 on any signed-in call signs out with a word why; deleting and
  reinstalling the app signs out, since the Keychain outlives the app).
  `Views/SignInView.swift` is the sign-in screen (email, code, name,
  welcome), shown on first launch with "Look around first", with Privacy
  and About links to the website under the email step (its note under
  the button says players also get the occasional newsletter: the server
  adds every player to Buttondown at first sign-in, Jamie, 2026-11-07, and
  a line under it, "By signing in you agree to the house rules.", links
  roadsignmath.xyz/rules, Jamie, 2026-11-10; Settings' About links the
  rules too), and
  `Views/MeView.swift` is You: your profile (signs, states, the year of
  your first sign), your signs as Home's timeline (the same cards, newest
  posted first) or a grid of photos (a tap opens the sign; held or hidden
  ones only you see say why instead), a warm empty state that opens Capture, and the settings
  sheet (profile photo, name, bio, website, home, email, Blocked players with a count,
  App icon, Help, Follow, About, sign out, delete my account, and the build at the
  bottom). Follow is `FollowAccount` (`Views/Help.swift`): the Mastodon
  (@roadsignmath@mastodon.social) and Bluesky (@roadsignmath.xyz)
  accounts new signs are syndicated to, the same two the website names.
  Every text limit counts as the server does, in UTF-16 units
  (`String.serverLength` and `clipped(to:)` in `TextLength.swift`, which
  never cut through a character), so an emoji counts two.
  The bio (`BioView`) is one line of at most 160 characters, Return
  being Done. Website and home (`ProfileLine`, `ProfileLineView`) are one
  line each, saved the way the bio is: 422 `refused` shows the moderator's
  words, 503 says nothing was saved, and a 400 (a bad address) shows the
  server's reason. Both show under the bio on You and on players' pages
  (`ProfileHeader`): home as plain text, the website by its host, opening
  in the browser. `Views/Help.swift` holds the rest: `HowToPlaySteps` (Spot
  it, Snap it, Solve it and the EXIT 2, COUNTY 5, 1 MILE example, √(5 − 1)
  = 2, the copy from the 1.0 canvas, shared with `HowToPlayCard`, Home's
  first-run card),
  `FeedbackView` (Send feedback: emailed to Jamie, the address being the
  server's `FEEDBACK_TO`, with the player's name and page and
  `Account.feedbackApp`, the build line, the iOS version and the phone's
  model; "Jamie can write back to <email>" is on to start and sends
  `reply_ok`, the only way the email goes along, as the Reply-To),
  `LicensesView` (Overpass, Latin Modern Math, SwiftMath with iosMath,
  and CC BY 4.0 for what players post, each license's whole text read
  from the bundle) and `SitePage`, the website pages the app links to,
  always the live site. `RoadSignMath/Licenses/` holds the license texts
  copied from SwiftMath's checkout (its MIT, iosMath's MIT and the GUST
  Font License); a new dependency's license goes there and on
  `LicensesView`. The profile photo (`Views/ProfilePhoto.swift`): "Choose a
  photo" (PhotosPicker), "Take a photo" (UIKit's camera picker, front
  first; hidden where there's no camera) and "Remove photo", from
  settings or a tap on your own avatar on You (the camera badge), then
  `PhotoCropView`, a square you drag and pinch seen through the circle
  it shows in, sent as a 1024-pixel JPEG by `Account.setPhoto` with a
  plain call ("Try again" on a failure, the server's words when the
  moderator refuses). `Store.showPhoto(of:)` puts it on your cards at
  once, since `/players` may be cached. `Avatar` (`Views/Bits.swift`)
  draws a player's photo over their letter once it's read (through
  `Photos.shared`, at the size shown), wherever the app draws one: the
  Home header, cards, the sign page, Post it's finders, You and player
  pages; `Store.photo(for:)` finds a finder's by handle in `/players`.
  Under the profile is "On your signs" (`Views/OnYourSigns.swift`;
  Jamie, 2026-10-31: "Yes! This is great!"): what's new on your signs,
  read by `Account.refresh` (each time the app opens, and after a block),
  the newest five rows with "Show all", a way's math on its plate, hearts
  gathered by sign, and the ones since you last looked marked new (a
  tint, a dot and the New pill) for that visit; a tap opens the sign. It
  isn't shown with nothing in the last 30 days. How far you've looked is
  kept on the phone (`Account.activitySeen`, UserDefaults per server and
  handle); the first read on a phone arrives seen, as badges do. No push
  and no running count: while something's new, Home's You avatar
  carries the dot new badges use, and it goes once You has shown it.
  Above it is the Years row (`YearsSection` and `YearRow` in
  `Views/BadgeArt.swift`), shown only when there is one: an orange plate
  per year the player found a sign, oldest first, a tap opening the
  badge's sheet (Jamie, 2026-11-07: "a special category of badge that
  would show on a person's profile"). Players' pages show it the same way.
  Under that is the Badges row (shown with none earned too, so "See all" says how to earn the first): the newest six earned,
  a red dot on any not seen on this phone, and "See all", the shelves
  (`Views/BadgesView.swift`: the shelves, Years last, earned in color with the step,
  the day and the sign, a tap opens that sign; not earned faded with how,
  a stepped one showing its first step; secret ones a blank plate
  until earned; each badge's own `BadgeSheet`). `Views/BadgeArt.swift`
  draws every badge natively as the website's `src/web/badges.tsx` does
  (same 64-point grid and colors; Tag Team, `tag-team`, is the merge sign
  by id, where app 1.0 draws its `1+1` mark on the plate), and `BadgeRow` is the earned-only row.
  Seen badges live on the phone (UserDefaults, per server and handle):
  the first time a player's badges are read, the ones already earned
  arrive seen, so there's no fanfare on day one; the You avatar on Home
  carries the dot too. Opening the shelves or a Posted! card sees them,
  and so does opening You: any badges not seen on this phone (earned
  on the website, or while the app was away) flip in on a
  `NewBadgesCard` under the profile with a heavy tap, then count as seen.
  Other players: tap a sign's finder for their page
  (`Views/PlayerView.swift`), pushed in whichever tab you're in: You's
  shape (`Views/Profile.swift` holds the header and the Signs or Photos
  view both share), their bio, earned badges only (never a count or the
  ones not earned), and their page on the website. Its ⋯ menu has Share
  and, on anyone else's page, Report this player (`PlayerReportSheet` in
  `Views/Safety.swift`: one reason, inappropriate, an optional note, then
  "Block <name> too"); signed out it asks you to sign in. Each tab's stack hands
  its screens an `Opener` (environment) that pushes a sign or a player;
  Home and the Map put a player on their stack of sign ids as `@handle`,
  and a `roadsignmath.xyz/players/<handle>` link (`-RSMOpen
  /players/jamie`) opens one. An id link (`/signs/<id>`, `/players/<id>`,
  given out on 2026-11-12 and redirected by the site since) opens the
  same; `PageKey` makes an id typed in another case uppercase for the API. You reads `GET /me` and your own
  `GET /players/{handle}` with your token, which carries your held and
  hidden signs; their photos are `/api/v1/me/photos/…`, which `Photos`
  reads with your token (every other photo is read without one). `Preferences.swift` holds `BuildInfo`, the stamped
  version, build and commit. Capture always shows "Passenger mode": a
  reminder, never a lock, with no setting to hide it (Jamie, 2026-10-30:
  "passenger mode leave on").
  Capture is `CaptureFlow.swift` (the shot, its reading and the checked
  list, shared by the screens after the camera), `Camera.swift`
  (AVFoundation on its own queue; the preview turns with the phone through
  the rotation coordinator) and `Views/CaptureView.swift` (camera and the
  shot with its numbers boxed), `CheckView.swift` (Check the numbers),
  `NumberSheet.swift` (fix or add a number), `SolveView.swift` (Solve: the
  math on a sign of its own, the numbers as tiles that check off, an
  operator keypad with no digits, and a live "It works"; the board,
  reading, tiles and keypad are `WayEditor.swift`, which "Find another
  way" shares; `WayDraft` in `SignCapture` is the math being written and
  asks `Equation` whether it's true), then posting: `PostView.swift` (Post it: name it; "Say something", an optional
  caption of up to 500 characters in one paragraph (`APIClient.captionMax`,
  the server's cap; Return ends typing) that shows under the title for
  everyone (a Home card shows its first four lines); the place from
  the photo's own GPS reverse-geocoded to a town, or, when the photo has
  none, "Where was it?", a town search; the day found; who found it and
  who spotted it (a name typed without tapping + is added when Post it is
  tapped; Jamie, 2026-12-24); your name if you've none yet; and "Posted already?",
  the signs nearby with the same numbers, each with "Find another way",
  which starts from the player's own math when its numbers are all on
  that sign), `PostedView.swift` (the post
  on its way, then "Posted!" with its numbers bursting out and any new
  badge flipping in with a heavy tap, "New badge: Square Root", and three
  buttons, "See your sign", "Share it" (its link) and "Snap another sign";
  or why it waits, is held or was refused; `NewBadgesCard` is that card, which
  "Find another way" shares), `Places.swift` (MapKit's reverse
  geocode and town search; never the phone's own location),
  `Outbox.swift` (the queue on the phone: it sends one post at a time,
  sleeps until the next is due, tries again at once when the network
  comes back or the app opens, and bumps `postedCount` so Home and the
  Map read again; when the app leaves the screen with a post going or due
  within ten seconds (`busy`), `RoadSignMathApp` asks the system for
  background time and holds it until the outbox settles (`settle`) or the
  time runs out, about half a minute; a post cut off there is picked up
  when the app is next opened, since nothing sends while the app is
  suspended: a background `URLSession` would, and isn't built) and
  `Views/OutboxNotes.swift` (Home's word about a post waiting, posted while you were away, held or refused;
  its buttons come from `OutboxItem.choices` in `Posting/OutboxDrafts.swift`). Each post keeps a draft
  linked to it (`Draft.post`, with the title, caption, spotters, place and way), hidden from Drafts while
  the post is in the outbox and removed once it is up; a refused post offers "Fix the post", which
  reopens Post it with all of that and the server's words, and Delete asks first. A draft whose post
  isn't in the outbox is listed in Drafts again. Post it's form lives in `CaptureFlow.form`, so a
  universal link (`AppLink` in the Kit, with `PlayerPath`) can open a sign over Capture, the first-run
  cover or a sheet and Capture comes back as it was. With no signal, Post it says the shot is safe and
  offers "Save for later"; a town picked for a photo whose town couldn't be looked up keeps the photo's
  own spot. A failed outbox save or Keychain write is said on Home and in sign-in.
  Drafts, for playing later (Jamie, 2026-10-31: "I take photos of any
  sign that looks hopeful and then I try to solve it later"): "Save for
  later" on the camera's review (the right-hand slot) and in Check's and
  Solve's toolbars (`.savesForLater()`) keeps the shot, its numbers and
  the math so far, and the camera is ready for the next sign. The
  camera's top right shows the Drafts button with a count while any are
  kept; `Views/DraftsView.swift` lists them newest first, a tap picks one
  up on the screen it reached (`CaptureFlow.resume`: Check, or Solve once
  math is begun) and a swipe deletes it. `RoadSignMath/DraftShelf.swift`
  is the list the screens watch; saving again updates the same draft, and
  posting it (into the outbox) removes it. They never leave the phone.
  A shot that's open and not saved is kept safe when the app goes to the
  background, where the system may end it: `RootView` calls
  `CaptureFlow.keepSafe`, which writes the shot to Drafts as it stands
  (photo, numbers so far, math, place; a shot opened from a draft has
  that draft's progress updated), and `takeBack` when the app is active
  again, which leaves Drafts exactly as they were, so a player who comes
  straight back sees no draft appear, stays on the screen they were on,
  and "Save for later" or a post cleans up as before (both take it back
  first). If the app was ended meanwhile, the shot is in Drafts at the
  next launch. Not kept: a photo still being opened from the library,
  and a shot already in the outbox.
  Each row is known by where the sign was (`Draft.heading`: the town
  from the photo's GPS, else "From your photos", "From the camera" or
  "The sample sign") and says when and how far (`Draft.details`: "Taken
  Sunday" or "Saved today", a library photo's own day being the day
  taken, then the numbers so far, or "no place in the photo"), with
  Solved, Math begun or Numbers checked beside. The town is looked up
  once, as it's saved; the list looks up any draft from your photos
  saved before that (`DraftShelf.findPlaces`), and tries again next
  time if the lookup fails.
  "Snap a road sign" (`SnapIntent.swift`) is an App Intent with its App
  Shortcut, for Siri, Shortcuts, Spotlight and the Action button: it opens
  the app on the camera and nothing more (the passenger still takes the
  photo). `Snap.shared.ask()` asks `RootView`, which closes a sheet in the
  way first (You, a report, "Find another way", a player's badge: each
  carries `.closesForSnap()`; the sign page's Block and Delete questions
  close too), waits for a sign-in under way, and leaves Capture where it
  is when it's already open. Capture opens only once nothing is presented
  (up to a second and a half): under a share sheet or an alert it couldn't
  show, and the Capture button would stick. A Control Center control
  comes later.
  `Views/AnotherWayView.swift` is "Find another way": from a Home card or
  the sign page (the `findWay` environment, set by `.findsAnotherWay()` on
  each tab's stack), a sheet with the sign, its ways so far and Solve's
  editor on the sign's numbers. It sends through `Account.solve` (API
  1.13.0): a new way goes on, updates the sign everywhere
  (`Store.wayAdded`) and shows "Another way!" with any badge it earned;
  another player's way written just so is "It works, and someone found it
  first", sent with "I found it too", and shows "You found it too." with
  no badge, or "That works! Someone found this way before you." when the
  server names no one (`by` null: a player you blocked; Jamie, 2026-12-24)
  (the editor's `mine`: a way with your name on it, yours or
  found too, can't be sent again). The same way in another order still
  reads as taken. Each way there and on the sign page carries "Also found
  by …"; On your signs says "Pat found it too on Twin Lakes". `Views/HeartButton.swift` is a sign's heart and count, on
  Home's cards and beside the finder on the sign page: a tap gives your
  heart with a burst of little hearts (`HeartBurst`, skipped with Reduce
  Motion) and a firm haptic, as the website's kudos button does; another
  takes it back with a light one; signed out it asks "Sign in to heart
  it"; a failure says so in the notice toast. The count is the website's
  and the app's hearts together, hidden when there are none.
  The sign page's ⋯ menu (`SignView.menu`) has Share, Report a duplicate
  on any shown sign, yours too, then for someone
  else's shown sign Report this sign and Block <poster>, and for your own
  (`posted_by` is your handle) Delete this sign. On a sign that credits
  you (your handle in `finders`) and that you did not post: Remove me from
  this sign, confirmed first, saying whether the other finders stay or the
  poster is named instead; a 409 offers Try again. Once off, the sign
  as the server now has it replaces it in every list, you leave its map pin
  (Mine), and You and players' pages read again (`Store.leftSign`). Reporting has one reason,
  inappropriate (Jamie, 2026-10-31: "we don't need that much yuck… just
  report it as inappropriate"): `Views/Safety.swift`'s `ReportSheet`
  takes an optional note, sends "Inappropriate" or "Inappropriate: <note>",
  and shows the moderator's answer and note, with "Block <poster> too".
  Report a duplicate (Jamie, 2026-11-07: "A duplicate sign should be
  submitted as a 'report a duplicate', similar to the other report
  function… we can figure out later what we do with that"):
  `DuplicateSheet` lists up to 12 signs within 25 miles, nearest first,
  with an optional note; the report is only kept, neither sign changes and
  the moderator never sees it. A sign with no pin has nothing to pick.
  Blocking confirms first and says they aren't told; a blocked player's
  signs leave Home and the map at once (`Store.blocked`), and every list and
  the map read again. The map reads with your token when signed in (API
  `GET /map` leaves out blocked players' signs for that reader and is
  never cached for anyone else). A player's page kept from before leaves
  out signs posted by a player blocked since (`Store.blockedHandles`) and
  reads again on any block or unblock (`Store.blockChanges`).
  Deleting confirms with what goes, counting the ways other players found
  (Jamie, 2026-10-31: yes, deleting takes them too, and the confirm says
  so). A deleted sign, or one a report took down, leaves every list, the
  map and the timelines at once (`Store.signGone`, `Store.gone`), and the
  page closes. A held or hidden sign has no page, so You's "Only you can
  see this one" alert has Delete this sign. Signed out, Report, Report a
  duplicate and Block
  ask you to sign in first. Settings has Blocked players
  (`BlockedPlayersView`), each with Unblock.
  Screen views: `countsView(_:)` (`Views/ScreenViews.swift`) counts a
  screen in the app's analytics each time it comes into view, as a page
  load would: a sign page (`/signs/<slug>`), a player's (`/players/<handle>`),
  You (`/you`) and Capture (`/capture`); `RootView` counts Home (`/`) and
  the Map (`/map`) when chosen or come back to. Home and the Map stay
  mounted side by side, so `tabShown` (environment) tells a page kept on
  a hidden tab when its tab is back, and it counts again. `Store.views`
  sends them through `AppAnalytics.sender()` (`AppAnalytics.swift`), with
  nothing about who looked, and the app sends what's counted as it goes
  to the background (`BackgroundTime` in `Posting`: if the system's few
  seconds run out first, the send is cancelled and those counts are lost,
  which is fine). Nothing is sent from a Debug build, a simulator or a
  test run (`AppAnalytics.sends`); a Debug build prints the platform and
  version a release build there would send. Counts are never per person.
  `Views/SignInToPost.swift` is the "Sign in to post" alert
  and sign-in sheet that Check, Solve and "Find another way" share
  (`signInFirst` asks the same in its own words, for hearts). The app stands upright except Capture, which
  turns: Info.plist allows both landscapes and `Orientation.swift` narrows
  the rest of the app to portrait. Capture never asks for the phone's
  location; a library photo brings its own day and place.
  `Theme.swift` is the boards' colors and type: Overpass (bundled, SIL
  OFL, its license beside it in `Fonts/`) for words, Latin Modern for
  math.
- `RoadSignMath/PrivacyInfo.xcprivacy` is the privacy manifest: no
  tracking; what the app sends that the server keeps (the email, for
  sign-in and for the newsletter, Developer Advertising; the name and
  handle, photos, a photo's own place, what players post, feedback, all
  linked to the player, and, not linked, for Analytics, screen views and
  the country Tinylytics may count them by, which Apple's definitions
  make coarse location); and UserDefaults (reason CA92.1, the app's own
  settings and the day's analytics key). Near you's location answers
  that one request and is kept nowhere (the server logs no paths or
  queries), so it isn't listed. A new API on Apple's required-reason list,
  or a new kind of data kept, goes in it and in App Store Connect's
  answers (`docs/DISTRIBUTION.md`).
- The identity: `design/brand/v1` is the approved brand package (Highway,
  the primary logo and default icon, and four alternates: Sunshine,
  Division, Factorial and Four Ways), as designed; read its
  `START-HERE.txt`. Don't redraw or recolor it. `scripts/app-icons.swift`
  (`swift scripts/app-icons.swift design/brand/v1
  RoadSignMath/Assets.xcassets`) makes everything the app uses from it:
  each icon's app icon set (`AppIcon` is Highway; the others are
  `AppIcon-<Name>`, listed in the target's
  `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`), with Any (the
  package's square 1024, byte for byte), Dark (its foreground layer on a
  transparent ground, deep green turned sign yellow) and Tinted (grayscale)
  looks, which Apple asks of every alternate too; an `Icon<Name>` vector
  picture of each for the picker; and `Logo` (Highway), the brand in
  Home's bar, whichever icon the Home Screen shows. It never reads the
  rounded previews. Change the package, then run the script; don't edit
  the generated sets by hand. `HomeScreenIcon.swift` is the five, read
  from and set through `UIApplication` (the system keeps the choice), and
  `Views/AppIconView.swift` is Settings > App icon: the five with the
  current one ticked, the system's own alert on a change, and a line
  when it fails, the tick staying where the icon really is.
- `Config/`: `Info.plist` (it also claims the `roadsignmath://` scheme,
  so `roadsignmath://signin?l=<login>&t=<token>` finishes a sign-in where
  a universal link can't), the entitlements (Associated Domains for
  `roadsignmath.xyz`: the server's AASA covers `/signin`, `/signs/*` and `/players/*`),
  and `Signing.xcconfig`, which includes the ignored
  `Signing.local.xcconfig` holding the team (`DEVELOPMENT_TEAM = ...`).
  Signing is Automatic. Never commit the local file or a team id.
- `scripts/testflight.sh` archives main and uploads it to TestFlight
  (`Config/ExportOptions-TestFlight.plist`, internal only unless
  `--external`); `docs/DISTRIBUTION.md` is the road from there to the App
  Store and `docs/PHONE-TEST.md` the pass each build gets on a phone.
  `scripts/asc.swift METHOD PATH [body.json]` makes one App Store Connect
  API call with the same key (never printed), for the steps an upload
  doesn't take: adding a build to the Beta group, What to Test, and
  submitting it for Beta App Review.
- `scripts/version.sh`: the version a build carries, the one in `VERSION`
  (1.2 now, Jamie's go on 2026-12-02: "set roadsignmath-ios VERSION to
  1.2", after Apple closed the approved 1.1's train; 1.0 went to the App
  Store on Jamie's go on 2026-11-10, then 1.1), set by hand
  when Jamie names a release (Jamie, 2026-10-31: "we will determine this
  in our own way.. Lets call this version 0.9.0"; the date arithmetic was
  only ever Changelog's). `scripts/version.sh test` checks its form,
  MAJOR.MINOR or MAJOR.MINOR.PATCH: 1.0 is written as App Store Connect
  names the version, so the build matches it exactly. A build phase stamps it, the commit count (the build
  number) and the commit into the built Info.plist. Apple takes each build
  number once per version, and the commit count only goes up.

## Rules

- This repo is public. Never commit secrets, tokens, signing files, team ids,
  Apple account details, email addresses, local paths, or photos with faces
  that aren't blurred. A plate in a photo is fine (Jamie, 2026-10-31: "I'm
  fine with the plate being visible. Not an issue."). Signing lives in the
  ignored `Config/Signing.local.xcconfig`. Tools take every path as an
  argument.
- Apple's frameworks plus SwiftMath (mgriebling/SwiftMath, pinned to an
  exact version), which draws the math. Any other package is Jamie's call.
- iOS 26 and later, iPhone only, Swift 6 strict concurrency.
- No task groups (`withTaskGroup` and its kin). An optimized build has ended
  one before its children finished and crashed a sibling app on launch, while
  Debug, and every test, ran fine. Run work side by side as one `Task` each,
  awaited in turn.
- Keep the package's tests passing in Debug and optimized:

  ```sh
  swift test --package-path RoadSignMathKit
  swift test -c release -Xswiftc -enable-testing --package-path RoadSignMathKit
  ```

  CI (`.github/workflows/test.yml`) runs both on every PR, after
  `scripts/check-vectors.sh`. Actions are pinned by commit SHA. With the
  server's repo checked out beside this one,
  `ROADSIGNMATH_SERVER=<its folder> swift test --package-path RoadSignMathKit`
  also compares the vectors with that checkout.
- Build the app for the simulator before pushing. CI also runs the hosted
  tests in `RoadSignMathTests/` on an iPhone simulator. These exercise the app
  and package together using temporary files.

  ```sh
  xcodebuild -project RoadSignMath.xcodeproj -scheme RoadSignMath \
    -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath build/dd CODE_SIGNING_ALLOWED=NO build
  ```

  A Debug build in the simulator reads the local server (`npm run dev` in
  the server's checkout, after its seed) at `http://localhost:8787/api/v1`,
  and on a phone the live one; set the
  scheme's `RSM_API` environment variable to read another, such as the live
  site (reads only). Release reads `https://roadsignmath.xyz/api/v1`. Debug
  builds also take launch arguments for screenshots: `-RSMTab map`,
  `-RSMFeed popular|complexity` (Home on that tab), `-RSMNoSignal YES`
  (Latest's reads fail as if there's no signal: the kept signs and the
  bar), `-RSMHowToPlay YES` (the first-run card, even for a player who
  has closed it or posted),
  `-RSMOpen /signs/<slug>`, `-RSMFocus <sign id>`, `-RSMSearch <words>`,
  `-RSMMine YES` (the Map's Mine chip), `-RSMSnap YES` ("Snap a road
  sign" three seconds after launch, over whatever else is open),
  and for sign-in `-RSMSignIn <email>` (opens sign-in and sends the
  email), `-RSMCode <digits>`, `-RSMName <name>` (`-RSMNameSave YES`
  saves it) and `-RSMMe YES` (opens You; `-RSMLook photos` shows the
  grid, `-RSMSettings YES` opens its settings, `-RSMPhoto menu` the
  profile photo's choices, and `-RSMPhoto <file>` squares up a file on
  this Mac as if picked; `-RSMPhotoSave YES` then sends it, so only
  ever against `npm run dev`). Capture's: `-RSMCapture camera`
  opens the camera, `-RSMCapture sample` shoots the sample sign and
  `-RSMCapture <file>` takes a file on this Mac as if picked from the
  library (the simulator reads Mac paths); then `-RSMCheck YES` (Check the
  numbers), `-RSMFix <n>` (the nth number's sheet), `-RSMAdd YES`,
  `-RSMSpot <x>,<y>` (a tap on the photo, 0 to 1 each way), `-RSMSolve YES`
  (with `-RSMWay <math>` to write the math, its numbers taken from the
  tiles) or `-RSMPost YES` (`-RSMWay` there posts the math as solved),
  and `-RSMLandscape YES` to turn sideways. Drafts: `-RSMSaveDraft YES`
  saves the read shot (with `-RSMWay`'s math), `-RSMDrafts YES` opens the
  list on the camera and `-RSMDrafts open` picks up the newest. On Post it: `-RSMTitle
  <name>`, `-RSMCaption <words>`, `-RSMSpotted <a,b>`, `-RSMPostName <name>`, `-RSMSayWhere YES`
  (the town search, `-RSMTown <words>` typed in it, `-RSMTownPick YES`
  picks the first), `-RSMScrollEnd YES` (to the bottom once "Posted
  already?" has its answer), `-RSMPostIt YES` (posts once the form is
  ready) and `-RSMOffline YES` (every send fails as if offline, for the
  waiting screens, and no signal on Post it; a simulator can't drop its network). `-RSMRefused YES`
  puts a refused sample post on Home (`fix` opens Fix the post, `delete` its confirm); `-RSMMoreFails YES`
  fails Latest's next page, `-RSMPlayersFail YES` the players list and `-RSMPhotoFails YES` each photo's
  first read, for the retry lines. Badges:
  `-RSMBadges YES` opens You's shelves, `-RSMBadge <id>` opens that
  badge's sheet over them, and `-RSMUnlocked <id,id>` shows Posted! for
  the sample sign as if its post had unlocked those badges (made from the
  catalog, a stepped one at its first step; nothing is sent).
  `-RSMHeart YES` with `-RSMOpen /signs/<slug>` taps the sign page's
  heart two seconds after it opens (`-RSMHeart twice` takes it back after);
  `npm run dev` has hearts off (no counts, and a heart answers 503), so
  seeing one go on needs a dev server given the tests' fake Tinylytics.
  `-RSMFindWay YES` with `-RSMOpen /signs/<slug>` opens "Find another
  way" on that sign (on Post it, on the first sign "Posted already?"
  finds); `-RSMWay <math>` writes the way there too, and
  `-RSMWayAdded <id,id>` shows it gone on with those badges (nothing is
  sent); `-RSMWaySend YES` sends `-RSMWay`'s math, signed in (only ever
  against `npm run dev`). With `-RSMOpen /signs/<slug>`, `-RSMReport YES` opens the report
  sheet (`-RSMReportNote <words>` writes the note, `-RSMReportSend YES`
  sends it), `-RSMBlock YES` the block confirm (`-RSMBlock send` blocks),
  and `-RSMDelete YES` the delete confirm on your own sign, `-RSMLeave
  YES` the Remove me confirm on a sign that credits you (`busy` shows the
  409 alert, `send` takes you off); with `-RSMOpen /players/<handle>`,
  `-RSMReportPlayer YES` opens Report this player (`-RSMReportNote` and
  `-RSMReportSend` as for a sign); `-RSMBlocked
  YES` with `-RSMMe YES -RSMSettings YES` opens Blocked players, and
  `-RSMAppIcon YES` opens App icon (`-RSMAppIconPick
  sunshine|division|factorial|fourWays|highway` taps one a second later,
  and `-RSMAppIconFail YES` makes every change fail). Sending
  or blocking only ever against `npm run dev`. With `-RSMMe YES
  -RSMSettings YES`: `-RSMBio YES` opens the bio (`-RSMBioText <words>`
  writes it, `-RSMBioSave YES` saves it), `-RSMWebsite YES` or `-RSMHome
  YES` opens that line (`-RSMLineText <words>` writes it, `-RSMLineSave
  YES` saves it), and `-RSMHelp
  play|feedback|licenses` opens How to play, Send feedback
  (`-RSMFeedbackText <words>` writes it, `-RSMFeedbackReply NO` turns
  the reply off, `-RSMFeedbackSend YES` sends it; its mail lands in
  the dev server's `.data/mail/`) or Licenses. Saving a bio, website or home, leaving a sign, reporting a player or sending
  feedback only ever against `npm run dev`. To see the
  You dot or the flip on You, write the seen record with `xcrun simctl
  spawn <sim> defaults write "$(xcrun simctl get_app_container <sim>
  xyz.roadsignmath.app data)/Library/Preferences/xyz.roadsignmath.app"
  'account:<api>:badgesSeen:<handle>' -data <hex of JSON {"keys":[...]}>`
  (the full container path, without `.plist`), with the app quit. Editing
  the plist file directly doesn't stick: cfprefsd writes its own copy back. The token lives
  in the Keychain, which an unsigned simulator build can't write, so for
  anything across relaunches (a post waiting in the outbox) build signed
  for the simulator as for the email's link below. `RSM_API`
  also works as a default (`xcrun simctl spawn <sim> defaults write xyz.roadsignmath.app
  RSM_API <url>`), which a launch from `simctl` without the scheme needs.
- Never sign in, post or report against the live API to test anything:
  `auth/start` emails a real person and `auth/verify` makes a live player.
  Sign in against `npm run dev`, whose emails land in its `.data/mail/`.
  To test the email's link, build signed for the simulator
  (`-allowProvisioningUpdates`, no `CODE_SIGNING_ALLOWED=NO`, so the
  associated domain is there), then take the link from the local mail and
  open it as `https://roadsignmath.xyz/signin?l=<login>&t=<token>` with
  `xcrun simctl openurl`: the app finishes it against the server it
  reads, so the live site is never asked. A `roadsignmath://` link asks
  "Open in?" first, which a headless simulator can't tap.
- TestFlight: `scripts/testflight.sh` uploads main for internal testers
  (`docs/DISTRIBUTION.md`). Jamie, 2026-10-30: "When you have a complete
  build go ahead and send internal build to TestFlight." So the first
  internal upload goes once the core loop works on main (Capture, Check
  the numbers, Solve, Post). After that, upload for a change worth a
  tester's time, not every merge: each upload pings the testers' phones.
  `--external`, the public beta and the App Store are each Jamie's call.
  Each build gets `docs/PHONE-TEST.md` on a real phone.
- Codex reviews every PR (`chatgpt-codex-connector[bot]`). Read its findings
  and fix or answer each one before calling the work done.
- What counts as a sign, what players are promised, and who sees what are
  product calls for Jamie. There are no points and no scoreboard.
