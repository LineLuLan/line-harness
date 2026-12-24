---
name: feedback-line-hub-style
description: "Line Hub UI taste (updated 2026-11-15): v4 look (tight padding, no big tiles/boxes) BUT few meaningful items; Overview must fit one screen; no Do-this-now banner; quota as horizontal bars"
metadata:
  node_type: memory
  type: feedback
  originSessionId: ea625a11-9d35-4bcd-9eab-c3b3d804ee03
  modified: 2026-11-14T19:46:41.466Z
---

**Look (still valid from 2026-11-14):** v4 visual style - card padding <= 12px, gaps <= 10px, no big KPI tiles with WATCH badges, no big ALL CLEAR box. Line rejected v5 for heavy padding and tile style.

**Content (new, 2026-11-15 - supersedes "add detail, never remove cards"):** Line: "Keep it short and make it good". Show only what helps Line decide; drop numbers that are meaningless to a user. Too-detailed tabs (Gates/evaluation, Trace, others) are hard to read - simplify them.
- Overview must ALWAYS fit in one screen window (no scroll) at Line's monitor (~2200 px wide screenshot).
- Remove the "DO THIS NOW" banner from Overview (not needed).
- Remove "Which model for which work today?" from Overview.
- "How much quota is left?" shows each quota as a horizontal bar (not a table).
- Flow page (2026-11-15): one-screen static SVG diagram in Hub theme, no live numbers - Line liked this direction after rejecting a long terminal-style data page.

**Why:** Line looked at the dense pages and said they look odd, are too long, and much of it means nothing to a user.
**How to apply:** before adding a card ask "what decision does Line make from this?"; if none, leave it out. Check every page screenshot at Line's screen size for fit before reporting. Ask before removing a whole page. Related: [[line-harness-repo]], [[harness-ontology-plan]].
