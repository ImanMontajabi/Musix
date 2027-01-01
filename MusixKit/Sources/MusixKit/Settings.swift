import Foundation

/// What the user has set, kept in `<data>/settings.json` so that an isolated run has its own.
public struct Settings: Codable, Sendable, Equatable {
  public var volume = 1.0
  /// In seconds, 0 for none.
  public var crossfade = 0.0
  public var repeats = PlayQueue.Repeats.off
  public var isShuffled = false
  public var pausesWhenOutputIsLost = false

  public init() {}

  /// Whatever is missing or unusable keeps its default, so that no settings file can stop the app.
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    func read<Value: Decodable>(_ key: CodingKeys, into value: inout Value) {
      if let found = try? values.decode(Value.self, forKey: key) { value = found }
    }
    read(.volume, into: &volume)
    read(.crossfade, into: &crossfade)
    read(.repeats, into: &repeats)
    read(.isShuffled, into: &isShuffled)
    read(.pausesWhenOutputIsLost, into: &pausesWhenOutputIsLost)
    clamp()
  }

  /// From the settings of 0.19.x, which came along with its library.
  init(legacy: [String: Any]) {
    volume = legacy["volume"] as? Double ?? volume
    crossfade = (legacy["crossfadeSeconds"] as? NSNumber)?.doubleValue ?? crossfade
    isShuffled = legacy["shuffle"] as? Bool ?? isShuffled
    pausesWhenOutputIsLost = legacy["pauseOnDisconnect"] as? Bool ?? pausesWhenOutputIsLost
    switch (legacy["repeat"] as? NSNumber)?.intValue {
    case 1: repeats = .all
    case 2: repeats = .one
    default: break
    }
    clamp()
  }

  private mutating func clamp() {
    volume = volume.isFinite ? min(max(0, volume), 1) : 1
    crossfade = crossfade.isFinite ? min(max(0, crossfade), 12) : 0
  }
}

public struct SettingsFile: Sendable {
  private let data: URL
  private var url: URL { data.appending(path: "settings.json") }

  public init(profile: Profile) { data = profile.data }

  public func load() -> Settings {
    if let saved = try? Data(contentsOf: url) { return (try? JSONDecoder().decode(Settings.self, from: saved)) ?? Settings() }
    guard let old = try? Data(contentsOf: data.appending(path: "imported/settings.plist")),
      let legacy = try? PropertyListSerialization.propertyList(from: old, format: nil) as? [String: Any]
    else { return Settings() }
    return Settings(legacy: legacy)
  }

  public func save(_ settings: Settings) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    try PrivateFile.write(try encoder.encode(settings), to: url)
  }
}
