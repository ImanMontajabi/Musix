import Observation
import SwiftUI

/// A place the sidebar leads to.
enum Destination: String, CaseIterable, Identifiable {
  case home, search, songs, albums, artists, playlists

  static let browse: [Destination] = [.home, .search]
  static let library: [Destination] = [.songs, .albums, .artists, .playlists]

  var id: Self { self }

  var title: LocalizedStringResource {
    switch self {
    case .home: "Home"
    case .search: "Search"
    case .songs: "Songs"
    case .albums: "Albums"
    case .artists: "Artists"
    case .playlists: "Playlists"
    }
  }

  var symbol: String {
    switch self {
    case .home: "house"
    case .search: "magnifyingglass"
    case .songs: "music.note"
    case .albums: "square.stack"
    case .artists: "music.microphone"
    case .playlists: "music.note.list"
    }
  }

  /// What the place says while there is nothing in it.
  var emptyMessage: LocalizedStringResource {
    switch self {
    case .home: "What you play and follow will show up here."
    case .search: "Find songs, albums, artists and playlists."
    case .songs: "Songs you add will show up here."
    case .albums: "Albums you add will show up here."
    case .artists: "Artists you add will show up here."
    case .playlists: "Playlists you make will show up here."
    }
  }
}

/// Where the main window is.
@MainActor @Observable
final class Navigation {
  /// Optional because a sidebar can lose its selection; the window then keeps showing `destination`.
  var selection: Destination? = .home {
    didSet { if let selection { destination = selection } }
  }
  private(set) var destination: Destination = .home
}
