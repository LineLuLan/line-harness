---
name: feedback-ask-with-options
description: "Line wants approvals and choices asked through the AskUserQuestion dialog with options, not as a plain-text question"
metadata:
  node_type: memory
  type: feedback
  originSessionId: 0954970a-83a1-4ae7-be15-bdbadc7e1015
  modified: 2026-12-12T10:03:20.074Z
---

When Claude needs Line's yes/no or a choice (deletes, restarts, next step in SAFE mode), ask with the AskUserQuestion tool and give clickable options (recommended first), not only a question at the end of the reply.

**Why:** 2026-12-12, during the C: drive cleanup, Line said "Ask me in Claude and give me options to choose from" after a plain-text approval question.

**How to apply:** Still show the facts (what, size, irreversible or not) in the reply text, then open AskUserQuestion. Overnight mode still forbids AskUserQuestion (see [[overnight-zombie-fix]]).
