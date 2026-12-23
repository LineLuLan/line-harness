---
name: th-backend-verify
description: Run layer 3 checks for a trusted backend packet on Line's Windows host. Run TypeScript and ESLint on the host and Vitest in an offline Docker runner.
---

# Verify a backend packet

Use slice A for layer 3 when the backend packet needs unit tests and static checks.
Slice B for live services is not available.

Use Windows PowerShell 5.1, Git for Windows with GNU tar, and Docker Desktop
with the local `desktop-linux` engine. The local image must be
`node:22.23.4-bookworm-slim`. The script does not pull it.
Install the worktree dependencies with `pnpm install` for the host checks.
Keep the worktree stable during verification. Set `%TEMP%` to a directory
outside the worktree. The script checks the resolved path before it writes
temporary files.

Run this command from the skill directory.

```powershell
.\verify-backend.ps1 -Worktree 'D:\work\backend'
```

| Parameter | Use |
| --- | --- |
| `-Worktree <path>` | Give the root of the backend worktree. This parameter is required. |
| `-Base <ref>` | Set the Git base. The default is `origin/staging`. |
| `-InjectSentinel` | Add a harmless `.env.thv-sentinel` to the copy. Expect exit 3 before any check. |
| `-InjectTypeError` | Use a temporary TypeScript project and source file outside the worktree. Expect `STEP tsc: FAIL` and exit 1. |

## Where checks run

After preflight, the host runs only `tsc` and `eslint`. These static checks
need more memory than the Docker VM can provide. They do not run the app or
use a database. Use trusted lint settings and plugins. If the worktree has no
`node_modules`, both checks skip. The sentinel self-test skips both checks.

App code (Vitest, later live mode) runs only in the `--network none` runner
after the canaries pass. A Docker setup failure leaves the host results intact.

The host uses the first `--max-old-space-size` value in
`.github/workflows/ci.yml`. If the file or value is absent, it uses 6144 MB.
The script prints the source. Vitest uses the smaller of this limit and 75%
of Docker's `MemTotal` in MB, rounded down.

## Isolation

Use trusted code only. The runner guards against accidental access to Line's
databases, host services, environment files and the internet.

The script excludes `.env*` paths, `.git` and `node_modules`. It rejects links
and junctions in the copy list. Only the install container uses the bridge
network. It prepares the pinned pnpm version and installs the frozen lockfile.
The backend controls which dependency builds can run. The script refuses root
install and prepare hooks. It also refuses settings that allow all dependency
builds in `package.json`, `pnpm-workspace.yaml` or `.npmrc`.
To keep child package scripts out of the install, it refuses a top-level
`packages:` key in `pnpm-workspace.yaml` or a `workspaces` key in `package.json`.
A workspace file with settings only is allowed.

The runner uses `--network none`. It checks its mounts and ports, then tests
loopback, external connections, DNS, files and environment keys. Vitest runs in
that same container. The script removes the run containers and work volume.
It keeps the shared `thv-cache` volume for the next install.

### Out of scope

- Unusual YAML spellings of `dangerouslyAllowAllBuilds`. The settings check
  covers only plain `key: true` and `key=true` forms.
- Duplicate keys or keys that differ only in case in Vitest's own JSON report.
- Hard links.
- Renamed secret files.
- Hostile dependency build scripts.
- A `%TEMP%` on a SUBST drive that maps into the worktree (only real paths and reparse points are resolved).
- The workspace check refuses any `packages:` key in pnpm-workspace.yaml, nested ones included (fail closed).

## Report the result

Vitest runs related tests in the unit project. ESLint checks the same changed
`.ts` and `.tsx` files under `src/` and `tests/`. The selection includes commits
since the merge base, local changes and untracked files in the copy.
Both steps skip an empty selection. TypeScript still runs if the host has
dependencies. For large selections, each batch must pass. The script adds
`numTotalTests` from each Vitest JSON report. A batch with no report counts
as zero only when Vitest exits with code 0 and prints `No test files found`.
The step shows `0 related tests` when the total for all batches is zero.

When results differ, the first applicable exit code in this table takes
precedence (`3 > 4 > 1 > 0`).

| Exit | Meaning |
| --- | --- |
| 3 | `REFUSED:` gives the policy or canary failure. Vitest did not run. |
| 4 | A check could not be verified, an infrastructure command failed, or cleanup failed. |
| 1 | A check failed. Read the last 30 lines of combined standard output and error in emission order. |
| 0 | Each step passed or skipped. |

Report the run ID, each `STEP` line, the exit code and `cleanup: left`.
Use **Verified** only for checks that ran and passed. Retain the
`0 related tests` note and state that no unit tests ran. Use **Not verified**
for skipped or blocked checks. `NOT VERIFIED (OOM)` means Vitest ran out of
heap space. `STEP copy: NOT VERIFIED (container lost)` and
`STEP vitest: NOT VERIFIED (runner lost)` mean the corresponding container
stopped or its state could not be checked. `NOT VERIFIED (invalid report)`
means a batch had no usable test count and did not meet the zero-test rule.
Report failures with their output.
If cleanup leaves objects, give the supervisor the run ID and count.
