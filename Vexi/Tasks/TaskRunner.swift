import CryptoKit
import Darwin
import Foundation
import Observation

// The fingerprints of the scripts the user has approved, so a new or changed one is asked about.
// shortcut: files a script calls aren't covered, and a program that deletes and re-creates the
// Keychain item could forge it; sign with a Developer ID and use an app-bound keychain to close that.
struct ScriptApprovals {
    static let keychainService = "com.joerey.vexi.scripts"

    let store: any SecretStore

    private func all() -> [String: String] {
        store.read().flatMap { try? JSONDecoder().decode([String: String].self, from: Data($0.utf8)) } ?? [:]
    }

    func approved(_ url: URL) -> String? { all()[url.path] }

    func approve(_ url: URL, _ fingerprint: String) {
        var entries = all()
        entries[url.path] = fingerprint
        if let data = try? JSONEncoder().encode(entries) { store.save(String(decoding: data, as: UTF8.self)) }
    }

    // SHA-256 of a file, or of every file in a .workflow folder. nil if it can't all be read,
    // or if the folder holds a link (which could point at anything).
    static func fingerprint(_ url: URL) -> String? {
        func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        let files = FileManager.default
        var isDirectory: ObjCBool = false
        guard files.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return nil }
        guard isDirectory.boolValue else { return (try? Data(contentsOf: url)).map(hash) }
        guard let paths = try? files.subpathsOfDirectory(atPath: url.path) else { return nil }
        var manifest = ""
        for path in paths.sorted() {
            let child = url.appendingPathComponent(path)
            switch (try? files.attributesOfItem(atPath: child.path))?[.type] as? FileAttributeType {
            case .typeDirectory: manifest += path + "\0\n"
            case .typeRegular:
                guard let data = try? Data(contentsOf: child) else { return nil }
                manifest += path + "\0" + hash(data) + "\n"
            default: return nil
            }
        }
        return hash(Data(manifest.utf8))
    }
}

// Milestone 11c: runs the user's own scripts. Each one is launched with posix_spawn as the
// leader of its own process group, so Stop and the timeout can end the script AND anything it
// started (a plain Process only reaches the script itself). Output is combined stdout and
// stderr, the last 64 KB kept. Runs live in memory only. Names, arguments and output are
// never logged; the diagnostics line carries outcomes and counts only.
@MainActor @Observable
final class TaskRunner {
    nonisolated static let fakeLaunchArgument = "--vexi-fake-tasks"
    static let maxOutputBytes = 64 * 1024
    static let maxRuns = 20
    static let maxRunning = 3
    nonisolated static let environmentPath = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"

    enum Status: Equatable {
        case running
        case finished
        case failed(exitCode: Int32)
        case timedOut
        case stopped
        case couldNotStart(String)
    }

    enum StartRefusal: Error, Equatable { case tooMany, alreadyRunning, notApproved }

    struct TaskRun: Identifiable, Equatable {
        let id: UUID
        let taskName: String
        let argument: String?
        let startTime: Date
        var status: Status = .running
        var endTime: Date?
        // Combined stdout and stderr in arrival order; only the last 64 KB is kept.
        var outputData = Data()
        // Everything the script printed, even what was dropped from the end of the box.
        var totalBytes = 0
        fileprivate var stderrData = Data()

        var output: String { String(decoding: outputData, as: UTF8.self) }
        // The last ~10 lines of stderr only, for the "failed" line.
        var stderrTail: String {
            String(decoding: stderrData, as: UTF8.self).split(whereSeparator: \.isNewline).suffix(10).joined(separator: "\n")
        }
        var isRunning: Bool { status == .running }
    }

    // Newest first, at most 20.
    private(set) var runs: [TaskRun] = []
    // Called once per run when it ends (for any reason).
    var onFinish: ((TaskRun) -> Void)?
    // Outcomes and counts only, never names or output.
    var onDiagnostic: ((String) -> Void)?
    var isAnyRunning: Bool { runs.contains { $0.isRunning } }

    private let timeoutSeconds: @MainActor () -> TimeInterval
    private let killGrace: TimeInterval
    private let home: URL
    private let approvals: ScriptApprovals
    // Asks the user about a new (false) or changed (true) script. Refuses unless one is supplied.
    private let confirm: @MainActor (TaskItem, Bool) -> Bool
    private var groups: [UUID: pid_t] = [:]
    private var endReasons: [UUID: Status] = [:]
    private var watchers: [UUID: [Task<Void, Never>]] = [:]

