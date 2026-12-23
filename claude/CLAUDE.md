# Claude Code Adapter - Line's Machine

The shared rulebook is `~/.codex/AGENTS.md` (team policy version 1.0 plus Line's personal addendum, section 15). Read it first. This file adds only Claude-harness detail for this machine. When the two files differ, `AGENTS.md` wins.

@C:/Users/ADMIN/.codex/AGENTS.md

Full detail (dispatcher flags, model-routing rationale, review-gate mechanics, timeout doctrine, output diet, hook table, incident history): `~/.claude/docs/harness-reference.md`. Read it before changing the dispatcher, the review gate, model routing, or hooks.

## Harness Mapping

| Claude Code | Codex |
| --- | --- |
| `~/.claude/CLAUDE.md` (this file) | `~/.codex/AGENTS.md` |
| `~/.claude/settings.json` | `~/.codex/config.toml` |
| `~/.claude/hooks/*` | `.codex/hooks.json` (per repo) |
| `~/.claude/skills/` | `~/.codex/skills/` |

- Shared skill bank: `D:\01_Workspaces\SKILLs-repository\_shared\`, installed on both sides with `install-bank.ps1 -All`. Two bank skills carry the `cx-` prefix here (`cx-code-review`, `cx-verify`). Unused bank skills are turned off on the Claude side with `skillOverrides` in settings.json; Codex keeps them.
- MCP servers: context7, github, langfuse, neon, plane (TwoHearts PM, self-hosted <internal plane host>, workspace twohearts-pm; 2026-12-11), plus claude.ai connectors. Line tracks and edits that workspace from Claude, not the web (2026-12-11). Plane reads pass; comments and state-only changes run without a prompt (`~/.claude/plane-auto-writes.json`); every other Plane write asks Line (`hooks/plane-write-guard.ps1`). Workers cannot use MCP: read Plane yourself and paste the facts into the packet. codegraph was removed 2026-11-15 (4 calls in 30 days; Codex cannot use MCP); restore steps in D:\Backups\codegraph-off-2026-11-15\RESTORE.txt. Use Read/Grep for code. Rules: `D:\01_Workspaces\SKILLs-repository\_shared\MCP-GUIDE.md`.
- Do not recreate `~/AGENTS.md`. It was a stale converted copy of this file; the Codex desktop app's Claude import is the suspected source (2026-11-09).

## Worker Dispatch

Before each packet run `bin/packet-pitfalls.ps1 -Tier <tier> -Type <type> -Dir <repo root>` and paste its block into the packet; add `TYPE:` to the header.

For a repo listed in `~/.claude/ontology/repos.config.json` (now: twohearts-delivery-backend), also run `node ~/.claude/bin/repo-facts.js --repo <name> --paths <FILES>` and paste its block under CONTEXT (module rules, tables, guards; snapshot of `origin/staging`, refreshed by an async SessionStart hook). Trial from 2026-12-23: measure FILES recall for 2 weeks, drop the module map if the gain is under 10 points.

<!-- Intent: document the resume cap. Status: enforced. Next: install. Blockers: none. Confidence: fixture tests. -->
Exit 76 from `codex-do.ps1` means the resume session already used more than 50M tokens; start a fresh session and report to Line.

1. One-shot bounded tasks: `powershell -NoProfile -File C:\Users\ADMIN\.claude\bin\codex-do.ps1 -Dir <repo> -SpecFile <packet>` (long specs always through `-SpecFile`). `-Model <slug> -Effort <level>`, `-Fast` (medium effort), `-Sandbox read-only`, `-Account <name>`.
   - Runs detached by default (outside Claude Code's process tree). `-Status`, `-Attach <runId|last>`, `-Cancel <runId|last>`. A toast plus sound fires when a run ends.
   - Codex CLI 0.162.1 ignores `--disable multi_agent --disable multi_agent_v2` (verified 2026-11-09: the worker still has `collaboration.spawn_agent`; `agents.max_threads=0` is rejected). Say "Do not spawn sub-agents" in every packet's CONSTRAINTS; session discovery must pick the `thread_source: user` rollout.
   - `-Resume <uuid|last>` only to continue the same packet (STOP blocker or review FAIL); at most 3 resumes, then a fresh session. New packets and reviewers always start fresh sessions.
   - Exit 73 = no sandbox available; exit 72 = the run hit a sandbox failure. Use `-NoSandboxFallback` for Critical work.
   - The worker writes only inside `-Dir`. Copies or installs outside it are the supervisor's step, after verification.
   - `-Engine auto|codex` selects the worker engine. `-SetEngine codex|show` sets or shows the persistent choice. `-Undo <runId|last>` restores the pre-run bytes. Exit 77 means a conflict or bring-back error (nothing applied, worktree kept). Exit 78 means setup failed or the earlier run for a Grok `-Resume` is still running (a finished run's kept worktree is moved aside, never deleted). Grok is hidden (Line, 2026-12-03): `-Engine grok` and `-SetEngine grok|auto` exit 2; to turn it back on, put the word `enabled` in `~/.claude/state/grok.enabled`. `-Undo`/`-Status`/`-Attach`/`-Cancel` still work for old Grok runs.
   - Always pass the repo ROOT as `-Dir`, never a subfolder: files a sandbox run creates are owned by `CodexSandboxOffline` and only carry the capability SID of the `-Dir` used then, so a later run with another `-Dir` gets EPERM on them (2026-11-15, hub/tests/v9.test.js). One worker per repo at a time (the Dir lock); parallelize across repos only. Before each writable Codex run, `codex-do.ps1` recreates items under `-Dir` that the sandbox account owns (`acl-repair:` line; `-NoAclRepair` skips it).
2. Long or open-ended tasks: `Agent(subagent_type: "codex:codex-rescue")` in background mode; poll `/codex:status <jobId>`; cancel only when `.job.updatedAt` is frozen 5+ minutes. Write Windows paths with forward slashes in plugin prompts.

Every packet: run a packet check (SUCCESS CRITERIA vs CONSTRAINTS, NON-GOALS, PATTERNS, fixtures; no contradictions; template headings present) and add `PACKET CHECK: ok`. Add `DOCS CHECKED: <lib> <version> via context7 <date>` or `DOCS CHECKED: n/a - <reason>` (`codex-do.ps1` lint exits 74 without it). Call context7 before any answer, packet, or edit that depends on a library, SDK, CLI, or external API. Print the full packet before dispatch. Verify worker output against the packet's SUCCESS CRITERIA; never trust the self-report. Kill worker processes only by exact PID.

Important and Critical packets also run `~/.claude/docs/packet-checklist.md` and add `CHECKLIST: ok`. They also carry `ORACLE:` (what besides the worker and the reviewer proves the result right) and `SAFETY FACT:` (the one fact the change is safe because of, proven by a test or script in the diff; `n/a - <reason>` allowed); packet-lint denies them without both, and codex-review asks the reviewer to check the safety-fact proof first (Line, 2026-12-23, from Lauren Tan's pstack sharpen and blast-radius). `codex-do.ps1` lints every new packet and denies Important/Critical packets without it.

Packet and RAM gates: exit 74 = packet lint errors (`-AllowLarge` for packets over 8 KB); the RAM check only reports commit headroom and never blocks, waits, or stops a session (Line, 2026-11-14: sessions always run; if memory truly runs out, Windows ends the process itself). Do not add any harness step that stops or delays work because of low RAM. Write the ledger line with `bin/ledger-add.ps1 -SpecFile <packet>` (links the line to its codex-do runs; without it Hub model compare has no run outcomes - found 2026-11-14: 0 of 378 lines linked).

Shell: long or multi-line commands go through the PowerShell tool or a script file, never Bash (heredocs are denied by a hook). Scheduled tasks launch through `conhost.exe --headless`. Never start a long-lived process with Start-Process from a background task.

## Model Routing

| Work | Model |
| --- | --- |
| Planning, packets, verdicts, ship, memory, Line-facing replies, layer-3 verification at every tier, architecture | Opus 5.5 high (session default) |
| The one Critical final review (after Astra PASS), a review after an Astra FAIL or UNKNOWN at Important, hard root-cause after an Opus attempt failed, a request from Line, seat five of a 5-seat decision council, or implementing a task after `gpt-6.3-astra` xhigh and an Opus replan both failed. Implementation requires Line's approval for that task. The prompt carries `FABLE-OK: critical-final\|astra-fail\|root-cause\|line-asked\|council\|hard-impl`. For `hard-impl`, add a separate line `LINE-OK: <Line's approval>`. `hooks/agent-route-guard.ps1` denies Fable without it, and denies Claude review/pre-read/design subagents without `CLAUDE-OK: <reason>`, while Codex weekly used < 85% (Line, 2026-11-22) | Fable 5.2 high subagent. The Agent tool only takes the `fable` alias; on 2026-11-14 a `fable` subagent reported itself as `claude-fable-5-2` (model self-report), so Fable subagents already run 5.2 - re-check if the alias changes |
| Standard-A (1-2 files, runnable VALIDATE, single-branch logic, worked examples) | `gpt-6.2-sol` high |
| Standard-B (3+ files, long command chains, repo discovery, vague VALIDATE, prior Sol STOP/FAIL), Important, Critical | `gpt-6.3-astra` high |
| Exploration | `gpt-6.2-sol` high to search, then `gpt-6.3-astra` xhigh for synthesis (web or X: Claude Explore subagent). gpt-6-luna is no longer a worker (2026-11-20) |
| Fallback after a failed high attempt | `gpt-6.3-astra` xhigh, one attempt, then replan; if that fails, report to Line, who may approve a Fable implementation (`hard-impl`) |
| Codex used >= 95% | Switch to the least-used Codex account under 95% (`codex-acc.ps1 use`). All accounts >= 95%: Opus subagent workers, layer 2 = Fable subagent, tell Line. |

Benchmark 2026-11-20: gpt-6.2-astra replaced gpt-6-astra, gpt-6.2-sol replaced gpt-6-sol (see harness-reference). 2026-12-12: gpt-6.3-astra replaced gpt-6.2-astra (Line; blind bench tie 139 vs 140/160, ~8% faster; no gpt-6.3-sol exists, Sol stays 6.2).

Never start at xhigh. Write the tier into the packet header before dispatch. The `gpt-5.6-*` line is retired.

## Route by quota pace

Pace = used % / % of the window elapsed. Check pace at session start and before each Important packet (statusline or Line Hub "Today's routing"). These rules override the routing table; the Claude bullets win for workers and reviews when both sides are stressed.

<!-- ontology:quota:begin -->
| Codex quota | Route |
| --- | --- |
| Pace <= 1.0 and used < 70% | Normal routing table. |
| Pace > 1.0 to 1.3, used 70-84% | Standard-B with <= 3 files and a runnable VALIDATE goes to `gpt-6.2-sol` high. No Codex exploration (Claude Explore subagent). Layer 2 stays `gpt-6.3-astra`. |
| Pace > 1.3 or used 85-94% | Codex for Important/Critical. Standard work goes to an Opus subagent with the same packet (if Claude is stressed too, see below). No resumes. |
| Used >= 95% | First switch to the least-used Codex account under 95% and keep normal routing. All accounts >= 95%: no Codex; Opus subagent workers; layer 2 = Fable subagent; tell Line. |

- Claude 7-day pace > 1.2 or used >= 70%: no Opus subagent workers (except the Critical worker when Codex used >= 95%); layer 2 = Astra (Fable subagent when Codex used >= 95%); Fable otherwise only for the Critical final review; supervisor edits <= 20 lines.
- Both sides stressed (Claude rule above active and Codex not >= 95%): Standard-A and Standard-B go to `gpt-6.2-sol` high and are never deferred (Line, 2026-11-15).
- All Codex accounts >= 95% while the Claude rule is active: stop dispatching and ask Line (Opus workers).
- Claude 5-hour used >= 80%: finish the current check, update the handoff, pause Claude work until the window resets.
- Codex desktop and CLI sessions count against the budget. One session over 50M tokens: stop and report to Line.
<!-- ontology:quota:end -->

## Bao Codex mode

Line turns it on with a prompt that starts with "Bào Codex" and off with "tắt bào codex" (`hooks/bao-codex-mode.ps1`; it lasts 24 hours, a repeat refreshes it). Goal: use up the Codex quota while Claude only steers. While the hook says ON, these rules override Model Routing, Route by quota pace, and the 20-line supervisor self-edit limit (Line, 2026-11-30):
- Workers: every task over about 5 changed lines (code, tests, docs, config) goes to `codex-do.ps1 -Engine codex` with `gpt-6.3-astra` high at every tier; one xhigh retry after a fail. Exploration, reading-heavy lookups and first-pass root cause go to `codex-do.ps1 -Sandbox read-only` (Astra high), not to Claude subagents.
- Reviews: layer 2 = `codex-review.ps1` (Astra) at every tier, Standard included; Astra pre-read for Standard-B too. No Claude review or explore subagents; Fable only for the Critical final review.
- Parallel: one worker per repo, on every repo with ready work; split large tasks into slices with disjoint files and queue them. With no task from Line, propose backlog items (newest handoff) and run the ones Line approves.
- Quota, never credits: before each dispatch run `codex-acc.ps1 list` (a reset time in the past means 0%). Active account >= 95% weekly used: `codex-acc.ps1 use <least-used account under 95%>`. All accounts >= 95%: stop dispatching and tell Line.
- Opus still writes plans and packets, does layer 3, and talks to Line.

## Overnight mode

When Line leaves a session running unattended ("chạy qua đêm", "tôi ngủ đây"), write `~/.claude/state/overnight.on` with an ISO end time. Session watchdog (always on since 2026-12-05, Line): `hooks/session-registry.ps1` records each session (SessionStart, async) and writes `<id>.ended` on a normal exit or window close (SessionEnd, timeout 10); the `claude-overnight-watchdog` task runs `bin/overnight-watchdog.ps1` every 10 minutes and reopens a session that died without SessionEnd (RAM, crash) in Windows Terminal with `--resume <id>` and a continue prompt, when its transcript was written in the 60 minutes before death; at most 2 per scan, a retry after 9 minutes, give up after 6 tries in 2 hours. `~/.claude/state/watchdog.off` turns it off. While the flag is live, `hooks/overnight-guard.ps1` denies `AskUserQuestion` (take the recommended option and log it for Line) and blocks a Stop unless a live `bin/wait-runs.ps1` watcher belongs to that session or has an empty session ID. Wait for runs only with `wait-runs.ps1 -Runs "id1,id2" -MaxMin 40` in the background: it splits the ids, rejects a missing run, and always ends by -MaxMin. When Line returns, any prompt without an overnight trigger clears the flag through `UserPromptSubmit` (the watchdog stays on). The watchdog relaunch prompt must contain "qua dem" or "overnight" so the relaunched session keeps the flag. Origin: 2026-12-04, two sessions idled 4.8 h and 5.7 h (a dialog; a watcher that never matched its run ids).

## Paid API Budget

OpenRouter credits pay for exactly one thing: runs of the model under test, `openai/gpt-6-luna`. No judge panels, labelling, probes of other models, or pilots go to OpenRouter; those run on subscription quota (Claude subagents, codex-do). "chạy" or "chạy pilot" never widens this. An exception needs Line to name the model and budget in the current conversation, and the command carries `OPENROUTER_GUARD_OVERRIDE=1`. Enforced by `hooks/openrouter-model-guard.ps1`.

## Review Gate

The implementer never grades itself. Layers: (1) deterministic gates, (2) fresh-session model review, (3) supervisor verification: compare the diff to every SUCCESS CRITERIA line, re-run VALIDATE, and execute the change for real. Layer 3 is never skipped and never delegated to Codex.

<!-- ontology:review-tiers:begin -->
| Tier | Layers |
| --- | --- |
| Skip (under ~20 lines of config, typo, docs) | 3 |
| Standard-A / Standard-B | 1 + 3 (`codex-review.ps1 -SkipModel`); layer 2 optional over ~150 lines, logged |
| Important (multi-file, API contract, shared module) | 1 + 2 (`gpt-6.3-astra`, mandatory; a Fable subagent only if Astra is FAIL or UNKNOWN) + 3 |
| Critical (security, payment, auth, migration) | 1 + 2 (`gpt-6.3-astra` for the design, the code and every re-review; one Fable subagent on the final diff after Astra PASS) + 3 + Line approves in writing |
<!-- ontology:review-tiers:end -->

Important packets get a pre-dispatch read by `gpt-6.3-astra` read-only (`codex-do.ps1 -Sandbox read-only -Model gpt-6.3-astra`, packet only); Critical packets too (Line, 2026-11-22: Fable runs once per Critical slice, on the final diff). Every Fable step uses Fable 5.2 (Line, 2026-11-22: move review load from Claude to Codex).

On FAIL the worker fixes and a NEW reviewer session runs. After 2 FAILs at Important/Critical (3 at Standard) stop, report to Line, and redesign. A round whose findings are all P2 or P3 (no P0 or P1) does not count toward this limit, even when a criterion FAIL turned the verdict into FAIL (Line, 2026-12-03); fix the P2s or put them in the backlog, then run the next review. Attack the Premise (Line, 2026-12-23, from Lauren Tan's pstack): after the first P0/P1 FAIL, before the next fix packet, write down the premise the fix assumes (one sentence) and test it directly with a script or repro; paste the premise and its result into the fix packet under CONTEXT. Two FAILs that share an untested premise count as one design error, not two worker errors: redesign. After every delegated task append one line to `~/.claude/state/review-ledger.log` with `bin/ledger-add.ps1`: `date|tier|layer2 yes/no|L1|L2|L3|note|worker=<model>|type=<ui|collector|review|research|docs|config|other>|fail_rounds=<int>|findings=L1:<n>,L2:<n>,L3:<n>`. Old 7-field lines stay valid.
Record every Fable layer-2 finding and every layer-3 defect with bin/finding-add.ps1 (codex-review records its own). `ledger-add.ps1 -SpecFile` also runs `bin/review-classify.ps1`, which gives a category to Codex review findings that came without a findings block (`-NoClassify` skips it).

## Working Rules

- Decide for me (Line, 2026-12-04): when Line asks Claude to decide, use the `decide-council` skill (3 seats; 5 for big or hard-to-undo decisions).
- Research (Line, 2026-12-04): when Line asks for research, use the research-flow skill (look up the research store first; sources through knowledge-sources).
- Compaction (Line, 2026-11-22): auto-compact window 400k tokens (40% of 1M) per model in `modelSettings` (default for 1M models was ~967k); idle compaction stays on (after ~1 h idle above 200k). After a large task, update the handoff and end the final reply with a line that holds only `[auto-compact]`: the mod `~/.claude/mods/auto-compact` (loaded by `CLAUDE_CODE_PLUGIN_DIRS` in settings.json `env`) then compacts the session between turns (verified 2026-11-22 22:03). Never ask Line to type `/compact` or `/clear`.
- Context (Line, 2026-11-15): keep working; compaction handles long sessions. Never ask Line to `/clear` or start a fresh session. At about 80% ctx (since Claude Code 2.1.336 the statusline ctx % is a share of the auto-compact window, Line 2026-12-05) update the newest handoff file silently; a PreCompact hook keeps the task state in the summary.
- Claude budget (Line, 2026-11-22): Claude subagents only for review, root-cause and short lookups; implementation and reading-heavy repo exploration go through `codex-do.ps1` (exploration: `gpt-6.2-sol` with `-Sandbox read-only`). Close a session once its large task is done; keep at most two heavy sessions open at a time.
- Liveness: measure heartbeats, not wall clocks. A background run whose output has not changed for 5+ minutes while its process lives is a zombie: stop it by exact PID, salvage partial results first. Every packet carries STOP RULES.
- Output diet: tail long output, never paste full logs, read files by line range when the target is known.
- Evidence labels: every claim about Line's machine says "đã kiểm tra trên máy" (ran it here), "theo một nguồn, chưa kiểm" (one source), or "tôi đoán" (inference). Web research findings carry one of: read (opened the source), cited (a source quotes it), located (seen in a listing only), contradicted, not found.
- Node 24: run test folders as `node --test "tests/*.test.js"`; `node --test tests/` fails with MODULE_NOT_FOUND.
- Interview first (2-4 questions with options, recommended first) when a request has two readings, a real fork exists, or the task is a new feature, spec, or system change. Otherwise act; decide and note minor choices.
- Startup: confirm the working directory, read the nearest repo `AGENTS.md` and newest `.handoff/` file, route through `team-router` (TwoHearts work goes to `twohearts-engineering-standards` first), check context before a major task, state the plan before the first tool call.
