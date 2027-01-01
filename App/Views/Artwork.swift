import SwiftUI

/// A cover, or a note where there is none.
struct Artwork: View {
  let url: URL?
  var cornerRadius: CGFloat = 6

  var body: some View {
    // The square comes from here: a cover is whatever shape its file is.
    Color.clear
      .aspectRatio(1, contentMode: .fit)
      .overlay {
        AsyncImage(url: url) { image in
          image.resizable().aspectRatio(contentMode: .fill)
        } placeholder: {
          Rectangle().fill(.quaternary).overlay { Image(systemName: "music.note").foregroundStyle(.tertiary) }
        }
      }
      .clipShape(.rect(cornerRadius: cornerRadius))
      .accessibilityHidden(true)
  }
}

extension Duration {
  /// "2:56", and "1:02:03" from an hour on.
  var trackLength: String {
    formatted(.time(pattern: self < .seconds(3600) ? .minuteSecond : .hourMinuteSecond))
  }
}
