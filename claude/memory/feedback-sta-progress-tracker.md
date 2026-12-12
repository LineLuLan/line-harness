---
name: feedback-sta-progress-tracker
description: "Line wants the Store Team Access artifact to carry a progress section (stage, done, doing, waiting, not started) updated after every finished task"
metadata:
  node_type: memory
  type: feedback
  originSessionId: 36bd969a-832e-496a-bcd3-eed0a8421ff2
  modified: 2026-12-09T17:27:03.536Z
---

CURRENT artifact (2026-12-10, new account, Line shared it with org: republish needs shared_live "org"; edit local file then publish_files): <private artifact url>, slug afce8254-5e14-49ab-9e35-f39e5352de65; local source C:\Users\ADMIN\Documents\sta-artifact\index.html. The old one below is dead (broken account).

Line (2026-12-09) asked that the Store Team Access artifact (old: <private artifact url>, slug d2596db3-e775-4be9-88e2-13ba370f4ab8, shared org) show a progress section: current stage, done, in progress, waiting/pending, not started, plus an update log. Update it after every finished issue, task or review round, so anyone who opens it knows where the work stands.

**Why:** teammates open the page and must see the current position without asking Line.

**How to apply:** after each finished step, re-read the artifact and replace the block between `<!-- progress:start -->` and `<!-- progress:end -->` with edit_version (shared_live "org"). Bilingual spans (en/vi), no internal paths or model names, no secrets. 2026-12-09: edit_version returned 403 "not a writer" from the current Claude account (the artifact belongs to another account); ask Line which account or a copy before retrying. Related: [[no-artifact-delivery]].
