import Foundation
import MusixKit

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
