import MusixKit
import SwiftUI

/// Under the title of a playlist that mirrors a chat.
struct TelegramPlaylistControls: View {
  let playlist: Library.Playlist

  @Environment(Telegram.self) private var telegram
  @Environment(Navigation.self) private var navigation

  var body: some View {
    if telegram.account == nil {
      HStack(spacing: 12) {
        Button("Sign In…") { navigation.openSettings(at: .telegram) }.buttonStyle(.bordered)
        Text("Sign in to Telegram to play and refresh these songs.").foregroundStyle(.secondary)
      }
    } else {
      controls
    }
  }

  @ViewBuilder private var controls: some View {
    let source = telegram.sources.first { $0.key == playlist.telegramKey }
    let kept = playlist.tracks.count { telegram.offline[$0.id] != nil }
    HStack(spacing: 12) {
      if let source {
        if telegram.activities[source.id]?.isRunning == true {
          Button("Stop", systemImage: "xmark") { telegram.cancelRefresh(source) }
        } else {
          Button("Refresh", systemImage: "arrow.clockwise") { telegram.refresh(source) }
        }
      }
      Menu("More", systemImage: "ellipsis") {
        if let source { Button("Full Resync") { telegram.refresh(source, inFull: true) } }
        if kept < playlist.tracks.count {
          Button("Keep Offline") { Task { await telegram.keepOffline(playlist.tracks) } }
        }
        if kept > 0 {
          Button("Remove Offline Songs", role: .destructive) { Task { await telegram.stopKeeping(playlist.tracks) } }
        }
      }
      .menuStyle(.button)
      .menuIndicator(.hidden)
      .fixedSize()
      VStack(alignment: .leading) {
        if let source { TelegramStatus(source: source) }
        if kept > 0 {
          let ready = playlist.tracks.count { telegram.offline[$0.id] == .ready }
          Text("\(ready) of \(kept) offline")
        }
      }
      .font(.subheadline)
      .foregroundStyle(.secondary)
    }
    .labelStyle(.iconOnly)
    .buttonStyle(.bordered)
  }
}

/// Whether a song is on this Mac.
struct OfflineBadge: View {
  let state: TelegramSongs.Offline

  var body: some View {
    switch state {
    case .queued: image("clock", "Waiting to download")
    case .downloading: image("arrow.down.circle.dotted", "Downloading")
    case .ready: image("arrow.down.circle.fill", "Offline")
    case .failed: image("exclamationmark.circle", "Not downloaded")
    }
  }

  private func image(_ name: String, _ label: LocalizedStringKey) -> some View {
    Image(systemName: name).foregroundStyle(.secondary).help(label).accessibilityLabel(label)
  }
}

extension View {
  /// Looks for the cover of a Telegram song while the view is on the screen.
  func findsCover(of track: Track) -> some View { modifier(CoverFinder(track: track)) }

  /// Tells what happened to a song that was to be kept.
  func telegramNotice(_ telegram: Telegram) -> some View {
    let notice = telegram.notice
    return alert(
      "Couldn’t Keep Offline", isPresented: Binding { notice != nil } set: { if !$0 { telegram.notice = nil } }
    ) {
    } message: {
      switch notice {
      case .diskFull: Text("There isn’t enough free space on your Mac. Musix leaves 500 MB free.")
      case .gone(let title): Text("“\(title)” is no longer in its chat.")
      case .failed(let title, let error): Text("“\(title)”: \(error.text)")
      case nil: EmptyView()
      }
    }
  }
}

private struct CoverFinder: ViewModifier {
  let track: Track

  @Environment(Telegram.self) private var telegram

  func body(content: Content) -> some View {
    content.task(id: track.id) {
      guard case .telegram = track.origin else { return }
      // What only flies past is not worth a request.
      try? await Task.sleep(for: .milliseconds(150))
      if !Task.isCancelled { await telegram.findCover(of: track) }
    }
  }
}
