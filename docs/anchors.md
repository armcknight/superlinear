# Anchors

Other repositories link to these sections, so their addresses must not change. Each section has an explicit anchor, `<a id="…"></a>`, above its heading, so a heading can be renamed without breaking a link. To link to a section from another repository, use its anchor below.

Rules:

- Do not rename or remove an anchor. When a section moves, move its anchor with it. When a section goes away, keep its anchor at the section that replaces it.
- Each new section that other repositories may link to gets an anchor, and a line here.
- `make check-docs`, which CI runs, fails when a link or anchor does not resolve, or when an anchor in `docs/` is not listed here.

## [The life of an issue](lifecycle.md)

| Anchor | Section |
| --- | --- |
| [`lifecycle.md#overview`](lifecycle.md#overview) | Overview: from issue to merge, step by step. |
| [`lifecycle.md#selection`](lifecycle.md#selection) | Selection: which issues superlinear picks, in `new` and `ready` mode. |
| [`lifecycle.md#first-poll`](lifecycle.md#first-poll) | The first poll of a new workspace. |
| [`lifecycle.md#github-issues`](lifecycle.md#github-issues) | GitHub issues: issues you open or comment `/superlinear-do` on. |
| [`lifecycle.md#ready-gate`](lifecycle.md#ready-gate) | The ready gate: blockers, human labels and holds. |
| [`lifecycle.md#agent`](lifecycle.md#agent) | The agent: the queue, the worktree and the prompt. |
| [`lifecycle.md#own-repository`](lifecycle.md#own-repository) | Agents stay in their own repository. |
| [`lifecycle.md#no-pull-request`](lifecycle.md#no-pull-request) | The label on an issue whose agent ended without a pull request. |
| [`lifecycle.md#linear-key`](lifecycle.md#linear-key) | The workspace's Linear key in every Claude session. |
| [`lifecycle.md#pull-request`](lifecycle.md#pull-request) | The pull request, and how the daemon follows it. |
| [`lifecycle.md#values-added-later`](lifecycle.md#values-added-later) | Values GitHub or Linear add after a build: pull request states, run statuses, state and relation types. |
| [`lifecycle.md#reviews`](lifecycle.md#reviews) | Reviews that bring an agent back. |
| [`lifecycle.md#linear-comments`](lifecycle.md#linear-comments) | Comments in Linear that bring an agent back. |
| [`lifecycle.md#conflicts`](lifecycle.md#conflicts) | Conflicts with the base branch. |
| [`lifecycle.md#stacks`](lifecycle.md#stacks) | Stacks: dependent work on open pull requests. |
| [`lifecycle.md#stackable`](lifecycle.md#stackable) | Which issues stack. |
| [`lifecycle.md#no-native-stacks`](lifecycle.md#no-native-stacks) | Why GitHub's native stacks are not used. |
| [`lifecycle.md#never-rewritten`](lifecycle.md#never-rewritten) | Reviewed pull requests are never rewritten. |
| [`lifecycle.md#keeping-stacks-current`](lifecycle.md#keeping-stacks-current) | Keeping a stack current. |
| [`lifecycle.md#limits`](lifecycle.md#limits) | Usage and spending limits: pausing and resuming. |
| [`lifecycle.md#claude-usage-limit`](lifecycle.md#claude-usage-limit) | The Claude usage limit, and `superlinear resume`. |
| [`lifecycle.md#spending-limit`](lifecycle.md#spending-limit) | The GitHub Actions spending limit. |
| [`lifecycle.md#auto-merge`](lifecycle.md#auto-merge) | Automatic merges with `mergePullRequest`. |
| [`lifecycle.md#merge-queue`](lifecycle.md#merge-queue) | The merge queue: one pull request at a time, brought up to date first. |
| [`lifecycle.md#merge`](lifecycle.md#merge) | The merge and completion. |
| [`lifecycle.md#started-issue-sweep`](lifecycle.md#started-issue-sweep) | Started issues the daemon does not follow. |
| [`lifecycle.md#after-merge`](lifecycle.md#after-merge) | What follows a merge. |

## [Planning](planning.md)

| Anchor | Section |
| --- | --- |
| [`planning.md#proposals`](planning.md#proposals) | Proposals and trust levels. |
| [`planning.md#trust-levels`](planning.md#trust-levels) | The trust levels: `auto`, `review` and `never`. |
| [`planning.md#proposal-kinds`](planning.md#proposal-kinds) | The kinds of proposal and their default trust levels. |
| [`planning.md#proposal-rules`](planning.md#proposal-rules) | The rules for applying a proposal. |
| [`planning.md#duplicate-check`](planning.md#duplicate-check) | Duplicate issues: how a new issue is compared with open issues and proposals, and merged. |
| [`planning.md#audit-log`](planning.md#audit-log) | The audit log, and `superlinear proposals`. |
| [`planning.md#daily-planning`](planning.md#daily-planning) | The planning job. |
| [`planning.md#expired-proposals`](planning.md#expired-proposals) | Expired proposals, looked at again by the next planning job. |
| [`planning.md#planning-model`](planning.md#planning-model) | The model for planning and answers: Fable, and Opus at Fable's limit. |
| [`planning.md#roadmap`](planning.md#roadmap) | The roadmap: the ordered plan across every workspace, and `superlinear roadmap`. |
| [`planning.md#roadmap-session`](planning.md#roadmap-session) | The roadmap session: what it reads and what it may run. |
| [`planning.md#roadmap-who`](planning.md#roadmap-who) | Who does a step of the roadmap: the rules the data settles. |
| [`planning.md#roadmap-cross-workspace`](planning.md#roadmap-cross-workspace) | Waits across workspaces: identifiers of another workspace's team. |
| [`planning.md#follow-ups`](planning.md#follow-ups) | Follow-ups from agents. |
| [`planning.md#follow-ups-other-workspaces`](planning.md#follow-ups-other-workspaces) | Follow-ups for another workspace's project. |
| [`planning.md#standup`](planning.md#standup) | Reviewing proposals in Linear. The anchor keeps the name of the command this replaced. |
| [`planning.md#proposal-comments`](planning.md#proposal-comments) | Questions and requests in comments, answered in Linear. |
| [`planning.md#issue-comments`](planning.md#issue-comments) | Comments on every issue of the watched teams, handled by the issue's state. |
| [`planning.md#spec-comments`](planning.md#spec-comments) | Comments on the spec document. |
| [`planning.md#standup-needs-human`](planning.md#standup-needs-human) | Signing off Needs human issues in Linear. |
| [`planning.md#project-updates`](planning.md#project-updates) | Project updates. |

## [Bootstrap](bootstrap.md)

| Anchor | Section |
| --- | --- |
| [`bootstrap.md#components`](bootstrap.md#components) | Components. |
| [`bootstrap.md#manifests`](bootstrap.md#manifests) | Component manifests. |
| [`bootstrap.md#secrets`](bootstrap.md#secrets) | Secrets and where they come from. |
| [`bootstrap.md#needs-human-steps`](bootstrap.md#needs-human-steps) | Steps that need a person. |
| [`bootstrap.md#bootstrap-check`](bootstrap.md#bootstrap-check) | `bootstrap --check`. |

## [Builds](builds.md)

| Anchor | Section |
| --- | --- |
| [`builds.md#ci`](builds.md#ci) | CI. |
| [`builds.md#testflight`](builds.md#testflight) | TestFlight builds: staging builds on demand, and TestFlight uploads by hand with `make deploy-beta`. |
| [`builds.md#nightly-testflight`](builds.md#nightly-testflight) | The old name of `builds.md#testflight`, kept for links to it. |
| [`builds.md#build-numbers`](builds.md#build-numbers) | Build numbers. |
| [`builds.md#release-rule`](builds.md#release-rule) | The release rule: agents never release. |
| [`builds.md#testflight-feedback`](builds.md#testflight-feedback) | TestFlight feedback: testers' feedback and crash reports become proposals, with their screenshots and crash logs attached. |

## [Configuration](configuration.md)

| Anchor | Section |
| --- | --- |
| [`configuration.md#top-level-keys`](configuration.md#top-level-keys) | Top-level keys. |
| [`configuration.md#workspaces`](configuration.md#workspaces) | `workspaces` |
| [`configuration.md#max-concurrent-agents`](configuration.md#max-concurrent-agents) | `maxConcurrentAgents` |
| [`configuration.md#workspace-keys`](configuration.md#workspace-keys) | Workspace keys. |
| [`configuration.md#name`](configuration.md#name) | `name` |
| [`configuration.md#api-key`](configuration.md#api-key) | `apiKey` |
| [`configuration.md#repo-path`](configuration.md#repo-path) | `repoPath` |
| [`configuration.md#team-ids`](configuration.md#team-ids) | `teamIds` |
| [`configuration.md#poll-interval-seconds`](configuration.md#poll-interval-seconds) | `pollIntervalSeconds` |
| [`configuration.md#github-issues`](configuration.md#github-issues) | `githubIssues` |
| [`configuration.md#selection`](configuration.md#selection) | `selection` |
| [`configuration.md#ready-states`](configuration.md#ready-states) | `readyStates` |
| [`configuration.md#human-labels`](configuration.md#human-labels) | `humanLabels` |
| [`configuration.md#autonomy`](configuration.md#autonomy) | `autonomy` |
| [`configuration.md#proposal-expiry-days`](configuration.md#proposal-expiry-days) | `proposalExpiryDays` |
| [`configuration.md#planning`](configuration.md#planning) | `planning` |
| [`configuration.md#stacking`](configuration.md#stacking) | `stacking` |
| [`configuration.md#max-stack-depth`](configuration.md#max-stack-depth) | `maxStackDepth` |
| [`configuration.md#autonomy-levels`](configuration.md#autonomy-levels) | The `autonomy` map and its trust levels. |
| [`configuration.md#merge-pull-request`](configuration.md#merge-pull-request) | `mergePullRequest`: who merges agents' pull requests. |
| [`configuration.md#auto-created-issues`](configuration.md#auto-created-issues) | The state of a new issue created at `auto`. |
| [`configuration.md#planning-keys`](configuration.md#planning-keys) | The `planning` keys. |
| [`configuration.md#config-changes`](configuration.md#config-changes) | Changing the config. |
| [`configuration.md#files`](configuration.md#files) | The files superlinear reads and writes. |

## [Operations](operations.md)

| Anchor | Section |
| --- | --- |
| [`operations.md#install`](operations.md#install) | Installation. |
| [`operations.md#usage`](operations.md#usage) | Usage. |
| [`operations.md#restarts`](operations.md#restarts) | Restarts. |
| [`operations.md#disk-space`](operations.md#disk-space) | Disk space. |
| [`operations.md#status`](operations.md#status) | `superlinear status`. |
| [`operations.md#stats`](operations.md#stats) | `superlinear stats`. |
| [`operations.md#dashboard`](operations.md#dashboard) | `superlinear dashboard`: the web page with a pipeline per workspace. |
| [`operations.md#dashboard-map`](operations.md#dashboard-map) | The dashboard's map: a dot for each issue, by workspace. |
| [`operations.md#dashboard-automation`](operations.md#dashboard-automation) | The dashboard's icons for what each workspace does without you. |
| [`operations.md#dashboard-release`](operations.md#dashboard-release) | What the dashboard counts as released, and as waiting for a release. |
| [`operations.md#dashboard-collapse`](operations.md#dashboard-collapse) | Collapsing a workspace's pipeline on the dashboard. |
| [`operations.md#dashboard-settings`](operations.md#dashboard-settings) | The dashboard's page that shows and edits the config. |
| [`operations.md#dashboard-access`](operations.md#dashboard-access) | Who can read the dashboard and change its settings. |
| [`operations.md#make-targets`](operations.md#make-targets) | Make targets. |
| [`operations.md#releasing`](operations.md#releasing) | Releasing superlinear. |