    // The timeout is read at each start (the UI passes the preference). Tests pass a short one.
    init(timeoutSeconds: @escaping @MainActor () -> TimeInterval = { 300 },
         killGrace: TimeInterval = 3,
         home: URL = FileManager.default.homeDirectoryForCurrentUser,
         approvals: ScriptApprovals = ScriptApprovals(store: InMemorySecretStore()),
         confirm: @escaping @MainActor (TaskItem, Bool) -> Bool = { _, _ in false }) {
        self.timeoutSeconds = timeoutSeconds
        self.killGrace = killGrace
        self.home = home
        self.approvals = approvals
        self.confirm = confirm
    }

    // A launch that fails (missing file, no permission) still returns .success: the run is in
    // `runs` as .couldNotStart and onFinish has been called.
    func start(_ item: TaskItem, argument: String?) -> Result<TaskRun.ID, StartRefusal> {
        // Before the running checks: the question can stay open while something else starts.
        guard isApproved(item) else { return .failure(.notApproved) }
        if runs.filter(\.isRunning).count >= Self.maxRunning { return .failure(.tooMany) }
        if runs.contains(where: { $0.isRunning && $0.taskName == item.name }) { return .failure(.alreadyRunning) }
        var run = TaskRun(id: UUID(), taskName: item.name, argument: argument, startTime: Date())
        let command = TaskLibrary.command(for: item, argument: argument, home: home)
        let spawned = Self.spawn(command.executable, command.arguments, home: home)
        runs.insert(run, at: 0)
        trimRuns()
        guard case .success(let process) = spawned else {
            if case .failure(let error) = spawned { run.status = .couldNotStart(error.message) }
            end(run)
            return .success(run.id)
        }
        let id = run.id
        groups[id] = process.pid
        monitor(process, id: id)
        let limit = max(timeoutSeconds(), 0.1)
        watchers[id] = [Task { [weak self] in
            try? await Task.sleep(for: .seconds(limit))
            self?.signal(id, reason: .timedOut)
        }]
        return .success(id)
    }

    private func isApproved(_ item: TaskItem) -> Bool {
        // An unreadable or missing file is left to the launch, which reports "couldn't start".
        guard FileManager.default.fileExists(atPath: item.url.path) else { return true }
        guard let fingerprint = ScriptApprovals.fingerprint(item.url) else { return false }
        let known = approvals.approved(item.url)
        if known == fingerprint { return true }
        // Checked again after the answer, in case it changed while the question was open.
        guard confirm(item, known != nil), ScriptApprovals.fingerprint(item.url) == fingerprint else { return false }
        approvals.approve(item.url, fingerprint)
        return true
    }

    // A polite stop, then a forced one after 3 seconds.
    func stop(_ id: TaskRun.ID) { signal(id, reason: .stopped) }

    // For app quit: both signals to every running group at once, no waiting.
    func stopAll() {
        for pid in groups.values { kill(-pid, SIGTERM); kill(-pid, SIGKILL) }
    }

    func run(_ id: TaskRun.ID) -> TaskRun? { runs.first { $0.id == id } }

    // MARK: - Ending

    private func signal(_ id: UUID, reason: Status) {
        guard let pid = groups[id], endReasons[id] == nil else { return }
        endReasons[id] = reason
        kill(-pid, SIGTERM)
        let grace = killGrace
        // Not kept in `watchers`: the leader exiting cancels those, and a child that ignored TERM
        // must still get its SIGKILL after the full grace. A group with a live member keeps its
        // pgid, so this can't hit a reused id; an empty group just returns ESRCH.
        Task {
            try? await Task.sleep(for: .seconds(grace))
            kill(-pid, SIGKILL)
        }
    }

    private func append(_ id: UUID, _ data: Data, isError: Bool) {
        guard let index = runs.firstIndex(where: { $0.id == id }) else { return }
        runs[index].totalBytes += data.count
        runs[index].outputData.append(data)
        if runs[index].outputData.count > Self.maxOutputBytes {
            runs[index].outputData = Data(runs[index].outputData.suffix(Self.maxOutputBytes))
        }
        if isError {
            runs[index].stderrData.append(data)
            if runs[index].stderrData.count > 8192 { runs[index].stderrData = Data(runs[index].stderrData.suffix(8192)) }
        }
    }

    private func exited(_ id: UUID, raw: Int32) {
        guard var run = runs.first(where: { $0.id == id }) else { return }
        let signalNumber = raw & 0x7f
        let code = (raw >> 8) & 0xff
        if let reason = endReasons[id] {
            run.status = reason
        } else if signalNumber == 0 {
            run.status = code == 0 ? .finished : .failed(exitCode: Int32(code))
        } else {
            run.status = .failed(exitCode: 128 + Int32(signalNumber))
        }
        groups[id] = nil
        endReasons[id] = nil
        watchers[id]?.forEach { $0.cancel() }
        watchers[id] = nil
        end(run)
    }

