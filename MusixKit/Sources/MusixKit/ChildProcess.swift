import Foundation
import Synchronization

/// One child process, from its input to its end.
///
/// Foundation's `Process` cannot give a child a session of its own, and the helpers need one: they start ffmpeg, and
/// stopping a helper has to stop what it started too.
enum ChildProcess {
  struct Result: Sendable {
    /// The exit status, or nil when a signal ended it.
    let status: Int32?
    let output: Data
    let errors: Data
  }

  struct CouldNotStart: Error, Equatable { let code: Int32 }
  struct TimedOut: Error, Equatable {}

  /// Runs `executable` with exactly `environment`, writes `input` to it and collects what it prints.
  ///
  /// By the time this returns or throws, the process and everything it started are gone.
  static func run(
    _ executable: URL, _ arguments: [String] = [], environment: [String: String], input: Data = Data(),
    timeout: Duration
  ) async throws -> Result {
    try await withThrowingTaskGroup(of: Result.self) { group in
      group.addTask { try await RunningChild().run(executable, arguments, environment: environment, input: input) }
      group.addTask {
        try await Task.sleep(for: timeout)
        throw TimedOut()
      }
      defer { group.cancelAll() }
      guard let first = try await group.next() else { throw CancellationError() }
      return first
    }
  }

  /// Ends every child still running. For when the app quits, as they would otherwise outlive it.
  public static func stopAll() { Children.stopAll() }
}

private final class RunningChild: Child {
  private struct State {
    var pid: pid_t?
    var isCancelled = false
    var waitStatus: Int32?
    var output = Data()
    var errors = Data()
    var openPipes = 2
    var continuation: CheckedContinuation<ChildProcess.Result, any Error>?
  }

  private let state = Mutex(State())
  private static let queue = DispatchQueue(label: "Musix.ChildProcess")

  func run(
    _ executable: URL, _ arguments: [String], environment: [String: String], input: Data
  ) async throws -> ChildProcess.Result {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let cancelled = state.withLock { state in
          state.continuation = continuation
          return state.isCancelled
        }
        if cancelled {
          finish(throwing: CancellationError())
        } else {
          do { try start(executable, arguments, environment, input) } catch { finish(throwing: error) }
        }
      }
    } onCancel: {
      state.withLock { $0.isCancelled = true }
      stop()
    }
  }

  /// Kills the child's whole process group. Under the lock, and only until it is reaped: after that the number may
  /// belong to somebody else.
  func stop() {
    state.withLock { state in
      if let pid = state.pid, state.waitStatus == nil { kill(-pid, SIGKILL) }
    }
  }

  private func start(
    _ executable: URL, _ arguments: [String], _ environment: [String: String], _ input: Data
  ) throws {
    let child = try Spawned(executable, arguments, environment) { spawn in
      // Recorded in the same breath as it is started, so a cancellation finds either no process or its number.
      state.withLock { $0.pid = spawn() }
    }
    let pid = child.pid
    Children.add(self, pid)

    send(input, to: child.stdin)
    collect(child.stdout) { $0.output.append($1) }
    collect(child.stderr) { $0.errors.append($1) }

    let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: Self.queue)
    source.setEventHandler { [pid] in
      self.state.withLock { state in
        // What the child started and left behind goes with it; its group still exists until it is reaped.
        kill(-pid, SIGKILL)
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        state.waitStatus = status
      }
      Children.remove(pid)
      source.cancel()
      self.finishIfDone()
    }
    source.activate()
    // Cancelled before the number was known.
    if state.withLock({ $0.isCancelled }) { stop() }
  }

  private func send(_ input: Data, to descriptor: Int32) {
    // A child that exits without reading must not take the app down with a SIGPIPE.
    _ = fcntl(descriptor, F_SETNOSIGPIPE, 1)
    let channel = DispatchIO(type: .stream, fileDescriptor: descriptor, queue: Self.queue) { _ in close(descriptor) }
    let data = input.withUnsafeBytes { DispatchData(bytes: $0) }
    channel.write(offset: 0, data: data, queue: Self.queue) { done, _, _ in
      if done { channel.close() }
    }
  }

  private func collect(_ descriptor: Int32, into add: @escaping @Sendable (inout State, Data) -> Void) {
    let channel = DispatchIO(type: .stream, fileDescriptor: descriptor, queue: Self.queue) { _ in close(descriptor) }
    channel.read(offset: 0, length: .max, queue: Self.queue) { done, data, _ in
      self.state.withLock { state in
        if let data, !data.isEmpty { add(&state, Data(data)) }
        if done { state.openPipes -= 1 }
      }
      if done {
        channel.close()
        self.finishIfDone()
      }
    }
  }

  private func finishIfDone() {
    let ending = state.withLock { state -> (CheckedContinuation<ChildProcess.Result, any Error>, State)? in
      guard state.openPipes == 0, state.waitStatus != nil, let continuation = state.continuation else { return nil }
      state.continuation = nil
      return (continuation, state)
    }
    guard let (continuation, state) = ending, let status = state.waitStatus else { return }
    if state.isCancelled {
      continuation.resume(throwing: CancellationError())
    } else {
      // WIFEXITED and WEXITSTATUS, which Swift does not import.
      let exited = status & 0x7f == 0
      continuation.resume(
        returning: ChildProcess.Result(
          status: exited ? (status >> 8) & 0xff : nil, output: state.output, errors: state.errors))
    }
  }

  private func finish(throwing error: any Error) {
    let continuation = state.withLock { state in
      defer { state.continuation = nil }
      return state.continuation
    }
    continuation?.resume(throwing: error)
  }
}

