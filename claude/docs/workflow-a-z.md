# Workflow A to Z on Line's machine

Updated 2026-12-24. Standard-A uses `gpt-6.2-sol` high. Standard-B, Important and Critical use `gpt-6.3-astra` high. During exploration, Sol high gathers information first. Astra xhigh then combines the findings. Luna no longer serves as a worker. Astra reads Important and Critical packets in read-only mode before dispatch. Opus 5.5 high verifies every tier at layer 3.

This summary draws on `~/.codex/AGENTS.md` and `~/.claude/CLAUDE.md`. Version 1.0 and the addendum in section 15 contain the shared team rules.

## Roles

| Role | Who | Model | Responsibilities |
| --- | --- | --- | --- |
| Line | Human | - | States the intent, chooses between alternatives, approves the Critical tier and gives commit and push orders. |
| Supervisor | Claude Code | Opus 5.5 high | Clarifies requirements, divides the work and writes the packet. Reads check results and decides when to apply changes. |
| Worker | Codex CLI | Skip and Standard-A use `gpt-6.2-sol` high. Standard-B, Important and Critical use `gpt-6.3-astra` high. If high fails, try Astra xhigh once. If that fails, revise the plan. | Writes code in the sandbox and checks it. Returns the diff and VALIDATE results. |
| Exploration | Codex CLI | `gpt-6.2-sol` high then `gpt-6.3-astra` xhigh | Sol gathers information. Astra combines evidence from multiple modules. |
| Packet pre-read | Codex CLI | `gpt-6.3-astra` high | Reads Important and Critical packets in read-only mode before dispatch. |
| Layer 1, automated gates | `codex-review.ps1` script | No model | Runs typecheck and lint. Scans for secrets and console.log. Runs before every review. |
| Layer 2, diff review | Codex CLI, fresh session | `gpt-6.3-astra` high | Checks the diff against each criterion. Required for Important and Critical. Optional for Standard when the diff exceeds about 150 lines. |
| Layer 2, additional review | Claude subagent, fresh session | Fable 5.2 high | For Important, reviews only if Astra returns FAIL or UNKNOWN. For Critical, reviews the final diff once after Astra returns PASS. |
| Layer 3, supervisor verification | Claude Code | Opus 5.5 high | Checks each criterion against the diff. Reruns VALIDATE and tests the actual change at every tier. |

## Steps

1. Receive the request. The supervisor confirms the directory and project. Read the nearest `AGENTS.md` and the latest handoff in `.handoff/`. Route through `team-router`. For TwoHearts work, start with `twohearts-engineering-standards`.
2. Interview Line when there is a real choice, a large task or two possible interpretations. Ask 2 to 4 questions. Give options for each question, with the recommended option first. Skip this step for small, clear tasks.
3. Choose a tier from Skip, Standard-A, Standard-B, Important or Critical. The tier determines the review layers and approval requirements.
4. Run `bin/packet-pitfalls.ps1 -Tier <tier> -Type <type> -Dir <repo>`. Write the packet using the template in section 4. Put `TYPE:` at the top and paste the `KNOWN PITFALLS:` block into the packet. For Important and Critical, add `ORACLE:` and `SAFETY FACT:`. The supervisor includes external facts in the packet because the worker has no MCP.
5. For Important and Critical, have Astra read the packet first with `codex-do.ps1 -Sandbox read-only -Model gpt-6.3-astra`. Print the full packet before calling the worker.
6. Call the worker. For a one-time task, use `codex-do.ps1 -Dir <repo> -SpecFile <packet>`. For long tasks, run the `codex-rescue` plugin in the background and monitor `.job.updatedAt`. The worker writes only inside `-Dir`. For home directory work, the worker edits a copy in the scratchpad. The supervisor copies it back after verification.
7. The worker runs VALIDATE and returns the diff and results. STOP RULES require the worker to stop and report if a prerequisite is missing, a requirement is unclear or the only option is a hack.
8. Run layers 1 and 2 according to the table below. The worker cannot approve its own changes.
9. At layer 3, the supervisor checks the diff against each line in SUCCESS CRITERIA. The supervisor personally reruns VALIDATE and tests the actual change at least once. Do not delegate this layer to Codex.

