import Foundation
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
    player = Player(
      engine: AudioEngine(), files: LocalSongFiles(), library: library,
      settingsFile: SettingsFile(profile: launch.profile))
    nowPlaying = NowPlaying(player: player, images: images)
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    helpers = HelperBridge(
      payload: HelperPayload(resources: resources), profile: launch.profile, version: version,
      network: network)
    let catalogue = Catalogue(bridge: helpers)
    self.catalogue = catalogue
    search = SearchModel { try await catalogue.search($0, for: $1) }
  }

  /// Everything as it was left last time.
  func open() async {
    await library.open()
    await player.restore()
  }

  func close() async {
    await player.close()
    await library.flush()
    nowPlaying.stop()
  }
}
