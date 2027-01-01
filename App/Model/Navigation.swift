import MusixKit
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

/// A page that is opened from another one.
enum Route: Hashable {
  case album(Shelves.Album.ID)
  case artist(Shelves.Artist.ID)
  case playlist(Library.Playlist.ID)
  case favourites
  /// An album, artist or playlist of YouTube Music.
  case catalogue(CatalogueItem)
}

enum SettingsTab: String { case playback, folders, telegram }

/// Where the main window is.
@MainActor @Observable
final class Navigation {
  /// Optional because a sidebar can lose its selection; the window then keeps showing `destination`.
  var selection: Destination? = .home {
    didSet {
      guard let selection else { return }
      destination = selection
      path = []
    }
  }
  private(set) var destination: Destination = .home
  var settingsTab = SettingsTab.playback
  /// Raised to have the settings window opened, which only a view can do.
  private(set) var settingsRequests = 0

  func openSettings(at tab: SettingsTab) {
    settingsTab = tab
    settingsRequests += 1
  }
  /// What has been opened on top of it.
  var path: [Route] = []
  var showsQueue = false
}
