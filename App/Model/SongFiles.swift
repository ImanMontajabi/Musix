import Foundation
import MusixKit

enum SongFileError: Error, Equatable {
  case missing
  case unsupportedSource

  var text: String {
    switch self {
    case .missing: String(localized: "The file is no longer there.")
    case .unsupportedSource: String(localized: "Musix can’t play songs from this source yet.")
    }
  }
}

/// Where the sound of a song is, as the engine takes it.
nonisolated protocol SongFiles: Sendable {
  /// True when `source` answers at once.
  func isAtHand(_ track: Track) -> Bool
  /// Returns once the song can be played, which for one from the internet is long before all of it is there.
  func source(of track: Track) async throws -> AudioEngine.Song.Source
}

/// The songs of this Musix: the user's own files, and YouTube's by way of the cache.
nonisolated struct AllSongFiles: SongFiles {
  let store: SongStore
  let telegram: TelegramSongs

  func isAtHand(_ track: Track) -> Bool {
    switch track.origin {
    case .file: true
    case .youtube(let video): store.cached(video) != nil
    case .telegram: telegram.file(of: track.id) != nil
    case .server: false
    }
  }

  func source(of track: Track) async throws -> AudioEngine.Song.Source {
    switch track.origin {
    case .file(let path, _):
      guard FileManager.default.fileExists(atPath: path) else { throw SongFileError.missing }
      return .file(URL(filePath: path))
    case .youtube(let video): return try await store.song(video)
    case .telegram: return try await telegram.song(track)
    case .server: throw SongFileError.unsupportedSource
    }
  }
}