/// A process that `ChildProcess.stopAll` can end.
protocol Child: AnyObject, Sendable {
  func stop()
}

enum Children {
  private static let live = Mutex<[pid_t: any Child]>([:])

  static func add(_ child: any Child, _ pid: pid_t) { live.withLock { $0[pid] = child } }
  static func remove(_ pid: pid_t) { live.withLock { _ = $0.removeValue(forKey: pid) } }
  static func stopAll() {
    for child in live.withLock({ Array($0.values) }) { child.stop() }
  }
}

/// A process that has just been started, and our ends of its pipes.
struct Spawned {
  let pid: pid_t
  let stdin: Int32
  let stdout: Int32
  let stderr: Int32

  /// `record` calls what it is given, which starts the process and returns its number, or nil if it did not start.
  init(
    _ executable: URL, _ arguments: [String], _ environment: [String: String], record: (() -> pid_t?) -> Void
  ) throws {
    let stdin = try Pipe(), stdout = try Pipe(), stderr = try Pipe()

    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_adddup2(&actions, stdin.read, STDIN_FILENO)
    posix_spawn_file_actions_adddup2(&actions, stdout.write, STDOUT_FILENO)
    posix_spawn_file_actions_adddup2(&actions, stderr.write, STDERR_FILENO)

    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    var none = sigset_t(), all = sigset_t()
    sigemptyset(&none)
    sigfillset(&all)
    posix_spawnattr_setsigmask(&attributes, &none)
    posix_spawnattr_setsigdefault(&attributes, &all)
    // A session of its own, which makes it the leader of a group that `stop` can kill, and none of our files.
    let flags = POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
    posix_spawnattr_setflags(&attributes, Int16(flags))

    let path = executable.path(percentEncoded: false)
    var pid: pid_t = 0, code: Int32 = 0
    withCStrings([path] + arguments) { argv in
      withCStrings(environment.map { "\($0.key)=\($0.value)" }) { envp in
        record {
          code = posix_spawn(&pid, path, &actions, &attributes, argv, envp)
          return code == 0 ? pid : nil
        }
      }
    }
    close(stdin.read)
    close(stdout.write)
    close(stderr.write)
    guard code == 0 else {
      close(stdin.write)
      close(stdout.read)
      close(stderr.read)
      throw ChildProcess.CouldNotStart(code: code)
    }
    self.pid = pid
    self.stdin = stdin.write
    self.stdout = stdout.read
    self.stderr = stderr.read
  }
}

private struct Pipe {
  let read: Int32
  let write: Int32

  init() throws {
    var ends: [Int32] = [-1, -1]
    guard pipe(&ends) == 0 else { throw ChildProcess.CouldNotStart(code: errno) }
    (read, write) = (ends[0], ends[1])
    _ = fcntl(read, F_SETFD, FD_CLOEXEC)
    _ = fcntl(write, F_SETFD, FD_CLOEXEC)
  }
}

private func withCStrings<R>(
  _ strings: [String], _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> R
) -> R {
  var pointers: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
  pointers.append(nil)
  defer { pointers.forEach { free($0) } }
  return body(pointers)
}
