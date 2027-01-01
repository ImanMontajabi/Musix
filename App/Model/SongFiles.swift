import Foundation
import MusixKit

enum SongFileError: Error, Equatable {
  case missing

  var text: String { String(localized: "The file is no longer there.") }
}

/// Where the sound of a song is, as the engine takes it.
nonisolated protocol SongFiles: Sendable {
  /// True when `source` answers at once.
  func isAtHand(_ track: Track) -> Bool
  /// Returns once the song can be played, which for one from the internet is long before all of it is there.
  func source(of track: Track) async throws -> AudioEngine.Song.Source
}

/// The songs of this Musix: the user's own files, and the others by way of their caches.
nonisolated struct AllSongFiles: SongFiles {
  let store: SongStore
  let telegram: TelegramSongs
  let servers: ServerSongs

  func isAtHand(_ track: Track) -> Bool {
    switch track.origin {
    case .file: true
    case .youtube(let video): store.cached(video) != nil
    case .telegram: telegram.file(of: track.id) != nil
    case .server: servers.cached(track) != nil
    }
  }

  func source(of track: Track) async throws -> AudioEngine.Song.Source {
    switch track.origin {
    case .file(let path, _):
      guard FileManager.default.fileExists(atPath: path) else { throw SongFileError.missing }
      return .file(URL(filePath: path))
    case .youtube(let video): return try await store.song(video)
    case .telegram: return try await telegram.song(track)
    case .server: return try await servers.song(track)
    }
  }
}
