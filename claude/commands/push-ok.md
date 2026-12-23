---
description: Line approves exactly one git push (hooks/push-ok-flag.ps1 sets the one-use flag)
disable-model-invocation: true
---

push ok: Line approved exactly ONE `git push`. Line's order for this push: $ARGUMENTS

<!-- Intent: the UserPromptSubmit hook hooks/push-ok-flag.ps1 sees "/push-ok" (or this expanded text, which
     starts with "push ok") and creates ~/.claude/state/allow-push-once. On the first push, git-push-guard.ps1
     consumes the flag. With a valid ID it keeps the claim as push-claims/<sha256hex>.claim for 15 minutes.
     The filename uses the lowercase hex SHA-256 of the exact tool_use_id encoded as UTF-8.
     push-claim-restore.ps1 returns it as the flag when auto mode refuses that exact call and no flag exists.
     A pre-run shell line here failed on Windows on 2026-11-30, so this file runs no shell.
     disable-model-invocation keeps the model from sending it. Line 2026-11-30. -->

If the order above is empty, the push is for the work already agreed in this conversation.
Before pushing, follow the repo's own rules (for line-harness: run `.\sync.ps1` first; it must exit 0).
Never create or touch the flag file yourself. If the hook did not print `[PUSH OK]`, tell Line the flag is not set.
