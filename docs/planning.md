# Planning

How superlinear keeps the plan in Linear up to date: it proposes changes in Linear, where you accept or reject them, or let them through on their own.

<a id="proposals"></a>
## Proposals and trust levels

superlinear can propose changes to the Linear workspace: new issues, edits, closures, relations, promotions from Backlog to Todo, spec changes, and project updates. Each proposal is kept in the state file with its kind, its target (an issue, a project, a document, or for a new issue its team), the change itself (for an edit, the old and the new text, so a diff can be shown), the reason, its source (a pull request, a commit range, an agent session with its issue and pull request, a workflow run, or a TestFlight item), when it was made, and its status: `pending`, `applied`, `rejected` or `expired`, with the reason for a rejection. [Agents' follow-ups](#follow-ups), failing CI on the default branch, TODOs in merged pull requests, [TestFlight feedback](builds.md#testflight-feedback), and the [planning job](#daily-planning) make proposals.

<a id="trust-levels"></a>
### Trust levels

The workspace's [`autonomy`](configuration.md#autonomy) config sets what happens to each kind:

| Level | Effect |
| --- | --- |
| `auto` | Applied at once, and still listed for review. A new issue is created in a state an agent starts from: see [New issues at `auto`](configuration.md#auto-created-issues). |
| `review` | Put in Linear for you to approve or reject there. See [Reviewing proposals in Linear](#standup). |
| `never` | Not proposed at all. |

<a id="proposal-kinds"></a>
### Kinds

| Kind | Change | Default |
| --- | --- | --- |
| `createIssue` | A new issue. | `review` |
| `editIssue` | A new description, or managed block, for an issue. | `review` |
| `closeIssue` | Moves an issue to its team's first canceled state. | `review` |
| `addRelation` | Relates two issues: `blocks`, `duplicate`, `related` or `similar`. | `auto` |
| `promoteIssue` | Moves an issue from Backlog to its team's first unstarted state, such as Todo, as when its blockers are done. | `review` |
| `changeSpec` | A new description for a project, or new content for a document. | `review` |
| `postProjectUpdate` | Posts a project update. The proposal names the project's overview issue, on which it is proposed; without one it is not proposed. | `review` |

<a id="proposal-rules"></a>
### Rules for applying a proposal

- **Its own issues are labelled.** Each issue superlinear creates gets the label `superlinear`, which it creates in the team when neither the team nor the workspace has it, and ends with a "Source" line linking to where it came from. Project updates end with the same line.
- **Your text is yours.** In an issue without the `superlinear` label, an edit changes only the managed block between `<!-- superlinear -->` and `<!-- /superlinear -->`, which Linear does not show; it adds the block at the end when there is none. The rest of the description is left exactly as it was. In an issue with the label, an edit replaces the description.
- **Hands off.** An issue with the label `superlinear: hands off` is never edited, closed, promoted or related. A proposal to change one is rejected.
- **No lost updates.** An edit or a spec change records the text it replaces. Before it applies one, superlinear reads the target again. If that text changed, the proposal is not applied but stays pending, sent back for review with a note, even when its kind is `auto`: it is [asked again in Linear](#standup), against the text as it is now. Only the text the proposal replaces counts, with no whitespace at its ends: a comment, a reaction, a label or an edit to another part of the issue, superlinear's own included, does not send a proposal back. A closure is not applied to an issue that is completed, canceled or a duplicate already, and a promotion only to an issue still in the backlog.
- **Closed issues stay closed.** An edit, closure or promotion of an issue that is completed, canceled or marked a duplicate is not applied, even when its kind is `auto` or you approved it: it is rejected, with that as the reason. One that waits in Linear is rejected at the next poll, before your reactions are read, so its comment says so and the `superlinear: proposed` label comes off. Relations still apply.
- **No duplicates.** A change already pending, or rejected before, is not proposed again: the same kind and target, and for a new issue the same title once case and punctuation are set aside, for a relation the same other issue and type. A new issue is also compared with the open issues and proposals by an agent, for the same work in other words: see [Duplicate issues](#duplicate-check).
- **Proposals expire.** A proposal still pending [`proposalExpiryDays`](configuration.md#proposal-expiry-days) days after it was [put in Linear](#standup) expires: its comment says so, or its issue is canceled with a note. One not yet in Linear does not expire. Applied and expired proposals drop out of the state file 30 days after; rejected ones stay, to keep the change from coming back. The next [planning job](#expired-proposals) looks at expired proposals again, and proposes again those still right.

<a id="duplicate-check"></a>
### Duplicate issues

Before a new issue is proposed, superlinear looks for the same work under another title. Its candidates are:

- the open issues in its team that Linear's search finds for its title, at most 10;
- the team's proposed issues that are pending or were rejected, at most 20, newest first. One already in Linear counts as the issue it is.

When there is one or more, a short headless Claude session, `claude -p` with no tools, gets the new issue's title and description and each candidate's, and says whether the new issue is the same work as one of them, may be the same work as some, or is the same work as none. Two issues are the same work when doing one would do the other: "Retry failed syncs" and "Make sync robust to network errors" are. Duplicates can say different things, so superlinear merges them, rather than keeping one and losing the other:

| The new issue is | What is proposed |
| --- | --- |
| The same work as an open issue, and says something that issue does not | An `editIssue` proposal that adds what it says to that issue, under the heading `Also from "<title>"`: to the description of an issue superlinear created, or else to the managed block. Its files, such as a TestFlight screenshot or crash log, are attached to that issue when the edit is applied. |
| The same work as an open issue, and adds no text but has files | An `editIssue` proposal that adds the line `Attached: <file names>.` under the heading `Also from "<title>"`, and attaches the files to that issue when the edit is applied. |
| The same work as an open issue, and adds nothing | Nothing, or, for an issue that follows from another, a `related` relation between that one and the open one. |
| The same work as a pending proposal not yet in Linear | Nothing new: what it adds goes into that proposal's description, and its files, such as a TestFlight screenshot or crash log, go with that proposal's own, to be attached to the issue it creates. When it adds no text but has files that proposal does not, the line `Attached: <file names>.` is added for them. |
| The same work as a rejected proposal | Nothing. |
| Maybe the same work as some candidates | The new issue, for review even when `createIssue` is `auto`, with a comment on the proposed issue that links each candidate. |
| The same work as none | The new issue. |

The session's answer names the candidates by their keys, and keys it does not know are dropped. When the session fails or its answer cannot be read, the daemon logs it and proposes the new issue for review, with every candidate listed. A hands-off issue gets no edit.

On a proposed issue that lists possible duplicates, you decide: accept it, decline it, or mark it a duplicate of one of them in Linear. Marking it a duplicate rejects the proposal, with the issue it duplicates in the reason, and proposes an `editIssue` that adds the proposed issue's description to that issue, so that nothing it says is lost. Reject that edit with 👎 when the issue says it all already.

<a id="audit-log"></a>
### The audit log

Each change applied is appended to `~/.local/share/superlinear/audit/<workspace>.jsonl`: the time, the proposal, and Linear's response, one JSON object a line. A failed write leaves the proposal pending, with the error, and writes nothing to the log.

`superlinear proposals [--workspace <name>]` lists each workspace's pending proposals, oldest first, then those applied, rejected or expired in the last 7 days, newest first. Each shows its ID's first 8 characters, kind, target, status, when it was made, reason and source, where it waits in Linear and since when, any rejection reason, note or error, and the change: a new issue's title and description, or a line diff for an edit.

<a id="daily-planning"></a>
## The planning job

For each workspace with [`planning.enabled`](configuration.md#planning-keys), the planning job reviews what was merged and how the open issues stand, and makes [proposals](#proposals). It never writes to Linear itself: each proposal's trust level decides whether it is applied at once or [put in Linear](#standup) for you.

### When it runs

There is no schedule. At a poll, when no job is running for the workspace, a job starts when:

- the workspace has had no job yet;
- the default branch moved since the last job (`git ls-remote`, so the poll fetches nothing); or
- an issue of the watched teams was completed since the last job ended; or
- a proposal [expired](#proposal-rules) without an answer since the last job started.

Jobs for one workspace run one at a time, so several merges during a job make one job after it. A failed job counts as a job: the next one waits for another change.

```sh
superlinear plan [--workspace <name>]
```

runs a job now, in the foreground, for the workspace named (even with `planning.enabled` off), or for every workspace with planning on. It refuses to start while another job runs for the workspace.

### What it does

The job is one headless Claude session on [Fable](#planning-model), in the worktree of the repository's default branch, which superlinear fetches and fast-forwards first when that worktree is clean. The session may read the code, run `git log`, `git show` and `git diff`, and read the workspace's Linear issues with `linctl` and the [workspace's key](lifecycle.md#linear-key). It writes one file: its proposals.

Its prompt has:

- the commits since the last job (on the first job, the last 24 hours, at most 100), with their pull requests and the issues they name;
- the issues completed since the last job;
- the open issues of the watched teams, with their state, priority, project, milestone, labels, relations and description, and each project's description and milestones;
- the spec document, when `planning.specDocumentURL` is set;
- <a id="expired-proposals"></a>the proposals that expired without an answer since the last job that ended without an error started, or on the first job every one the state file keeps: each with its kind, target, reason, source and change, and for a new issue the issue that expiry canceled. The prompt says that they expired because you did not answer, not because you rejected them, and asks the session to propose again, as new proposals, only those still right and needed, changed where the code or the issues moved on. One whose issue is closed, whose work is done, or that an open issue or relation covers is left. Project updates are not among them, as the job does not propose those.

It looks for:

| Finding | Proposal |
| --- | --- |
| An issue the merged changes made obsolete or already did | `closeIssue` |
| An issue whose description the changes made wrong | `editIssue` of its managed block |
| A missing relation, or a duplicate | `addRelation` |
| Work that the spec or a project needs and no issue covers, or an issue with no acceptance criteria | `createIssue`, `editIssue` |
| Code and spec that no longer agree | `changeSpec`, or `createIssue` to fix the code |
| A backlog issue that is now unblocked | `promoteIssue` |

When the session ends, superlinear checks each proposal against what the job was given. It refuses one with no reason, one that names an issue not open in the watched teams or labeled `superlinear: hands off`, and one that changes nothing. The rest go through the [proposal rules](#proposal-rules) and the [duplicate check](#duplicate-check). The job's time, head, token use and counts are kept in the state file, and shown by `superlinear stats`; refusals go to the daemon log.

### Restarts and limits

- A job outlives a daemon restart: the next daemon waits for it, takes in its proposals if it ended, or resumes its session if it was interrupted, up to three times.
- At Fable's usage limit, the job resumes on Opus: see [the model](#planning-model).
- At the Claude usage limit on Opus, the job ends as failed. The next change in the workspace starts a new one.
- Jobs do not count toward [`maxConcurrentAgents`](configuration.md#max-concurrent-agents), and have no token budget of their own.

`superlinear plan` keeps its jobs and proposals in `~/.local/share/superlinear/planning.json`, because only the daemon writes the state file. The daemon takes them in, and puts the proposals in Linear, at its next poll.

At the end of each job, the daemon's or `superlinear plan`'s, superlinear rebuilds the [roadmap](#roadmap) of every workspace.

<a id="planning-model"></a>
## The model for planning and answers

The planning job, the [roadmap session](#roadmap-session) and the sessions that [answer your comments](#proposal-comments) run on Fable: the daemon passes `--model fable` to `claude`. Agents that work on issues run on Opus: see [The agent](lifecycle.md#agent).

Fable has a usage limit of its own. When one of these sessions ends with a usage limit message while it runs on Fable, such as `Fable weekly limit reached ∙ resets Mon 9am`, the daemon:

- Remembers the limit in the state file, until the reset time in the message, or for one hour when it gives none. A later message with a later reset time moves it.
- Runs these sessions on Opus until then: it resumes the stopped planning job in its Claude session on Opus, and asks a stopped comment question again in a new session on Opus. Agents are not paused.
- Uses Fable again for the first session that starts after the reset time.

`superlinear status` shows the limit while it holds, as `Fable usage limit: planning and comment answers run on opus until …`. `superlinear plan` reads the limit from the state file and starts on Opus while it holds. When its job stops at Fable's limit, it resumes the job on Opus, but does not write the limit, as only the daemon writes the state file.

A session on Opus that stops at the usage limit is handled as before: a comment answer pauses every session at the [Claude usage limit](lifecycle.md#claude-usage-limit), and a planning job ends as failed.

<a id="roadmap"></a>
## The roadmap

```sh
superlinear roadmap [--workspace <names>] [--json]
```

The roadmap is the order of the open work across every configured workspace, who does each step, an agent or you, and what you must do now so that agents are not waiting. It prints:

- A table, one row per step: the step's number, its work, with the identifiers and titles of its issues, and who does it, as `agent`, `you` or `agent, then you`. Every open issue of the watched teams, in Triage, Backlog, Todo, In Progress or In Review, is in one step. A step may also be an action outside Linear that the issues name, such as a release.
- **Waits across workspaces**: the [references between workspaces](#roadmap-cross-workspace), with the step that holds each issue named.
- **Now, for you**: each thing you must do now, with the step it unblocks.
- **Triage**: duplicates, issues that belong together, and issues to split or close.

In a terminal that shows links, each issue's identifier links to it in Linear, and each action to the pull request or issue it is done on.

The command only reads. It prints the roadmap that the daemon last built, with the time it was built, and says when a workspace's default branch moved since, as known locally. It does not build a roadmap and does not write a file. When there is no roadmap yet, it says so and exits 1. `--workspace` shows the part of that roadmap about the named workspaces, comma-separated; the option may repeat. That part has the steps with an issue of those workspaces, under their numbers in the full roadmap, the actions for those steps or issues, the triage notes about their issues, and the waits from or to them. `--json` prints the roadmap as JSON, for other tools: the steps with their issues, Who and why, the actions, the notes, the references, the heads it looked at, and warnings.

The daemon builds the roadmap of every workspace when it starts and has none, and the planning job rebuilds it at its end, so `superlinear roadmap` is usually current. In the daemon the build runs in the background; jobs that end while one is building lead to one more build after it, and none starts while Claude sessions are paused at the usage limit. `superlinear status` begins with a line that says when the roadmap was last built and how many actions it lists for you.

Roadmaps are kept in `~/.local/share/superlinear/roadmap.json`, one for each set of workspaces, with the time, the workspaces and the head of each default branch it looked at. The daemon and `superlinear plan` both build roadmaps, and only the daemon writes the state file, so the roadmap is kept apart from it, as `superlinear plan`'s jobs are. A build does not start while another session builds the same roadmap.

<a id="roadmap-session"></a>
### The roadmap session

For each workspace, superlinear reads what `status` and the planning job read: the open issues of the watched teams with their state, priority, labels, project, milestone, relations and description; the proposals waiting in Linear; the open pull requests of those issues, with their review and CI state and whether they wait on you; the issues blocked, and by what, as of the daemon's last poll; the human labels; and the default branch's commits of the last 7 days, at most 30. It fetches the default branch first.

A headless Claude session on the [planning model](#planning-model) then orders the work. It is read only, like the planning job's: it may read each workspace's repository, which is added to it, and run `git log`, `git show`, `git diff`, `gh pr view`, `gh pr list` and the read-only `linctl` commands for each workspace. It runs them through small scripts, one set per workspace, that run them in that workspace's repository and give `linctl` that workspace's [Linear key](lifecycle.md#linear-key) from the environment, so no key is in the prompt or in the allowed commands. Its one output is a JSON file: the ordered steps, each with its issues, who does it and why it is in its place; your actions, each tied to the step it unblocks; and the notes for triage. When Fable's limit stops it, it resumes on Opus.

The session orders and explains. superlinear does the rest: the reads, the references between workspaces, the Who rules below, and the rendering. It puts each open issue in the first step that names it, and gives each open issue the session left out a step of its own at the end, "Not placed by the roadmap session". It drops identifiers that are not open issues, with a warning.

<a id="roadmap-who"></a>
### Who does a step

The data settles that a step is yours when one of its issues:

- has a [human label](configuration.md#human-labels);
- waits in Triage: an issue superlinear proposed, in Triage or, for a team with Triage off, in Backlog, or an issue a person filed in Triage;
- has a [proposal](#standup) on it that waits for your answer in a comment;
- has an open pull request that [waits on you](operations.md#status), for review, or, once approved, for the merge.

superlinear puts `you` first among such a step's Who when the session left you out, and lists each such issue under **Now, for you**, with what to do and the step it is in, when the session did not. The session also gives you a step that is an action outside Linear that the issues name: a release, a tag, a key, a purchase, an account. Otherwise, a step is an agent's.

<a id="roadmap-cross-workspace"></a>
### Waits across workspaces

Linear cannot relate issues in different workspaces. The roadmap treats an identifier of another configured workspace's team in an issue's description, outside the "Source:" line and a [follow-up's](#follow-ups-other-workspaces) "Found by" line, such as "waits for WOR-7" in a TEM issue, as a dependency on that issue: it lists it under **Waits across workspaces**, and the session puts the named issue first. Only identifiers in upper case count, as people write them in prose, and not words such as `UTF-8` or `SHA-256`. A named issue that is not open is shown as such. An identifier of a team no workspace watches is shown as unknown. Mentions of a team of the issue's own workspace are left to Linear's relations.

Two workspaces may each have a team with the same key, such as `WOR`. A reference to such a key is to the workspace that has the issue open, when only one does, and is shown as ambiguous otherwise. In the roadmap, an identifier that two workspaces have is written with its workspace, as `workflows:WOR-7`, and links to neither issue.

Not built yet: writing the roadmap to Linear, as a document or a project update. Acting on your actions is not planned: a release or a key is always yours.

<a id="follow-ups"></a>
## Follow-ups from agents

Agents find bugs and missing work outside their issue. Every agent's prompt — for a new issue, a review or a conflict — tells it not to fix such work and not to create Linear issues, but to add an entry to the JSON array in `.superlinear/followups.json` at the root of its worktree:

```json
[
  {
    "title": "Status crashes on an empty state file",
    "description": "It force-unwraps the last poll, which a new state file does not have.",
    "kind": "bug",
    "evidence": "Sources/superlinear/Status.swift:42",
    "relatedIssue": "SPL-4"
  }
]
```

`kind` is `bug`, `task`, `test` or `spec`. `evidence` is the file and line, the failing command, or a log excerpt. `relatedIssue` is optional: the issue the work blocks or relates to. `workspace` is optional: see [Follow-ups for another project](#follow-ups-other-workspaces). Before each launch, the daemon adds `/.superlinear/` to the repository's `info/exclude`, which every worktree shares, so git ignores the file.

When an agent exits, the daemon reads the file and stores each entry as a `createIssue` proposal in the team of the agent's issue. Its description has the entry's description, kind, evidence and related issue, and its source is the agent's session, issue and pull request. The new issue follows from `relatedIssue`, or else from the agent's issue, so an open issue that is the [same work](#duplicate-check), with nothing to add to it, becomes an `addRelation` proposal between the two instead. For a [GitHub issue's](lifecycle.md#github-issues) agent, which has no Linear issue, the proposal goes to the workspace's first `teamIds` entry or else Linear's first team, and follows from `relatedIssue` alone. Entries that could not be proposed, as when Linear is down, stay in the file for the next agent on the issue; the rest are removed with it. A malformed file — not a JSON array of entries, an unknown `kind`, or a blank title, description or evidence — is logged, nothing in it is proposed, and it stays where it is for inspection.

<a id="follow-ups-other-workspaces"></a>
### Follow-ups for another project

An agent may find work that belongs to another project superlinear works on, as in a shared workflow or template its own project uses. Each agent's prompt lists the other configured workspaces, by name, with their repositories. For such work, the agent adds `"workspace": "<name>"` to the entry, and the daemon proposes the issue in that workspace, for its own agents, as agents [never work in another repository](lifecycle.md#own-repository): in its first [`teamIds`](configuration.md#team-ids) entry, or else Linear's first team, with that workspace's key, under its [`autonomy`](configuration.md#autonomy-levels), and compared with its open issues for [duplicates](#duplicate-check). With `createIssue` at `auto` there, it is created [ready to start](configuration.md#auto-created-issues).

Linear cannot relate issues in different workspaces, so the new issue says where it came from in text: its last lines link the agent's issue, as `Found by the agent working on [DIF-5](https://linear.app/…), in the diffr workspace.`; a [GitHub issue's](lifecycle.md#github-issues) agent has no Linear issue to link, so its line names `GH-<number>` alone. Its Source line links the agent's pull request. `relatedIssue` names an issue of the other workspace: one Linear finds there is related, as in the agent's own workspace; otherwise it is only named. The [roadmap](#roadmap-cross-workspace) reads a "Related to" line that names another workspace's issue as a dependency, but not the "Found by" and Source lines: where the work was found is not work to wait for. A name no workspace has is logged, and the issue is proposed in the agent's own workspace.

Two more sources make `createIssue` proposals:

- **Failing CI on the default branch.** Each poll lists the workflow runs on the branch `origin/HEAD` names (`main` when it names none). For each workflow whose latest completed run failed, timed out or could not start, it proposes "CI fails on `<branch>`: `<workflow>`", with the run as its source, in the workspace's first `teamIds` entry or else Linear's first team. The title is the same for each run of a workflow, so while that proposal is pending, or the issue it made is open, later failures propose nothing. The daemon screens each failed run once until it restarts. A run the [GitHub Actions spending limit](lifecycle.md#spending-limit) stopped is not a failure: it proposes nothing, and the daemon reruns it when the limit is raised.
- **TODOs in merged pull requests.** When an agent's pull request merges, the daemon reads its diff, and proposes an issue for each added comment whose first word is `TODO` or `FIXME` and that names no issue (a comment that names one, such as `SPL-24`, is already tracked). The word in a string, such as a test's name, later in a comment's text, or in inline code between backticks, such as a comment that Markdown quotes, is not a marker, and neither is a comment in a test's fixture diff, where only the fixture line's `+` or `-` comes before the comment. Test files and test data are skipped too, as their markers are fixtures: files under a directory such as `Tests/`, `test/`, `spec/`, `__tests__/`, `fixtures/` or `testdata/`, or one whose name ends in `Tests`, and files named as tests, such as `ATests.swift`, `a_test.go`, `test_a.py`, `a.test.ts` or `a_spec.rb`. The title is the words after the marker; the description gives the file and line. Its source is the pull request and the agent's issue, which the new issue follows from; for a GitHub issue's pull request, the proposal goes to the workspace's first `teamIds` entry or else Linear's first team, and follows from no issue. Pull requests merged outside the daemon's merge watch are not read.

<a id="standup"></a>
## Reviewing proposals in Linear

Proposals that need you are reviewed in Linear, where the rest of your triage happens: there is no second place to look. At each poll, the daemon puts every pending proposal in Linear, in the form its kind takes, reads your answers to those already there, and applies or rejects them. Only the answers of the API key's user count.

| Kind | In Linear | Approve | Reject |
| --- | --- | --- | --- |
| `createIssue` | The issue itself, created at once in the team's **Triage** state, with the labels `superlinear` and `superlinear: proposed`, its reason and its source, and a comment that links its [possible duplicates](#duplicate-check), if any. | Accept it from Triage, into any state. | Decline or cancel it, or mark it a duplicate. Marking it a duplicate of an issue proposes to add its text to that issue. |
| `editIssue`, `closeIssue`, `addRelation`, `promoteIssue` | A comment on the target issue, written by superlinear: what it proposes, the reason, the source, and for an edit the diff of the managed block. The issue gets the label `superlinear: proposed` while it waits. | React 👍 on the comment. | React 👎 on the comment. |
| `changeSpec` | An issue in Triage, labeled `superlinear: spec` as well, with the diff of the spec and a link to the document or the project. | Accept it from Triage. The change is applied to the document or project, and the issue completed. | Decline or cancel it, or mark it a duplicate. |
| `postProjectUpdate` | A comment on the project's overview issue, as above. | React 👍. | React 👎. |

A team with Triage off: superlinear turns Triage on when the API key may, and logs once when it may not. Then the issue is created in Backlog with the same labels; moving it out of Backlog, or removing the `superlinear: proposed` label, approves it, and canceling it rejects it. Deleting a proposed issue, or a proposal's comment, rejects it too.

Once answered, superlinear edits the comment's first line to say so, with the time: `**Applied 2026-10-17T20:31:00Z.** superlinear proposed to cancel this issue.` The `superlinear: proposed` label comes off the issue once nothing waits on it, so the issues with that label are the proposals still open: the number waiting in each workspace is in [`superlinear status`](operations.md#status), with a link to each. A rejection is recorded, so the same change is not proposed again. Each approval goes through the [rules above](#proposal-rules): one whose target text [changed](#proposal-rules) since it was proposed is not applied, but asked again in a new comment with a note, the old one marked superseded; a spec change goes back to Triage with a note. An issue labeled `superlinear: hands off` gets no comment: the proposal is rejected.

<a id="proposal-comments"></a>
### Questions and requests in comments

Comment on any issue of the watched teams, and superlinear handles the comment. Ask about a proposal, and it answers in the comment's thread; ask about any other issue, or ask for a change to it, and what it does depends on where the issue stands: see [Comments on every issue](#issue-comments). A comment is about a proposal when you write it on a proposed issue that waits in Triage or Backlog, or as a reply in the thread of a proposal's comment.

These rules hold for every comment:

- Only comments from the API key's user count. A comment from another user is left alone, and logged once with why.
- superlinear's own comments do not count: each reply it writes starts with the line `*Written by superlinear.*`, and its proposal comments start with what they propose.
- Only issues of the watched teams ([`teamIds`](configuration.md#team-ids)) count. A comment on another team's issue is logged once with why.
- Each comment is handled once for each version of its text.

Each poll asks Linear for the API key's user's comments changed since the last poll, and reads the comments of the issues they are on, with those of the issues superlinear proposed or works on. An issue it read comments on in the last day is read again at each poll, so a comment still on the queue when the daemon restarts is found again. When a comment goes on the queue, superlinear adds a 👀 reaction to it, once, so you see in Linear that it was seen, even when the answer waits for an agent.

For each comment, the daemon runs a short headless Claude session on [Fable](#planning-model) that only reads. The session first decides what the comment is: a question, a request for a change, or a note that needs nothing, such as "thanks" or "FYI". A note gets no reply. It can read the code and its history in the repository's default-branch worktree, look at pull requests and CI runs with `gh`, and read the workspace's Linear issues with `linctl issue get`, `linctl issue list` and `linctl issue search`, with the [workspace's key](lifecycle.md#linear-key) in its environment. It cannot edit files, commit, push, open pull requests, or write to Linear or GitHub: no other `linctl` command is allowed. Its prompt has the proposal (its kind, reason, source, and the text or the diff), the comments before yours, and your comment. It also has the issues of the workspace's teams that your comment or the proposal names, up to 10, each with its title, state, labels, relations and description, so "is this a duplicate of TEM-22?" needs no tool call. Identifiers of teams outside the workspace, and the proposed issue itself, are not fetched. The answer is posted as a reply under your comment. superlinear adds the marker line at the start of the reply, and its notes, such as the one that says it changed the proposal, at the end; the prompt tells the session not to write them, and superlinear removes them from the start and end of the answer should the session copy them from its earlier replies. Ask "What would this cost in CI?" on a proposed CI change, and the reply estimates the minutes it adds to each run, and says on which runners.

When the comment asks for a change to the proposal, such as "make it optional" or "only for main", the session may also return new text. superlinear then edits the proposed issue's description, or the proposal's comment, and says in the reply that it did. The proposal still waits for your answer. This applies to the kinds that have text: a new issue's description, an edit's new text, a spec change, and a project update. For a closure, a relation or a promotion, the reply tells you to reject the proposal and say what you want instead.

A reply that superlinear writes with your API key does not reach your Linear inbox. So the reply also keeps the label `superlinear: proposed` on the issue, or puts it back, and the issue stays in the proposals view until you answer the proposal.

Each comment is answered once for each version of its text. The daemon records, in the state file, each comment it handled and the text the comment had then. If you edit a comment after it was answered, it is answered again, and the prompt has the old text and the new text. A change only to the comment's reactions does not count. On an issue superlinear neither proposed nor works on, the record is kept for 30 days after its last comment was handled, so an edit within that time is answered again. At the first poll after an upgrade to a version that answered comments, only comments made after the proposal was put in Linear count, so old comments are not all answered at once.

<a id="issue-comments"></a>
#### Comments on every issue

A comment outside any proposal is handled by the issue's state. The session's prompt has the issue (its title, state, labels, link and description), where it stands, the comments before yours in its thread, your comment, and the issues it names.

| The issue | A question | A request for a change |
| --- | --- | --- |
| Open, and no agent works on it: in Triage, Backlog or Todo, with a [`humanLabels`](configuration.md#human-labels) label, or started by hand | A reply with the answer. | superlinear changes the issue's description to the one the session wrote, and the reply says what changed. An issue labeled `superlinear: hands off` is not changed; the reply says so. |
| An agent is running | A reply with what is known now. | It waits. When the agent ends, the next agent on the issue gets it: the review agent of its pull request, or a new agent when it opened none. See [Comments in Linear](lifecycle.md#linear-comments). A running agent is never stopped. |
| Its agent ended, with an open pull request or with none | A reply. | The review agent of its pull request, or a new agent, as above. |
| Done | A reply, such as "done in #12", with the link. | A `createIssue` proposal for the change, in the issue's team and project and related to it, linked in the reply. Its [trust level](#trust-levels) applies. |
| Canceled, or a duplicate | A reply with why it was closed, or the issue it duplicates. | A `createIssue` proposal, as for a done issue. |

A request that waits for an agent gets no reply. `superlinear status` lists it under "Comments waiting for an agent", with its issue and a link: see [Status](operations.md#status). Should the issue be done or closed before an agent takes it, a session reads the comment again by the new state.

A reply on an issue that is not a proposal puts the label `superlinear: replied` on it, as a reply written with the API key does not reach your Linear inbox; filter on the label to find them. superlinear does not take the label off. An issue labeled `superlinear: hands off` gets no label.

**Comments that waited:** at the first poll after the upgrade to this rule, superlinear also handles your comments that the old rule skipped: those made after it first kept a record of comments in the workspace, on issues that were neither proposals nor worked on. A comment superlinear replied to already is not answered again.

The sessions run one at a time in each workspace, in the background, so a poll does not wait for them. They wait while the [Claude usage limit](lifecycle.md#claude-usage-limit) pauses sessions. A session that stops at the limit pauses Claude like any other session, and its comment is answered after the pause. Each session's token use is recorded in the state file and logged. Claude's output goes to `~/.local/share/superlinear/logs/comments-<workspace>.log`. If a comment's session fails three times, the comment is logged and left unanswered.

<a id="spec-comments"></a>
### Comments on the spec document

Proposals are checked against the workspace's spec document ([`planning.specDocumentURL`](configuration.md#planning)), so a question or a request on it is answered like one on a proposal. Each poll reads the document's comments. A new comment from the API key's user gets a read-only session. Its prompt has the document, the comment's thread, the open issues of the watched teams, and the issues the comment names, and it runs in the repository's default-branch worktree with the same tools. The answer is a reply in the comment's thread.

A request to change the spec, such as "this should also cover X", becomes a `changeSpec` proposal. It goes to Triage like any other proposal, and the reply links to it. superlinear never edits the document unless you accept the proposal. Only comments made after the daemon first reads the document count. Comments on other documents, on projects and on project updates are ignored.

<a id="standup-needs-human"></a>Issues that need a human need nothing from superlinear: when you mark one Done in Linear, the issues it blocks become ready at the next poll. Holding an issue back is moving it to Backlog; the Todo order in Linear — priority, project, milestone, sort order — is the only queue order.

**Expiry:** [`proposalExpiryDays`](configuration.md#proposal-expiry-days) counts from when the proposal was put in Linear. An expired comment's first line says so; an expired Triage issue is canceled with a note.

**Migration:** at the first poll after an upgrade from a version that reviewed proposals in the terminal, every pending proposal in the state file is put in Linear as above. Those with the old trust name read as `review`.

<a id="project-updates"></a>
## Project updates

superlinear does not post project updates on its own. The `postProjectUpdate` kind is in the proposal store, so it has a [trust level](#trust-levels) and a [form in Linear](#standup), but nothing makes such proposals: the project updates and milestone forecasts that SPL-13 planned were canceled.
