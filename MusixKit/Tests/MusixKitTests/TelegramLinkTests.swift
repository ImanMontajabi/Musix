import Foundation
import Testing

@testable import MusixKit

struct TelegramTextTests {
  @Test(arguments: [
    ("The Weeknd - Blinding Lights @MusicHub", "Telegram Audio", "Blinding Lights", "The Weeknd"),
    ("Song | @MusicHub", "@MusicHub", "Song", ""),
    ("Plain_File @MusicHub.mp3", "", "Plain_File", ""),
    ("Calvin Harris - Feel So Close (TMC & BLH Remix) [t.me/music_hub]", "", "Feel So Close (TMC & BLH Remix)", "Calvin Harris"),
    ("Untouched (Live)", "Real Artist", "Untouched (Live)", "Real Artist"),
    ("01 - Opening", "", "01 - Opening", ""),
    ("Song (feat. Somebody) 【@one | @two】", "Artist - Join @channel", "Song (feat. Somebody)", "Artist"),
    ("Song || https://example.org/x || Live", "A", "Song | Live", "A"),
    ("@channel", "", "@channel", ""),
    ("", "", "Untitled", ""),
    ("me@example.org", "A", "me@example.org", "A"),
  ])
  func marketingGoesAndMusicStays(title: String, artist: String, cleanTitle: String, cleanArtist: String) {
    let cleaned = TelegramText.clean(title: title, artist: artist)
    #expect(cleaned.title == cleanTitle)
    #expect(cleaned.artist == cleanArtist)
  }
}

/// The scripted account the C++ tests use, behind a payload whose Python is the system's.
final class TelegramSetup: Sendable {
  let root = URL.temporaryDirectory.appending(path: "musix-telegram-\(UUID().uuidString)", directoryHint: .isDirectory)
  var profile: Profile { Profile(isolatedAt: root.appending(path: "profile", directoryHint: .isDirectory)) }
  var folder: URL { profile.data.appending(path: "telegram", directoryHint: .isDirectory) }

  init(signedIn: Bool = false) throws {
    let bin = root.appending(path: "Resources/runtime/bin", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let fixture = URL(filePath: #filePath).appending(path: "../../../../tests/telegram_fixture.py").standardizedFileURL
    let python = bin.appending(path: "python3")
    try Data("#!/bin/sh\nexec /usr/bin/python3 '\(fixture.path(percentEncoded: false))'\n".utf8).write(to: python)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: python.path(percentEncoded: false))
    try Data("one".utf8).write(to: root.appending(path: "Resources/runtime/.musix-payload"))
    if signedIn { try Data("{}".utf8).write(to: folder.appending(path: "account.json")) }
  }

  deinit { try? FileManager.default.removeItem(at: root) }

  func link(
    mode: String = "", credentials: TelegramCredentials? = .init(id: "12345", hash: "abc"),
    patience: Duration = .seconds(25), linger: Duration = .milliseconds(50)
  ) -> TelegramLink {
    TelegramLink(
      bridge: HelperBridge(
        payload: HelperPayload(resources: root.appending(path: "Resources", directoryHint: .isDirectory)),
        profile: profile, version: "1.2.3"),
      folder: folder, credentials: credentials, extra: ["FIXTURE_MODE": mode], patience: patience, linger: linger)
  }
}

extension TelegramLink {
  func reaches(_ wanted: (State) -> Bool) async -> Bool {
    for _ in 0..<2000 {
      if wanted(state) { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return false
  }
}

/// This suite and the other two that start helpers run one test at a time: forty Pythons at once take a small machine away
/// from the tests that measure time.
@Suite(.serialized, .timeLimit(.minutes(2))) struct TelegramLinkTests {
  private let ada = TelegramLink.State.ready(.init(id: "4242", name: "Ada Lovelace", username: "ada"))

  @Test func aBuildWithoutCredentialsStartsNothing() async throws {
    let setup = try TelegramSetup(), link = setup.link(credentials: nil)
    await link.hold()
    #expect(await link.state == .closed)
    await #expect(throws: TelegramError.unavailable) { try await link.whenReady() }
  }

  @Test(arguments: [(nil, "a"), ("0", "a"), ("x", "a"), ("1", ""), ("1", nil)] as [(String?, String?)])
  func unusableCredentialsAreNone(id: String?, hash: String?) {
    #expect(TelegramCredentials(id: id, hash: hash) == nil)
  }

  @Test func signingInWithACodeAndAPassword() async throws {
    let setup = try TelegramSetup(), link = setup.link()
    await link.hold()
    #expect(await link.reaches { $0 == .needsPhone })
    await #expect(throws: TelegramError.signedOut) { try await link.whenReady() }
    await #expect(throws: TelegramError.failed("That phone number isn’t valid.")) {
      try await link.ask("phone", ["phone": .string("123")])
    }
    try await link.ask("phone", ["phone": .string("+4999")])
    #expect(await link.state == .needsCode(kind: "app"))
    await #expect(throws: TelegramError.failed("That code isn’t right.")) {
      try await link.ask("code", ["code": .string("1")])
    }
    try await link.ask("code", ["code": .string("12345")])
    #expect(await link.state == .needsPassword(hint: "first pet"))
    try await link.ask("password", ["password": .string("secret")])
    #expect(await link.state == ada)
    try await link.whenReady()
    try await link.ask("logout")
    #expect(await link.state == .needsPhone)
  }

