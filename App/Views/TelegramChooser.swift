import MusixKit
import SwiftUI

/// Where to take music from: one of the person's chats, a topic of a forum, or a public channel.
struct TelegramChooser: View {
  @Environment(\.dismiss) private var dismiss
  @State private var path: [TelegramChat] = []

  var body: some View {
    NavigationStack(path: $path) {
      ChatList()
        .navigationTitle("Choose Music")
        .navigationDestination(for: TelegramChat.self) { TopicList(forum: $0) }
        .toolbar {
          ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }
    .frame(width: 460, height: 520)
  }
}

private enum Loading<Value> {
  case loading
  case failed(String)
  case shown(Value)

  init(_ body: () async throws -> Value) async {
    do { self = .shown(try await body()) } catch { self = .failed((error as? TelegramError ?? .noReply).text) }
  }
}

private struct ChatList: View {
  @Environment(Telegram.self) private var telegram
  @State private var chats = Loading<[TelegramChat]>.loading
  @State private var text = ""
  @State private var found: Loading<TelegramChat>?

  var body: some View {
    Group {
      switch chats {
      case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      case .failed(let message):
        FailureView(title: "Couldn’t load your chats", message: message) { Task { await load() } }
      case .shown(let chats): list(chats)
      }
    }
    .searchable(text: $text, prompt: "Your chats, or a public @channel")
    .onSubmit(of: .search) { if isPublicName { Task { await find() } } }
    .onChange(of: text) { found = nil }
    .task { await load() }
  }

  private var isPublicName: Bool { text.hasPrefix("@") || text.localizedCaseInsensitiveContains("t.me/") }

  private func list(_ chats: [TelegramChat]) -> some View {
    let shown = text.isEmpty || isPublicName ? chats : chats.filter { $0.title.localizedStandardContains(text) }
    return List {
      if isPublicName {
        Section("Public Channel") {
          switch found {
          case nil: Button("Find “\(text)”") { Task { await find() } }
          case .loading: ProgressView().controlSize(.small)
          case .failed(let message): Text(message).foregroundStyle(.red)
          case .shown(let chat): ChatRow(chat: chat)
          }
        }
      }
      Section("Your Chats") { ForEach(shown) { ChatRow(chat: $0) } }
    }
    .overlay { if shown.isEmpty, !isPublicName { ContentUnavailableView.search(text: text) } }
  }

  private func load() async {
    chats = .loading
    chats = await Loading { try await telegram.chats() }
  }

  private func find() async {
    let name = text
    found = .loading
    let result = await Loading { try await telegram.chat(named: name) }
    if name == text { found = result }
  }
}

private struct ChatRow: View {
  let chat: TelegramChat

  var body: some View {
    if chat.kind == .forum {
      NavigationLink(value: chat) { label }
    } else {
      HStack {
        label
        Spacer()
        AddButton(source: TelegramSource(chat: chat))
      }
    }
  }

  private var label: some View {
    Label {
      VStack(alignment: .leading) {
        Text(chat.title).lineLimit(1)
        if !chat.username.isEmpty { Text(verbatim: "@\(chat.username)").font(.subheadline).foregroundStyle(.secondary) }
      }
    } icon: {
      Image(systemName: chat.kind.symbol)
    }
  }
}

private struct TopicList: View {
  let forum: TelegramChat

  @Environment(Telegram.self) private var telegram
  @State private var topics = Loading<[TelegramTopic]>.loading

  var body: some View {
    Group {
      switch topics {
      case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
      case .failed(let message):
        FailureView(title: "Couldn’t load the topics", message: message) { Task { await load() } }
      case .shown(let topics):
        List {
          row(Text("All Topics"), TelegramSource(chat: forum))
          Section("Topics") {
            ForEach(topics) { row(Text(verbatim: $0.title), TelegramSource(chat: forum, topic: $0)) }
          }
        }
      }
    }
    .navigationTitle(forum.title)
    .task { await load() }
  }

  private func row(_ title: Text, _ source: TelegramSource) -> some View {
    HStack {
      title.lineLimit(1)
      Spacer()
      AddButton(source: source)
    }
  }

  private func load() async {
    topics = .loading
    topics = await Loading { try await telegram.topics(of: forum) }
  }
}

private struct AddButton: View {
  let source: TelegramSource

  @Environment(Telegram.self) private var telegram

  var body: some View {
    if telegram.sources.contains(where: { $0.key == source.key }) {
      Label("Added", systemImage: "checkmark").foregroundStyle(.secondary)
    } else {
      Button("Add") { telegram.add(source) }
    }
  }
}

extension TelegramChat.Kind {
  fileprivate var symbol: String {
    switch self {
    case .saved: "bookmark"
    case .channel: "megaphone"
    case .group: "person.2"
    case .forum: "bubble.left.and.bubble.right"
    }
  }
}
