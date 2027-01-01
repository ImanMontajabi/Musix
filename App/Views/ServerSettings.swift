import MusixKit
import SwiftUI

/// The accounts on music servers.
struct ServerSettings: View {
  @Environment(Servers.self) private var servers
  @State private var isAdding = false

  var body: some View {
    Form {
      ForEach(servers.accounts) { ServerAccountSection(account: $0) }
      Section {
        Button("Add a Server…") { isAdding = true }
      } footer: {
        Text(
          "Navidrome, Jellyfin and everything that speaks Subsonic’s language. Musix never keeps your password, only what the server gives for it, in a file only you can read."
        )
        .foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
    .sheet(isPresented: $isAdding) { ServerSignIn() }
  }
}

private struct ServerAccountSection: View {
  let account: ServerAccount

  @Environment(Servers.self) private var servers
  @State private var folders: [ServerFolder] = []
  @State private var isAsking = false

  var body: some View {
    Section {
      LabeledContent {
        Button("Sign Out…") { isAsking = true }
      } label: {
        Text(account.host)
        Text("\(account.username) · \(account.kind.name)")
      }
      if folders.count > 1 {
        Picker("Show music from", selection: Binding { account.folder } set: { servers.setFolder($0, of: account.id) }) {
          Text("All folders").tag(String?.none)
          ForEach(folders) { Text($0.name).tag(String?.some($0.id)) }
        }
      }
      Picker("Quality", selection: Binding { account.bitrate } set: { servers.setBitrate($0, of: account.id) }) {
        ForEach(ServerAccount.bitrates, id: \.self) { bitrate in
          if bitrate == 0 { Text("Original").tag(0) } else { Text("\(bitrate) kbit/s").tag(bitrate) }
        }
      }
      if account.bitrate != 0 {
        Text("The server converts each song first, so it downloads completely before it starts.")
          .foregroundStyle(.secondary)
      }
      Toggle(
        "Tell the server what I play",
        isOn: Binding { account.reportsPlays } set: { servers.setReportsPlays($0, of: account.id) })
      if account.isUnencrypted { UnencryptedNote() }
    }
    .task(id: account.id) { folders = (try? await servers.folders(of: account.id)) ?? [] }
    .confirmationDialog("Sign out of \(account.host)?", isPresented: $isAsking) {
      Button("Sign Out", role: .destructive) { Task { await servers.signOut(account.id) } }
    } message: {
      Text("Its songs stay in your playlists, and play again once you sign in.")
    }
  }
}

private struct UnencryptedNote: View {
  var body: some View {
    Label("This connection isn’t encrypted. Use it only in a network you trust.", systemImage: "lock.open")
      .foregroundStyle(.secondary)
  }
}

private struct ServerSignIn: View {
  @Environment(Servers.self) private var servers
  @Environment(\.dismiss) private var dismiss
  @State private var kind = ServerKind.subsonic
  @State private var address = ""
  @State private var username = ""
  @State private var password = ""
  @State private var problem: String?
  @State private var attempt: Task<Void, Never>?

  var body: some View {
    VStack(spacing: 0) {
      Form {
        Section {
          Picker("Server", selection: $kind) {
            Text("Navidrome or Subsonic").tag(ServerKind.subsonic)
            Text("Jellyfin").tag(ServerKind.jellyfin)
          }
          TextField("Address", text: $address, prompt: Text(verbatim: "https://music.example.com"))
          TextField("Username", text: $username)
          SecureField("Password", text: $password)
          if address.lowercased().hasPrefix("http:") { UnencryptedNote() }
          if let problem { Text(problem).foregroundStyle(.red) }
        } header: {
          Text("Sign In to a Music Server")
        }
      }
      .formStyle(.grouped)
      HStack {
        if attempt != nil { ProgressView().controlSize(.small) }
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Sign In", action: signIn)
          .keyboardShortcut(.defaultAction)
          .disabled(address.isEmpty || username.isEmpty || attempt != nil)
      }
      .padding(20)
    }
    .frame(width: 440, height: 340)
    .onChange(of: kind, initial: true) { suggest() }
    .onDisappear { attempt?.cancel() }
  }

  /// What 0.19.x was signed in to, which had no password to hand over.
  private func suggest() {
    guard address.isEmpty || ServerKind.allCases.contains(where: { servers.remembered($0)?.address == address }) else { return }
    let old = servers.remembered(kind)
    address = old?.address ?? ""
    username = old?.username ?? ""
  }

  private func signIn() {
    problem = nil
    attempt = Task {
      do {
        try await servers.signIn(to: kind, address: address, username: username, password: password)
        if !Task.isCancelled { dismiss() }
      } catch {
        problem = (error as? ServerError)?.text ?? error.localizedDescription
      }
      attempt = nil
    }
  }
}
