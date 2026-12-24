---
name: feedback-ram-no-worry
description: "Line 2026-11-14 - Low RAM is normal. Keep sessions and workers running. The harness must NEVER block, wait or stop work on its own because of RAM. Let Windows handle it if RAM runs out."
metadata:
  node_type: memory
  type: feedback
  originSessionId: ea625a11-9d35-4bcd-9eab-c3b3d804ee03
  modified: 2026-11-14T15:10:53.721Z
---

Line’s machine often has very little free physical RAM (0.5 GB), but workers still run to completion. Line: "Keep sessions running. When RAM is low, let the session stop on its own if it runs out. Don’t stop it in advance."

**Why:** Line sees that runs still work well (the pagefile gives ~15 GB of commit headroom). A gate that blocks or waits for RAM only wastes work.
**How to apply:** Do not block, wait, kill processes or impose a "run 1 process" limit because of RAM. Do not list low RAM as a risk when assigning work. Since 2026-11-14, `ram-preflight.ps1` (`Wait-FreeRam`) only prints commit headroom and a warning. It always returns $true. Hub rule b only shows a toast when commit > 90% (notification only, nothing stops). Keep terminating processes on timeout, cancellation or zombie detection for reasons unrelated to RAM. See [[ram-leak-investigation]].
