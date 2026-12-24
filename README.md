# Line Harness

Line's agent-coding setup on Windows 11: Claude Code as the supervisor, the Codex CLI as the worker, plus the hooks, skills, status line, and terminal configuration that hold them together.

This repository is a working backup of a real machine. You can read it to learn the setup, or restore it on a new machine with `restore.ps1`.

## How it works

| Role | Who | Job |
| --- | --- | --- |
| Owner | Line | Decides; approves Critical work; the only one who commits, pushes, or deploys |
| Supervisor | Claude Code, Opus 5.5 high | Plans the work and writes the packet. Runs layer 3 at every tier. Installs the change and reports the result. |
| Worker | Codex CLI | Uses `gpt-6.2-sol` high for Standard-A. Uses `gpt-6.3-astra` high for Standard-B, Important, and Critical. Writes only in the assigned repo. |
| Explorer | Codex CLI | Searches with `gpt-6.2-sol` high. Combines the results with `gpt-6.3-astra` xhigh. |
| Backup worker | Claude Opus subagent | Takes Standard work when Codex quota is tight |
| Packet and diff reviewer | `gpt-6.3-astra` high | Reads Important and Critical packets in read-only mode before dispatch. Reviews the diff in a fresh session at layer 2. |
| Additional reviewer | Fable 5.2 high subagent | At Important, reviews only after Astra returns FAIL or UNKNOWN. At Critical, reviews the final diff once after Astra returns PASS. |

### One task, end to end

```mermaid
flowchart TD
    A["Line asks for a change"] --> B["Supervisor classifies the tier<br/>Skip / Standard-A / Standard-B / Important / Critical"]
    B --> C["Check quota pace<br/>Line Hub: Today's routing"]
    C --> D["Pick worker + reviewer<br/>from the routing matrix"]
    D --> E["Write the task packet<br/>TIER, TYPE, GOAL, SUCCESS CRITERIA, FILES, VALIDATE, STOP RULES"]
    E --> F{"Important or Critical?"}
    F -- yes --> G["gpt-6.3-astra reads the packet in read-only mode<br/>Supervisor fixes gaps before dispatch"]
    F -- no --> H
    G --> H["codex-do.ps1<br/>packet lint (exit 74), repo root as -Dir,<br/>one worker per repo, detached run"]
    H --> I["Worker implements in the sandbox"]
    I --> J{"Needs anything outside scope?"}
    J -- yes --> K["Worker STOPs and reports<br/>supervisor amends the packet, resumes"]
    K --> I
    J -- no --> T{"Skip?"}
    T -- yes --> O
    T -- no --> L{"Layer 1 gates pass?<br/>Tests, lint and secrets"}
    L -- no --> X
    L -- yes --> U{"Layer 2?<br/>Required for Important and Critical<br/>Optional for Standard over about 150 lines"}
    U -- no --> O
    U -- yes --> M["Layer 2 in a fresh gpt-6.3-astra session<br/>Check each criterion and rate findings P0 to P3<br/>Missing criteria give INCOMPLETE"]
    M --> N{"Astra verdict and tier?"}
    N -- "Important FAIL or UNKNOWN" --> V["Fable 5.2 reviews the diff"]
    N -- "Critical PASS" --> W["Fable 5.2 reviews the final diff once"]
    N -- "Other PASS" --> O
    N -- "Other FAIL or UNKNOWN" --> X{"Failure limit reached?"}
    V --> Y{"Review passed?"}
    W --> Y
    Y -- no --> X
    X -- yes --> Z["Stop and report to Line"]
    X -- no --> I
    Y -- yes --> O["Layer 3 by the supervisor, Opus 5.5 high<br/>Check each criterion against the diff<br/>Run VALIDATE again and run the change"]
    O -- "Checks pass" --> AA{"Critical?"}
    O -- FAIL --> X
    AA -- yes --> S["Line approves in writing"]
    AA -- no --> P
    S --> P["Install into ~/.claude or ~/.codex<br/>with a backup"]
    P --> Q["ledger-add.ps1 -SpecFile<br/>links the ledger line to its runs"]
    Q --> R["Line Hub measures models, gates, quota"]
```

Before dispatch at Important and Critical, run `codex-do.ps1 -Sandbox read-only -Model gpt-6.3-astra`. At Critical, Astra reviews the design, the code, and every revision.

Skip uses layer 3 alone. Standard-A and Standard-B use `codex-review.ps1 -SkipModel` for layer 1. Layer 2 is optional for diffs over about 150 lines. The supervisor runs layer 3 at every tier.

