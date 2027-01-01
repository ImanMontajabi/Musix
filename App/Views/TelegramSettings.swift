import MusixKit
import SwiftUI

/// The account, and the chats whose songs are playlists.
struct TelegramSettings: View {
  @Environment(Telegram.self) private var telegram

  var body: some View {
    if telegram.isAvailable {
      Form {
        TelegramAccountSection()
        if telegram.account != nil || !telegram.sources.isEmpty { TelegramSourcesSection() }
      }
      .formStyle(.grouped)
      // The helper runs while this is on the screen.
      .task { await telegram.stayOpen() }
    } else {
      ContentUnavailableView(
        "No Telegram in This Build", systemImage: "paperplane",
        description: Text("It was made without the keys that Telegram gives an app."))
    }
  }
}

private struct TelegramAccountSection: View {
  @Environment(Telegram.self) private var telegram

  var body: some View {
    Section {
      switch telegram.state {
      case .closed, .starting:
        LabeledContent(telegram.account?.name ?? String(localized: "Connecting…")) {
          ProgressView().controlSize(.small)
        }
      case .offline(let message):
        LabeledContent {
          Button("Try Again") { Task { await telegram.retry() } }
        } label: {
          Text("Couldn’t reach Telegram")
          if !message.isEmpty { Text(message) }
        }
      case .needsPhone:
        SignInStep(prompt: "Phone number", example: "+49 151 23456789", action: "Next") {
          try await telegram.submit(phone: $0)
        }
      case .needsCode(let kind):
        SignInStep(prompt: "Code", example: "12345", action: "Confirm", canGoBack: true) {
          try await telegram.submit(code: $0)
        }
        Text(Self.hint(for: kind)).foregroundStyle(.secondary)
      case .needsPassword(let hint):
        SignInStep(prompt: "Password", example: hint, action: "Sign In", isSecret: true, canGoBack: true) {
          try await telegram.submit(password: $0)
        }
        Text("Your account has two-step verification. This is the password you chose for it.")
          .foregroundStyle(.secondary)
      case .ready(let account): SignedIn(account: account)
      }
    } header: {
      Text("Account")
    } footer: {
      Text("Musix talks to Telegram directly and keeps the session on this Mac, in a file only you can read.")
        .foregroundStyle(.secondary)
    }
  }

  private static func hint(for kind: String) -> LocalizedStringKey {
    switch kind {
    case "app": "Telegram sent a code to your other devices."
    case "sms": "Telegram sent a code by SMS."
    case "call": "Telegram is calling you with the code."
    default: "Telegram sent you a code."
    }
  }
}

private struct SignedIn: View {
  let account: TelegramLink.Account

  @Environment(Telegram.self) private var telegram
  @State private var isAsking = false

  var body: some View {
    LabeledContent {
      Button("Sign Out…") { isAsking = true }
    } label: {
      Text(account.name)
      if !account.username.isEmpty { Text(verbatim: "@\(account.username)") }
    }
    .confirmationDialog("Sign out of Telegram?", isPresented: $isAsking) {
      Button("Sign Out", role: .destructive) { Task { try? await telegram.signOut() } }
    } message: {
      Text("Songs you kept offline are deleted from this Mac. Your playlists stay, and play again once you sign in.")
    }
  }
}

/// One thing Telegram asks for.
private struct SignInStep: View {
  let prompt: LocalizedStringKey
  let example: String
  let action: LocalizedStringKey
  var isSecret = false
  var canGoBack = false
  let submit: (String) async throws -> Void

  @Environment(Telegram.self) private var telegram
  @State private var text = ""
  @State private var problem: String?
  @State private var isBusy = false
  @FocusState private var isFocused: Bool

  var body: some View {
    Group {
      if isSecret {
        SecureField(prompt, text: $text, prompt: Text(verbatim: example))
      } else {
        TextField(prompt, text: $text, prompt: Text(verbatim: example))
      }
    }
    .focused($isFocused)
    .onSubmit(send)
    .onAppear { isFocused = true }
    if let problem { Text(problem).foregroundStyle(.red) }
    HStack {
      if canGoBack {
        Button("Use Another Number") { Task { try? await telegram.goBack() } }
      }
      Spacer()
      if isBusy { ProgressView().controlSize(.small) }
      Button(action, action: send)
        .buttonStyle(.borderedProminent)
        .disabled(text.isEmpty || isBusy)
    }
  }

  private func send() {
    guard !text.isEmpty, !isBusy else { return }
    isBusy = true
    problem = nil
    Task {
      do { try await submit(text) } catch { problem = (error as? TelegramError ?? .noReply).text }
      isBusy = false
    }
  }
}

private struct TelegramSourcesSection: View {
  @Environment(Telegram.self) private var telegram
  @State private var isChoosing = false

  var body: some View {
    Section {
      ForEach(telegram.sources) { SourceRow(source: $0) }
      HStack {
        Button("Choose Music…") { isChoosing = true }.disabled(telegram.account == nil)
        Spacer()
        Button("Refresh All") { telegram.refreshAll() }
          .disabled(telegram.sources.isEmpty || telegram.account == nil)
      }
    } header: {
      Text("Music")
    } footer: {
      Text("Each chat is a playlist. Refresh looks for new songs; Full Resync also drops those deleted in Telegram.")
        .foregroundStyle(.secondary)
    }
    .sheet(isPresented: $isChoosing) { TelegramChooser() }
  }
}

private struct SourceRow: View {
  let source: TelegramSource

  @Environment(Telegram.self) private var telegram

  var body: some View {
    LabeledContent {
      HStack {
        if telegram.activities[source.id]?.isRunning == true {
          Button("Stop", systemImage: "xmark.circle") { telegram.cancelRefresh(source) }
        } else {
          Button("Refresh", systemImage: "arrow.clockwise") { telegram.refresh(source) }
        }
        Menu("More", systemImage: "ellipsis.circle") {
          Button("Full Resync") { telegram.refresh(source, inFull: true) }
          Divider()
          Button("Remove", role: .destructive) { telegram.remove(source) }
        }
        .menuIndicator(.hidden)
      }
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
      .fixedSize()
    } label: {
      Text(source.title).lineLimit(1)
      TelegramStatus(source: source)
    }
  }
}

/// How a source is getting on, in a few words.
struct TelegramStatus: View {
  let source: TelegramSource

  @Environment(Telegram.self) private var telegram

  var body: some View {
    switch telegram.activities[source.id] {
    case .queued: Text("Waiting…")
    case .syncing(let found): Text("Looking for songs… \(found) found")
    case .waiting(let seconds): Text("Telegram asks for a pause of \(seconds) seconds…")
    case .failed(let error): Text(error.text).foregroundStyle(.red)
    case .incomplete(let found): Text("Stopped after \(found) songs. Refresh for the rest.")
    case nil:
      if let date = source.lastSync {
        Text("\(source.count) songs, updated \(date.formatted(.relative(presentation: .named)))")
      } else {
        Text("Not refreshed yet")
      }
    }
  }
}

extension Telegram.Activity {
  var isRunning: Bool {
    switch self {
    case .queued, .syncing, .waiting: true
    case .failed, .incomplete: false
    }
  }
}
