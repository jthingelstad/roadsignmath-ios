import Posting
import RoadSignMathAPI
import SignCapture
import SwiftUI

/// Home and Map side by side, each keeping its place, under the boards' tab
/// bar: Home, the raised green Capture button, Map.
struct RootView: View {
  @Environment(Store.self) private var store
  @Environment(Account.self) private var account
  @Environment(Outbox.self) private var outbox
  @State private var flow = CaptureFlow()
  @Environment(\.scenePhase) private var phase
  /// Someone chose "Look around first" (or "Not now"): sign-in waits until
  /// they ask for it.
  @AppStorage("lookedAround") private var lookedAround = false
  @State private var firstRun = false
  /// "Snap a road sign" asks for Capture through this.
  private let snap = Snap.shared
  /// How many of its asks have been answered.
  @State private var snapsAnswered = 0

  var body: some View {
    @Bindable var account = account
    VStack(spacing: 0) {
      ZStack {
      HomeView()
        .opacity(store.tab == .home ? 1 : 0)
        .allowsHitTesting(store.tab == .home)
        .accessibilityHidden(store.tab != .home)
        .environment(\.tabShown, store.tab == .home)
      MapScreen()
        .opacity(store.tab == .map ? 1 : 0)
        .allowsHitTesting(store.tab == .map)
        .accessibilityHidden(store.tab != .map)
        .environment(\.tabShown, store.tab == .map)
      }
      // Below the screens, not over them, so nothing hides behind it; the
      // raised Capture button still rises over their bottom edge.
      TabBar(capture: { flow.begin() })
        // Like the system's tab bars: the standard size at every text size,
        // with the large content viewer (touch and hold) for larger ones.
        .dynamicTypeSize(...DynamicTypeSize.large)
        .zIndex(1)
    }
    .ignoresSafeArea(.keyboard, edges: .bottom)
    .background(Color.ground)
    // Me's "Open the camera" starts Capture from its sheet.
    .environment(flow)
    .fullScreenCover(isPresented: $flow.open) {
      CaptureScreen()
        .environment(flow)
        .overlay(alignment: .top) { NoticeToast() }
    }
    .fullScreenCover(isPresented: $account.signingIn) {
      SignInView(firstRun: firstRun) {
        lookedAround = true
        firstRun = false
        account.finishSignIn()
      }
      .overlay(alignment: .top) { NoticeToast() }
    }
    .overlay(alignment: .top) { NoticeToast() }
    .onAppear {
      flow.outbox = outbox
      // A deleted account's posts that hadn't gone leave the phone, with
      // the drafts kept for them.
      account.onDeleted = { [outbox, drafts = flow.drafts] handle in
        drafts.forget(posts: outbox.forget(handle: handle))
      }
      welcome()
    }
    // Drafts kept for posts in the outbox: off the Drafts list while the
    // post is on its way or refused, gone once it's up.
    .onChange(of: outbox.items, initial: true) { _, items in flow.drafts.follow(items) }
    // A link to a sign or a player: what's over Home gets out of the way.
    .onChange(of: store.linksOpened) { clearForLink() }
    // "Snap a road sign" (Siri, Shortcuts, the Action button): Capture, once
    // sign-in is out of the way.
    .onChange(of: snap.asked, initial: true) { answerSnap() }
    .onChange(of: account.signingIn) { answerSnap() }
    // Off the screen, the system may end the app without a word: a shot
    // that isn't posted or saved waits in Drafts until the player is back.
    .onChange(of: phase) { _, now in
      if now == .background { flow.keepSafe() }
      if now == .active { flow.takeBack() }
    }
    // Home or the Map coming into view (chosen, or back from a sign).
    .onChange(of: store.rootScreen, initial: true) { _, now in
      if let now { store.saw(now) }
    }
    // A post waiting for its poster goes once they're signed in, and a
    // post that went up shows on Home and the Map.
    .onChange(of: account.me?.handle) {
      outbox.signedInChanged()
      store.signedInChanged()
    }
    .onChange(of: outbox.postedCount) {
      Task {
        await store.loadLatest()
        if store.popularLoad == .loaded { await store.loadPopular() }
        if store.complexLoad == .loaded { await store.loadComplex() }
        await store.loadMap()
      }
      // A post can earn a badge; reading you again puts its dot on Home.
      Task { await account.refresh() }
    }
  }

  /// Opens Capture for "Snap a road sign". Already on Capture, it stays on
  /// whatever screen it's at; a sheet in the way (You, a report, "Find
  /// another way") closes first; a sign-in under way finishes first.
  private func answerSnap() {
    guard snap.asked > snapsAnswered, !account.signingIn else { return }
    snapsAnswered = snap.asked
    guard !flow.open else { return }
    guard covered else { return flow.begin() }
    snap.clear()
    Task {
      // Capture opens once what was up has gone. Something Snap can't
      // close (a share sheet, an alert, a sign-in to heart a sign) stays,
      // and Capture doesn't open under it, where it couldn't show and the
      // Capture button would be left stuck.
      for _ in 0..<15 {
        try? await Task.sleep(for: .milliseconds(100))
        if !covered { return flow.begin() }
      }
    }
  }

  /// A sign's or player's link opened (already on Home's stack): Capture
  /// steps aside, keeping its shot where it was; the sign-in screen
  /// closes as "Look around first" would (an email waiting for its code
  /// still waits); sheets that can close do. Something that can't (a
  /// share sheet, an alert) stays, and the page is under it.
  private func clearForLink() {
    var up: AppLink.Covers = []
    if flow.open { up.insert(.capture) }
    if account.signingIn { up.insert(.signIn) }
    if covered { up.insert(.sheet) }
    for step in AppLink.clearing(up) {
      switch step {
      case .captureAside: flow.stepAside()
      case .closeSignIn:
        lookedAround = true
        firstRun = false
        account.finishSignIn()
      case .closeSheets: snap.clear()
      }
    }
  }