Stop and report to Line after two FAILs at Important or Critical. At Standard, stop after three FAILs. A round with only P2 or P3 findings does not count.

### Routing by quota

Pace = used % / % of the window elapsed. The values live in `claude/ontology/harness.ontology.json`.

```mermaid
flowchart TD
    Q["Read Codex and Claude quota"] --> X{"Active Codex account used >= 95%?"}
    X -- yes --> A{"Any Codex account under 95%?"}
    A -- yes --> SWITCH["Switch to the least-used account"] --> Q
    A -- no --> OUT["Tell Line. Use Opus workers and a Fable subagent for layer 2.<br/>If Claude is stressed, ask Line before dispatch."]
    X -- no --> Y{"Claude stressed?<br/>7-day pace > 1.2 or used >= 70%"}
    Y -- yes --> BOTH["Use gpt-6.2-sol high for both Standard tiers without delay.<br/>Use gpt-6.3-astra for layer 2. Do not use Opus workers."]
    Y -- no --> Z{"Codex level"}
    Z -- "C0: pace <= 1.0, used < 70%" --> N0["Normal table:<br/>Standard-A sol, Standard-B / Important / Critical astra,<br/>exploration sol then astra"]
    Z -- "C1: pace > 1.0 and at most 1.3 or used 70-84%" --> N1["Use gpt-6.2-sol high for Standard-B with at most 3 files and a runnable VALIDATE.<br/>Use the Claude Explore subagent for all exploration.<br/>Layer 2 stays on gpt-6.3-astra."]
    Z -- "C2: pace > 1.3 or used 85-94%" --> N2["Codex for Important/Critical only,<br/>Standard to an Opus subagent, no resumes"]
```

Low free RAM never blocks, waits, or stops a session. The RAM check only reports commit headroom.

### Components and data flow

```mermaid
flowchart LR
    subgraph RULES["Rules"]
        AG["codex/AGENTS.md<br/>shared policy"]
        CM["claude/CLAUDE.md<br/>Claude detail + generated blocks"]
        ON["claude/ontology/harness.ontology.json<br/>single source: quota, routing,<br/>review table, actions, hooks"]
    end
    subgraph RUN["Run"]
        DO["claude/bin/codex-do.ps1<br/>dispatch"]
        RV["claude/bin/codex-review.ps1<br/>layers 1 + 2"]
        LA["claude/bin/ledger-add.ps1"]
        HK["claude/hooks/*<br/>shell guards, delegation guard,<br/>context guard, notify"]
    end
    subgraph STATE["State in ~/.claude/state"]
        RUNS["runs/&lt;runId&gt;/run.json"]
        REV["reviews.jsonl"]
        LED["review-ledger.log"]
    end
    subgraph HUB["Line Hub (hub/)"]
        COL["collector<br/>SessionStart + Stop hooks,<br/>sampler every minute"]
        DB[("~/.line-hub/hub.db")]
        UI["web UI<br/>Usage, Routing, Models, Gates, System"]
    end
    CHK["claude/bin/ontology-check.js<br/>SessionStart sensor"]
    ON --> CM
    ON --> UI
    ON --> CHK
    CHK -. "drift, stale rules, hook wiring" .-> CM
    DO --> RUNS
    RV --> REV
    LA --> LED
    RUNS --> COL
    REV --> COL
    LED --> COL
    COL --> DB --> UI
    UI -. "desktop toasts" .-> L["Line"]
```

`ontology-check.js` runs at every session start. It prints only when something is wrong: a generated CLAUDE.md block that was edited by hand, a hook that is not wired as the ontology says, a repo file that differs from the installed one, or a stale rule value in memory or docs. To change a rule, edit the ontology, then run `node ~/.claude/bin/ontology-check.js --write`.

The full operating policy is in `codex/AGENTS.md` (shared rules) and `claude/CLAUDE.md` (Claude-side detail).

## What changed since 2026-12-04

