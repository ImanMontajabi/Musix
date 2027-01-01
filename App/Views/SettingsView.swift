import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
  @Bindable var navigation: Navigation

  var body: some View {
    TabView(selection: $navigation.settingsTab) {
      Tab("Playback", systemImage: "play.circle", value: .playback) { PlaybackSettings() }
      Tab("Music Folders", systemImage: "folder", value: .folders) { FolderSettings() }
      Tab("Music Servers", systemImage: "server.rack", value: .servers) { ServerSettings() }
      Tab("Telegram", systemImage: "paperplane", value: .telegram) { TelegramSettings() }
    }
    .frame(width: 560, height: 440)
  }
}

private struct PlaybackSettings: View {
  @Environment(Player.self) private var player

  var body: some View {
    let crossfade = player.settings.crossfade
    Form {
      Section {
        LabeledContent("Crossfade") {
          HStack {
            Slider(value: Binding { crossfade } set: { player.setCrossfade($0.rounded()) }, in: 0...12)
              .labelsHidden()
            Text(crossfade == 0 ? String(localized: "Off") : Duration.seconds(crossfade).formatted(.units(width: .abbreviated)))
              .monospacedDigit()
              .frame(width: 48, alignment: .trailing)
          }
        }
      } footer: {
        Text("Without crossfade, songs follow each other without a gap.").foregroundStyle(.secondary)
      }
      Section {
        Toggle(
          "Pause when headphones are disconnected",
          isOn: Binding { player.settings.pausesWhenOutputIsLost } set: { player.setPausesWhenOutputIsLost($0) })
      }
    }
    .formStyle(.grouped)
  }
}

private struct FolderSettings: View {
  @Environment(LibraryModel.self) private var library
  @Environment(FoldersModel.self) private var folders
  @State private var isChoosing = false

  var body: some View {
    Form {
      Section {
        ForEach(library.library.folders, id: \.self) { folder in
          HStack {
            Label(folder, systemImage: "folder").lineLimit(1).truncationMode(.middle)
            Spacer()
            Button("Remove", systemImage: "minus.circle") { folders.remove(folder) }
              .labelStyle(.iconOnly)
              .buttonStyle(.borderless)
              .disabled(folders.isBusy)
          }
        }
        HStack {
          Button("Add Folder…") { isChoosing = true }
          Button("Look for Changes") { Task { await folders.rescan() } }
            .disabled(library.library.folders.isEmpty)
          Spacer()
          FolderState(state: folders.state)
        }
        .disabled(folders.isBusy)
      } footer: {
        Text("Removing a folder takes its songs out of Musix. The files stay where they are.")
          .foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
    .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
      if let urls = try? result.get() { Task { await folders.add(urls) } }
    }
  }
}

private struct FolderState: View {
  let state: FoldersModel.State

  var body: some View {
    switch state {
    case .idle: EmptyView()
    case .looking: ProgressView().controlSize(.small)
    case .reading(let done, let total): Text("\(done) of \(total)").monospacedDigit().foregroundStyle(.secondary)
    case .failed(let message): Text(message).foregroundStyle(.red).lineLimit(2)
    }
  }
}
