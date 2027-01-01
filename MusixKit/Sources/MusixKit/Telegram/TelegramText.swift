import Foundation

/// What a Telegram song's title and artist say once the channel's own marketing is taken off them. Channels append
/// "@name", "t.me/…" links and "Join @name", and a document's title is its file name. "Song | @channel" is nobody's
/// track: cleaned, a library is readable and lyrics and scrobbles find the song.
enum TelegramText {
  /// A handle or a link, with the word that only ever points at a channel in front of it.
  private static let promo =
    #"(?:(?<!\w)(?:join|follow|subscribe(?:\s+to)?|via|channel)\s*[:：]?\s*|🆔\s*[:：]?\s*)?"#
    + #"(?:(?<![\w.@])@\w{3,}|(?:https?://|www\.)[^\s\]\)\}|,;]+|(?<![\w.])(?:t|telegram)\.me/[^\s\]\)\}|,;]+)"#
  /// A bracket with nothing else in it: "[ @name ]", "(t.me/music)", "【@a | @b】".
  private static let wrapped = regex(
    #"[\[\(\{【（]\s*"# + promo + #"(?:\s*[|,&/·•-]\s*"# + promo + #")*\s*[\]\)\}】）]"#)
  private static let bare = regex(promo)
  private static let fileExtension = regex(#"\.(?:mp3|flac|m4a|ogg|opus|wav|aac|wma|alac|aiff?|ape)$"#)
  private static let emptyBrackets = regex(#"[\[\(\{【（]\s*[\]\)\}】）]"#)
  private static let pipes = regex(#"\s*\|(?:\s*\|)+\s*"#)
  private static let spaces = regex(#"\s+"#)
  private static let number = regex(#"^\d{1,3}[.)]?$"#)
  private static let edges = CharacterSet(charactersIn: " \t|-–—•·~:,/")

  private static func regex(_ pattern: String) -> NSRegularExpression {
    // The patterns are fixed, and the tests use every one.
    try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .useUnicodeWordBoundaries])
  }

  private static func replace(_ regex: NSRegularExpression, in text: String, with new: String = "") -> String {
    regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: new)
  }

  /// Brackets that belong to the music, such as "(feat. …)" or "(TMC & BLH Remix)", stay.
  static func withoutPromo(_ text: String) -> String {
    let before = replace(fileExtension, in: text.trimmingCharacters(in: .whitespacesAndNewlines))
    var text = replace(bare, in: replace(wrapped, in: before))
    guard text != before else { return before.trimmingCharacters(in: .whitespacesAndNewlines) }
    text = replace(emptyBrackets, in: text)
    text = replace(pipes, in: text, with: " | ")
    return replace(spaces, in: text, with: " ").trimmingCharacters(in: edges)
  }

  /// As they should be shown. With no performer known, "Artist - Title" is split into its two parts.
  static func clean(title: String, artist: String) -> (title: String, artist: String) {
    let shown = withoutPromo(title)
    var artist = withoutPromo(artist)
    if ["telegram audio", "unknown", "unknown artist", "<unknown>"].contains(artist.lowercased()) { artist = "" }
    guard !shown.isEmpty else {
      // All promo: better what the message said than no title.
      let said = replace(fileExtension, in: title.trimmingCharacters(in: .whitespacesAndNewlines))
      return (said.isEmpty ? "Untitled" : said, artist)
    }
    guard artist.isEmpty,
      let separator = [" - ", " – "].compactMap({ shown.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound })
    else { return (shown, artist) }
    let left = shown[..<separator.lowerBound].trimmingCharacters(in: .whitespaces)
    let right = shown[separator.upperBound...].trimmingCharacters(in: .whitespaces)
    // "01 - Title" has a track number there, not an artist.
    let isNumber = number.firstMatch(in: left, range: NSRange(left.startIndex..., in: left)) != nil
    return left.isEmpty || right.isEmpty || isNumber ? (shown, "") : (right, left)
  }
}