- **Packet pitfalls.** Before each packet, run `bin/packet-pitfalls.ps1 -Tier <tier> -Type <type> -Dir <repo>`. Paste its `KNOWN PITFALLS:` block into the packet. Put `TYPE:` in the header.
- **Work-repo ontology.** At SessionStart, `bin/repo-ontology.js` takes snapshots from `origin/staging` in the background. `ontology/repos.config.json` lists one TwoHearts backend repo. Run `bin/repo-facts.js --repo <name> --paths <FILES>` for module rules, tables, and guards to put in `CONTEXT`. `sync.ps1` and `.gitignore` keep snapshots private. The two-week trial began on 2026-12-23. It measures how many required files the packet lists in `FILES`.
- **Independent checks.** In Important and Critical packets, `ORACLE:` names an independent check. `SAFETY FACT:` states why the change is safe. `bin/packet-lint.ps1` rejects a missing field with exit 74. `codex-review.ps1` asks the reviewer to check the safety proof first.
- **Attack the Premise.** After the first P0 or P1 FAIL from `codex-review.ps1`, state the assumption behind the fix in one sentence. Test it with a script or a reproduction before the next fix packet. Two FAILs with the same untested assumption count as one design error.
- **Backend checks.** Use `th-backend-verify` for layer 3 on trusted backend packets. The Windows host runs TypeScript and ESLint. An offline Docker runner runs Vitest. These checks cover accidental mistakes only.
- **Progress board.** `CLAUDE_CODE_PLUGIN_DIRS` loads `claude/mods/progress-board`. Its live plan and checklist survive reloads and compaction. The `progress` tool supports `set_plan`, `set_task`, `update`, `wait_add`, `wait_done`, and `clear`. At UserPromptSubmit, `[PROGRESS]` asks for `set_task` for three or more steps. If the model skips the board, v6 shows an AUTO card and reminds it once on the third tool call. The board never repeats Line's prompt.
- **Compaction.** With `claude/mods/auto-compact`, put `[auto-compact]` alone on the last line of a reply to compact between turns. Each model has a 400k-token window for auto-compact.
- **Overnight sessions.** Set an ISO end time in `state/overnight.on`. `hooks/overnight-guard.ps1` blocks `AskUserQuestion`. Take the recommended option. Stop requires a live `bin/wait-runs.ps1` watcher for this session. A normal prompt from Line clears the flag. The watchdog also runs outside overnight mode. Every 10 minutes, `bin/overnight-watchdog.ps1` checks the records from `hooks/session-registry.ps1`. It uses `--resume` for sessions that died without SessionEnd. Use `state/watchdog.off` to disable it.
- **Plane MCP.** TwoHearts tracks projects in self-hosted Plane. `hooks/plane-write-guard.ps1` allows reads. It allows only the comments and state-only changes listed in `plane-auto-writes.json` without approval. All other writes need Line's approval.
- **Push approval.** Line types `/push-ok [order]`. `hooks/push-ok-flag.ps1` creates `state/allow-push-once`. `hooks/git-push-guard.ps1` consumes it on the first `git push`. If auto mode then denies the call, the PermissionDenied hook `hooks/push-claim-restore.ps1` restores that approval only for the same `tool_use_id`. The claim lasts at most 15 minutes. The hook never blocks or asks.
- **Docker cleanup.** Label each new container and volume with `line.lifetime=keep|once|until=YYYY-MM-DD`. `hooks/docker-lifetime-guard.ps1` blocks unlabeled creation except for `docker run --rm`. `hooks/docker-gc-due.ps1` reminds Line at SessionStart. Use `bin/docker-gc.ps1` with `-Report` or `-Keep`.
- **Bào Codex mode.** When a prompt starts with `Bào Codex`, `hooks/bao-codex-mode.ps1` enables the mode for 24 hours. Use `tắt bào codex` to turn it off. While active, Codex Astra handles work over about five lines and all layer 2 reviews. When Line asks Claude to decide, `decide-council` uses three or five judges. Use `research-flow` for research.

## Workers, engines and accounts

### Worker dispatch

`codex-do.ps1` defaults to `-Engine auto`. This runs Codex. At 95% weekly use, switch to the least-used Codex account under 95%. Continue normal routing. If every account has reached 95%, tell Line. Use Opus workers and a Fable subagent for layer 2. If Claude is also stressed, ask Line before dispatch.

If a high attempt fails, try `gpt-6.3-astra` xhigh once. If that fails, revise the plan.

Grok is hidden (Line, 2026-12-03). To turn it back on, put the word `enabled` in `~/.claude/state/grok.enabled`.

```powershell
codex-do.ps1 -SetEngine show                 # current engine, its source, Codex used %
codex-do.ps1 -Dir <repo> -SpecFile p.md      # dispatch the packet
codex-do.ps1 -Status                         # list runs;  -Attach last  /  -Cancel last
```

### Codex accounts (`codex-acc.ps1`, in this repository)

`codex-acc.ps1` manages four accounts on this machine. Their names are `main`, `codex2`, `codex3`, and `codex4`.

Each account has its own Codex home under `~/.codex-accounts/<name>`, so switching never copies or rewrites tokens. `codex-do.ps1 -Account <name>` runs one packet on another account without changing the default.