    private func end(_ finished: TaskRun) {
        var run = finished
        run.endTime = Date()
        if let index = runs.firstIndex(where: { $0.id == run.id }) { runs[index] = run }
        let seconds = Int(run.endTime!.timeIntervalSince(run.startTime).rounded())
        switch run.status {
        case .finished: onDiagnostic?("Task: finished in \(seconds) s")
        case .failed(let code): onDiagnostic?("Task: failed, exit \(code)")
        case .timedOut: onDiagnostic?("Task: timed out")
        case .stopped: onDiagnostic?("Task: stopped")
        case .couldNotStart: onDiagnostic?("Task: could not start")
        case .running: break
        }
        onFinish?(run)
    }

    private func trimRuns() {
        while runs.count > Self.maxRuns, let index = runs.lastIndex(where: { !$0.isRunning }) { runs.remove(at: index) }
    }

    // MARK: - Process plumbing

    private struct Spawned: Sendable { let pid: pid_t; let outFD: Int32; let errFD: Int32 }
    private struct SpawnError: Error { let message: String }

    nonisolated private static func spawn(_ executable: URL, _ arguments: [String], home: URL) -> Result<Spawned, SpawnError> {
        var outPipe: [Int32] = [0, 0], errPipe: [Int32] = [0, 0]
        guard pipe(&outPipe) == 0 else { return .failure(SpawnError(message: String(cString: strerror(errno)))) }
        guard pipe(&errPipe) == 0 else {
            close(outPipe[0]); close(outPipe[1])
            return .failure(SpawnError(message: String(cString: strerror(errno))))
        }
        // Close-on-exec everywhere, so a task never holds another task's pipes. The dup2'd
        // copies on 1 and 2 are not close-on-exec.
        for fd in outPipe + errPipe { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
        posix_spawn_file_actions_addchdir_np(&actions, home.path)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawnattr_setpgroup(&attributes, 0)

        func cStrings(_ strings: [String]) -> [UnsafeMutablePointer<CChar>?] {
            var pointers: [UnsafeMutablePointer<CChar>?] = []
            for string in strings { pointers.append(strdup(string)) }
            return pointers + [nil]
        }
        let argv = cStrings([executable.path] + arguments)
        let envp = cStrings(["PATH=\(environmentPath)", "HOME=\(home.path)"])
        defer { (argv + envp).forEach { free($0) } }

        var pid: pid_t = 0
        let result = posix_spawn(&pid, executable.path, &actions, &attributes, argv, envp)
        close(outPipe[1]); close(errPipe[1])
        guard result == 0 else {
            close(outPipe[0]); close(errPipe[0])
            return .failure(SpawnError(message: String(cString: strerror(result))))
        }
        return .success(Spawned(pid: pid, outFD: outPipe[0], errFD: errPipe[0]))
    }

    // One background thread per run: polls both pipes and the process, and hands chunks to the
    // main actor in order. Polling (not waiting for end-of-file) means a leftover background
    // child holding a pipe open can't hang the run.
    private func monitor(_ process: Spawned, id: UUID) {
        let runner = self
        DispatchQueue.global(qos: .utility).async {
            var fds = [process.outFD, process.errFD]
            var buffer = [UInt8](repeating: 0, count: 16384)
            var raw: Int32 = 0
            var reaped = false
            func pump(wait: Int32) -> Bool {
                var polls = fds.map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
                guard poll(&polls, 2, wait) > 0 else { return false }
                var any = false
                for (index, entry) in polls.enumerated() where entry.revents != 0 && fds[index] >= 0 {
                    let count = Darwin.read(fds[index], &buffer, buffer.count)
                    if count > 0 {
                        any = true
                        let data = Data(buffer.prefix(count))
                        let isError = index == 1
                        DispatchQueue.main.async { MainActor.assumeIsolated { runner.append(id, data, isError: isError) } }
                    } else {
                        close(fds[index]); fds[index] = -1
                    }
                }
                return any
            }
            while !reaped {
                _ = pump(wait: 100)
                var status: Int32 = 0
                if waitpid(process.pid, &status, WNOHANG) == process.pid { raw = status; reaped = true }
            }
            while pump(wait: 0) {}
            fds.filter { $0 >= 0 }.forEach { close($0) }
            DispatchQueue.main.async { MainActor.assumeIsolated { runner.exited(id, raw: raw) } }
        }
    }

    // MARK: - UI tests

    // A temporary scripts folder for UI tests started with --vexi-fake-tasks.
    nonisolated static func fakeFolder() -> URL {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("VexiFakeTasks", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let scripts = [
            "ok.sh": "#!/bin/sh\necho \"all good\"\n",
            "fail.sh": "#!/bin/sh\necho \"broke\" >&2\nexit 3\n",
            "slow.sh": "#!/bin/sh\nsleep 30\n",
        ]
        for (name, body) in scripts {
            let url = folder.appendingPathComponent(name)
            try? body.write(to: url, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        return folder
    }
}
