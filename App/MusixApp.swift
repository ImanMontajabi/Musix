import MusixKit
import SwiftUI

@main
struct MusixApp: App {
  private let launch: Launch
  @State private var navigation = Navigation()

  init() {
    launch = Self.settleLaunch()
  }

  var body: some Scene {
    // One window, not a WindowGroup: there is one player.
    Window("Musix", id: "main") {
      MainView(navigation: navigation)
        .task {
          if launch.isSmokeTest { await SmokeTest(navigation: navigation).run() }
        }
    }
    .defaultSize(width: 1180, height: 800)
    // A test run neither reopens the user's windows nor leaves its own behind.
    .restorationBehavior(launch.profile.isIsolated ? .disabled : .automatic)
  }

  /// Decides which profile this run may use, and ends the process if it may use none.
  private static func settleLaunch() -> Launch {
    var environment = ProcessInfo.processInfo.environment
    // The unit tests run inside the app, started by Xcode without a profile: give them one that is thrown away.
    if environment["XCTestConfigurationFilePath"] != nil, environment["MUSIX_PROFILE"] == nil {
      environment["MUSIX_PROFILE"] = URL.temporaryDirectory
        .appending(path: "musix-test-host-\(ProcessInfo.processInfo.processIdentifier)").path(percentEncoded: false)
    }
    #if MUSIX_TEST_BUILD
      let needsProfile = true
    #else
      let needsProfile = false
    #endif
    do {
      return try Launch(
        arguments: CommandLine.arguments, environment: environment, needsProfile: needsProfile)
    } catch {
      FileHandle.standardError.write(Data("Musix: \(error)\n".utf8))
      exit(2)
    }
  }
}
