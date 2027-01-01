import MusixKit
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
        if let url, Servers.isReference(url) { ServerPicture(reference: url) } else { Picture(url: url) }
      }
      .clipShape(.rect(cornerRadius: cornerRadius))
      .accessibilityHidden(true)
  }
}

private struct Picture: View {
  let url: URL?

  var body: some View {
    AsyncImage(url: url) { image in
      image.resizable().aspectRatio(contentMode: .fill)
    } placeholder: {
      Rectangle().fill(.quaternary).overlay { Image(systemName: "music.note").foregroundStyle(.tertiary) }
    }
  }
}

/// A cover on a music server, which is fetched with the account's secret and then shown as a file.
private struct ServerPicture: View {
  let reference: URL

  @Environment(Servers.self) private var servers: Servers?
  @State private var found: (reference: URL, file: URL?)?

  var body: some View {
    Picture(url: found?.reference == reference ? found?.file : nil)
      .task(id: reference) { found = (reference, await servers?.cover(reference)) }
  }
}

extension Duration {
  /// "2:56", and "1:02:03" from an hour on.
  var trackLength: String {
    formatted(.time(pattern: self < .seconds(3600) ? .minuteSecond : .hourMinuteSecond))
  }
}
