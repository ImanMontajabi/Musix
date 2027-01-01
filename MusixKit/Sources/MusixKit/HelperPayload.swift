import Foundation

/// What the app carries for its helpers: the scripts, a Python with the resolver's packages, and ffmpeg.
/// `scripts/bundle-payload.sh` puts it in the bundle.
public struct HelperPayload: Sendable, Equatable {
  let scripts: URL
  let runtime: URL
  let ffmpeg: URL

  public init(resources: URL) {
    scripts = resources.appending(path: "helper", directoryHint: .isDirectory)
    runtime = resources.appending(path: "runtime", directoryHint: .isDirectory)
    ffmpeg = resources.appending(path: "ffmpeg", directoryHint: .isDirectory)
  }

  /// A build made by Xcode alone carries none of it.
  public var isPresent: Bool { identity != nil }

  /// Changes whenever the runtime that ships does.
  var identity: String? { Self.identity(of: runtime) }

  static func identity(of runtime: URL) -> String? {
    guard FileManager.default.isExecutableFile(atPath: python(in: runtime).path(percentEncoded: false)) else {
      return nil
    }
    return try? String(contentsOf: runtime.appending(path: ".musix-payload"), encoding: .utf8)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static func python(in runtime: URL) -> URL { runtime.appending(path: "bin/python3") }
}

/// The environment of every helper process. Nothing else builds one.
///
/// It inherits nothing: an app opened from Finder has a bare environment and one started from a terminal does not,
/// and for three releases of 0.1x that difference hid a bug from every test. Here both get the same.
struct HelperEnvironment: Sendable, Equatable {
  var network: NetworkSettings
  let payload: HelperPayload
  let version: String

  var variables: [String: String] {
    let fixed = [
      "HOME": URL.homeDirectory.path(percentEncoded: false),
      "TMPDIR": URL.temporaryDirectory.path(percentEncoded: false),
      "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
      "LANG": "en_US.UTF-8",
      "MUSIX_VERSION": version,
      // The helpers are shared with 0.19.x, which gave this its name.
      "SUNG_FFMPEG_DIR": payload.ffmpeg.path(percentEncoded: false),
      "PYTHONUTF8": "1",
      // Writing bytecode into the bundle would break its signature, and packages installed by the user for another
      // Python have no business here.
      "PYTHONDONTWRITEBYTECODE": "1",
      "PYTHONNOUSERSITE": "1",
      "PIP_CONFIG_FILE": "/dev/null",
      "PIP_DISABLE_PIP_VERSION_CHECK": "1",
    ]
    return fixed.merging(network.environment) { $1 }
  }
}
