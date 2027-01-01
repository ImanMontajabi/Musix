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
