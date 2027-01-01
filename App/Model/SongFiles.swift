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

/// Where the sound of a song is, as a file the engine can read.
nonisolated protocol SongFiles: Sendable {
  /// True when `file` answers at once.
  func isAtHand(_ track: Track) -> Bool
  /// Fetches it first if need be.
  func file(for track: Track) async throws -> URL
}

nonisolated struct LocalSongFiles: SongFiles {
  func isAtHand(_ track: Track) -> Bool {
    if case .file = track.origin { true } else { false }
  }

  func file(for track: Track) async throws -> URL {
    guard case .file(let path, _) = track.origin else { throw SongFileError.unsupportedSource }
    guard FileManager.default.fileExists(atPath: path) else { throw SongFileError.missing }
    return URL(filePath: path)
  }
}
