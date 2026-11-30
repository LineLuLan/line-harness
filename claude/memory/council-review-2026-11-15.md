---
name: council-review-2026-11-15
description: "External 11-model council review of line-harness (b270da3) on 2026-11-15; what Line approved, what was done (K3a/K3b/K3c), what is deferred"
metadata:
  node_type: memory
  type: project
  originSessionId: ea625a11-9d35-4bcd-9eab-c3b3d804ee03
  modified: 2026-11-15T13:20:02.330Z
---

A friend of Line ran an 11-model "council" over the public repo at b270da3 (files were in D:\.temp\line-harness-council.zip + lineharnessreview.html). Ranked verdict: make files agree with Line's decisions first, then remove dead machinery, wait 2 weeks and read Hub before adding gates.

Line's decisions (2026-11-15):
- claude/skills/synced/ (671 files, 12 "(c) Anthropic, All rights reserved"): untracked + .gitignore; NO history rewrite. Commit/push still needs Line's order.
- Delete codex-job-watcher (beep), codex/hooks/ folder (repo + live ~/.codex/hooks), daily-budget rule.
- Every Fable step uses Fable 5.2 (L3 Important too); ontology 1.3.0, fable51 model removed, staleValues pattern now bare "Fable 5\.1" (history lines need "until/since <date>" or "superseded").

Done: Codex rules git add/commit allow removed (repo + live); K3a drift cleanup; K3b ledger-add throws on unmatched -SpecFile, codex-review derives -Paths from packet FILES (-AllPaths to opt out) + psparse L1 gate; K3c one runner for all test files. Live backup D:\Backups\council-fixes-20261115.

**Why:** Line wants agent quality fixed for good; drifted text makes agents act against his decisions.
**How to apply:** Line closed the open items (2026-11-15): TwoHearts guard rules in public settings.json stay ("bình thường"); MCP keeps weekly auto-update; commit guard = nothing beyond removing the Codex allow rules; README got a Credits table (licences checked on GitHub); K3e weekly state backup (state-backup.ps1, D:\Backups\state, keep 8) as a 2nd action of the MCP-Weekly-Update task; machine-path config skipped (one machine). Stray zero-byte files allow-push-onc / allow-push-once. in state are Line's old typos; the push guard matches only the exact name. Gotcha found: `powershell -File script.ps1 -Paths $array` passes only the first element - use -Command or rely on packet-derived paths. Related: [[harness-ontology-plan]], [[line-harness-repo]].
