import Foundation

public enum HelperError: Error, Equatable {
  /// This build carries no helpers.
  case notInstalled
  case timedOut
  /// It ended without an answer that can be read.
  case noReply
  /// A recording too long to be kept.
  case tooLarge
  /// What the helper itself reported.
  case failed(String)
}

/// The one way from Swift to the Python helpers.
///
/// A catalogue request is a process of its own: JSON in, JSON out. Cancelling the task that made it stops the process.
public actor HelperBridge {
  private let runtime: PythonRuntime
  private let payload: HelperPayload
  private var environment: HelperEnvironment
  private var sessions: [ObjectIdentifier: LineChild] = [:]

  public init(payload: HelperPayload, profile: Profile, version: String, network: NetworkSettings = .system) {
    self.payload = payload
    runtime = PythonRuntime(payload: payload, data: profile.data)
    environment = HelperEnvironment(network: network, payload: payload, version: version)
  }

  /// Applies to every helper started from now on. One that stays up is ended, and whoever needs it starts it again.
  public func use(_ network: NetworkSettings) {
    environment.network = network
    sessions.values.forEach { $0.close() }
  }

  /// Gets the runtime ready. Requests made meanwhile are served from the bundle.
  public func prepare(updatingResolver: Bool) async {
    await runtime.seed()
    if updatingResolver { await runtime.update(environment: environment.variables) }
  }

  /// After a song would not play, in case YouTube changed and the resolver already knows. True if it is newer now.
  public func repairResolver() async -> Bool {
    await runtime.update(environment: environment.variables, force: true) == .updated
  }

  /// Stops every helper. For when the app quits.
  public nonisolated func stopAll() { ChildProcess.stopAll() }

  /// Asks `catalog.py` for `request`, which encodes to an object with an `op`.
  func ask<Reply: Decodable & Sendable>(
    _ request: some Encodable & Sendable, as reply: Reply.Type = Reply.self, timeout: Duration = .seconds(45)
  ) async throws -> Reply {
    let input = try JSONEncoder().encode(request)
    let script = payload.scripts.appending(path: "catalog.py").path(percentEncoded: false)
    let variables = environment.variables
    let result: ChildProcess.Result
    do {
      result = try await runtime.withPython { python in
        try await ChildProcess.run(python, [script], environment: variables, input: input, timeout: timeout)
      }
    } catch is ChildProcess.TimedOut {
      throw HelperError.timedOut
    } catch is ChildProcess.CouldNotStart {
      throw HelperError.notInstalled
    }
    let decoder = JSONDecoder()
    guard let status = try? decoder.decode(Status.self, from: result.output) else { throw HelperError.noReply }
    guard status.ok else { throw HelperError.failed(status.error ?? "") }
    do { return try decoder.decode(Reply.self, from: result.output) } catch { throw HelperError.noReply }
  }

  /// Runs `script`, a helper that stays up, for as long as `body` does.
  func converse(
    with script: String, environment extra: [String: String], _ body: @Sendable (LineChild) async -> Void
  ) async throws {
    let path = payload.scripts.appending(path: script).path(percentEncoded: false)
    let variables = environment.variables.merging(extra) { $1 }
    try await runtime.withPython { python in
      guard let child = try? LineChild(python, [path], environment: variables) else { throw HelperError.notInstalled }
      await self.keep(child)
      await body(child)
      child.close()
      // Not done before it has gone: until then it uses the runtime.
      for await _ in child.lines {}
      await self.forget(child)
    }
  }

  private func keep(_ child: LineChild) { sessions[ObjectIdentifier(child)] = child }
  private func forget(_ child: LineChild) { sessions[ObjectIdentifier(child)] = nil }

  private struct Status: Decodable {
    let ok: Bool
    let error: String?
  }
}
