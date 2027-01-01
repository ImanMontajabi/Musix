import Foundation
import MusixKit
import Testing

@testable import Musix

@MainActor
struct ListeningTests {
  private static let song = Track(id: "a", origin: .youtube(video: "a"), title: "a")
  private var tracker = ListeningTracker()
  private var state = ListeningTracker.State(
    track: ListeningTests.song, phase: .paused, isWaiting: false, position: 0, length: 100, jumps: 0, beginnings: 1)
  private var now = Date(timeIntervalSince1970: 1000)

  /// A second at a time, as the player's clock does it.
  private mutating func pass(_ seconds: Int) -> [PlaybackReport] {
    (0..<seconds).flatMap { _ in
      now += 1
      if state.phase == .playing { state.position += 1 }
      return tracker.take(state, at: now).map(\.1)
    }
  }
  private mutating func look() -> [PlaybackReport] { tracker.take(state, at: now).map(\.1) }

  @Test mutating func aSongIsToldFromItsStartToItsEnd() {
    #expect(look().isEmpty, "it was only put there")
    state.phase = .playing
    #expect(look() == [.started])
    #expect(pass(25) == [.at(10, isPaused: false), .at(20, isPaused: false)])
    state.phase = .paused
    #expect(look() == [.at(25, isPaused: true)])
    #expect(pass(60).isEmpty, "a pause is not listening")
    state.phase = .playing
    #expect(look() == [.at(25, isPaused: false)])
    #expect(pass(24).contains { if case .listened = $0 { true } else { false } } == false)
    #expect(pass(1).contains(.listened(since: Date(timeIntervalSince1970: 1000))))
    #expect(pass(40).contains { if case .listened = $0 { true } else { false } } == false, "once is enough")

    // The same song again is another play.
    state.beginnings += 1
    state.position = 0
    #expect(look() == [.stopped(at: 90), .started])
    state.phase = .stopped
    #expect(look() == [.stopped(at: 0)])
    #expect(tracker.stop().isEmpty)
  }

  @Test mutating func aSongTakenUpInTheMiddleSaysWhere() {
    state.phase = .playing
    state.position = 42
    #expect(look() == [.started, .at(42, isPaused: false)])
  }

  @Test mutating func aJumpOrAWaitIsNotListening() {
    state.phase = .playing
    _ = look()
    state.position = 95
    state.jumps = 1
    #expect(look() == [.at(95, isPaused: false)])
    state.isWaiting = true
    _ = look()
    now += 3600
    #expect(!look().contains { if case .listened = $0 { true } else { false } })
  }

  @Test mutating func longSongsCountAfterFourMinutes() {
    state.length = 7200
    state.phase = .playing
    _ = look()
    #expect(!pass(239).contains { if case .listened = $0 { true } else { false } })
    #expect(pass(1).contains { if case .listened = $0 { true } else { false } })
  }

  @Test func thePlayerIsListenedTo() async {
    let setup = await PlayerSetup()
    var reports: [(PlaybackReport, String)] = []
    let reporter = ListeningReporter(player: setup.player) { reports.append(($0, $1.title)) }
    reporter.start()
    setup.player.play(setup.tracks("ab"))
    #expect(await setup.plays("a"))
    #expect(await setup.eventually { reports.count == 1 })
    #expect(await setup.follows("b"))
    await setup.engine.finish()
    #expect(await setup.eventually { reports.count == 3 })
    #expect(reports.map(\.1) == ["a", "a", "b"] && reports[2].0 == .started)
    setup.player.playNext(setup.tracks("c"))
    reporter.stop()
    #expect(reports.count == 4)
  }

  @Test func aQueueFromAnotherDeviceWaitsToBePlayed() async {
    let setup = await PlayerSetup(), player = setup.player
    player.takeUp(setup.tracks("abc"), at: 1, position: 42)
    #expect(player.current?.title == "b" && player.position == 42 && player.phase == .paused)
    #expect(await setup.engine.loaded.isEmpty)
    player.play()
    #expect(await setup.plays("b"))
    #expect(await setup.engine.status.position == 42)
  }
}