| Tier | Criteria | Code writer | Layer 1 automated gates | Layer 2 review in a fresh session | Layer 3 supervisor | Line |
| --- | --- | --- | --- | --- | --- | --- |
| Skip | Under 20 lines, configuration, typos, renames, docs | Sol high or supervisor | No | No | Opus 5.5 high | No |
| Standard-A | 1 to 2 files, runnable VALIDATE, single-branch logic, packet with input and output examples | Sol high | Yes, `codex-review.ps1 -SkipModel` | Optional when the diff exceeds about 150 lines. Record the reason in the ledger. | Opus 5.5 high | No |
| Standard-B | 3 or more files, long command chains, need to find context in the repo, unclear VALIDATE or a previous Sol STOP or FAIL on similar work | Astra high | Yes, `-SkipModel` | Same as Standard-A | Opus 5.5 high | No |
| Important | Multiple files, API contracts, shared modules | Astra high | Yes | Astra high must review in a fresh session. Call Fable 5.2 only if Astra returns FAIL or UNKNOWN. | Opus 5.5 high | No |
| Critical | Security, payments, authentication, data migration | Astra high | Yes | Astra high reviews the design, code and every fix. After Astra returns PASS, Fable 5.2 reviews the final diff once. | Opus 5.5 high | Written approval |

   Layer 1 runs tsc and lint and scans the diff for patterns. At Standard, Sol or Astra writes the code. Opus verifies it at layer 3. Put the sub-tier and the reason at the top of the packet.

10. After the first FAIL with a P0 or P1 issue, state the assumption behind the proposed fix in one sentence. Test it before writing the fix packet. If a fix is necessary, return to step 6 and then review in a fresh session. Stop and report to Line after two FAILs at Important or Critical. At Standard, stop after three FAILs. Exclude rounds with only P2 or P3 issues.
11. Ship. The supervisor copies the files to their live locations and runs the final checks. Report under Completion Contract §14 using Verified, Static review only or Not verified. Do not commit or push unless Line orders that exact action.
12. Learn. Use memory to record facts you cannot infer from the code. Update the handoff when context runs low or the session ends. Add one line to `~/.claude/state/review-ledger.log` with the date, tier, whether layer 2 ran and the defect count for each layer. After 20 entries, summarize the results and use the numbers to adjust the tiers.

## Context window

- Each time the statusline renders, it writes the session’s context usage percentage to a cache file.
- The `context-guard.ps1` hook reads that file each time Line sends a message. It stays silent below 85%.
- At 85% or above, the supervisor silently updates the latest handoff file and keeps working. Compaction handles long sessions.
- Delegation keeps worker output out of the supervisor’s context. The worker uses 82,000 tokens. The supervisor receives only the last 40 to 60 lines.

## Safety gates

- Get Line’s written request before working on the production DB, authentication, payments, secrets or deployments, or making high-impact GitHub writes.
- Do not read secret values. Check only whether the variable name exists.
- Run two workers in parallel only if their file scopes have no overlap.
- A job is a zombie if its timestamp has not changed for 5 minutes. Let a slow job run while its timestamp keeps changing.

## Measured performance

| Metric | Value | Source |
| --- | --- | --- |
| Worker startup without MCP vs with MCP | 12.6 seconds vs 48.7 seconds | Measured 2026-08-01 |
| One layer 2 review of a small diff | 17,713 Codex tokens, 8 to 13 seconds | Measured 2026-09-08 |
| Layer 1 at Standard | A few seconds, 0 tokens | Measured 2026-09-08 |
| Context hook | Under 300 ms per turn | Measured 2026-09-08 |
| Today’s statusline task | Worker used 54k tokens in one turn. Supervisor verified 5/5 criteria. | 2026-09-07 |
| codex-review.ps1 task | Worker used 82k tokens in one coding turn. Supervisor fixed 2 verdict parsing issues after a live test. | 2026-09-08 |
| Target work split | Supervisor 30, worker 70 | AGENTS.md §1 |

For the first 3 tasks in the ledger (7 to 8/9), layer 3 caught 2 defects. Layers 1 and 2 caught 0. Astra used 6.5 Codex quota points per million tokens compared with 5.1 for Sol. On the morning of 8/9, Astra rose to 13.5 after OpenAI reset the window. Line then restricted Astra to Critical. The FAIL rate, rework count and defects that reached production remain unmeasured. Continue recording results in the ledger from now on.

## Did Line build this harness?

Yes. It builds on two existing products, Claude Code and Codex CLI. Line and the supervisor built everything that connects them into one workflow on this machine.

- Rules in `AGENTS.md` and `CLAUDE.md`, the packet template, tiers and the review gate.
- Scripts including `codex-do.ps1`, `codex-review.ps1`, `edit-delegation-guard.ps1`, `context-guard.ps1`, the quality hooks and the UltraThink statusline.
- The shared skill bank at `D:\01_Workspaces\SKILLs-repository`.
- Memory and handoffs so the next session can continue.
- Backups at `D:\01_Workspaces\agent-coding`.

Line shares part of this personal harness with the team through the skill bank. It is not a packaged product. Line alone maintains it.
