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
    isTestHost = environment["XCTestConfigurationFilePath"] != nil
    smokeSearch = arguments.compactMap { $0.wholeMatch(of: /--smoke-search=(.+)/)?.1 }.first.map(String.init)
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
