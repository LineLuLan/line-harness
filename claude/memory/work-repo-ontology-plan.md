---
name: work-repo-ontology-plan
description: 2026-12-23 Line approved deterministic per-repo ontology (backend first) and a TwoHearts backend real-verify skill
metadata:
  node_type: memory
  type: project
  originSessionId: 0954970a-83a1-4ae7-be15-bdbadc7e1015
  modified: 2026-12-23T17:51:35.781Z
---

2026-12-23 Line approved two plans:

1. Work-repo ontology. A deterministic generator (0 model tokens) writes one file per main repo to `~/.claude/ontology/repos/` (outside the repos, so no TwoHearts PR). Content: tables/columns from drizzle schema, permissions from roles/guards, business rules quoted from module SPEC.md with file:line, module map. Regenerates when origin/dev moves, only changed modules. About 40 lines pasted per packet. Order: backend first, measure 2 weeks, then dashboard → mission-control → HPFN-flex → Research projects.
2. Backend verify skill (harness only, not in the repo, not named twohearts-*): narrow vitest + typecheck + lint; scratch DB from docker-compose.db.yml (label once, own port, migrate only the scratch DB); run app on it and call the changed endpoint with 2 tenants; evidence block for L3. Never reads .env; third-party keys needed → "Not verified".

**Why:** Line's condition (verbatim gist): content must stay up to date, sync must not burn tokens; drop the module map once file finding is fine, and Line is not sure the map finds the right files.
**How to apply:** Measure FILES recall (packet FILES vs the `diff --git` paths in each run's out.log; tree.json is the process tree, not files) with `~/.claude/bin/files-recall.js`; drop the module map if gain < 10 points. Baseline 2026-12-23 (backend runs since 2026-11-24, packets that list real paths, n=246): micro 54.5%, macro 69.7%. Re-measure 2027-01-06 with the same filter (`.handoff/work-2026-12-23/recall-listed.js`). Status 2026-12-23: generator live (ref origin/staging, not stale origin/dev), async SessionStart hook, CLAUDE.md dispatch step added; verify skill got Astra FIX FIRST (10 P0, isolation) → redesign. v2 (Docker `--internal`, premise proven on host by `.handoff/work-2026-12-23/premise-internal-net.ps1`) got FIX FIRST again (9 P0, many assume a malicious repo). **Line decided 2026-12-23: threat model = accidental only** (team code trusted; block accidental real-DB/.env/host-service/internet access; do NOT design for a repo that deliberately escapes, e.g. hard links or hostile lifecycle scripts). v3 = `--network none` single runner for quick mode; live mode = slice B on an internal network. **2026-12-24 slice A INSTALLED** at `~/.claude/skills/th-backend-verify` (repo copy line-harness, uncommitted): tsc+eslint run on the HOST (Line: Docker VM capped at 3,584 MB in .wslconfig, tsc needs >2.9 GB heap; uses CI heap 6144), vitest in the offline runner; exit 0/1/3/4; real ORACLE on igfix passed (~3.5 min warm). Slice B (live mode: scratch DB, migrate, app, endpoints) = backlog. Related: [[harness-ontology-plan]], [[progress-board-mod]].
