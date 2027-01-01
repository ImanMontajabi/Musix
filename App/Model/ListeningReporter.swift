import Foundation
import MusixKit
import Observation

/// Makes reports out of what the player does.
struct ListeningTracker {
  struct State: Equatable, Sendable {
    var track: Track?
    var phase: Player.Phase
    var isWaiting: Bool
    var position: Double
    var length: Double
    var jumps: Int
    var beginnings: Int
  }

  private struct Play {
    let track: Track
    let beginning: Int
    let since: Date
    var listened = 0.0
    var isCounted = false
    var last: State
    var seenAt: Date
    var toldAt: Date
  }

  private static let pause = 10.0
  private var play: Play?

  mutating func take(_ state: State, at now: Date) -> [(Track, PlaybackReport)] {
    var reports: [(Track, PlaybackReport)] = []
    if let play, play.beginning != state.beginnings || play.track.id != state.track?.id || state.phase == .stopped {
      reports += stop()
    }
    guard var play else {
      // A song that is only put there, as after a start, has not begun.
      if let track = state.track, state.phase == .playing {
        self.play = Play(
          track: track, beginning: state.beginnings, since: now, last: state, seenAt: now, toldAt: now)
        reports.append((track, .started))
        // Taken up where it was left.
        if state.position >= 1 { reports.append((track, .at(state.position, isPaused: false))) }
      }
      return reports
    }
    // By the clock and not by the position, which a seek moves too. Not more than the time between two looks, or a
    // Mac that slept would have listened all night.
    if play.last.phase == .playing, !play.last.isWaiting {
      play.listened += min(5, max(0, now.timeIntervalSince(play.seenAt)))
    }
    let length = state.length > 0 ? state.length : play.track.length ?? 0
    if !play.isCounted, play.listened >= (length > 0 ? min(240, length / 2) : 240) {
      play.isCounted = true
      reports.append((play.track, .listened(since: play.since)))
    }
    if play.last.phase != state.phase || play.last.jumps != state.jumps
      || (state.phase == .playing && now.timeIntervalSince(play.toldAt) >= Self.pause)
    {
      play.toldAt = now
      reports.append((play.track, .at(state.position, isPaused: state.phase != .playing)))
    }
    play.last = state
    play.seenAt = now
    self.play = play
    return reports
  }

  mutating func stop() -> [(Track, PlaybackReport)] {
    defer { play = nil }
    return play.map { [($0.track, .stopped(at: $0.last.position))] } ?? []
  }
}

/// Tells whoever wants to know what is listened to.
@MainActor
final class ListeningReporter {
  private let player: Player
  private let report: (PlaybackReport, Track) -> Void
  private var tracker = ListeningTracker()
  private var watcher: Task<Void, Never>?

  init(player: Player, report: @escaping (PlaybackReport, Track) -> Void) {
    self.player = player
    self.report = report
  }

  func start() {
    watcher = Task { [weak self, player] in
      let changes = Observations {
        ListeningTracker.State(
          track: player.current, phase: player.phase, isWaiting: player.isWaiting, position: player.position,
          length: player.length, jumps: player.jumps, beginnings: player.beginnings)
      }
      for await state in changes { self?.take(state) }
    }
  }

  private func take(_ state: ListeningTracker.State) {
    for (track, what) in tracker.take(state, at: .now) { report(what, track) }
  }

  func stop() {
    watcher?.cancel()
    for (track, what) in tracker.stop() { report(what, track) }
  }
}
