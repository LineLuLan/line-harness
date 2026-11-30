---
description: Line approves exactly one git push (sets the one-use flag that hooks/git-push-guard.ps1 consumes)
disable-model-invocation: true
allowed-tools: Bash(touch:*), Bash(ls:*)
---

<!-- Intent: Line types /push-ok instead of `! touch ~/.claude/state/allow-push-once` (typos made stray files
     allow-push-onc and allow-push-once.). The ! lines below run when Line sends the command, not by the model.
     disable-model-invocation keeps the model from setting the flag itself. Line 2026-11-30. -->

!`touch "$HOME/.claude/state/allow-push-once"`
Flag: !`ls "$HOME/.claude/state/allow-push-once"`

Line has approved exactly ONE `git push` (the flag above is used up by the first push).
Line's order for this push: $ARGUMENTS

If the order above is empty, the push is for the work already agreed in this conversation.
Before pushing, follow the repo's own rules (for line-harness: run `.\sync.ps1` first; it must exit 0).
Never create or touch the flag file yourself.
