import MusixKit
import Observation
import SwiftUI

/// A place the sidebar leads to.
enum Destination: String, CaseIterable, Identifiable {
  case home, search, songs, albums, artists, playlists, servers

  static let browse: [Destination] = [.home, .search]
  static let library: [Destination] = [.songs, .albums, .artists, .playlists]
  /// Shown once there is an account on a music server.
  static let elsewhere: [Destination] = [.servers]

  var id: Self { self }

  var title: LocalizedStringResource {
    switch self {
    case .home: "Home"
    case .search: "Search"
    case .songs: "Songs"
    case .albums: "Albums"
    case .artists: "Artists"
    case .playlists: "Playlists"
    case .servers: "Music Server"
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
    case .servers: "server.rack"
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
    case .servers: "Sign in to your Navidrome, Jellyfin or other Subsonic server."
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
  /// An album, artist, playlist or genre on a music server.
  case server(ServerItem)
}

enum SettingsTab: String { case playback, folders, servers, telegram }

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
  /// Which music server is looked at, when there are several, and which part of it.
  var serverAccount: ServerAccount.ID?
  var serverSection = ServerSection.albums
}
