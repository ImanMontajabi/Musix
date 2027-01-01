import Foundation
import Synchronization

/// A child process that stays up and is talked to a line at a time.
final class LineChild: Child {
  /// What it prints, a line each. Ends when the process has ended.
  let lines: AsyncStream<Data>

  private struct State {
    var pid: pid_t
    var hasEnded = false
    var partial = Data()
    var input: DispatchIO?
  }

  private let state: Mutex<State>
  private let coming: AsyncStream<Data>.Continuation
  private static let queue = DispatchQueue(label: "Musix.LineChild")

  init(_ executable: URL, _ arguments: [String], environment: [String: String]) throws {
    let child = try Spawned(executable, arguments, environment) { _ = $0() }
    (lines, coming) = AsyncStream.makeStream()
    // A child that has gone must not take the app down with a SIGPIPE.
    _ = fcntl(child.stdin, F_SETNOSIGPIPE, 1)
    let input = DispatchIO(type: .stream, fileDescriptor: child.stdin, queue: Self.queue) { _ in Darwin.close(child.stdin) }
    state = Mutex(State(pid: child.pid, input: input))
    Children.add(self, child.pid)

    let ended = DispatchGroup()
    ended.enter()
    read(child.stdout) { [self] in
      receive($0)
    } end: {
      ended.leave()
    }
    // Read so that it cannot fill up and stop the child. Nothing in it is kept: it could name what the user listens to.
    ended.enter()
    read(child.stderr) { _ in } end: { ended.leave() }

    ended.enter()
    let source = DispatchSource.makeProcessSource(identifier: child.pid, eventMask: .exit, queue: Self.queue)
    source.setEventHandler { [self] in
      state.withLock { state in
        kill(-state.pid, SIGKILL)
        var status: Int32 = 0
        while waitpid(state.pid, &status, 0) == -1 && errno == EINTR {}
        state.hasEnded = true
      }
      Children.remove(child.pid)
      source.cancel()
      ended.leave()
    }
    source.activate()
    ended.notify(queue: Self.queue) { [coming] in coming.finish() }
  }

  func send(_ line: Data) {
    let data = (line + Data("\n".utf8)).withUnsafeBytes { DispatchData(bytes: $0) }
    state.withLock { $0.input?.write(offset: 0, data: data, queue: Self.queue) { _, _, _ in } }
  }

  /// Ends its input, upon which it is to leave by itself. One that does not is killed.
  func close(within seconds: Double = 2) {
    state.withLock {
      $0.input?.close()
      $0.input = nil
    }
    Self.queue.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.stop() }
  }

  func stop() {
    state.withLock { if !$0.hasEnded { kill(-$0.pid, SIGKILL) } }
  }

  private func receive(_ data: Data) {
    state.withLock { state in
      state.partial += data
      while let end = state.partial.firstIndex(of: 10) {
        coming.yield(Data(state.partial[state.partial.startIndex..<end]))
        state.partial = Data(state.partial[(end + 1)...])
      }
    }
  }

  private func read(_ descriptor: Int32, _ body: @escaping @Sendable (Data) -> Void, end: @escaping @Sendable () -> Void) {
    let channel = DispatchIO(type: .stream, fileDescriptor: descriptor, queue: Self.queue) { _ in Darwin.close(descriptor) }
    // Hand over what there is at once, not once there is a lot.
    channel.setLimit(lowWater: 1)
    channel.read(offset: 0, length: .max, queue: Self.queue) { done, data, _ in
      if let data, !data.isEmpty { body(Data(data)) }
      if done {
        channel.close()
        end()
      }
    }
  }
}