  /// Something is presented over Home and the Map.
  private var covered: Bool {
    UIApplication.shared.connectedScenes
      .compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController?.presentedViewController }
      .first != nil
  }

  /// The first time, the app opens on sign-in, with "Look around first"
  /// for anyone who'd rather see the signs. A sign-in left waiting for its
  /// code (the app closed while you were in Mail) picks up where it was.
  private func welcome() {
    flow.script()
    #if DEBUG
      // `-RSMSnap YES`: "Snap a road sign" run three seconds after launch,
      // over whatever the other arguments opened.
      if Script.flag("RSMSnap") {
        Task {
          try? await Task.sleep(for: .seconds(3))
          snap.ask()
        }
      }
      // `-RSMRefused YES`: Home's note about a refused post; `fix` then
      // taps "Fix the post", `delete` its Delete.
      if let refused = Script.value("RSMRefused") {
        let picture = SampleSign.photo().flatMap { UIImage(data: $0.data) }
        outbox.scriptRefused(drafts: flow.drafts, picture: picture)
        if refused == "fix", let item = outbox.items.last {
          Task {
            try? await Task.sleep(for: .seconds(1))
            flow.fix(item)
          }
        }
      }
      if let ids = Script.value("RSMUnlocked") {
        Task {
          let picture = SampleSign.photo().flatMap { UIImage(data: $0.data) }
          let id = await outbox.scriptPosted(unlocked: ids.split(separator: ",").map(String.init), picture: picture)
          flow.begin()
          flow.path = [.posted(id)]
        }
      }
    #endif
    guard !account.signedIn else { return account.resumeNaming() }
    if Script.value("RSMSignIn") != nil {
      account.useAnotherEmail()
      account.beginSignIn()
    } else if !Script.scripted, store.linksOpened == 0, !lookedAround || account.pending != nil {
      // Not over a link the app was opened with: its page shows, and the
      // first-run sign-in waits for the next launch.
      firstRun = !lookedAround
      account.beginSignIn()
    }
  }
}

/// A word that floats down from the top for a few seconds: signed out by
/// the server, the account deleted, already signed in.
private struct NoticeToast: View {
  @Environment(Account.self) private var account

  var body: some View {
    ZStack {
      if let notice = account.notice {
        Text(notice)
          .face(.name)
          .foregroundStyle(Color.card)
          .multilineTextAlignment(.center)
          .padding(.horizontal, 18)
          .padding(.vertical, 12)
          .background(Color.ink, in: Capsule())
          .shadow(color: .black.opacity(0.2), radius: 8, y: 4)
          .padding(.horizontal, 24)
          .padding(.top, 8)
          .transition(.move(edge: .top).combined(with: .opacity))
          .onTapGesture { account.notice = nil }
          .task(id: notice) {
            AccessibilityNotification.Announcement(notice).post()
            try? await Task.sleep(for: .seconds(4))
            withAnimation { account.notice = nil }
          }
          .accessibilityAddTraits(.isStaticText)
      }
    }
    .animation(.spring(duration: 0.4), value: account.notice)
  }
}

/// The boards' tab bar: two tabs either side of a raised Capture button.
private struct TabBar: View {
  let capture: () -> Void
  @Environment(Store.self) private var store

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      item(.home, "Home", symbol: "house", chosen: "house.fill")
      Button(action: capture) {
        Image(systemName: "camera")
          .font(.system(size: 24, weight: .semibold))
          .foregroundStyle(.white)
          .frame(width: 72, height: 56)
          .background(Color.signGreen, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
          .shadow(color: Color.signGreen.opacity(0.4), radius: 8, y: 6)
          .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
      }
      .buttonStyle(CardPress())
      .offset(y: -18)
      .frame(maxWidth: .infinity)
      .accessibilityLabel("Capture a sign")
      .accessibilityShowsLargeContentViewer { Label("Capture a sign", systemImage: "camera") }
      .sensoryFeedback(.impact(weight: .medium), trigger: store.tab)
      item(.map, "Map", symbol: "map", chosen: "map.fill")
    }
    .padding(.top, 6)
    .frame(height: 52, alignment: .top)
    .frame(maxWidth: .infinity)
    .background {
      Color.card
        .ignoresSafeArea(edges: .bottom)
        .overlay(alignment: .top) { Color.rule.frame(height: 1) }
    }
  }

  private func item(_ tab: Store.Tab, _ label: String, symbol: String, chosen: String) -> some View {
    let on = store.tab == tab
    return Button {
      withAnimation(.snappy(duration: 0.2)) { store.choose(tab) }
    } label: {
      VStack(spacing: 2) {
        Image(systemName: on ? chosen : symbol)
          .font(.system(size: 22, weight: on ? .semibold : .regular))
          .frame(height: 28)
          .contentTransition(.symbolEffect(.replace))
        Text(label).face(on ? .tabOn : .tab)
      }
      .foregroundStyle(on ? Color.greenInk : Color.ink3)
      .frame(width: 80, height: 48)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .frame(maxWidth: .infinity)
    .accessibilityAddTraits(on ? .isSelected : [])
    .accessibilityShowsLargeContentViewer { Label(label, systemImage: on ? chosen : symbol) }
    .sensoryFeedback(.selection, trigger: on)
  }
}

