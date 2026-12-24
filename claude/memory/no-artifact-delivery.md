---
name: no-artifact-delivery
description: Line rule — Claude Artifact only when Line names it in the current request (opened conditionally 2026-12-03); default deliverable = local file opened in browser
metadata:
  node_type: memory
  type: feedback
  originSessionId: eed7f892-2910-4b32-9b77-71872cf5291b
  modified: 2026-12-03T02:40:44.599Z
---

2026-08-27 Line: "Never open it as a Claude Artifact" (after the first `learn` skill test published an Artifact).
2026-12-03 Line relaxed it to "Allow Artifacts under certain conditions": an Artifact is allowed when Line asks for one (names "artifact" / a claude.ai link) in the current conversation. Artifacts must then follow the fixed output format (see [[output-format-standard]]).

**Why:** Line wants local files by default and kept re-editing ad-hoc formats; a fixed format per channel (markdown file, gist, artifact) cuts the rework.

**How to apply:** Default: write the local file (.md or .html), open it with `Start-Process <path>`, report the path. Publish an Artifact only when Line asked for it in this conversation; never on my own initiative, even when a tool description suggests it. The [[learn-skill]] SKILL.md still delivers local files.
