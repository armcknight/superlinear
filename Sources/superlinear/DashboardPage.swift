/// The dashboard's page. It is in the binary, as Homebrew installs the binary
/// alone. The page puts every value from the data in the document as text,
/// never as HTML: issue titles come from whoever can file an issue.
enum DashboardPage {
    static let html = #"""
        <!doctype html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>superlinear</title>
        <style>
        :root {
          color-scheme: light dark;
          --plane: light-dark(#f9f9f9, #0b0b0b);
          --surface: light-dark(#ffffff, #191919);
          --ink: light-dark(#191919, #efefef);
          --ink-2: light-dark(#666666, #9c9c9c);
          --line: light-dark(#e3e3e3, #303030);
          --active: light-dark(#257de0, #338ced);
          --warning: #fbb315;
          --good: #0aac23;
          --critical: #dc3c3d;
        }
        * { box-sizing: border-box; }
        body { margin: 0; padding: 24px; background: var(--plane); color: var(--ink);
          font: 14px/1.45 system-ui, sans-serif; }
        a { color: inherit; }
        :focus-visible { outline: 2px solid var(--active); outline-offset: 2px; }
        header { display: flex; flex-wrap: wrap; align-items: baseline; gap: 8px 24px; margin-bottom: 16px; }
        h1 { font-size: 20px; margin: 0; }
        h2 { font-size: 16px; margin: 0; }
        h3 { font-size: 13px; font-weight: 600; margin: 0 0 8px; display: flex; justify-content: space-between; }
        h3 .count, .meta { color: var(--ink-2); font-weight: 400; }
        .meta { font-size: 13px; }
        header label { margin-left: auto; }
        .notice { background: var(--surface); border: 1px solid var(--line); border-left: 4px solid var(--warning);
          border-radius: 4px; padding: 8px 12px; margin: 0 0 8px; }
        .notice.error { border-left-color: var(--critical); }
        .pipeline { margin: 24px 0; }
        .pipeline > .heading { display: flex; flex-wrap: wrap; align-items: baseline; gap: 4px 16px; margin-bottom: 8px; }
        .stages { display: grid; grid-template-columns: repeat(5, minmax(200px, 1fr)); gap: 8px; overflow-x: auto;
          align-items: start; }
        .stage { background: var(--surface); border: 1px solid var(--line); border-radius: 8px; padding: 10px; min-width: 0; }
        .stage.busy { border-top: 3px solid var(--active); padding-top: 8px; }
        .agents { display: grid; grid-template-columns: repeat(auto-fill, minmax(260px, 1fr)); gap: 8px; margin-top: 8px; }
        .agents .card, .agents .card:last-child { background: var(--surface); border: 1px solid var(--line); border-top: 3px solid var(--active);
          border-radius: 8px; padding: 8px 10px; }
        .idle h3 { margin: 0; color: var(--ink-2); font-weight: 400; }
        ul { list-style: none; margin: 0; padding: 0; }
        .card { border-top: 1px solid var(--line); padding: 8px 0; overflow-wrap: anywhere; }
        .card:last-child { padding-bottom: 0; }
        .card .top { display: flex; justify-content: space-between; gap: 8px; font-size: 13px; }
        .card .id { font-weight: 600; }
        .card .title { margin: 2px 0; }
        .card .status::before { content: "○"; display: inline-block; width: 1.3em; color: var(--ink-2); }
        .card .status.active::before { content: "●"; color: var(--active); }
        .card .status.warning::before { content: "▲"; color: var(--warning); }
        .card .status.good::before { content: "✓"; color: var(--good); }
        .card .small { font-size: 12px; color: var(--ink-2); }
        button { font: inherit; font-size: 13px; color: var(--ink); background: none; border: 1px solid var(--line);
          border-radius: 4px; padding: 4px 8px; margin-top: 8px; cursor: pointer; }
        </style>
        </head>
        <body>
        <header>
          <h1>superlinear</h1>
          <span id="agents"></span>
          <span id="daemon" class="meta"></span>
          <label class="meta"><input type="checkbox" id="hide-idle"> Hide idle workspaces</label>
        </header>
        <div id="error" role="alert"></div>
        <div id="notices"></div>
        <main>
          <section id="running" aria-label="Agents running now"></section>
          <div id="pipelines"><p class="meta">Loading…</p></div>
        </main>
        <script>
        "use strict";
        const STAGES = [["waiting", "Waiting"], ["queued", "Queued"], ["running", "Agent running"],
          ["merging", "Awaiting merge"], ["done", "Done in the last 24 hours"]];
        const LIMIT = 3, REFRESH = 5000;
        const byId = id => document.getElementById(id);
        const expanded = new Set();
        let latest = null, shown = "";

        function el(tag, className, ...children) {
          const node = document.createElement(tag);
          if (className) node.className = className;
          node.append(...children.filter(child => child !== null && child !== undefined));
          return node;
        }
        function link(url, text, className) {
          if (!url || !url.startsWith("https://")) return el("span", className, text);
          const node = el("a", className, text);
          node.href = url; node.target = "_blank"; node.rel = "noopener noreferrer";
          return node;
        }
        function duration(milliseconds) {
          const minutes = Math.max(0, Math.floor(milliseconds / 60000));
          if (minutes < 1) return "<1m";
          if (minutes < 60) return `${minutes}m`;
          if (minutes < 1440) return `${Math.floor(minutes / 60)}h ${minutes % 60}m`;
          return `${Math.floor(minutes / 1440)}d ${Math.floor(minutes % 1440 / 60)}h`;
        }
        // Times tick in place, so an unchanged page is not built again.
        function time(date, prefix, suffix) {
          const node = el("time");
          node.dateTime = date; node.title = new Date(date).toLocaleString();
          node.dataset.prefix = prefix; node.dataset.suffix = suffix;
          return node;
        }
        function tick() {
          for (const node of document.querySelectorAll("time"))
            node.textContent = node.dataset.prefix + duration(Date.now() - new Date(node.dateTime)) + node.dataset.suffix;
        }
        function card(item, workspace) {
          const number = item.pullRequestURL?.match(/\/pull\/(\d+)$/)?.[1];
          const active = item.stage === "running" || item.stage === "queued";
          return el("li", "card",
            workspace ? el("div", "small", workspace) : null,
            el("div", "top", link(item.issueURL, item.identifier, "id"),
              item.pullRequestURL ? link(item.pullRequestURL, number ? `PR #${number}` : "Pull request") : null),
            item.title ? el("div", "title", item.title) : null,
            // The stage's heading says so already.
            item.status === "Awaiting merge" || item.status === "Done" ? null : el("div", `status ${item.tone}`, item.status),
            item.detail ? el("div", "small", item.detail) : null,
            item.since ? el("div", "small", item.stage === "done" ? time(item.since, "", " ago") : time(item.since, "For ", "")) : null,
            item.branch && active ? el("div", "small", item.branch) : null);
        }
        function stage(pipeline, key, name) {
          const cards = pipeline.cards.filter(item => item.stage === key);
          const id = JSON.stringify([pipeline.name, key]);
          const all = expanded.has(id);
          const node = el("section", key === "running" && cards.length ? "stage busy" : "stage",
            el("h3", "", name, el("span", "count", String(cards.length))));
          if (cards.length) node.append(el("ul", "", ...(all ? cards : cards.slice(0, LIMIT)).map(item => card(item))));
          if (cards.length > LIMIT) {
            const button = el("button", "", all ? "Show fewer" : `Show ${cards.length - LIMIT} more`);
            button.dataset.key = id;
            button.setAttribute("aria-expanded", String(all));
            button.onclick = () => { all ? expanded.delete(id) : expanded.add(id); render(); };
            node.append(button);
          }
          return node;
        }
        function isIdle(pipeline) { return !pipeline.cards.length && !pipeline.planningSince && !pipeline.pollError; }
        function pipelineNode(pipeline) {
          return el("section", pipeline.cards.length ? "pipeline" : "pipeline idle",
            el("div", "heading", el("h2", "", pipeline.name),
              pipeline.planningSince ? el("span", "", time(pipeline.planningSince, "Planning job running for ", "")) : null,
              pipeline.lastPollAt ? el("span", "meta", time(pipeline.lastPollAt, "Last polled ", " ago"))
                : el("span", "meta", "Not polled yet")),
            pipeline.pollError ? el("p", "notice error", `The last poll failed: ${pipeline.pollError}`) : null,
            el("div", "stages", ...STAGES.map(([key, name]) => stage(pipeline, key, name))));
        }
        function render() {
          const data = latest;
          const count = key => data.pipelines.reduce((sum, p) => sum + p.cards.filter(c => c.stage === key).length, 0);
          byId("agents").textContent = `${count("running")} of ${data.maxConcurrentAgents} agents running, ${count("queued")} queued`;
          const daemon = data.daemon;
          byId("daemon").replaceChildren(...(daemon.running
            ? [`Daemon ${daemon.version ?? ""} running, pid ${daemon.pid}`,
              ...(daemon.startedAt ? [time(daemon.startedAt, ", for ", "")] : [])] : []));
          byId("notices").replaceChildren(
            ...(daemon.running ? [] : [el("p", "notice error", "The daemon is not running. No new agent starts.")]),
            ...data.notices.map(text => el("p", "notice", text)));
          const agents = data.pipelines.flatMap(p => p.cards.filter(c => c.stage === "running").map(c => card(c, p.name)));
          const planning = data.pipelines.filter(p => p.planningSince).map(p => el("li", "card",
            el("div", "small", p.name), el("div", "title", "Planning job"),
            el("div", "small", time(p.planningSince, "For ", ""))));
          byId("running").replaceChildren(el("h2", "", "Running now"), agents.length + planning.length
            ? el("ul", "agents", ...agents, ...planning) : el("p", "meta", "No agent is running."));
          const focused = document.activeElement?.dataset?.key;
          const scrolls = new Map([...document.querySelectorAll(".stages")].map(n => [n.dataset.name, n.scrollLeft]));
          const visible = data.pipelines.filter(p => !(byId("hide-idle").checked && isIdle(p)));
          byId("pipelines").replaceChildren(...(visible.length ? visible.map(p => {
            const node = pipelineNode(p);
            node.querySelector(".stages").dataset.name = p.name;
            return node;
          }) : [el("p", "meta", "No workspace has work now.")]));
          for (const node of document.querySelectorAll(".stages")) node.scrollLeft = scrolls.get(node.dataset.name) ?? 0;
          if (focused) [...document.querySelectorAll("button")].find(b => b.dataset.key === focused)?.focus();
          tick();
        }
        async function refresh() {
          try {
            const response = await fetch("/api/dashboard", { signal: AbortSignal.timeout(20000) });
            if (!response.ok) throw new Error(await response.text());
            const data = await response.json();
            const { generatedAt, ...rest } = data;
            latest = data;
            if (JSON.stringify(rest) !== shown) { render(); shown = JSON.stringify(rest); }
            byId("error").replaceChildren();
          } catch (error) {
            byId("error").replaceChildren(el("p", "notice error",
              `Not up to date. Is "superlinear dashboard" running? ${error.message}`));
          }
          tick();
          setTimeout(refresh, REFRESH);
        }
        byId("hide-idle").checked = localStorage.getItem("hideIdle") === "true";
        byId("hide-idle").onchange = event => {
          localStorage.setItem("hideIdle", String(event.target.checked));
          if (latest) render();
        };
        refresh();
        </script>
        </body>
        </html>
        """#
}
