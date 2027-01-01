import MusixKit
import SwiftUI

@main
struct MusixApp: App {
  @NSApplicationDelegateAdaptor private var delegate: AppDelegate
  private let model: AppModel

  init() {
    model = AppModel(launch: Self.settleLaunch())
    delegate.model = model
  }

  var body: some Scene {
    // One window, not a WindowGroup: there is one player.
    Window("Musix", id: "main") {
      MainView(navigation: model.navigation, search: model.search, catalogue: model.catalogue)
        .environment(model.player)
        .environment(model.library)
        .environment(model.folders)
        .environment(model.telegram)
        .environment(model.servers)
        .asyncImageURLSession(model.images)
    }
    .defaultSize(width: 1180, height: 800)
    // A test run neither reopens the user's windows nor leaves its own behind.
    .restorationBehavior(model.launch.profile.isIsolated ? .disabled : .automatic)
    .commands { PlaybackCommands(player: model.player, navigation: model.navigation) }

    SwiftUI.Settings {
      SettingsView(navigation: model.navigation)
        .environment(model.player)
        .environment(model.library)
        .environment(model.folders)
        .environment(model.telegram)
        .environment(model.servers)
    }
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

final class AppDelegate: NSObject, NSApplicationDelegate {
  var model: AppModel?
  private var isClosing = false

  // Here and not in the window's own task: a window that never opens is one of the things the smoke test looks for.
  func applicationDidFinishLaunching(_ notification: Notification) {
    guard let model, !model.launch.isTestHost else { return }
    Task {
      if model.launch.isSmokeTest {
        await SmokeTest(model: model).run()
      } else {
        async let preparing: Void = model.helpers.prepare(updatingResolver: true)
        await model.open()
        model.nowPlaying.start()
        await model.openWindow()
        await preparing
        // An isolated run stays away from folders nobody has pointed it to.
        if !model.launch.profile.isIsolated { await model.folders.rescan() }
      }
    }
  }

  /// Waits for the place in the song and the library to be saved.
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let model, model.library.state == .open, !isClosing else { return .terminateNow }
    isClosing = true
    Task {
      await model.close()
      sender.reply(toApplicationShouldTerminate: true)
    }
    return .terminateLater
  }

  // The helpers have sessions of their own, so nothing else ends them.
  func applicationWillTerminate(_ notification: Notification) { model?.helpers.stopAll() }
}
