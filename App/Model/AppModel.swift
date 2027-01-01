import AppKit
import MusixKit

/// What the whole app shares. The pages take the parts they use, not this.
@MainActor
final class AppModel {
  let launch: Launch
  let navigation = Navigation()
  let helpers: HelperBridge
  let catalogue: Catalogue
  let search: SearchModel
  let library: LibraryModel
  let folders: FoldersModel
  let player: Player
  let nowPlaying: NowPlaying
  /// What `AsyncImage` loads covers with: through the app's network settings, and cached in the profile.
  let images: URLSession

  init(launch: Launch, resources: URL = Bundle.main.resourceURL ?? Bundle.main.bundleURL) {
    self.launch = launch
    let network = NetworkSettings.system
    let configuration = network.sessionConfiguration()
    configuration.urlCache = URLCache(
      memoryCapacity: 32 << 20, diskCapacity: 256 << 20, directory: launch.profile.cache.appending(path: "images"))
    library = LibraryModel(profile: launch.profile, importSource: launch.importSource)
    images = URLSession(configuration: configuration)
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    helpers = HelperBridge(
      payload: HelperPayload(resources: resources), profile: launch.profile, version: version,
      network: network)
    let catalogue = Catalogue(bridge: helpers)
    self.catalogue = catalogue
    folders = FoldersModel(library: library, folders: MusicFolders(bridge: helpers, profile: launch.profile))
    player = Player(
      engine: AudioEngine(), files: AllSongFiles(store: SongStore(profile: launch.profile, catalogue: catalogue, network: network)),
      library: library, settingsFile: SettingsFile(profile: launch.profile))
    nowPlaying = NowPlaying(player: player, images: images)
    search = SearchModel { try await catalogue.search($0, for: $1) }
  }

  /// Everything as it was left last time.
  func open() async {
    await library.open()
    await player.restore()
  }

  /// The page and the looks this run was asked for.
  func openWindow() async {
    switch launch.appearance {
    case "light": NSApp.appearance = NSAppearance(named: .aqua)
    case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
    default: break
    }
    navigation.showsQueue = launch.showsQueue
    if launch.isPlaying { player.play() }
    guard let page = launch.page else { return }
    if let destination = Destination(rawValue: page) {
      navigation.selection = destination
    } else if page == "album", let album = library.shelves.albums.first {
      navigation.selection = .albums
      // The stack forgets what is on it while it takes up another root.
      try? await Task.sleep(for: .milliseconds(300))
      navigation.path = [.album(album.id)]
    } else if page == "playlist", let playlist = library.library.playlists.last {
      navigation.selection = .playlists
      try? await Task.sleep(for: .milliseconds(300))
      navigation.path = [.playlist(playlist.id)]
    }
  }

  func close() async {
    await player.close()
    await library.flush()
    nowPlaying.stop()
  }
}
