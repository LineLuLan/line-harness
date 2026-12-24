---
name: feedback-harness-english-only
description: "2026-12-24 Line - everything published to the line-harness repo must be English; write memory, docs, skills in English at the source"
metadata:
  node_type: memory
  type: feedback
  originSessionId: 0954970a-83a1-4ae7-be15-bdbadc7e1015
  modified: 2026-12-24T04:56:42.230Z
---

Everything that goes to the public line-harness repo must be in English. Translate at the source (live memory files, ~/.claude/docs, skills, mods), not only the repo copy, because sync.ps1 copies live files over the repo. New memory notes and docs are written in English from now on. Chat replies to Line stay in short, simple Vietnamese ([[line-simple-language]]).

**Why:** Line shares the repo with the team for review (2026-12-24); Vietnamese text blocks them. Line chose "translate at the source + block in sync".

**How to apply:** Keep Vietnamese only where it is functional: hook trigger phrases (`Bào Codex`, `tắt bào codex`, `qua đêm`, `tôi ngủ`, skill trigger phrases such as `tôi muốn học`), test fixtures that exercise them, and quoted user prompts that a regex must match. sync.ps1 checks for Vietnamese outside its allowlist (see [[line-harness-repo]]).
