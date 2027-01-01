import Foundation
import MusixKit
import Testing

@testable import Musix

/// An engine without sound, which does only what the test tells it to.
actor SilentEngine: SoundEngine {
  nonisolated let events: AsyncStream<AudioEngine.Event>
  private let report: AsyncStream<AudioEngine.Event>.Continuation
  private(set) var status = AudioEngine.Status()
  private(set) var next: AudioEngine.Song?
  private(set) var loaded: [String] = []
  private(set) var pauses = false
  private(set) var volume: Float = 0

  init() { (events, report) = AsyncStream.makeStream() }

  func load(_ song: AudioEngine.Song, at position: Double, playing: Bool) {
    loaded.append(song.file.lastPathComponent)
    next = nil
    status = .init(song: song.id, position: position, length: 200, isPlaying: playing)
  }
  func setNext(_ song: AudioEngine.Song?) { next = song }
  func play() { status.isPlaying = true }
  func pause() { status.isPlaying = false }
  func stop() {
    status = .init()
    next = nil
  }
  func seek(to position: Double) { status.position = position }
  func setVolume(_ volume: Float) { self.volume = volume }
  func setCrossfade(_ seconds: Double) {}
  func setPausesWhenOutputIsLost(_ pauses: Bool) { self.pauses = pauses }

  func go(to position: Double) { status.position = position }
  /// The song is over.
  func finish() {
    if let next {
      status = .init(song: next.id, position: 0, length: 200, isPlaying: true)
      self.next = nil
      report.yield(.advanced(to: next.id))
    } else {
      status = .init()
      report.yield(.ended)
    }
  }
  func lose() {
    status.isPlaying = false
    report.yield(.outputLost)
  }
}

nonisolated private struct TestFiles: SongFiles {
  var missing: Set<String> = []
  func isAtHand(_ track: Track) -> Bool { true }
  func file(for track: Track) async throws -> URL {
    if missing.contains(track.title) { throw SongFileError.missing }
    return URL(filePath: "/music/\(track.title)")
  }
}

@MainActor
final class PlayerSetup {
  let profile = Profile(isolatedAt: .temporaryDirectory.appending(path: "musix-player-\(UUID().uuidString)"))
  let engine = SilentEngine()
  let library: LibraryModel
  let player: Player

  init(missing: Set<String> = []) async {
    library = LibraryModel(profile: profile, importSource: nil)
    player = Player(
      engine: engine, files: TestFiles(missing: missing), library: library,
      settingsFile: SettingsFile(profile: profile))
    await library.open()
    await player.restore()
  }
  deinit { try? FileManager.default.removeItem(at: profile.data) }

  func tracks(_ names: String) -> [Track] {
    names.map { Track(id: "\($0)", origin: .youtube(video: "\($0)"), title: "\($0)") }
  }
  func eventually(_ condition: () async -> Bool) async -> Bool {
    for _ in 0..<300 {
      if await condition() { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
  }
  func plays(_ title: String) async -> Bool {
    await eventually { self.player.phase == .playing && self.player.current?.title == title }
  }
  func follows(_ title: String) async -> Bool {
    await eventually { await self.engine.next?.file.lastPathComponent == title }
  }
}

@MainActor
struct PlayerTests {
  @Test func songsFollowEachOtherAndEachIsRecorded() async {
    let setup = await PlayerSetup(), player = setup.player
    player.play(setup.tracks("abc"), at: 1)
    #expect(await setup.plays("b"))
    #expect(await setup.follows("c"))
    await setup.engine.finish()
    #expect(await setup.plays("c"))
    #expect(await setup.engine.loaded == ["b"], "the second one followed without being loaded again")
    await setup.engine.finish()
    #expect(await setup.eventually { player.phase == .paused && player.position == 0 })
    #expect(setup.library.library.plays.map(\.title) == ["b", "c"])
  }

  @Test func whatComesNextChangesWithTheQueue() async {
    let setup = await PlayerSetup(), player = setup.player
    player.play(setup.tracks("abc"))
    #expect(await setup.follows("b"))
    player.playNext(setup.tracks("x"))
    #expect(await setup.follows("x"))
    player.removeFromQueue(1)
    #expect(await setup.follows("b"))
    player.setRepeats(.one)
    #expect(await setup.follows("a"))
    await setup.engine.finish()
    #expect(await setup.eventually { setup.library.library.plays.count == 2 }, "a repeat is a play of its own")
    #expect(player.current?.title == "a")
  }

  @Test func previousGoesBackToTheStartFirst() async {
    let setup = await PlayerSetup(), player = setup.player
    player.play(setup.tracks("ab"), at: 1)
    #expect(await setup.plays("b"))
    await setup.engine.go(to: 40)
    #expect(await setup.eventually { player.position == 40 })
    player.previous()
    #expect(await setup.eventually { await setup.engine.status.position == 0 })
    #expect(player.current?.title == "b")
    player.previous()
    #expect(await setup.plays("a"))
  }

  @Test func pausedItStaysPausedWhenSkipping() async {
    let setup = await PlayerSetup(), player = setup.player
    player.play(setup.tracks("ab"))
    #expect(await setup.plays("a"))
    player.pause()
    player.next()
    #expect(player.phase == .paused && player.current?.title == "b")
    player.play()
    #expect(await setup.plays("b"))
  }

  @Test func aSongThatCannotBePlayedIsNamedAndSkipped() async {
    let setup = await PlayerSetup(missing: ["a"]), player = setup.player
    player.play(setup.tracks("ab"))
    #expect(await setup.eventually { player.current?.title == "b" })
    #expect(await setup.eventually { await setup.engine.loaded == ["b"] })
  }

  @Test func threeFailuresInARowStopIt() async {
    let setup = await PlayerSetup(missing: ["a", "b", "c", "d"]), player = setup.player
    player.play(setup.tracks("abcd"))
    #expect(await setup.eventually { player.phase == .paused })
    #expect(player.current?.title == "c" && player.problem?.hasPrefix("c: ") == true)
    #expect(setup.library.library.plays.isEmpty)
  }

  @Test func losingTheHeadphonesPausesAndPlayGoesOn() async {
    let setup = await PlayerSetup(), player = setup.player
    player.setPausesWhenOutputIsLost(true)
    #expect(await setup.eventually { await setup.engine.pauses })
    player.play(setup.tracks("a"))
    #expect(await setup.plays("a"))
    await setup.engine.go(to: 30)
    await setup.engine.lose()
    #expect(await setup.eventually { player.phase == .paused && player.position == 30 })
    player.play()
    #expect(await setup.eventually { await setup.engine.status.isPlaying })
    #expect(await setup.engine.loaded.count == 1)
  }

  @Test func theNextStartTakesUpWhereThisOneLeftOff() async {
    let setup = await PlayerSetup(), player = setup.player
    player.play(setup.tracks("abc"), at: 1)
    player.setVolume(0.3)
    #expect(await setup.plays("b"))
    await setup.engine.go(to: 72)
    await player.close()
    await setup.library.flush()

    let library = LibraryModel(profile: setup.profile, importSource: nil), engine = SilentEngine()
    let again = Player(
      engine: engine, files: TestFiles(), library: library, settingsFile: SettingsFile(profile: setup.profile))
    await library.open()
    await again.restore()
    #expect(again.current?.title == "b" && again.position == 72 && again.phase == .paused)
    #expect(await engine.volume == 0.3)
    #expect(await engine.loaded.isEmpty, "nothing is fetched before Play")
    again.play()
    #expect(await setup.eventually { await engine.status.isPlaying })
    #expect(await engine.status.position == 72)
  }
}
