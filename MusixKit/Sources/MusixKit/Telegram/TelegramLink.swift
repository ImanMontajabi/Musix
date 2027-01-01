import Foundation

/// The app's own API id and hash, which the build puts in. They name the app, not the person.
public struct TelegramCredentials: Sendable, Equatable {
  let id: String
  let hash: String

  /// Nil for a build that was given none.
  public init?(id: String?, hash: String?) {
    guard let id, let hash, (Int(id) ?? 0) > 0, !hash.isEmpty else { return nil }
    self.id = id
    self.hash = hash
  }
}

public enum TelegramError: Error, Equatable {
  /// This build has no credentials.
  case unavailable
  case signedOut
  /// The helper ended, or never answered.
  case noReply
  /// The message is no longer in the chat.
  case gone(String)
  case failed(String)
}

/// Talks to `helper/telegram.py`, which holds the session. Unlike the other helper it stays up: the code Telegram
/// sends belongs to the connection that asked for it. It runs while somebody holds it, and a while longer.
public actor TelegramLink {
  public struct Account: Sendable, Equatable {
    public let id: String
    public let name: String
    public let username: String
  }

  public enum State: Sendable, Equatable {
    case closed, starting
    case offline(String)
    case needsPhone
    case needsCode(kind: String)
    case needsPassword(hint: String)
    case ready(Account)
  }

  /// What a job says before it is done: a page of a sync, or how far it is.
  typealias Listener = @Sendable (_ event: String, _ message: JSONValue) -> Void

  nonisolated let states: AsyncStream<State>
  private let coming: AsyncStream<State>.Continuation
  private let bridge: HelperBridge
  private let environment: [String: String]?
  private let folder: URL
  private let patience: Duration
  private let linger: Duration

  private(set) var state = State.closed
  private var child: LineChild?
  private var running: Task<Void, Never>?
  private var watchdog: Task<Void, Never>?
  private var closing: Task<Void, Never>?
  private var holders = 0
  /// The helper has been told to leave, which takes it a moment. Nothing it is asked now would be answered.
  private var isLeaving = false
  private var crashes = 0
  private var lastNumber = 0
  private var replies: [Int: CheckedContinuation<JSONValue, any Error>] = [:]
  private var listeners: [Int: Listener] = [:]
  private var waiting: [UUID: CheckedContinuation<Void, any Error>] = [:]

  /// - Parameter extra: for the tests, whose helper is a scripted one.
  init(
    bridge: HelperBridge, folder: URL, credentials: TelegramCredentials?, extra: [String: String] = [:],
    patience: Duration = .seconds(25), linger: Duration = .seconds(90)
  ) {
    self.bridge = bridge
    self.folder = folder
    self.patience = patience
    self.linger = linger
    environment = credentials.map {
      [
        "MUSIX_TELEGRAM_DIR": folder.path(percentEncoded: false),
        "MUSIX_TELEGRAM_API_ID": $0.id, "MUSIX_TELEGRAM_API_HASH": $0.hash,
      ].merging(extra) { $1 }
    }
    (states, coming) = AsyncStream.makeStream()
  }

  // MARK: Keeping it up

  /// Starts the helper if need be, and keeps it up until `release`.
  func hold() {
    holders += 1
    closing?.cancel()
    closing = nil
    if isLeaving {
      // One that is not even up has not been told yet, and can stay. After the other, the next one starts.
      if child == nil { isLeaving = false }
      change(.starting)
    }
    start()
  }

  func release() {
    holders = max(0, holders - 1)
    guard holders == 0, running != nil else { return }
    closing = Task {
      try? await Task.sleep(for: linger)
      if !Task.isCancelled, holders == 0 { leave() }
    }
  }

  private func leave(within seconds: Double = 2) {
    isLeaving = true
    change(holders > 0 ? .starting : .closed)
    child?.close(within: seconds)
  }

  /// Tries again after it could not reach Telegram.
  func retry() {
    crashes = 0
    if running != nil { leave(within: 0) } else { start() }
  }

  private func start() {
    guard running == nil, let environment else { return }
    change(.starting)
    try? FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    running = Task {
      try? await bridge.converse(with: "telegram.py", environment: environment) { await self.listen(to: $0) }
      await ended()
    }
  }

  private func listen(to child: LineChild) async {
    self.child = child
    if isLeaving { child.close() }
    watchdog = Task {
      try? await Task.sleep(for: patience)
      if !Task.isCancelled, state == .starting { child.stop() }
    }
    for await line in child.lines {
      if let message = try? JSONDecoder().decode(JSONValue.self, from: line) { receive(message) }
    }
  }

  private func ended() async {
    watchdog?.cancel()
    child = nil
    let open = replies.values
    replies = [:]
    open.forEach { $0.resume(throwing: TelegramError.noReply) }
    running = nil
    if isLeaving {
      isLeaving = false
      if holders > 0 {
        start()
      } else {
        change(.closed)
        settle(throwing: TelegramError.noReply)
      }
      return
    }
    // One that said why it leaves would only say it again.
    if case .offline = state {
      settle(throwing: TelegramError.noReply)
      return
    }
    guard holders > 0, crashes < 3 else {
      let wasWanted = holders > 0
      change(wasWanted ? .offline("") : .closed)
      settle(throwing: TelegramError.noReply)
      return
    }
    crashes += 1
    change(.starting)
    try? await Task.sleep(for: .milliseconds(500 * crashes))
    if holders > 0 { start() } else { change(.closed) }
  }

  // MARK: Asking

  func nextNumber() -> Int {
    lastNumber += 1
    return lastNumber
  }

  /// Sends one request and waits for its answer. One with a job can be cancelled, and says how it is getting on.
  @discardableResult
  func ask(
    _ command: String, _ fields: [String: JSONValue] = [:], job: Int? = nil, listener: Listener? = nil,
    whenSent: (@Sendable () -> Void)? = nil
  ) async throws -> JSONValue {
    guard environment != nil else { throw TelegramError.unavailable }
    guard child != nil, !isLeaving else { throw TelegramError.noReply }
    let number = nextNumber()
    var request = fields
    request["cmd"] = .string(command)
    if let job {
      request["job"] = .number(Double(job))
      listeners[job] = listener
    }
    defer { if let job { listeners[job] = nil } }
    let reply = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        replies[number] = continuation
        send(request, number)
        whenSent?()
      }
    } onCancel: {
      if let job { Task { await self.cancel(job) } }
    }
    try Task.checkCancellation()
    if reply["ok"]?.bool == true { return reply["result"] ?? .null }
    let message = reply["error"]?.string ?? ""
    throw reply["gone"]?.bool == true ? TelegramError.gone(message) : .failed(message)
  }

  /// For what needs an account: waits until the helper is up and signed in.
  func whenReady() async throws {
    guard environment != nil else { throw TelegramError.unavailable }
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        guard !Task.isCancelled else {
          continuation.resume(throwing: CancellationError())
          return
        }
        waiting[id] = continuation
        settle()
      }
    } onCancel: {
      Task { await self.giveUp(id) }
    }
  }

  private func giveUp(_ id: UUID) { waiting.removeValue(forKey: id)?.resume(throwing: CancellationError()) }

  private func cancel(_ job: Int) { send(["cmd": .string("cancel"), "job": .number(Double(job))], nextNumber()) }

  private func send(_ request: [String: JSONValue], _ number: Int) {
    var request = request
    request["id"] = .number(Double(number))
    if let data = try? JSONEncoder().encode(JSONValue.object(request)) { child?.send(data) }
  }

  // MARK: Hearing

  private func receive(_ message: JSONValue) {
    guard let event = message["event"]?.string else {
      if let number = message["id"]?.count { replies.removeValue(forKey: number)?.resume(returning: message) }
      return
    }
    if event == "state" {
      if !isLeaving, let new = Self.state(message) { change(new) }
    } else if let job = message["job"]?.count {
      listeners[job]?(event, message)
    }
  }

  private static func state(_ message: JSONValue) -> State? {
    switch message["state"]?.string {
    case "starting": return .starting
    case "offline": return .offline(message["error"]?.string ?? "")
    case "wait-phone": return .needsPhone
    case "wait-code": return .needsCode(kind: message["codeKind"]?.string ?? "")
    case "wait-password": return .needsPassword(hint: message["passwordHint"]?.string ?? "")
    case "ready":
      let id = message["userId"]?.double.map { String(Int64($0)) }
      return .ready(
        Account(id: id ?? "", name: message["name"]?.string ?? "", username: message["username"]?.string ?? ""))
    default: return nil
    }
  }

  private func change(_ new: State) {
    guard new != state else { return }
    state = new
    if case .ready = new { crashes = 0 }
    coming.yield(new)
    settle()
  }

  /// Answers those who wait for an account, once it is known whether there is one.
  private func settle(throwing failure: TelegramError? = nil) {
    let result: Result<Void, any Error>
    switch state {
    case .ready: result = .success(())
    case .needsPhone, .needsCode, .needsPassword: result = .failure(TelegramError.signedOut)
    case .offline(let why): result = .failure(why.isEmpty ? TelegramError.noReply : .failed(why))
    case .starting, .closed:
      guard let failure else { return }
      result = .failure(failure)
    }
    let all = waiting.values
    waiting = [:]
    all.forEach { $0.resume(with: result) }
  }
}
