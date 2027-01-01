import Foundation
import MusixKit

extension StreamError {
  /// What the person is told.
  var text: String {
    switch self {
    case .refused: String(localized: "The server refused to send it. Try again.")
    case .lost: String(localized: "The connection was lost.")
    case .noSpace: String(localized: "There isn’t enough free space on your Mac.")
    case .changed, .cancelled, .notStreamable: String(localized: "It broke off. Try again.")
    }
  }
}

extension TelegramError {
  /// What the person is told.
  var text: String {
    switch self {
    case .unavailable: String(localized: "This build of Musix has no Telegram support.")
    case .signedOut: String(localized: "Sign in to Telegram in Settings first.")
    case .noReply: String(localized: "Telegram didn’t answer. Try again.")
    case .gone(let message), .failed(let message): message
    }
  }
}

extension ServerError {
  /// What the person is told.
  var text: String {
    switch self {
    case .badAddress: String(localized: "This isn’t the address of a server. It looks like https://music.example.com.")
    case .wrongPassword: String(localized: "The username or password is wrong.")
    case .signedOut: String(localized: "The server has signed you out. Sign in again in Settings.")
    case .noAccount: String(localized: "Sign in to this song’s server in Settings first.")
    case .notAllowed: String(localized: "Your account on the server isn’t allowed to do this.")
    case .gone: String(localized: "It is no longer on the server.")
    case .notThisKind: String(localized: "There is no server of this kind at this address.")
    case .movedElsewhere: String(localized: "The server sends Musix on to another address. Use that one instead.")
    case .certificate: String(localized: "The server’s certificate can’t be trusted.")
    case .unreachable: String(localized: "The server can’t be reached. Check the address and your connection.")
    case .noNetwork:
      String(
        localized:
          "There is no connection. For a server at home, allow Musix in System Settings → Privacy & Security → Local Network.")
    case .tooLarge: String(localized: "This is too much for one request to the server. Try fewer songs.")
    case .playlistChanged: String(localized: "The playlist has changed on the server in the meantime. Nothing was changed.")
    case .failed(let message):
      message.isEmpty ? String(localized: "The server couldn’t do this.") : message
    }
  }
}

extension HelperError {
  /// What the person is told.
  var text: String {
    switch self {
    case .notInstalled: String(localized: "This build of Musix has no YouTube support.")
    case .timedOut: String(localized: "Connection timed out. Try again.")
    case .noReply: String(localized: "The YouTube helper didn’t answer. Try again.")
    case .tooLarge: String(localized: "This recording is too long to play.")
    case .failed(let message): message
    }
  }
}
