import CryptoKit
import Foundation

public enum ServerKind: String, Codable, Sendable, CaseIterable, Identifiable {
  /// Also Navidrome, Gonic, Airsonic and everything else that speaks its language.
  case subsonic
  case jellyfin

  public var id: Self { self }
  public var name: String { self == .subsonic ? "Subsonic" : "Jellyfin" }
}

/// Something that must not end up in a log: whatever prints it prints dots.
struct Secret: Codable, Sendable, Hashable, CustomStringConvertible, CustomReflectable {
  let value: String

  init(_ value: String) { self.value = value }
  init(from decoder: any Decoder) throws { value = try decoder.singleValueContainer().decode(String.self) }
  func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(value)
  }
  var description: String { "•••" }
  var customMirror: Mirror { Mirror(reflecting: "•••") }
}

/// An account on a music server.
public struct ServerAccount: Codable, Sendable, Hashable, Identifiable {
  /// The one 0.19.x gave it, so that the songs of an imported library find their server again.
  public let id: String
  public let kind: ServerKind
  public let address: String
  public let username: String
  /// Jellyfin's own id for the person.
  let user: String
  /// What the server lets this Mac in with. Never the password: for Subsonic that is a hash of it with `salt`.
  let token: Secret
  let salt: String
  /// Tells this Mac from the person's other devices.
  let device: String
  /// The server takes its parameters in the body too, where there is room for thousands of songs.
  var takesForms = false

  /// The music folder that is shown, or nil for all.
  public var folder: String?
  /// In kbit/s, or 0 for the songs as they are.
  public var bitrate = 0
  /// Tells the server what is played, for its history and play counts.
  public var reportsPlays = true

  public static let bitrates = [0, 320, 192, 128]

  init(
    kind: ServerKind, address: String, username: String, user: String, token: String, salt: String = "",
    device: String = ""
  ) {
    id = Self.hash(address + "\n" + (kind == .subsonic ? username : user))
    self.kind = kind
    self.address = address
    self.username = username
    self.user = user
    self.token = Secret(token)
    self.salt = salt
    self.device = device
  }

  /// Sent over the network in the clear.
  public var isUnencrypted: Bool { address.hasPrefix("http:") }
  public var host: String { URL(string: address)?.host() ?? address }

  static func hash(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  /// The address as the person typed it, made into the one requests are built on.
  static func normalised(_ text: String, for kind: ServerKind) throws -> String {
    let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard var parts = URLComponents(string: typed.contains("://") ? typed : "https://" + typed),
      let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme), let host = parts.host, !host.isEmpty,
      parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil
    else { throw ServerError.badAddress }
    parts.scheme = scheme
    parts.host = host.lowercased()
    while parts.path.hasSuffix("/") { parts.path.removeLast() }
    if kind == .subsonic, parts.path.hasSuffix("/rest") { parts.path.removeLast("/rest".count) }
    guard let address = parts.string else { throw ServerError.badAddress }
    return address
  }
}

public enum ServerError: Error, Equatable {
  /// Not something that can be the address of a server.
  case badAddress
  case wrongPassword
  /// What let this Mac in does not any more.
  case signedOut
  /// The account this song belongs to is not signed in.
  case noAccount
  case notAllowed
  case gone
  /// There is something at this address, but not such a server.
  case notThisKind
  /// It sends requests on to another address, which would then get the secrets too.
  case movedElsewhere
  case certificate
  case unreachable
  /// macOS keeps the app away from the local network, or there is no network.
  case noNetwork
  case tooLarge
  /// A playlist is not any more what was on the screen.
  case playlistChanged
  /// What the server itself says.
  case failed(String)
}
