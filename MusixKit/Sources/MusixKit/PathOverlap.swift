import Foundation

/// Whether two locations are the same, or one holds the other, as the file system sees it.
///
/// Comparing paths alone is not enough: `/tmp` is a link, the disk ignores case, and `/System/Volumes/Data/Users` is
/// `/Users` under another name. So every folder on the way is compared by identity too. A location that does not
/// exist yet is judged by its nearest existing parent and the names below it.
func overlaps(_ a: URL, _ b: URL) -> Bool {
  let first = Location(a), second = Location(b)
  return first.holds(second) || second.holds(first)
}

private struct Location {
  /// The canonical path in lower case, one element per component.
  let components: [String]
  /// The identity of the location itself, when it exists.
  let identity: FileIdentity?
  /// The identities of the location and of every folder above it that exists.
  let lineage: Set<FileIdentity>

  init(_ url: URL) {
    var existing = url.absoluteURL.standardizedFileURL
    var missing: [String] = []
    while FileIdentity(path: existing.path(percentEncoded: false)) == nil, existing.pathComponents.count > 1 {
      missing.insert(existing.lastPathComponent, at: 0)
      existing.deleteLastPathComponent()
    }
    let canonical = Self.canonical(existing.path(percentEncoded: false))
    components = (canonical.pathComponents + missing).map { $0.lowercased() }
    identity = missing.isEmpty ? FileIdentity(path: canonical.path(percentEncoded: false)) : nil

    var found: Set<FileIdentity> = []
    var folder = canonical
    while true {
      if let id = FileIdentity(path: folder.path(percentEncoded: false)) { found.insert(id) }
      if folder.pathComponents.count <= 1 { break }
      folder.deleteLastPathComponent()
    }
    lineage = found
  }

  func holds(_ other: Location) -> Bool {
    if other.components.starts(with: components) { return true }
    guard let identity else { return false }
    return other.lineage.contains(identity)
  }

  private static func canonical(_ path: String) -> URL {
    guard let resolved = realpath(path, nil) else { return URL(filePath: path) }
    defer { free(resolved) }
    return URL(filePath: String(cString: resolved))
  }
}

private struct FileIdentity: Hashable {
  let device: dev_t
  let inode: ino_t

  init?(path: String) {
    var info = stat()
    guard stat(path, &info) == 0 else { return nil }
    device = info.st_dev
    inode = info.st_ino
  }
}
