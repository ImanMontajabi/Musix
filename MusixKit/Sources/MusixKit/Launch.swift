import Foundation

/// How this process was asked to run, settled before anything is read or written.
public struct Launch: Sendable, Equatable {
  public let profile: Profile
  /// `--smoke-test`: exercise the running app, then exit with 0 only if everything worked.
  public let isSmokeTest: Bool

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
    guard let path = environment["MUSIX_PROFILE"], !path.isEmpty else {
      if needsProfile || isSmokeTest { throw .needsProfile }
      profile = Profile(in: folders)
      return
    }
    let root = URL(filePath: path, directoryHint: .isDirectory).absoluteURL
    if let real = folders.protected.first(where: { overlaps(root, $0) }) {
      throw .unsafeProfile(path, overlaps: real.path(percentEncoded: false))
    }
    profile = Profile(isolatedAt: root)
  }
}
