import AppKit
import MediaPlayer
import MusixKit
import Observation

/// Tells macOS what plays, for Control Center and the lock screen, and takes its media keys.
@MainActor
final class NowPlaying {
  private let player: Player
  private let images: URLSession
  private let servers: Servers
  private var watcher: Task<Void, Never>?
  private var artwork: (url: URL, image: MPMediaItemArtwork)?
  private var loading: Task<Void, Never>?

  private struct State: Equatable, Sendable {
    var track: Track?
    var phase: Player.Phase
    var length: Double
    var jumps: Int
    var isWaiting: Bool
  }

  init(player: Player, images: URLSession, servers: Servers) {
    self.player = player
    self.servers = servers
    self.images = images
  }

  func start() {
    listen()
    watcher = Task { [weak self, player] in
      let changes = Observations {
        State(
          track: player.current, phase: player.phase, length: player.length, jumps: player.jumps,
          isWaiting: player.isWaiting)
      }
      for await _ in changes { self?.publish() }
    }
  }

  func stop() {
    watcher?.cancel()
    loading?.cancel()
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    MPNowPlayingInfoCenter.default().playbackState = .stopped
  }

  /// Not while time passes: macOS counts that itself.
  func publish() {
    let center = MPNowPlayingInfoCenter.default()
    guard let track = player.current else {
      center.nowPlayingInfo = nil
      center.playbackState = .stopped
      return
    }
    var info: [String: Any] = [
      MPMediaItemPropertyTitle: track.title,
      MPMediaItemPropertyArtist: track.artist,
      MPMediaItemPropertyAlbumTitle: track.album,
      MPMediaItemPropertyPlaybackDuration: player.length,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: player.position,
      MPNowPlayingInfoPropertyPlaybackRate: player.phase == .playing && !player.isWaiting ? 1.0 : 0.0,
      MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
      MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
    ]
    if let url = track.artwork {
      if artwork?.url == url { info[MPMediaItemPropertyArtwork] = artwork?.image } else { load(url) }
    }
    center.nowPlayingInfo = info
    center.playbackState = player.isPlaying ? .playing : .paused

    let commands = MPRemoteCommandCenter.shared()
    commands.nextTrackCommand.isEnabled = player.canGoNext
  }

  private func load(_ url: URL) {
    loading?.cancel()
    loading = Task {
      var place: URL? = url
      if Servers.isReference(url) { place = await servers.cover(url) }
      guard let place else { return }
      let data = place.isFileURL ? try? Data(contentsOf: place) : try? await images.data(from: place).0
      guard !Task.isCancelled, let data, let image = Self.artwork(from: data) else { return }
      artwork = (url, image)
      publish()
    }
  }

  /// Not on the main actor, and neither is the block: macOS asks for the picture on a queue of its own.
  private nonisolated static func artwork(from data: Data) -> MPMediaItemArtwork? {
    guard let size = NSImage(data: data)?.size, size.width > 0 else { return nil }
    return MPMediaItemArtwork(boundsSize: size) { _ in NSImage(data: data) ?? NSImage() }
  }

  // MARK: Media keys

  enum Command: Sendable { case play, pause, toggle, next, previous, seek(Double) }

  func perform(_ command: Command) {
    switch command {
    case .play: player.play()
    case .pause: player.pause()
    case .toggle: player.toggle()
    case .next: player.next()
    case .previous: player.previous()
    case .seek(let position): player.seek(to: position)
    }
  }

  private func listen() {
    let center = MPRemoteCommandCenter.shared()
    for command in [
      center.skipForwardCommand, center.skipBackwardCommand, center.seekForwardCommand, center.seekBackwardCommand,
      center.likeCommand, center.dislikeCommand, center.bookmarkCommand, center.stopCommand,
    ] { command.isEnabled = false }
    Self.connect(center) { [weak self] command in Task { @MainActor in self?.perform(command) } }
  }

  /// Not on the main actor, for the same reason as the artwork.
  private nonisolated static func connect(
    _ center: MPRemoteCommandCenter, _ perform: @escaping @Sendable (Command) -> Void
  ) {
    func add(_ remote: MPRemoteCommand, _ command: Command) {
      remote.isEnabled = true
      remote.addTarget { _ in
        perform(command)
        return .success
      }
    }
    add(center.playCommand, .play)
    add(center.pauseCommand, .pause)
    add(center.togglePlayPauseCommand, .toggle)
    add(center.nextTrackCommand, .next)
    add(center.previousTrackCommand, .previous)
    center.changePlaybackPositionCommand.isEnabled = true
    center.changePlaybackPositionCommand.addTarget { event in
      guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
      perform(.seek(event.positionTime))
      return .success
    }
  }
}
