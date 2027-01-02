import Foundation

// launchd sends stdout to the daemon log, a file, which makes it block-buffered:
// lines would appear only once the buffer filled. Flush each line instead.
setvbuf(stdout, nil, _IOLBF, 0)

let usage = """
Usage: superlinear [--config <path>]
       superlinear install [--force]
       superlinear uninstall
       superlinear status [--since <duration>] [--status <names>] [--workspace <names>] [--config <path>]
       superlinear stats [--config <path>]
       superlinear proposals [--workspace <name>] [--config <path>]
       superlinear plan [--workspace <name>] [--config <path>]
       superlinear roadmap [--workspace <names>] [--json] [--config <path>]
       superlinear dashboard [--port <number>] [--open] [--config <path>]
       superlinear resume

Watches Linear for new issues and starts an autonomous Claude Code agent
for each one. With no subcommand, runs the daemon in the foreground.

Subcommands:
  install     Write the launchd agent for this binary and load it, so the
              daemon starts at login. Reinstalling reloads it. A Homebrew
              binary leaves an agent that runs a local build in place;
              --force replaces it anyway.
  uninstall   Unload the launchd agent and remove it.
  status      List, for each workspace, what waits on you: open pull
              requests for Linear issues, those holding back the most work
              first, with review and CI state, and the proposals waiting in
              Linear; drafts; then its tasks: agents running or queued, and
              tasks completed, with pull request URLs. A task is completed
              once its pull request is merged and its Linear issue is done.
              Then what superlinear did on its own since --since (default
              24h), and the risks: pauses, CI failing on the default branch,
              the GitHub rate limit.
              --status shows only the named sections, comma-separated:
              awaiting-review (what waits on you), drafts, running,
              addressing-review, resolving-conflicts, interrupted, queued,
              blocked, needs-human, open-pull-requests, merged,
              no-pull-request, completed, closed, done, risks, stale.
              --workspace shows only the named workspaces, comma-separated.
              Either option may repeat.
  stats       Measure the agents' work: how many items each status section
              holds across all workspaces; per pull request, the lines,
              files, tokens, agent time and CI time, with medians and
              histograms; the totals over every tracked task; and the same
              by project. Reads the Claude transcripts, the CI runs and the
              local repositories, so it takes longer than status.
  proposals   List the changes to Linear that superlinear proposed: those
              pending, with where they wait in Linear, then those applied,
              rejected or expired in the last 7 days, with reasons, sources
              and diffs. --workspace limits it to one workspace.
  plan        Run the planning job now and wait for it: Claude reviews
              the default branch's new commits, the completed and open
              issues and the spec, and proposes changes to Linear, which
              the daemon puts in Linear for you to accept or reject.
              Without --workspace, runs it for each workspace with
              planning on.
  roadmap     Show the ordered plan across every workspace: a table of
              steps, each with its issues and who does it, an agent or you;
              the waits between workspaces; what you must do now, with the
              step it unblocks; and notes for triage. Prints the roadmap
              the daemon last built, when it started or at the end of a
              planning job; it builds nothing. --workspace shows only the
              part about the named workspaces, comma-separated. --json
              prints it as JSON.
  dashboard   Serve a web page, on this Mac only, that shows each
              workspace's issues as a pipeline: waiting, queued, agent
              running, awaiting merge, done since the last release. It
              refreshes itself. --port sets the port (default 7337);
              --open opens the page in the browser.
  resume      End the pause of Claude sessions that the Claude usage limit
              started, at once, as when you bought more usage. The daemon
              also checks every 15 minutes, and resumes at the reset time.

Options:
  --config <path>   Config file. Default: ~/.config/superlinear/config.json
  --version         Print the version and exit.
  --help, -h        Print this message and exit.
"""

