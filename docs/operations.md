# Operations

How to install and run the daemon, and what it does to keep going: restarts, disk space, and the status report.

<a id="install"></a>
## Installation

From the Homebrew tap:

```sh
brew install --cask armcknight/tools/superlinear
superlinear install     # register the launch agent
```

Or from a checkout:

```sh
make init     # trust the third-party taps, then install the Brewfile
make config   # write an example config, then open it in $EDITOR
make load     # build, install into ~/.local/bin, then register the agent
```

`superlinear install` writes `~/Library/LaunchAgents/com.armcknight.superlinear.plist` and loads it, pointing the agent at whichever binary you ran it from. Re-running it reloads. `superlinear uninstall` stops the agent and removes it. With the cask, the daemon follows Homebrew itself: within a minute of `brew upgrade` it exits and launchd restarts it on the new version, and a few minutes after `brew uninstall` it removes its own agent. A daemon that launchd runs from `~/.local/bin/superlinear` is restarted by `make install` itself, with `launchctl kickstart -k`, as launchd's own restart of a replaced binary can fail with `OS_REASON_CODESIGNING`. Agents in flight carry on through the restart.

If both installs are present, the local build wins. `superlinear install` from the Homebrew binary leaves an agent that runs an existing local build in place; pass `--force` to replace it. The agent runs one binary, so a new build of the other kind does not restart the daemon: to switch, run `superlinear install` from the binary to switch to. `superlinear status` shows which binary the daemon runs. `superlinear --version` tells them apart: a local build appends the commit, as in `1.1.0+d0a4bc2`, plus `.dirty` when the working tree had uncommitted or untracked changes.

The agent is generated rather than checked in because launchd expands neither `~` nor `$HOME` inside a plist — every path in it has to be absolute, so no single file can serve every machine. The cask cannot do this either: Homebrew has no launchd support for casks, and the `service` stanza installs to `~/Library/Services`, which is the Services menu, not an agent.

<a id="usage"></a>
## Usage

```
superlinear [--config <path>]
superlinear install
superlinear uninstall
superlinear status [--since <duration>] [--status <names>] [--workspace <names>] [--config <path>]
superlinear stats [--config <path>]
superlinear proposals [--workspace <name>] [--config <path>]
superlinear plan [--workspace <name>] [--config <path>]
superlinear roadmap [--workspace <names>] [--json] [--config <path>]
superlinear dashboard [--port <number>] [--open] [--config <path>]
superlinear resume
```

With no subcommand it runs the daemon in the foreground, which is how to test a configuration without registering a launch agent. `--config` overrides the default path, `--version` prints the version, and `--help` prints this.

