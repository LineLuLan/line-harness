---
name: twohearts-plane-pm
description: "11/12 Line: TwoHearts PM tracks work on self-hosted Plane (<internal plane host>, workspace twohearts-pm). The plane MCP is connected. Line wants to track and edit the workspace in Claude. Allow comments and state changes automatically. Ask before other writes."
metadata:
  node_type: memory
  type: project
  originSessionId: ea625a11-9d35-4bcd-9eab-c3b3d804ee03
  modified: 2026-12-11T10:09:14.589Z
---

TwoHearts PM tracks all TwoHearts work on self-hosted Plane at `https://<internal plane host>` in the `twohearts-pm` workspace. Projects (2026-12-11): PM, CHATOS, TWOHEARTS, TINYFISH, BEDELIVERY.

**Why:** Line wants Claude to read and update Plane tasks during TwoHearts work. Line stores the token in `D:\01_Workspaces\TwoHearts\.env.local` (PLANE_ACCESS_TOKEN). Do not copy it elsewhere.

**How to apply:** Use the `plane` MCP (user scope, launcher `~/.claude/bin/plane-mcp.py`). Read freely. The `plane-write-guard.ps1` hook asks Line in a dialog before every write (create, edit, delete, comment, change state) except the types in `~/.claude/plane-auto-writes.json`. The Codex worker has no MCP, so the supervisor reads Plane and pastes the facts into the packet. `workitem count` without project_id returns 404. This Plane version does not support PQL. Filter on the client. The TWOHEARTS project (Twohearts website) returned 403 when listing work items or members (verified via MCP, 2026-12-11). Account `line` is a workspace Admin (role 20). Settings > Members confirms this in Line’s 2026-12-11 screenshot. The workspace menu incorrectly says "Member". The project is public (network 2), but `is_member: false`. This self-hosted version does NOT let admins read work items in projects they have not joined. Newer docs say they can, but cover a different version. RESOLVED 2026-12-11. Line clicked Join and MCP could read TWOHEARTS. If a new project returns 403, remind Line to join first. MCP has no action to join or add a member. Line must click Join once on the website. Cloudflare blocks direct API calls from Python scripts (error 1010). Do not spoof the User-Agent. Read through MCP.

Line (2026-12-11): "Track and adjust the workspace here without going to the website." Claude is the main place to view and edit Plane. `plane-auto-writes.json` = `workitem_comment.create` + `workitem.update.state_only` (run automatically without asking). Still ask before all other writes. See [[twohearts-pr-target-rule]].