```powershell
codex-acc.ps1 list                 # accounts, weekly used %, reset, logged in
codex-acc.ps1 add <name>           # new home + browser login (names: lowercase; main/acc1/acc2 are reserved)
codex-acc.ps1 login <name>         # log in again
codex-acc.ps1 use <name>           # switch the default account
codex-acc.ps1 run -Account <name>  # start Codex on one account
```

Log each ChatGPT account into one name only; two homes with the same login rotate each other's token out.

### Claude accounts (optional external tool)

Claude Code account switching uses [realiti4/claude-swap](https://github.com/realiti4/claude-swap) (MIT, not included here). It was reviewed before use (static review 2026-11-18: only Anthropic hosts and a PyPI update check). Install it pinned: `uv tool install claude-swap==1.1.0`, then `cswap config set updates.check false`.

```text
/login (Claude Code)  then  cswap add     # store an account (never /logout first)
cswap list                                # every account's 5h / 7d usage
cswap switch [n | email | --strategy best]
cswap run <n>                             # one terminal on another account, others unchanged
```

On Windows it keeps tokens base64-encoded in `~/.claude-swap-backup/`; treat that folder as a secret store. A switch moves every running Claude Code session to the new account on its next message. The status line notices a switch at once (caches older than `~/.claude/.credentials.json` are refreshed).

## Layout

| Path | Restores to | Contents |
| --- | --- | --- |
| `claude/CLAUDE.md`, `claude/settings.json` | `~/.claude/` | Claude Code rules and settings (hooks, model, status line) |
| `claude/bin/` | `~/.claude/bin/` | Worker dispatch (`codex-do.ps1`), review gate (`codex-review.ps1`), ledger (`ledger-add.ps1`), packet lint, ontology sensor (`ontology-check.js`), Codex account switcher, sandbox preflight, run notifications, weekly MCP updater, self-tests |
| `claude/hooks/` | `~/.claude/hooks/` | PreToolUse, PostToolUse, PostToolUseFailure, PermissionDenied, Notification, Stop, UserPromptSubmit, SessionStart, SessionEnd, PreCompact |
| `claude/mods/` | Claude Code | `auto-compact` and `progress-board` |
| `claude/docs/` | `~/.claude/docs/` | Harness reference, packet checklist, workflow notes |
| `claude/ontology/` | `~/.claude/ontology/` | `harness.ontology.json` defines quota, routing, review, action, and hook rules. `claude/ontology/repos.config.json` lists the repos for the work-repo ontology. |
| `claude/statusline-ultrathink.js` | `~/.claude/` | UltraThink status line: model, context, quotas, worker runs |
| `claude/commands/`, `claude/skills/` | `~/.claude/` | Slash commands and the installed skill bank |
| `claude/memory/` | `~/.claude/projects/<project>/memory/` | Persistent memory notes (reference only, machine-specific) |
| `claude/mcp-servers.json` | `mcpServers` in `~/.claude.json` | MCP server definitions (tokens removed) |
| `claude/plugins/` | `~/.claude/plugins/` | Installed plugin and marketplace lists |
| `codex/AGENTS.md`, `codex/config.toml`, `codex/hooks.json` | `~/.codex/` | Codex rules, configuration, and hooks |
| `codex/rules/`, `codex/skills/`, `codex/skills-archive/` | `~/.codex/` | Codex rules, active and archived skills |
| `hub/` | runs in place | Line Hub: local dashboard (collector, server, web UI, tests). Start with `npm run hub` in `hub/` |
| `terminal/windows-terminal-settings.json` | Windows Terminal `LocalState/settings.json` | Windows Terminal profiles and theme |
| `scheduled-tasks/*.xml` | Task Scheduler | The repo has only two XML files. They define `DockerRamTrack` and `MCP-Weekly-Update`. Both run through `conhost.exe --headless`.<br/>**On this machine but not exported**<br/>`claude-overnight-watchdog`, `claude-docker-gc-sample`, `claude-docker-gc-report`, `claude-docker-gc-apply`, `LineHub-SystemSample`, `claude-review-L7`, `claude-review-S8a`, and `claude-review-S8b`. |

## Restore on a new machine

Requirements: Windows 11, PowerShell 5.1, Node.js, Git, the Claude Code CLI, and the Codex CLI. The optional claude-swap tool requires `uv`.

```powershell
git clone https://github.com/LineLuLan/line-harness.git
cd line-harness
powershell -NoProfile -ExecutionPolicy Bypass -File .\restore.ps1          # dry run: shows what would be copied
powershell -NoProfile -ExecutionPolicy Bypass -File .\restore.ps1 -Apply   # copies files, backs up existing ones first
```

Claude uses five MCP servers on this machine. `restore.ps1` merges only the four in `claude/mcp-servers.json` (context7, github, neon, langfuse). It uses `claude/merge-mcp.js` to back up `~/.claude.json` and add only missing servers. Set up the fifth server (plane) by hand. Read its token from an environment variable. Never write the Plane token to `settings.json` or `~/.claude.json`. Codex MCP servers come with `codex/config.toml`.

Do these steps by hand:

1. Set the `GITHUB_PAT_TOKEN` environment variable. The GitHub MCP header uses `Bearer ${GITHUB_PAT_TOKEN}`; Claude Code documents `${VAR}` expansion for `.mcp.json`. If the server does not authenticate from `~/.claude.json`, put your token in that header directly.
2. Neon signs in through OAuth on first use. Langfuse reads `LANGFUSE_*` keys from `D:\01_Workspaces\TwoHearts\.env.local` (see `claude/bin/langfuse-mcp-launch.ps1`); change that path if your keys are elsewhere.
3. Sign in: `claude` and `codex login`.
4. Plugins: `settings.json` enables `codex@openai-codex` and `eli5@claude-community` and lists their marketplaces. If Claude Code does not install them on first start, run `/plugin install codex@openai-codex` and `/plugin install eli5@claude-community`. Codex plugin packages are not in this repository; Codex downloads them from its marketplaces.
5. Import a scheduled task: `Register-ScheduledTask -Xml (Get-Content .\scheduled-tasks\MCP-Weekly-Update.xml -Raw) -TaskName MCP-Weekly-Update`.

The configs were captured on a machine whose user folder is `C:\Users\ADMIN`. With `-Apply`, `restore.ps1` rewrites that folder to your own user folder in `~/.claude/settings.json` (hooks and status line), `~/.codex/config.toml`, and `~/.codex/hooks.json`. The rule files (`CLAUDE.md`, `AGENTS.md`) still mention `C:\Users\ADMIN` as text.

## Refresh this backup

Preview changes from the live Claude harness, then apply them from the repository root.

```powershell
.\sync.ps1 -DryRun
.\sync.ps1
```

The replacements file stays outside the repository and supplies the local redaction rules.
Sync stops before writing with exit code 2 for an unredacted e-mail, 3 for any detected secret, or 4 for a missing replacements file.
Exit code 5 means sync found Vietnamese text outside the rules in `sync-vi-allow.txt`.

## What is not in this repository

Credentials (`auth.json`, `.credentials.json`, `.env`), API tokens, conversation transcripts, session logs, and caches. All files were scanned for secrets before publication. The one live token found (a GitHub token in an MCP header) was replaced with `${GITHUB_PAT_TOKEN}`.

## Credits

Some parts come from other projects. Each keeps its own licence; the MIT licence of this repository does not replace it. Licences were checked on GitHub on 2026-11-15.

| Part in this repository | Source | Licence |
| --- | --- | --- |
| `claude/statusline-ultrathink.js` (redesigned) | [InugamiDev/ultrathink-oss](https://github.com/InugamiDev/ultrathink-oss) statusline | MIT |
| `impeccable-*` skills (adapted) | [pbakaus/impeccable](https://github.com/pbakaus/impeccable) | Apache-2.0 (the copies are modified) |
| `gsd-*` skills (adapted) | [gsd-build/get-shit-done](https://github.com/gsd-build/get-shit-done) | MIT |
| `ui-ux-pro-max` skill (adapted edition) | [nextlevelbuilder/ui-ux-pro-max-skill](https://github.com/nextlevelbuilder/ui-ux-pro-max-skill) | MIT |
| `vercel-react-native-skills` | [vercel-labs/agent-skills](https://github.com/vercel-labs/agent-skills) | MIT (stated in its SKILL.md) |
| `codex/skills/.system/*` | Bundled with the OpenAI Codex CLI | Apache-2.0 (licence file in each folder) |
| `codex/skills-archive/compliance-checker` | Affitor | MIT (licence file in the folder) |
| `twohearts-*` skills | Twohearts-Technologies/SKILLs-repository (team bank) | Published with the team's knowledge; ask the team before reuse |
| `vc-*` skills | Source not recorded | Ask before reuse |

Account-synced Claude skills (`claude/skills/synced/`) are not published.

## License

MIT for the original parts. See `LICENSE` and the Credits table above.