`superlinear roadmap` prints the ordered plan across every workspace, who does each step, and what you must do now: see [The roadmap](planning.md#roadmap).

`superlinear resume` ends a pause of Claude sessions at the usage limit at once, as after you buy more usage or change plans before the reset time. It signals a running daemon, which starts the waiting sessions at once; with no daemon running, it lifts the pause in the state file. See [Usage and spending limits](lifecycle.md#limits).

<a id="restarts"></a>
## Restarts

Agents outlive the daemon, so restarting it — an upgrade, a config edit, `make reload`, a crash — does not stop work in flight. On start, the daemon checks each run left in the state file:

- **Still running:** it waits for that process and records the run finished when it exits.
- **Finished while the daemon was down:** a small wrapper around `work` leaves its exit status in a file, so the run is recorded finished.
- **Interrupted**, as by a reboot: it goes back in the queue at its original place. When it starts, it runs `work start --headless --resume <uuid>`, which continues the same Claude session with a prompt to work out where it stopped and carry on. If Claude had not saved the session yet, it starts again under the same ID instead. A run interrupted three times is abandoned, with a message in the daemon log.
- **Queued and never started:** it stays in the queue.

<a id="disk-space"></a>
## Disk space

Agents' builds fill the disk fast: a SwiftPM `.build` directory or an Xcode DerivedData directory per worktree, often gigabytes each. The daemon frees them with `work clean`, which keeps the worktree:

- **As it goes:** when an agent ends — its work pushed and its pull request opened — its worktree's `.build` and DerivedData are removed.
- **At startup:** every worktree of a configured repository whose agent is not running is cleaned if its build output has been idle for an hour, so one you are using by hand is spared, and the DerivedData of worktrees since removed goes too. The daemon restarts on every upgrade, config edit and login, so anything missed is caught then.
- **On merge:** `work finish` removes the worktree whole, with its DerivedData.
- **Merged branches it could not remove:** at startup, and every 24 hours after, the daemon runs `work finish` on each worktree under `worktrees/`, where `work start` makes them, whose branch's pull request merged with no commit after the merged head, as listed under [Stale branches and worktrees](#status). This catches merges whose removal failed, such as worktrees with submodules before `work` could remove them, and branches merged while the daemon was not watching. It leaves alone a branch with no such worktree, which takes no space and may be your own, the branches of agents running or queued and of merge watches, every branch with no pull request or a closed one, and every branch with commits a merge left out: those stay in `status` for you. It also leaves alone a worktree with changes not committed, in it or in its submodules, since `work finish` deletes ignored files such as `.env` before it finds the changes. A branch it cannot remove is logged once, and tried again at the next sweep.

<a id="status"></a>
## Status

`superlinear status` lists, for each workspace, what waits on you, then the tasks the daemon tracks, grouped by where they stand, then what it did on its own and what puts the work at risk:

| Section | Name | Meaning |
| --- | --- | --- |
| Waiting on you | `awaiting-review` | Every open, non-draft pull request whose branch or title names an issue in the workspace's Linear, tracked by the daemon or not, those holding back the most work first: the open issues their issues block, directly and indirectly, and the pull requests stacked on them, each stack bottom first. A pull request that targets another listed one's branch is listed after it, indented, with "stacked on #n": see [Stacks](lifecycle.md#stacks). Shows the review state — not reviewed, changes requested, approved, new feedback (a review or conversation comment from you that an agent has yet to address), agent addressing review, or agent resolving conflicts — whether it conflicts with its base branch, the CI state, how many issues it blocks, and the URL. Pull requests an agent is working on come last. Then the number of [proposals waiting in Linear](planning.md#standup), labeled `superlinear: proposed`, with a link to each. |
| Draft pull requests | `drafts` | The same, for drafts, with the CI state, each stack bottom first. A draft the daemon made because the pull request below it was closed without a merge says so, and asks for a decision. |
| Running | `running` | An agent works on the issue now. Shows its pid and log. After the tasks, "Comments waiting for an agent" lists your [requests in Linear](planning.md#issue-comments) that wait for an issue's next agent, each with its issue, its first line and a link; this section's name shows them too. |
| Addressing review | `addressing-review` | An agent addresses your review of the issue's pull request, or your comment on it, or is queued to. Shows the pull request, and the pid and log once it runs. An interrupted one is listed as interrupted, and resumes like any other. |
| Resolving conflicts | `resolving-conflicts` | An agent merges the base branch into the branch of the issue's pull request, which conflicts with it, or is queued to. Shows the pull request, and the pid and log once it runs. |
| Fixing CI | `fixing-ci` | An agent fixes CI that failed after the [merge queue](lifecycle.md#merge-queue) merged the default branch into the issue's pull request, or is queued to. Shows the pull request, and the pid and log once it runs. |
| Interrupted | `interrupted` | The agent stopped without finishing, as at a reboot. The daemon resumes it when it next starts. |
| Queued | `queued` | Waiting for a free agent slot, or for a pause at the Claude usage limit to end. A session the limit stopped says so; it resumes first. |
| Blocked | `blocked` | Waiting for the issues blocking it to be completed, canceled or marked a duplicate, as of the daemon's last poll, with its open blockers. Also an issue whose pull request is [stacked](lifecycle.md#stacks) on one closed without a merge: its own pull request is a draft until you decide. |
| Needs human | `needs-human` | A [`humanLabels`](configuration.md#human-labels) label on the issue keeps agents off it, as of the daemon's last poll. Shows the labels. |
| Open pull requests | `open-pull-requests` | The agent finished and its pull request is open. Shown only when open pull requests are not listed for review, because they could not be or because `--status` leaves out both review sections; otherwise they appear above. |
| Merged, issue not done | `merged` | The pull request is merged, but the Linear issue is not in a completed state. |
| Finished without a pull request | `no-pull-request` | The agent ended, but no pull request is open or merged, and the issue is still open. In Linear it has the [needs-human label](lifecycle.md#no-pull-request). |
| Completed | `completed` | The pull request is merged and the Linear issue is done. |
| Closed without a merge | `closed` | The issue was closed in Linear without a merged pull request. |
| Done autonomously | `done` | What the daemon did on its own since `--since` (a number and a unit: `24h`, the default, `7d`, `90m`), oldest first: agents started, finished, failed or stopped; reviews addressed; conflicts resolved; issues completed in Linear after their merge; pull requests merged with [`mergePullRequest`](configuration.md#merge-pull-request) at `auto`, those brought up to date to merge, and CI fixed on them; and proposals applied with `auto`. Not the pull requests you merged: you know those. |
| Risks | `risks` | The active [pauses](lifecycle.md#limits) with the work they hold back, CI failing on the default branch, and GitHub's rate limit when less than a fifth of it is left. |
| Stale branches and worktrees | `stale` | Local branches no longer needed: their pull request merged, or closed without a merge, or, for a worktree under `worktrees/` with no agent running or queued, none was opened. The base branch, branches with an open pull request, and branches of your own without such a worktree are never listed. Each shows its worktree if it has one, its last commit's age, and the commits removing it would lose: for a merged or closed pull request, those made after its head, as a squash merge leaves the rest on no remote branch; otherwise those no remote branch has. `work finish <branch>` removes the branch and its worktree. |

Issues taken from [GitHub](lifecycle.md#github-issues) are listed as `GH-<number>`, with their GitHub state in place of Linear's.

Two options narrow the report:

- `--status <names>` shows only the named sections, by the names in the table, comma-separated: `superlinear status --status running,blocked`. The option may repeat. An unknown name is an error that lists the names there are.
- `--workspace <names>` shows only the named workspaces, comma-separated, in config order: `superlinear status --workspace app,web`. The option may repeat. The pause lines and the polls follow the selection. A name no workspace has is an error that lists the configured ones.

The report begins with a line about the [roadmap](planning.md#roadmap) of every workspace: when it was last built and how many actions it lists for you, or that none is built yet. When a [pause](lifecycle.md#limits) is active, a line for it follows. So does [Fable's usage limit](planning.md#planning-model), while it holds.

The report ends with this command's version and binary, then the daemon's: its pid, version, binary and start time, or that it is not running. It warns when the daemon's binary has been replaced since the daemon started. Last, under **Polls**, each workspace shows when its last poll ended, whether it failed, and when the next one is due, or, once that time has passed, that it is polling now. Each workspace polls on its own loop, which waits its `pollIntervalSeconds` after each poll ends, so each has its own times.

What the agents' work took is not part of the report: see [Stats](#stats).

<a id="stats"></a>
## Stats

`superlinear stats` measures the agents' work across all workspaces. It gathers the same tasks and pull requests as `status`, then reads the Claude transcripts of each branch, lists the repository's CI runs with `gh run list`, and diffs each open pull request's branch locally, so it takes longer than `status`. It prints:

- **Counts:** the number of projects, and of items in each [status](#status) section, across all workspaces, the proposals in Linear among them.
- **Out of sync:** for each workspace whose open pull requests fork off local commits not yet pushed, how many do. GitHub shows such pull requests larger than they are; the stats measure them from the local fork point, and warn to push the base branch.
- **Per pull request:** the total, median, minimum and maximum of each measure, and a histogram of its values in 16 equal ranges from minimum to maximum, over the agents' pull requests — those of finished tasks that are open or merged, and the open ones listed for review. The measures are lines added and removed and files changed; tokens, cache reads and agent time, from the Claude transcripts; and CI time.
- **All tracked tasks:** the tokens, cache reads, agent time and CI time of every task, with or without a pull request.
- **Comment answers:** how many read-only sessions [answered the owner's comments](lifecycle.md#linear-comments), and their tokens, cache reads and agent time, from the latest 100 such sessions of each workspace that the state file keeps.
- **Planning jobs:** how many [planning jobs](planning.md#daily-planning) ran, and their tokens, cache reads and agent time, from the latest 30 jobs of each workspace that the state file keeps for the daemon and `planning.json` keeps for `superlinear plan`.
- **By project:** each workspace's tasks, pull requests, lines, tokens, agent time and CI time.

Problems that left the stats incomplete, such as Linear, GitHub or the CI runs being out of reach, are printed first as warnings, each with its workspace's name. Like `status`, it takes no daemon lock, so it runs beside a daemon.

Lines and files of an open pull request come from `git diff --shortstat` in the local repository, measured from the later of two fork points: where the branch left the local base branch, and where it left `origin/<base>`. An agent forks off the local base, so when that is ahead of GitHub's, GitHub counts the unpushed commits as part of each pull request. The workspace then shows a warning to push the base branch. Merged pull requests, and branches found neither locally nor on `origin`, use GitHub's numbers.

Tokens are input, cache writes included, plus output; cache reads, much cheaper, are shown apart. The transcripts are found under `~/.claude/projects` by the name of the agent's worktree branch, so they count also after the worktree is removed. Each message counts once, and subagents' tokens count too. Agent time is the time between consecutive entries in the main session's transcripts, leaving out gaps over 30 minutes, as while the Mac slept. CI time is the start-to-end time of the branch's finished GitHub Actions runs, from `gh run list`; a dash means the repository has no runs. A dash in the tokens column means no transcripts were found.

A task is completed only when both its pull request is merged and its Linear issue is done. With Linear's GitHub integration installed for the repository, Linear moves the issue to done when the pull request merges, by default. Without it, the daemon marks the issue done itself on a later poll.

The command reads the state file, asks Linear for the state of each issue the daemon processed and of each issue an open pull request names, and runs `gh pr list` in each repository for the pull requests, their reviews, conversation comments, checks and sizes, `gh api user` for the user whose reviews and comments agents answer, `gh run list` for the CI runs, and `gh api rate_limit` for the rate limit. Where a repository requires no review, the review state comes from the latest reviews: an approval or a change request, or else not reviewed. It needs `gh` signed in. Issues archived in Linear drop out of the list. If Linear or GitHub is out of reach, it prints a warning and shows only the agents in flight.

<a id="dashboard"></a>
## Dashboard

`superlinear dashboard` serves a web page that shows the agents that work on issues, with a pipeline for each configured workspace. The most automated workspaces come first, in the map and in the pipelines: those with the most [automation icons](#dashboard-automation). Workspaces with the same number of icons are in config order. Open the address it prints, or pass `--open` to open it in the browser; <http://127.0.0.1:7337/> shows the same page, without access to the [settings](#dashboard-settings); `--port` sets another port. The command serves the page until you stop it with Control-C. It takes no daemon lock and runs beside the daemon.

<a id="dashboard-map"></a>Under the header, a map shows all work at once: each workspace's name, above a line with a dot for each issue in its pipeline. Marks on the line separate the stages below, in order. A blue dot is an agent or a planning job at work, a yellow triangle needs your attention, a green dot is done, and a hollow dot waits. Point at a dot, or move to it with the Tab key, to see the issue's details; click it to go to the issue's card in the pipeline, or to the workspace's heading for a planning job.

<a id="dashboard-automation"></a>Icons show what each workspace does without you, from its [config](configuration.md#workspace-keys). An icon for something that moves issues to the next stage is between the two stages, both on the map's line and in the pipeline. The others are next to the workspace's name, and have their names in the pipeline's heading. Point at the icons, or move to them with the Tab key, to see what each means; click them on the map to go to the same icons in the pipeline. An automation that is off has no icon, so where there is no Auto-merge icon before the Done stage, the merge waits for you. No setting affects the steps from Queued to Agent running and on to Awaiting merge, so they have no icons:

| Icon | Name | Place | Shown when |
| --- | --- | --- | --- |
| Star | New issues | Before Queued | [`selection`](configuration.md#selection) is `"new"`. |
| Play | Ready issues | Before Queued | `selection` is `"ready"`; the details give the [`readyStates`](configuration.md#ready-states). |
| Circle with a dot | GitHub issues | Before Queued | [`githubIssues`](configuration.md#github-issues) is on. |
| Layers | Stacks | Before Queued | [`stacking`](configuration.md#stacking) is on and [`maxStackDepth`](configuration.md#max-stack-depth) is more than `1`. |
| Up arrow | Promotes issues | Before Queued | `promoteIssue` is `"auto"`. |
| Merging branches | Auto-merge | Before Done | [`mergePullRequest`](configuration.md#merge-pull-request) is `"auto"`. |
| Calendar | Planning | Workspace's name | The [planning job](planning.md#daily-planning) is on. |
| Plus in a square | Creates issues | Workspace's name | [`createIssue`](configuration.md#auto-created-issues) is `"auto"`. |
| Pencil | Other changes | Workspace's name | `editIssue`, `closeIssue`, `changeSpec` or `postProjectUpdate` is `"auto"`; the details say which. |

`addRelation` has no icon: it is `"auto"` by default and starts no work.

Each pipeline has these stages, and each issue is in one:

| Stage | Issues in it |
| --- | --- |
| Waiting | Blocked by other issues, with the blockers; with a [human label](configuration.md#human-labels); whose last agent [ended without a pull request](lifecycle.md#no-pull-request); or whose pull request is [stacked](lifecycle.md#stacks) on one closed without a merge. |
| Queued | Waiting for a free agent slot, in the order they start, or for the [Claude usage limit](lifecycle.md#claude-usage-limit) to reset; or interrupted, until the daemon next starts. |
| Agent running | An agent works now: on the issue, on a review, on conflicts, on failed CI or on your comments. Shows for how long. |
| Awaiting merge | The agent ended, and the daemon watches the issue's pull request. Shows the pull request it is stacked on, if any. |
| Done since *version* | The issue was completed after its pull request merged, and its work is not in a [released version](#dashboard-release) yet. |

<a id="dashboard-release"></a>The last stage is the work that waits for a release. A release is a version tag in the repository, such as `1.2.0`, `v1.2.0` or `1.0.0-RC2+3`, so a release candidate counts as one; a tag such as `v4`, which moves with each release, does not. The stage's heading names the newest. An issue leaves the stage when a version tag has the merge of its pull request, found by the pull request's number in the merge's subject. Where no such commit has the number, as after a rebase merge, an issue completed before the newest version is released. In a repository with no version tag, the heading is "Done, no release found" and the stage has every issue the daemon completed. The state file keeps completed issues for good from the version of superlinear that added this; before, it dropped them after 30 days, and those do not come back.

A card shows the issue's title, and its branch while it is queued or an agent works on it, with links to the issue in Linear and to its pull request. A stage with more than three issues shows the first three and a button for the rest. Between the map and the pipelines, "Running now" lists every agent and planning job at work, in all workspaces; the short sessions that answer comments or build the roadmap are not shown. Above the map are the number of agents running and the most that may run, the daemon, and the active [pauses](lifecycle.md#limits). A workspace's heading shows when it was last polled, whether that failed, and its [planning job](planning.md#daily-planning) while one runs. "Hide idle workspaces" leaves out those with nothing to show, in the map too.

<a id="dashboard-collapse"></a>Click a workspace's name above its pipeline to collapse the pipeline to its heading, and again to show it. A collapsed workspace keeps its line on the map, its agents under "Running now", and the error of a failed poll. Clicking one of its issues, or the icons between two stages, on the map shows its pipeline again. The browser remembers which workspaces are collapsed.

The page refreshes every five seconds from the state file, so it is as current as the daemon's last poll and a refresh asks neither Linear nor GitHub for anything. It reads each clone's version tags every 30 seconds, and every five minutes, while the page is open, it runs `git fetch` for the clone's default branch and the new tags on it, for releases made elsewhere. Titles and links to Linear are not in the state file: the command asks Linear for them once per issue, and GitHub for the titles of [GitHub issues](lifecycle.md#github-issues). For review and CI state, see [Status](#status).

<a id="dashboard-settings"></a>
### Settings

"Settings" at the top of the dashboard opens a page that shows the [config](configuration.md) and edits it: the number of agents at once, and every key of each workspace. It also adds and removes workspaces. A key that the file leaves out shows its default, and stays out of the file until you change it; empty a number to go back to its default.

"Save" writes the config file, and the daemon [takes the change on its own](configuration.md#config-changes). Nothing is written, and the page says why, when:

- a value is not valid, such as a workspace with no name or with the name of another, a new path with no Git repository, or a poll interval under one second;
- the file changed since the page read it, as when you also edit it by hand. "Discard changes" reads the file again.

A save writes the file again in full, indented and with the keys in the order of [the documentation](configuration.md#workspace-keys). Keys superlinear does not know are kept. A file that does not load cannot be edited on the page: correct it by hand first.

The page never shows an API key: it says that a workspace keeps the one it has, unless you type a new one. Be careful when you change a workspace's name: the daemon keeps its state by name, so it no longer follows the agents and pull requests of the old one.

To read or save the settings, the browser needs the key in the address that `superlinear dashboard` prints, which `--open` opens too: `http://127.0.0.1:7337/#key=…`. Each start of the command makes a new key. The browser keeps it, so you need the address once per start. Without it, the dashboard works and the settings do not open.

<a id="dashboard-access"></a>
### Access

The server listens on `127.0.0.1` only, and answers only requests addressed to `127.0.0.1` or `localhost`. Apart from the config, when you save the settings, it changes nothing but what the `git fetch` [above](#dashboard) updates. The dashboard has no password, so any user or program on the Mac can read it, issue titles included. The [settings](#dashboard-settings) need their key, because the config says which repositories agents work in and what they do without you. The server never sends the API keys. The dashboard's data is JSON at `/api/dashboard`; its format may change.

<a id="make-targets"></a>
## Make targets

| Target | Effect |
| --- | --- |
| `init` | Trust the third-party taps, then install the [Brewfile](../Brewfile). Run by `work start` in each new worktree, so it is idempotent. |
| `build` | Build the release binary. |
| `test` | Run the unit tests. |
| `check-docs` | Check that the relative links and anchors in the README and `docs/` resolve, and that `docs/anchors.md` lists every anchor. CI runs it. |
| `install` | Build with the git commit in the version, then copy the binary to `~/.local/bin`. Warns when another `superlinear` shadows it in `PATH`. |
| `load` | Install, then register and start the launch agent. |
| `unload` | Stop the launch agent and remove it. |
| `reload` | `unload` then `load`. |
| `logs` | Follow the daemon log. |
| `config` | Create the example config if absent, then open it. |
| `status` | Show whether launchd is running the daemon. |
| `reset` | Delete state, run records and per-issue logs, and kill leftover `superlinear_*` tmux sessions. The next poll starts over as for a new workspace: see [First poll](lifecycle.md#first-poll). Agents already running are not stopped. |
| `patch` | Bump the version and commit. Also `minor`, `major`. |
| `deploy` | Tag and push the current version, shipping the stable cask. Also `deploy-beta` for an RC. |

`make help` prints this list too.

<a id="releasing"></a>
## Releasing superlinear

A person releases superlinear, as any project: see [the release rule](builds.md#release-rule).

```sh
make patch      # or minor / major — bumps Sources/superlinear/Version.swift
make deploy     # tag and push, which ships the cask
```

The tag triggers the release workflow, which checks the tag against the version in source, builds, Developer ID signs and notarizes, then bumps `Casks/superlinear.rb` in the tap. `make deploy-beta` cuts a release candidate into the `superlinear-rc` cask instead.

Signing is on because launchd starts this binary, not your shell. An unsigned CLI is fine when a shell runs it; a quarantined binary launched by launchd is not.
