import Foundation
import RoadSignMathAPI
import UIKit

/// The app's screen counts go straight from the phone to Tinylytics' App
/// Analytics site for the app: the platform, the marketing version, a
/// random key for today and a count per screen path. Never from a Debug
/// build, a simulator or a test run, so only real players on real devices
/// are counted.
enum AppAnalytics {
  /// Whether this run sends anything.
  static var sends: Bool {
    #if DEBUG || targetEnvironment(simulator)
      return false
    #else
      let environment = ProcessInfo.processInfo.environment
      if environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil { return false }
      if NSClassFromString("XCTestCase") != nil { return false }
      return true
    #endif
  }

  /// The device, decided once at run time: an iPad running this iPhone
  /// app in compatibility mode is `iPadOS`, a Mac `macOS`.
  @MainActor static let platform: String = AppPlatform.of(
    onMac: ProcessInfo.processInfo.isiOSAppOnMac,
    model: UIDevice.current.model,
    systemName: UIDevice.current.systemName)

  /// The marketing version (`CFBundleShortVersionString`), not the build.
  static var version: String { BuildInfo.version }

  /// What `Store.views` calls with each batch: a send to the collector,
  /// or nothing when this run doesn't send.
  @MainActor static func sender() -> ViewCounter.Send {
    #if DEBUG
      // What a release build on this device would report, for checking
      // the platform on an iPad or a Mac; a Debug build sends nothing.
      print("App Analytics: platform \(platform), version \(version), sends \(sends)")
    #endif
    guard sends else { return { _ in } }
    let collector = AppAnalyticsCollector()
    let key = DailyKey.standard()
    let platform = platform
    let version = version
    return { events in
      let report = AppAnalyticsReport(platform: platform, appVersion: version, clientKey: key.current(), events: events)
      try await collector.send(report)
    }
  }
}
