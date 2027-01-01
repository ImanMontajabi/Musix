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
  let telegram: Telegram
  let servers: Servers
  let player: Player
  let nowPlaying: NowPlaying
  let listening: ListeningReporter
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
    let servers = Servers(profile: launch.profile, version: version, network: network)
    self.servers = servers
    // The player needs Telegram's songs, and Telegram the player's queue.
    weak var queue: Player?
    telegram = Telegram(
      bridge: helpers, profile: launch.profile, credentials: Self.telegramCredentials,
      shelf: .init(
        change: { [library] body in
          var answer: Bool?
          library.change { answer = body(&$0) }
          return answer
        }, updateQueue: { queue?.update($0) }))
    player = Player(
      engine: AudioEngine(),
      files: AllSongFiles(
        store: SongStore(profile: launch.profile, catalogue: catalogue, network: network), telegram: telegram.songs,
        servers: servers.songs),
      library: library, settingsFile: SettingsFile(profile: launch.profile))
    queue = player
    nowPlaying = NowPlaying(player: player, images: images, servers: servers)
    listening = ListeningReporter(player: player) { servers.report($0, of: $1) }
    search = SearchModel { try await catalogue.search($0, for: $1) }
  }

  /// Put there by scripts/build-release.sh. A build made by Xcode alone takes them from its environment.
  private static var telegramCredentials: TelegramCredentials? {
    let environment = ProcessInfo.processInfo.environment
    func value(_ key: String, _ variable: String) -> String? {
      Bundle.main.object(forInfoDictionaryKey: key) as? String ?? environment[variable]
    }
    return TelegramCredentials(
      id: value("MusixTelegramAPIID", "MUSIX_TELEGRAM_API_ID"),
      hash: value("MusixTelegramAPIHash", "MUSIX_TELEGRAM_API_HASH"))
  }

  /// Everything as it was left last time.
  func open() async {
    await library.open()
    // Before the player, which may be asked for a song of theirs at once.
    await servers.start()
    await player.restore()
    listening.start()
    await telegram.start()
  }

  /// The page and the looks this run was asked for.
  func openWindow() async {
    switch launch.appearance {
    case "light": NSApp.appearance = NSAppearance(named: .aqua)
    case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
    default: break
    }
    // Not smaller than a person could drag it.
    if let size = launch.windowSize, let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) {
      window.setContentSize(
        NSSize(width: max(size.width, window.contentMinSize.width), height: max(size.height, window.contentMinSize.height)))
    }
    navigation.showsQueue = launch.showsQueue
    if launch.isPlaying { player.play() }
    guard let page = launch.page else { return }
    if page.hasPrefix("settings-"), let tab = SettingsTab(rawValue: String(page.dropFirst("settings-".count))) {
      navigation.openSettings(at: tab)
      return
    }
    if let destination = Destination(rawValue: page) {
      navigation.selection = destination
    } else if page.hasPrefix("servers-"), let section = ServerSection(rawValue: String(page.dropFirst("servers-".count))) {
      navigation.serverSection = section
      navigation.selection = .servers
    } else if page == "album", let album = library.shelves.albums.first {
      navigation.selection = .albums
      // The stack forgets what is on it while it takes up another root.
      try? await Task.sleep(for: .milliseconds(300))
      navigation.path = [.album(album.id)]
    } else if page == "server-playlist", let account = servers.accounts.first?.id {
      navigation.selection = .servers
      guard let page = try? await servers.browse(.playlists, on: account), let playlist = page.items.first else { return }
      navigation.path = [.server(playlist)]
    } else if page == "playlist", let playlist = library.library.playlists.last {
      navigation.selection = .playlists
      try? await Task.sleep(for: .milliseconds(300))
      navigation.path = [.playlist(playlist.id)]
    }
  }

  func close() async {
    listening.stop()
    await player.close()
    await servers.finishReports()
    await library.flush()
    nowPlaying.stop()
  }
}
