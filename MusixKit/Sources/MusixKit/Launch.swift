import Foundation

/// How this process was asked to run, settled before anything is read or written.
public struct Launch: Sendable, Equatable {
  public let profile: Profile
  /// `--smoke-test`: exercise the running app, then exit with 0 only if everything worked.
  public let isSmokeTest: Bool
  /// `--smoke-search=<words>`: the smoke test also searches YouTube Music for them. The only part that goes online.
  ///
  /// One argument, because AppKit takes a word of its own for a file to open, and then opens no window.
  public let smokeSearch: String?
  /// `--smoke-play`: and plays the first song found, muted, from its start to its end, until the next one starts. Takes
  /// as long as the song does, and downloads both.
  public let isSmokePlaying: Bool

  /// `--page=<name>`, `--appearance=light` or `dark`, `--window=<width>x<height>`, `--queue`, `--play`: how the app starts, to look at and measure
  /// it without a click.
  public let page: String?
  public let appearance: String?
  public let windowSize: CGSize?
  public let showsQueue: Bool
  public let isPlaying: Bool

  /// Where a library of 0.19.x may be taken over from, when this profile has none of its own yet.
  ///
  /// An isolated run takes none unless `MUSIX_IMPORT_FROM` names a copy (with `data`, `cache` and `settings.plist` in
  /// it), or is `0.19` for the real one, which is only read.
  public let importSource: LegacyFolders?

  /// Started by Xcode to run the unit tests in, so it does nothing of its own.
  public let isTestHost: Bool

  public enum Refusal: Error, Equatable, CustomStringConvertible {
    case needsProfile
    case unsafeProfile(String, overlaps: String)

    public var description: String {
      switch self {
      case .needsProfile:
        "MUSIX_PROFILE is not set, so this test run would use the real library"
      case .unsafeProfile(let profile, let real):
        "MUSIX_PROFILE \(profile) overlaps the real \(real)"
      }
    }
  }

  /// - Parameter needsProfile: true for a build made for tests, which must never open the real library.
  /// - Throws: `Refusal` when the run could reach a real library it has no business with.
  public init(
    arguments: [String], environment: [String: String], needsProfile: Bool, folders: UserFolders = .current
  ) throws(Refusal) {
    isSmokeTest = arguments.contains("--smoke-test")
    isSmokePlaying = arguments.contains("--smoke-play")
    isTestHost = environment["XCTestConfigurationFilePath"] != nil
    func value(_ name: String) -> String? {
      arguments.first { $0.hasPrefix("--\(name)=") }.map { String($0.dropFirst(name.count + 3)) }.flatMap { $0.isEmpty ? nil : $0 }
    }
    smokeSearch = value("smoke-search")
    page = value("page")
    appearance = value("appearance")
    let sides = value("window")?.split(separator: "x").compactMap { Double($0) } ?? []
    windowSize = sides.count == 2 ? CGSize(width: sides[0], height: sides[1]) : nil
    showsQueue = arguments.contains("--queue")
    isPlaying = arguments.contains("--play")
    guard let path = environment["MUSIX_PROFILE"], !path.isEmpty else {
      if needsProfile || isSmokeTest { throw .needsProfile }
      profile = Profile(in: folders)
      importSource = LegacyFolders(in: folders)
      return
    }
    let root = URL(filePath: path, directoryHint: .isDirectory).absoluteURL
    if let real = folders.protected.first(where: { overlaps(root, $0) }) {
      throw .unsafeProfile(path, overlaps: real.path(percentEncoded: false))
    }
    profile = Profile(isolatedAt: root)
    importSource =
      switch environment["MUSIX_IMPORT_FROM"] {
      case nil, "": nil
      case "0.19": LegacyFolders(in: folders)
      case let copy?: LegacyFolders(copyAt: URL(filePath: copy, directoryHint: .isDirectory).absoluteURL)
      }
  }
}