  @Test func theHelperGetsTheCredentialsAndLeavesWhenNobodyHoldsIt() async throws {
    let setup = try TelegramSetup(signedIn: true), link = setup.link()
    await link.hold()
    try await link.whenReady()
    let seen = try JSONDecoder().decode(
      [String: String].self, from: Data(contentsOf: setup.folder.appending(path: "seen-env.json")))
    #expect(seen == ["MUSIX_TELEGRAM_API_ID": "12345", "MUSIX_TELEGRAM_API_HASH": "abc", "MUSIX_VERSION": "1.2.3"])
    await link.hold()
    await link.release()
    try await Task.sleep(for: .milliseconds(300))
    #expect(await link.state == ada)
    await link.release()
    #expect(await link.reaches { $0 == .closed })
  }

  @Test func oneThatDiesIsStartedAgain() async throws {
    let setup = try TelegramSetup(signedIn: true), link = setup.link(mode: "crash")
    await link.hold()
    #expect(await link.reaches { $0 == ada })
  }

  @Test func oneThatSaysWhyAndLeavesIsNot() async throws {
    let setup = try TelegramSetup(), link = setup.link(mode: "exit2")
    await link.hold()
    await #expect(throws: TelegramError.failed("This build has no Telegram API credentials.")) { try await link.whenReady() }
  }

  @Test func oneThatNeverSpeaksIsGivenUp() async throws {
    let setup = try TelegramSetup(), link = setup.link(mode: "silent", patience: .milliseconds(200))
    await link.hold()
    await #expect(throws: TelegramError.noReply) { try await link.whenReady() }
  }

  @Test func aJobThatIsCancelledEnds() async throws {
    let setup = try TelegramSetup(signedIn: true), link = setup.link(mode: "slow")
    await link.hold()
    try await link.whenReady()
    let job = await link.nextNumber()
    let sync = Task { try await link.ask("sync", ["chatId": .string("-1001")], job: job) }
    try await Task.sleep(for: .milliseconds(200))
    let asked = ContinuousClock.now
    sync.cancel()
    await #expect(throws: CancellationError.self) { try await sync.value }
    #expect(.now - asked < .seconds(5))
  }

  /// It is told to leave after a while without work, and takes a moment over it.
  @Test(arguments: [0, 20, 60, 120, 200]) func whoeverComesWhileItLeavesIsServed(after wait: Int) async throws {
    let setup = try TelegramSetup(signedIn: true), link = setup.link(linger: .milliseconds(1))
    for _ in 0..<3 {
      await link.hold()
      try await link.whenReady()
      let reply = try await link.ask("dialogs")
      #expect(reply["dialogs"]?.array.count == 4)
      await link.release()
      try await Task.sleep(for: .milliseconds(wait))
    }
    #expect(await link.reaches { $0 == .closed })
  }

  @Test func nobodyKeepsAHelperThatWasGivenUpBeforeItWasUp() async throws {
    let setup = try TelegramSetup(signedIn: true), link = setup.link(linger: .zero)
    await link.hold()
    await link.release()
    try await Task.sleep(for: .milliseconds(20))
    #expect(await link.reaches { $0 == .closed })
  }

  @Test func tryingAgainStartsAnother() async throws {
    let setup = try TelegramSetup(signedIn: true), link = setup.link(mode: "offline")
    await link.hold()
    #expect(await link.reaches { $0 == .offline("No connection") })
    try Data().write(to: setup.folder.appending(path: "online"))
    await link.retry()
    #expect(await link.reaches { if case .ready = $0 { true } else { false } })
    await link.release()
  }
}