// Subcommands run to completion and exit; they never reach the run loop.
var configPath: String?
switch Command.parse(Array(CommandLine.arguments.dropFirst())) {
case .install(let force):
    let agent = LaunchAgent.current()
    if !force, let devBinary = agent.devBinaryToKeep() {
        print("[superlinear] Kept the agent for the local build at \(devBinary)")
        print("  A local build takes precedence over Homebrew. Use --force to replace it,")
        print("  or `make unload` in the superlinear repo to remove it first.")
        exit(0)
    }
    do {
        try agent.install()
        print("[superlinear] Loaded \(LaunchAgent.label)")
        print("  Agent:  \(agent.plistPath)")
        print("  Binary: \(agent.executablePath)")
        print("  Log:    \(agent.logPath)")
        print("Configure it with: superlinear --help")
        exit(0)
    } catch {
        print("[superlinear] Install failed: \(error.localizedDescription)")
        exit(1)
    }

case .uninstall:
    do {
        try LaunchAgent.current().uninstall()
        print("[superlinear] Unloaded and removed \(LaunchAgent.label)")
        exit(0)
    } catch {
        print("[superlinear] Uninstall failed: \(error.localizedDescription)")
        exit(1)
    }

case .status(let path, let filter, let since):
    // Reads the state file and Linear; it takes no daemon lock, so it runs
    // beside a daemon.
    Task { exit(await StatusCommand.run(configPath: path, filter: filter, since: since)) }
    dispatchMain()

case .stats(let path):
    Task { exit(await StatsCommand.run(configPath: path)) }
    dispatchMain()

case .proposals(let path, let workspace):
    exit(ProposalsCommand.run(configPath: path, workspace: workspace))

case .plan(let path, let workspace):
    Task { exit(await PlanCommand.run(configPath: path, workspace: workspace)) }
    dispatchMain()

case .roadmap(let path, let workspaces, let json):
    Task { exit(await RoadmapCommand.run(configPath: path, workspaces: workspaces, json: json)) }
    dispatchMain()

case .dashboard(let path, let port, let open):
    Task { exit(await DashboardCommand.run(configPath: path, port: port, open: open)) }
    dispatchMain()

case .resume:
    exit(ResumeCommand.run())

case .version:
    print(Superlinear.fullVersion)
    exit(0)

case .help:
    print(usage)
    exit(0)

case .invalid(let message):
    FileHandle.standardError.write(Data("superlinear: \(message)\n\n\(usage)\n".utf8))
    exit(64) // EX_USAGE

case .run(let path):
    configPath = path
}

let stateDirectory = "\(Paths.home)/.local/share/superlinear"
try? FileManager.default.createDirectory(atPath: stateDirectory, withIntermediateDirectories: true)
if case .held(let holder) = DaemonLock.acquire(path: "\(stateDirectory)/daemon.lock") {
    let who = holder.map { "pid \($0)" } ?? "another process"
    print("[superlinear] Another daemon is already running (\(who)); exiting")
    exit(1)
}

// Ignore default signal handlers so DispatchSource can intercept them
signal(SIGTERM, SIG_IGN)
signal(SIGINT, SIG_IGN)
// `superlinear resume` sends SIGUSR1 to end the Claude pause.
signal(SIGUSR1, SIG_IGN)

var daemonTask: Task<Void, Error>?
var runningDaemon: Daemon?
var binaryWatcher: BinaryWatcher?
var configWatcher: ConfigWatcher?

let sigterm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
sigterm.setEventHandler {
    print("[superlinear] Received SIGTERM, shutting down...")
    daemonTask?.cancel()
    exit(0)
}
sigterm.resume()

let sigint = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
sigint.setEventHandler {
    print("[superlinear] Received SIGINT, shutting down...")
    daemonTask?.cancel()
    exit(0)
}
sigint.resume()

let sigusr1 = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
sigusr1.setEventHandler {
    guard let daemon = runningDaemon else { return }
    Task { await daemon.resumeClaude() }
}
sigusr1.resume()

do {
    let path = configPath ?? Config.defaultPath
    let contents = try Data(contentsOf: URL(fileURLWithPath: path))
    let config = try Config.decoded(from: contents)

    if config.workspaces.isEmpty {
        print("[superlinear] No workspaces configured. Edit ~/.config/superlinear/config.json")
        exit(1)
    }

    do {
        try DaemonInfo.current().write()
    } catch {
        print("[superlinear] Could not write \(DaemonInfo.fileURL().path): \(error)")
    }
    let daemon = Daemon(config: config)
    runningDaemon = daemon
    daemonTask = Task {
        try await daemon.run()
    }
    binaryWatcher = BinaryWatcher.watchedPath().map(BinaryWatcher.start)
    configWatcher = ConfigWatcher.start(
        path: path, started: contents,
        restartable: ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == LaunchAgent.label
    )
} catch {
    print("[superlinear] Failed to load config: \(error)")
    exit(1)
}

RunLoop.main.run()
