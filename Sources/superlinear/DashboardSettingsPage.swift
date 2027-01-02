/// The dashboard's page that shows and edits the config. Like the dashboard,
/// it puts every value in the document as text or as a control's value.
///
/// It edits a copy of the config and changes only what the owner changes, so
/// a key that the file leaves out stays out, with its default in force.
enum DashboardSettingsPage {
    static let html = #"""
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>superlinear settings</title>
        <style>
        \#(DashboardPage.baseStyle)
        body { padding-bottom: 88px; }
        form { max-width: 860px; }
        details, .general { background: var(--surface); border: 1px solid var(--line); border-radius: 8px; margin: 0 0 8px; padding: 10px 14px; }
        summary { cursor: pointer; overflow-wrap: anywhere; }
        summary h2 { display: inline; margin-right: 12px; }
        .field { display: grid; grid-template-columns: 200px minmax(0, 1fr); gap: 2px 16px; margin: 0; padding: 10px 0; border: 0;
          border-top: 1px solid var(--line); }
        .general .field { border-top: 0; }
        details > .field:first-of-type { margin-top: 10px; }
        .name { font-weight: 600; padding: 4px 0 0; float: left; }
        .field > :not(.name) { grid-column: 2; }
        .hint { font-size: 12px; color: var(--ink-2); }
        input:not([type=checkbox]), select, textarea { font: inherit; color: var(--ink); background: var(--plane);
          border: 1px solid var(--line); border-radius: 4px; padding: 4px 8px; width: 100%; }
        input[type=number], select { width: 180px; }
        :user-invalid { border-color: var(--critical); }
        .options { display: flex; flex-wrap: wrap; gap: 4px 16px; padding-top: 4px; }
        .levels { display: grid; grid-template-columns: minmax(0, 1fr) 180px; gap: 6px 16px; align-items: center; }
        .remove { margin-top: 8px; color: var(--critical); }
        .bar { position: fixed; inset: auto 0 0; background: var(--surface); border-top: 1px solid var(--line);
          padding: 12px 24px; display: flex; align-items: center; gap: 12px; }
        .bar button { font-size: 14px; padding: 6px 14px; }
        .bar .save { background: #1f6fc9; border-color: #1f6fc9; color: #fff; }
        button:disabled { opacity: 0.5; cursor: default; }
        #path, #message { overflow-wrap: anywhere; min-width: 0; }
        #message.error::before { content: "▲ "; color: var(--critical); }
        @media (max-width: 600px) { .field { display: block; } .name { display: block; float: none; } }
        </style>
        </head>
        <body>
        <header>
          <h1>Settings</h1>
          <span id="path" class="meta"></span>
          <a href="/">Dashboard</a>
        </header>
        <form id="form" novalidate autocomplete="off">
          <div id="fields"><p class="meta">Loading…</p></div>
          <div class="bar">
            <button type="submit" class="save" id="save" disabled>Save</button>
            <button type="button" id="discard" disabled>Discard changes</button>
            <span id="message" role="status"></span>
          </div>
        </form>
        <script>
        "use strict";
        \#(DashboardPage.keyScript)
        const AUTONOMY = {
          createIssue: "Create issues", editIssue: "Edit issues", closeIssue: "Close issues", addRelation: "Link issues",
          promoteIssue: "Promote issues to Todo", changeSpec: "Change the spec", postProjectUpdate: "Post project updates",
          mergePullRequest: "Merge agents' pull requests",
        };
        const LEVELS = { auto: "Automatic", review: "Ask me", never: "Never" };
        const SELECTIONS = { new: "New issues", ready: "Ready issues" };
        // Each makes the controls for one key of a workspace.
        const FIELDS = {
          name: entry => text(entry, "name", "Name", entry.source === null ? "The name in logs and in superlinear status."
            : "The daemon keeps its records by this name. After a change, it no longer follows this workspace's agents and pull requests.",
            { required: true }),
          apiKey: entry => apiKey(entry),
          repoPath: entry => text(entry, "repoPath", "Repository", "The path of the repository agents work in, such as ~/Code/my-repo.", { required: true }),
          teamIds: entry => lines(entry, "teamIds", "Linear teams", "The IDs of the teams to watch, one on each line. Empty for every team."),
          pollIntervalSeconds: entry => number(entry.value, entry.defaults, "pollIntervalSeconds", "Poll interval", "Seconds between polls.", 86400),
          githubIssues: entry => toggle(entry.value, entry.defaults, "githubIssues", "GitHub issues",
            "Also work on GitHub issues that you open or comment /superlinear-do on."),
          selection: entry => choice(entry, "selection", "Issues to start", SELECTIONS, data.choices.selection,
            "New issues are those created since the last poll. Ready issues are all those in the ready states."),
          readyStates: entry => readyStates(entry),
          humanLabels: entry => lines(entry, "humanLabels", "Human labels",
            "No agent starts on an issue with one of these labels, one on each line. The first goes on an issue whose agent ended without a pull request."),
          autonomy: entry => autonomy(entry),
          proposalExpiryDays: entry => number(entry.value, entry.defaults, "proposalExpiryDays", "Proposals expire", "Days a proposal waits for your answer.", 3650),
          planning: entry => planning(entry),
          stacking: entry => toggle(entry.value, entry.defaults, "stacking", "Stacks",
            "Start an issue on top of the open pull request of the one issue that blocks it."),
          maxStackDepth: entry => number(entry.value, entry.defaults, "maxStackDepth", "Most in a stack",
            "Pull requests in one stack, the bottom one included.", 1000),
        };
        const byId = id => document.getElementById(id);
        // `draft` is the config without its workspaces, which are in `entries`
        // with their index in the file, or null for a new one.
        let data = null, draft = null, entries = [], saved = "", nextId = 0, busy = false;

        function el(tag, className, ...children) {
          const node = document.createElement(tag);
          if (className) node.className = className;
          node.append(...children.filter(child => child !== null && child !== undefined));
          return node;
        }
        const snapshot = () => JSON.stringify([draft, entries.map(entry => [entry.source, entry.value])]);
        const dirty = () => data !== null && snapshot() !== saved;
        function changed() {
          byId("save").disabled = busy || !dirty();
          byId("discard").disabled = busy || !dirty();
        }
        function say(message, isError) {
          byId("message").textContent = message;
          byId("message").className = isError ? "error" : "";
        }
        function set(object, key, value) {
          value === undefined ? delete object[key] : object[key] = value;
          say(""); changed();
        }
        // A control with its name and its hint.
        function field(name, control, hint) {
          const id = `f${nextId++}`, label = el("label", "name", name), help = el("div", "hint", hint);
          control.id = id; label.htmlFor = id; help.id = `${id}h`;
          control.setAttribute("aria-describedby", help.id);
          return el("div", "field", label, control, help);
        }
        // Several controls with one name.
        function group(name, hint, ...controls) {
          return el("fieldset", "field", el("legend", "name", name), ...controls, hint ? el("div", "hint", hint) : null);
        }
        function text(entry, key, name, hint, { required = false, object = entry.value, type = "text" } = {}) {
          const input = el("input");
          input.type = type; input.required = required; input.spellcheck = false; input.value = object[key] ?? "";
          input.oninput = () => set(object, key, required ? input.value : input.value.trim() || undefined);
          return field(name, input, hint);
        }
        function apiKey(entry) {
          const isNew = entry.source === null;
          const node = text(entry, "apiKey", "Linear API key", isNew ? "A personal API key for the Linear workspace."
            : "The page does not show the key it has. Type a new one to replace it, or leave this empty to keep it.", { type: "password" });
          const input = node.querySelector("input");
          input.required = isNew; input.autocomplete = "new-password";
          return node;
        }
        function number(object, defaults, key, name, hint, max) {
          const input = el("input");
          input.type = "number"; input.min = 1; input.max = max; input.step = 1;
          input.value = object[key] ?? ""; input.placeholder = `${defaults[key]} (default)`;
          input.oninput = () => set(object, key, input.value === "" ? undefined : Number(input.value));
          return field(name, input, hint);
        }
        function checkbox(name, checked, change) {
          const input = el("input");
          input.type = "checkbox"; input.checked = checked; input.onchange = () => change(input.checked);
          return el("label", "", input, ` ${name}`);
        }
        function toggle(object, defaults, key, name, hint) {
          return group(name, hint, el("div", "options", checkbox("On", object[key] ?? defaults[key], on => set(object, key, on))));
        }
        function select(names, values, value, change) {
          const node = el("select", "", ...values.map(value => {
            const option = el("option", "", names[value] ?? value);
            option.value = value;
            return option;
          }));
          node.value = value; node.onchange = () => change(node.value);
          return node;
        }
        function choice(entry, key, name, names, values, hint) {
          return field(name, select(names, values, entry.value[key] ?? entry.defaults[key], value => set(entry.value, key, value)), hint);
        }
        function lines(entry, key, name, hint) {
          const input = el("textarea"), values = entry.value[key] ?? entry.defaults[key];
          input.rows = Math.max(2, values.length); input.spellcheck = false; input.value = values.join("\n");
          input.oninput = () => set(entry.value, key, input.value.split("\n").map(line => line.trim()).filter(Boolean));
          return field(name, input, hint);
        }
        function readyStates(entry) {
          const current = () => entry.value.readyStates ?? entry.defaults.readyStates;
          const hint = el("span");
          const describe = () => hint.textContent = "The Linear state types that mean \"build this\", when ready issues start. "
            + `An issue made without you goes into the first that its team has. Order: ${current().join(", ") || "none"}.`;
          describe();
          return group("Ready states", hint, el("div", "options", ...data.choices.readyStates.map(state =>
            checkbox(state, current().includes(state), on => {
              set(entry.value, "readyStates", on ? [...current(), state] : current().filter(other => other !== state));
              describe();
            }))));
        }
        function autonomy(entry) {
          const rows = data.choices.autonomy.flatMap(kind => {
            // "standup" is the old name of "review".
            const level = entry.value.autonomy?.[kind] ?? entry.defaults.autonomy[kind];
            const node = select(LEVELS, data.choices.levels.filter(level => kind !== "mergePullRequest" || level !== "never"),
              level === "standup" ? "review" : level, value => set(entry.value, "autonomy", { ...entry.value.autonomy, [kind]: value }));
            const label = el("label", "", AUTONOMY[kind] ?? kind);
            node.id = `f${nextId++}`; label.htmlFor = node.id;
            return [label, node];
          });
          return group("What needs you", "Automatic: done at once, with no review. Ask me: waits for your answer. Never: not proposed.",
            el("div", "levels", ...rows));
        }
        function planning(entry) {
          const value = { ...entry.value.planning };
          // The object is in the config only once it is changed.
          const proxy = new Proxy(value, {
            set(target, key, next) { target[key] = next; entry.value.planning = { ...target }; return true; },
            deleteProperty(target, key) { delete target[key]; entry.value.planning = { ...target }; return true; },
          });
          return el("div", "", toggle(proxy, entry.defaults.planning, "enabled", "Planning", "Run the daily planning job."),
            text(entry, "specDocumentURL", "Spec document", "The URL of the Linear document with the project's spec. Optional.", { object: proxy, type: "url" }));
        }
        function workspace(entry) {
          const title = el("h2", "", entry.value.name || "New workspace"), node = el("details");
          const remove = el("button", "remove", "Remove workspace");
          remove.type = "button";
          remove.disabled = entries.length === 1;
          remove.onclick = () => {
            entries = entries.filter(other => other !== entry);
            say(`${entry.value.name || "The new workspace"} is removed when you save.`);
            render(); changed();
          };
          node.open = entry.open;
          node.ontoggle = () => { entry.open = node.open; };
          node.append(el("summary", "", title, el("span", "meta", entry.value.repoPath ?? "")),
            ...Object.values(FIELDS).map(make => make(entry)), remove);
          return node;
        }
        function render() {
          const add = el("button", "", "Add workspace");
          add.type = "button"; add.id = "add";
          add.onclick = () => {
            entries.push({ source: null, value: { name: "", repoPath: "" }, defaults: data.defaults.workspace, open: true });
            say(""); render(); changed();
            [...document.querySelectorAll("details")].at(-1).querySelector("input").focus();
          };
          byId("fields").replaceChildren(
            el("div", "general", number(draft, data.defaults, "maxConcurrentAgents", "Agents at once",
              "The most agents that run at the same time, in all workspaces.", 1000)),
            ...entries.map(workspace), add);
        }
        function show(form) {
          const open = new Set(entries.filter(entry => entry.open).map(entry => entry.value.name));
          data = form;
          const { workspaces, ...rest } = structuredClone(form.config);
          draft = rest;
          entries = workspaces.map((value, source) => ({ source, value, defaults: form.defaults.workspace, open: open.has(value.name) }));
          saved = snapshot();
          byId("path").textContent = form.path;
          render(); changed();
        }
        async function request(options = {}) {
          let response;
          try {
            response = await fetch("/api/settings", { ...options, signal: AbortSignal.timeout(20000),
              headers: { "X-Superlinear-Key": localStorage.getItem("settingsKey") ?? "" } });
          } catch {
            throw new Error("No answer. Is \"superlinear dashboard\" running?");
          }
          if (!response.ok) throw new Error((await response.text()).trim());
          return response.json();
        }
        async function load() {
          try {
            show(await request());
          } catch (error) {
            byId("fields").replaceChildren(el("p", "notice error", `Could not read the config: ${error.message}`));
          }
        }
        byId("discard").onclick = async () => { say(""); await load(); };
        byId("form").onsubmit = async event => {
          event.preventDefault();
          if (busy || !dirty()) return;
          const invalid = [...byId("form").elements].find(node => node.tagName !== "FIELDSET" && !node.checkValidity());
          if (invalid) {
            const closed = invalid.closest("details");
            if (closed) closed.open = true;
            invalid.reportValidity();
            return;
          }
          busy = true; changed(); say("Saving…");
          // No edit while the request runs: the answer replaces the form.
          byId("fields").inert = true;
          try {
            show(await request({ method: "PUT", body: JSON.stringify({ revision: data.revision,
              config: { ...draft, workspaces: entries.map(entry => entry.value) }, sources: entries.map(entry => entry.source) }) }));
            say("Saved. The daemon restarts with the new settings in a few seconds. One run in the foreground needs a restart.");
          } catch (error) {
            say(error.message, true);
          }
          busy = false; byId("fields").inert = false; changed();
        };
        addEventListener("beforeunload", event => { if (dirty()) event.preventDefault(); });
        load();
        </script>
        </body>
        </html>
        """#
}
