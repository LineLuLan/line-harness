import type { Run } from '../types'

const MINUTE = 60_000
const WINDOW = 12 * 60 * MINUTE

type Metadata = { runId: string; model: string; started: number }

// The writer names directories in local time. A status file can change mtime
// hours later, so only the name decides whether to read run.json.
export function recentFolders(entries: readonly { kind: string; name: string }[], now: number): string[] {
  const folders: string[] = []
  for (const { kind, name } of entries) {
    if (kind !== 'dir' || name.length !== 20) continue
    const parts = /^(\d{4})(\d\d)(\d\d)-(\d\d)(\d\d)(\d\d)-[a-zA-Z0-9]{4}/.exec(name)
    if (!parts) continue
    const [, year, month, day, hour, minute, second] = parts
    // A local ISO timestamp rejects invalid minutes/seconds. Date also rolls
    // short months and DST gaps forward, so check the resulting day and hour.
    const start = new Date(year + '-' + month + '-' + day + 'T' + hour + ':' + minute + ':' + second)
    const age = now - start.getTime()
    if (age >= 0 && age <= WINDOW && start.getDate() === Number(day) && start.getHours() === Number(hour))
      folders.push(name)
  }
  return folders.sort().reverse()
}

export function parseRun(raw: string, session: string): Metadata | undefined {
  try {
    const { runId, model, startedUtc, specFile, claudeSession } = JSON.parse(raw.replace(/^\uFEFF/, ''))
    // codex-do records claudeSession since 2026-12-23; older runs only match by the spec path.
    const isMine = claudeSession === session || (typeof specFile === 'string' && specFile.includes(session))
    if (!session || !isMine ||
        typeof runId !== 'string' || !runId || typeof model !== 'string' || !model ||
        typeof startedUtc !== 'string') return
    const started = Date.parse(startedUtc)
    if (Number.isFinite(started)) return { runId, model, started }
  } catch {
    // A run can still be writing its metadata. Read it again next tick.
  }
}

export function newest(candidates: (Metadata | undefined)[]): Metadata[] {
  return candidates.filter((run): run is Metadata => run !== undefined)
    .sort((a, b) => b.started - a.started).slice(0, 6)
}

export function runRow(run: Metadata, exit: string | undefined, activity: string | undefined, now: number): Run {
  const code = Number(exit?.trim())
  if (exit?.trim() && Number.isInteger(code)) {
    return { text: [code === 0 ? '✓' : '✗', run.runId, 'exit', code].join(' '), finished: true }
  }
  const minutes = (ms: number) => Math.max(0, Math.floor(ms / MINUTE)) + 'm'
  const elapsed = minutes(now - run.started)
  const idle = now - Date.parse(activity?.trim() ?? '')
  const warning = idle > 5 * MINUTE ? ' (silent ' + minutes(idle) + ')' : ''
  return { text: ['▶', run.runId, run.model, elapsed].join(' ') + warning, finished: false }
}
