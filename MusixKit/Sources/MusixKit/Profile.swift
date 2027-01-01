import Foundation

/// Where Musix keeps what it writes.
///
/// Normally that is its own folders in Application Support and Caches. With `MUSIX_PROFILE` naming a directory,
/// everything goes under it instead, which is how the app is launched and tested without touching a real library.
public struct Profile: Sendable, Equatable {
  /// The directory `MUSIX_PROFILE` named, or nil for the user's own profile.
  public let root: URL?
  public let data: URL
  public let cache: URL

  public var isIsolated: Bool { root != nil }

  public init(isolatedAt root: URL) {
    self.root = root
    data = root.appending(path: "data", directoryHint: .isDirectory)
    cache = root.appending(path: "cache", directoryHint: .isDirectory)
  }

  public init(in folders: UserFolders) {
    root = nil
    data = folders.applicationSupport.appending(path: "Musix", directoryHint: .isDirectory)
    cache = folders.caches.appending(path: "Musix", directoryHint: .isDirectory)
  }
}

/// The user's own folders, as a value so that tests can name others.
public struct UserFolders: Sendable, Equatable {
  public let applicationSupport: URL
  public let caches: URL
  public let preferences: URL

  public init(applicationSupport: URL, caches: URL, preferences: URL) {
    self.applicationSupport = applicationSupport
    self.caches = caches
    self.preferences = preferences
  }

  /// Not derived from `$HOME`, which the system's own lookups do not follow either.
  public static var current: UserFolders {
    UserFolders(
      applicationSupport: .applicationSupportDirectory,
      caches: .cachesDirectory,
      preferences: .libraryDirectory.appending(path: "Preferences", directoryHint: .isDirectory))
  }

  /// What an isolated run must stay clear of: this app's folders, those of the 0.19.x app (which called itself
  /// Sung on disk), and the preferences of both.
  public var protected: [URL] {
    [applicationSupport, caches].flatMap { parent in
      ["Musix", "Sung"].map { parent.appending(path: $0, directoryHint: .isDirectory) }
    } + [preferences]
  }
}
