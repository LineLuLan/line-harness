---
name: twohearts-ci-snapshot-refs-allowed
description: "Line's standing written approval (2026-12-03) for local CI snapshot refs refs/ci/snap-* and local branches ci/snap-* in TwoHearts worktrees; never push, never a working branch"
metadata:
  node_type: memory
  type: feedback
  originSessionId: 66f303d5-2e3a-44c1-9887-b69a20c318f1
  modified: 2026-12-03T15:37:11.992Z
---

Line approved on 2026-12-03, in writing ("Grant standing permission"), that the supervisor may create local CI snapshots in TwoHearts worktrees: `ci-snapshot.ps1` (commit-tree object under `refs/ci/snap-<tag>`) and `git branch -f ci/snap-<tag>` (needed by `ci-db-linux.ps1` and the Node 22 Docker runner).

**Why:** DB CI and Node 22 checks read from git, not the working tree; a pre-read flagged that these git writes had no written authorization.

**How to apply:** allowed only for `refs/ci/snap-*` and local `ci/snap-*` branches. Never push them, never commit to or move a working branch, never use this as cover for a real commit. Real commits and pushes still need Line's exact order ([[line-git-authority]]). Workers stay read-only to git.
