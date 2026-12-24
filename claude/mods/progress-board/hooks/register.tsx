import { atom, read, update } from 'claude-code'
import type { EngineInterface, Register, SessionLoadResult, StateDollar, ToolCallInput } from 'claude-code'
import type { Activity, Checklist, Folds, Item, Run, Usage, Waiting } from '../types'
import { newest, parseRun, recentFolders, runRow } from './runs'

// LineLuLan-Portfolio/app/themes.css, html[data-mode="dark"].
const palette = {
  kafka: '#D08BE0', nebula: '#8FA8FF', mars: '#FF9A6B', rose: '#F28BB4',
  muted: '#B4AFC4', aurora: '#6FD3A8', line: '#3A3550',
} as const
const PANE = 'progress-board'
// Dock width and inline height the pane asks for; a size Line drags wins.
const OPEN = { id: PANE, title: 'Progress', columns: 52, rows: 16 } as const
const shape = { shape: 'pb-1' }
const plan = atom({ plugin: 'progress-board', key: 'plan' } as const, null, shape)
const task = atom({ plugin: 'progress-board', key: 'task' } as const, null, shape)
const emptyUsage: Usage = { tools: {}, skills: {} }
const usage = atom({ plugin: 'progress-board', key: 'usage' } as const, emptyUsage, shape)
const running = atom({ plugin: 'progress-board', key: 'running' } as const, [], shape)
const emptyActivity: Activity = { calls: 0, progressCalls: 0, nudged: false, recent: [], active: false }
const activity = atom({ plugin: 'progress-board', key: 'activity' } as const, emptyActivity, shape)
const waiting = atom({ plugin: 'progress-board', key: 'waiting' } as const, [], shape)
const waitSequence = atom({ plugin: 'progress-board', key: 'waitSequence' } as const, 0, shape)
const runs = atom({ plugin: 'progress-board', key: 'runs' } as const, [], shape)
const folded = atom({ plugin: 'progress-board', key: 'folded' } as const, {} as Folds, shape)
const isOpen = atom({ plugin: 'progress-board', key: 'isOpen' } as const, false, shape)

// Square boxes (Line, 2026-12-23): empty, current, ticked, crossed.
const icons = { pending: '☐', in_progress: '▣', done: '☑', blocked: '☒' }
const limit = 200
const maxItems = 30
const LABEL_DELAY_MS = 1500
const NUDGE = '[PROGRESS] This turn has made 3+ tool calls and the board has no task for it. ' +
  'Call mcp__progress-board__progress set_task now with the remaining steps (short English), then update each step as it starts and ends.'

function roadmapCheck(list: Checklist | null, completedTask?: string) {
  if (!list || count(list) === list.items.length) return ''
  const prefix = '\nROADMAP CHECK: '
  if (completedTask) return prefix + 'task "' + completedTask + '" is complete. ' +
    'Mark its roadmap step done and the next step in_progress (update list=plan).'
  const active = list.items.find(item => item.status === 'in_progress')
  const state = active ? 'step ' + active.id + ' "' + active.text + '" is in progress' : 'no step is in progress'
  return prefix + state + ', ' + fraction(list) + ' done. If earlier steps are finished, mark them done; ' +
    'mark the step this task belongs to in_progress (update list=plan).'
}

const short = { type: 'string', maxLength: limit }
const schema = {
  type: 'object', required: ['action'], additionalProperties: false,
  properties: {
    action: { type: 'string', enum: ['set_plan', 'set_task', 'update', 'wait_add', 'wait_done', 'clear'] },
    title: { type: 'string', minLength: 1 },
    items: { type: 'array', minItems: 1, maxItems, items: { ...short, minLength: 1 } },
    list: { type: 'string', enum: ['plan', 'task'] },
    id: { type: 'string' },
    status: { type: 'string', enum: Object.keys(icons) },
    note: short,
    text: { ...short, minLength: 1 },
  },
}

const instructions = {
  id: 'progress-board:checklists', scope: 'session',
  text: 'Keep the progress tool current without being asked. Call set_task at the start of any task with 3+ steps. ' +
    'Use update as each step starts and ends. Call set_plan when Line agrees to a multi-task plan. ' +
    'When a task starts or finishes a roadmap step, update the plan in the same turn. ' +
    'Call wait_add whenever you ask Line for approval or action, then wait_done when Line answers. ' +
    'Never invent steps you will not perform. Write titles, items, notes and wait texts in short English (Line, 2026-12-23), whatever language the chat uses.',
} as const

function count(list: Checklist) {
  return list.items.filter(item => item.status === 'done').length
}

function fraction(list: Checklist) {
  return count(list) + '/' + list.items.length
}

function paint(text: string, hex: string) {
  const rgb = [1, 3, 5].map(i => parseInt(hex.slice(i, i + 2), 16))
  return '\x1b[38;2;' + rgb.join(';') + 'm' + text + '\x1b[0m'
}

const dot = ' · '
const separator = paint(dot, palette.muted)

function statusLine(plan: Checklist | null, task: Checklist | null, waits: Waiting[]) {
  const parts: string[] = []
  if (task) {
    parts.push(paint('☑ task ' + fraction(task), palette.kafka))
    const active = task.items.find(item => item.status === 'in_progress')
    if (active) parts.push(paint(singleLine(active.text), palette.kafka))
  } else if (plan) parts.push(paint('☑ plan ' + fraction(plan), palette.kafka))
  if (waits.length) parts.push(paint('⏳ ' + waits.length + ' awaiting Line', palette.mars))
  return parts.join(separator) || undefined
}

// Line asked (2026-12-23) for the board line under the status line, not above it.
// With no row to spare it joins the last row instead of being cut.
function footer(base: string | null, ours: string, maxRows: number) {
  if (!base) return ours
  const rows = base.replace(/\n+$/, '').split('\n')
  if (rows.length < maxRows) return [...rows, ours].join('\n')
  rows[rows.length - 1] += separator + ours
  return rows.join('\n')
}

function singleLine(text: string) {
  return text.replace(/[\r\n\t\u2028\u2029]+/g, ' ')
}

function showAuto(a: Activity) {
  return a.calls >= 3 && a.progressCalls === 0
}

function activityLabel(e: ToolCallInput) {
  const { tool } = e
  const describe = (value: unknown, prefix = tool + ' ') =>
    typeof value === 'string' && value.trim() ? prefix + value : tool
  let label: string = tool
  if (tool === 'Bash' || tool === 'PowerShell') label = describe(e.description, '')
  else if (tool === 'Edit' || tool === 'Write' || tool === 'Read' || tool === 'NotebookEdit') {
    const args = e as Record<string, unknown>
    const path = tool === 'NotebookEdit' ? args.notebook_path : args.file_path
    if (typeof path === 'string') label = describe(path.split(/[\\/]/).at(-1))
  } else if (tool === 'Grep' || tool === 'Glob') label = describe(e.pattern)
  else if (tool === 'Agent') label = describe(e.description)
  else if (tool === 'Skill') label = describe(e.skill)
  else if (tool === 'WebSearch') label = describe(e.query, 'Search ')
  else {
    const match = /^mcp__(.+?)__(.+)$/.exec(tool)
    if (match) label = match[1]!.replace(/^claude_ai_/, '') + ' ' + match[2]
  }
  return [...singleLine(label)].slice(0, 80).join('')
}

function validText(value: unknown): value is string {
  return typeof value === 'string' && [...value].length <= limit
}

function validStatus(value: unknown): value is Item['status'] {
  return typeof value === 'string' && Object.hasOwn(icons, value)
}

type Part = { text: string; color?: string; dim?: boolean; bold?: boolean }
type Line = Part[]
type Card = { key: keyof Folds; label: string; count: string; color: string; isFolded: boolean; lines: Line[] }

const wide = /[\u1100-\u115f\u2e80-\ua4cf\uac00-\ud7a3\uf900-\ufaff\uff01-\uff60\u{1f300}-\u{1faff}\u{20000}-\u{3ffff}]/u
function cells(char: string) {
  return /\p{Mark}/u.test(char) ? 0 : wide.test(char) ? 2 : 1
}

function width(text: string) {
  let size = 0
  for (const char of text) size += cells(char)
  return size
}

// Choose word breaks before adding the hang. A word too long for even a
// fresh row fills the available cells, keeping the box with its first chunk.
function wrap(text: string, columns: number, hang = 0) {
  const lines: string[] = []
  let line = ''
  let used = 0
  function newline() {
    lines.push(line)
    line = ' '.repeat(hang)
    used = hang
  }
  for (const [index, word] of singleLine(text).split(' ').entries()) {
    if (index) {
      const size = width(word)
      const room = columns - used - 1
      if (size > room && (size <= columns - hang || room < 1)) newline()
      else {
        line += ' '
        used++
      }
    }
    for (const char of word) {
      const n = cells(char)
      if (used + n > columns) newline()
      line += char
      used += n
    }
  }
  lines.push(line)
  return lines
}

export function wrapIndent(text: string, columns: number) {
  return wrap(text, columns, 2)
}

function bar(list: Checklist, cells: number, withPercent = true): Line {
  const total = list.items.length
  const fill = total ? Math.round(cells * count(list) / total) : 0
  const parts: Line = [
    { text: '█'.repeat(fill), color: palette.aurora },
    { text: '░'.repeat(cells - fill), color: palette.line },
  ]
  if (withPercent) parts.push({ text: ' ' + (total ? Math.round(100 * count(list) / total) : 0) + '%', color: palette.muted })
  return parts
}

const tone: Record<Item['status'], Omit<Part, 'text'>> = {
  pending: {}, in_progress: { color: palette.kafka, bold: true },
  done: { color: palette.muted }, blocked: { color: palette.mars },
}

function itemLines(item: Item, inner: number): Line[] {
  const body = singleLine(icons[item.status] + ' ' + item.text)
  const source = body + (item.note ? ' — ' + singleLine(item.note) : '')
  let offset = 0
  return wrapIndent(source, inner).map((text, index) => {
    // Map the wrapped row back to the source, skipping the dropped space.
    const hang = index ? 2 : 0
    offset = source.indexOf(text.slice(hang), offset)
    const end = offset >= body.length ? 0 : body.length - offset + hang
    offset += text.length - hang
    const row: Line = []
    const tick = !index && item.status === 'done'
    if (tick) row.push({ text: icons.done, color: palette.aurora })
    if (end) row.push({ text: text.slice(tick ? icons.done.length : 0, end), ...tone[item.status] })
    if (end < text.length) row.push({ text: text.slice(end), color: palette.muted })
    return row
  })
}

type Density = 'full' | 'compact' | 'fold'

function checklistCard(key: 'plan' | 'task', list: Checklist, inner: number, isFolded: boolean, density: Density): Card {
  const lines: Line[] = wrap(list.title, inner).map(text => [{ text, bold: true }])
  if (density === 'full') lines.push([{ text: '' }])
  lines.push(bar(list, Math.max(4, Math.min(30, inner - 5))))
  if (density === 'full') lines.push([{ text: '' }])
  const done = count(list)
  const fold = density === 'fold' && done > 1
  if (fold) lines.push([{ text: icons.done, color: palette.aurora }, { text: ' ' + done + ' done', color: palette.muted }])
  for (const item of list.items) {
    if (fold && item.status === 'done') continue
    lines.push(...itemLines(item, inner))
  }
  return {
    key, label: key === 'plan' ? 'ROADMAP' : 'NOW', count: fraction(list),
    color: key === 'plan' ? palette.nebula : palette.kafka, isFolded, lines,
  }
}

// Keep a name and its count together unless that entry alone exceeds the row.
function usageLines(counts: Record<string, number>, inner: number, prefix = '') {
  const lines: Line[] = []
  let row: Line = []
  let used = 0
  const entries = Object.entries(counts).sort(([a, x], [b, y]) => y - x || (a < b ? -1 : 1))
  for (const [key, count] of entries) {
    const name = prefix + singleLine(key)
    prefix = ''
    const amount = ' ' + count
    if (used && used + dot.length + width(name) + amount.length > inner) {
      lines.push(row)
      row = []
      used = 0
    }
    if (used) {
      row.push({ text: dot })
      used += dot.length
    }
    for (const part of [{ text: name }, { text: amount, color: palette.muted }]) {
      let text = ''
      for (const char of part.text) {
        const n = cells(char)
        if (used + n > inner) {
          if (text) row.push({ ...part, text })
          lines.push(row)
          row = []
          used = 0
          text = ''
        }
        text += char
        used += n
      }
      row.push({ ...part, text })
    }
  }
  if (row.length) lines.push(row)
  return lines
}

function cards(plan: Checklist | null, task: Checklist | null, waits: Waiting[], runs: Run[],
               folds: Folds, counts: Usage, a: Activity, inner: number, density: Density) {
  const out: Card[] = []
  if (plan) out.push(checklistCard('plan', plan, inner, !!folds.plan, density))
  if (task) {
    out.push(checklistCard('task', task, inner, !!folds.task, density))
    const total = [...Object.values(counts.tools), ...Object.values(counts.skills)].reduce((sum, n) => sum + n, 0)
    if (total) {
      const lines = [...usageLines(counts.tools, inner), ...usageLines(counts.skills, inner, 'Skill: ')]
      out.push({
        key: 'tools', label: 'TOOLS', count: total + ' calls', color: palette.muted, isFolded: !!folds.tools,
        lines: density === 'fold' ? lines.slice(0, 1) : lines,
      })
    }
  }
  if (showAuto(a)) {
    const rows = ['No task set - recent activity', ...a.recent.map((label, i) =>
      (a.active && i === a.recent.length - 1 ? icons.in_progress : '›') + ' ' + label)]
    const lines = rows.flatMap(row => wrapIndent(row, inner).map(text => [{ text, dim: !a.active }]))
    out.push({
      key: 'auto', label: 'AUTO', count: a.active ? a.calls + ' calls' : 'last turn',
      color: palette.muted, isFolded: !!folds.auto, lines: density === 'fold' ? lines.slice(0, 1) : lines,
    })
  }
  if (waits.length) out.push({
    key: 'waits', label: 'NEEDS LINE', count: String(waits.length), color: palette.mars, isFolded: !!folds.waits,
    lines: waits.flatMap(item => wrapIndent('◆ ' + item.text, inner).map(text => [{ text }])),
  })
  if (runs.length) out.push({
    key: 'runs', label: 'WORKERS', count: runs.filter(run => !run.finished).length + ' running',
    color: palette.rose, isFolded: !!folds.runs,
    lines: runs.flatMap(run => wrapIndent(run.text, inner).map(text => [{ text, dim: run.finished }])),
  })
  return out
}

// Each card costs its two border rows and its header row.
function height(list: Card[]) {
  return list.reduce((sum, card) => sum + 3 + (card.isFolded ? 0 : card.lines.length), 0)
}

function layout(plan: Checklist | null, task: Checklist | null, waits: Waiting[], runs: Run[],
                folds: Folds, counts: Usage, a: Activity, columns: number, room: number) {
  const inner = Math.max(8, columns - 4) // round border plus one cell of padding each side
  const draw = (density: Density) => cards(plan, task, waits, runs, folds, counts, a, inner, density)
  const full = draw('full')
  if (height(full) <= room) return full
  const compact = draw('compact')
  return height(compact) <= room ? compact : draw('fold')
}

function record(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value)
}

function checklist(value: unknown): value is Checklist | null {
  return value === null || (record(value) && typeof value.title === 'string' && Array.isArray(value.items) &&
    value.items.every(item => record(item) && typeof item.id === 'string' && validText(item.text) &&
      validStatus(item.status) && (item.note === undefined || validText(item.note))))
}

async function snapshot($: StateDollar) {
  const [roadmap, current, waits, sequence, folds] = await Promise.all([
    read($, plan), read($, task), read($, waiting), read($, waitSequence), read($, folded),
  ])
  return { plan: roadmap, task: current, waiting: waits, waitSequence: sequence, folded: folds }
}

const boardPrefix = 'board:'
async function persist($: EngineInterface) {
  try {
    const [id, savedAt, board] = await Promise.all([$.session.id(), $.clock.now(), snapshot($)])
    await $.store.set(boardPrefix + id, { savedAt, ...board })
  } catch {
    // A busy or full store must not fail the action. The next change saves a full snapshot.
  }
}

type BoardReader = StateDollar & { store: { get(key: string): Promise<unknown> } }

async function restore($: BoardReader, id: string, emptyOnly: boolean) {
  const saved = await $.store.get(boardPrefix + id)
  if (!record(saved)) return
  const live = emptyOnly ? await snapshot($) : undefined
  const { plan: roadmap, task: current, waiting: waits, waitSequence: sequence, folded: folds } = saved
  if (!live?.plan && checklist(roadmap)) await update($, plan, () => roadmap)
  if (!live?.task && checklist(current)) await update($, task, () => current)
  if (!live?.waiting.length && Array.isArray(waits) &&
      waits.every(row => record(row) && typeof row.id === 'string' && validText(row.text)))
    await update($, waiting, () => waits)
  if (!live?.waitSequence && typeof sequence === 'number' && Number.isSafeInteger(sequence) && sequence >= 0)
    await update($, waitSequence, () => sequence)
  if ((!live || !Object.keys(live.folded).length) && record(folds) &&
      Object.values(folds).every(value => typeof value === 'boolean'))
    await update($, folded, () => folds)
}

export async function restoreLoaded($: BoardReader, result: SessionLoadResult) {
  if (result.id !== undefined) await restore($, result.id, false)
  return result
}

async function prune($: EngineInterface) {
  const cutoff = await $.clock.now() - 14 * 86_400_000
  const keys = (await $.store.keys()).filter(key => key.startsWith(boardPrefix))
  const boards = await Promise.all(keys.map(async key => {
    const entry = await $.store.get(key)
    return { key, savedAt: record(entry) && typeof entry.savedAt === 'number' ? entry.savedAt : undefined }
  }))
  // Unknown ages rank last for the count cap, but do not prove expiry.
  boards.sort((a, b) => (b.savedAt ?? -Infinity) - (a.savedAt ?? -Infinity))
  for (const [index, board] of boards.entries()) {
    if (index >= 50 || (board.savedAt !== undefined && board.savedAt < cutoff))
      await $.store.delete(board.key).catch(() => {})
  }
}

export const register: Register = on => {
  // Serialize mutations with their snapshots so an older write cannot land last.
  let tail = Promise.resolve()
  function enqueue<T>(apply: () => Promise<T>) {
    const pending = tail.then(apply)
    tail = pending.then(() => {}, () => {})
    return pending
  }

  on('session.start', async ($, e, next) => {
    await $.tool.register({
      name: 'progress', isDeferred: false, inputSchema: schema,
      // The tool text carries the standing instruction too: another plugin's prompt.compose
      // hook can settle the event before ours runs (seen live 2026-12-23, cc-plugin-sec-default).
      description: 'Line’s live progress pane. ' + instructions.text + ' ' +
        'set_plan/set_task take title and items (p1…/t1…). ' +
        'update takes list, id, status and optional note. wait_add takes text, wait_done takes its id. ' +
        'clear takes a list or clears both lists and waits.',
      whenToUse: 'At the start of any task with 3+ steps, at every step start and end, and whenever you ask Line for something.',
    })
    await $.command.register({ name: 'progress', description: 'Open the progress board' })
    void $.ui.open(OPEN).then(opened => update($, isOpen, () => opened.isPlaced), () => {})
    // v2 put the line in $.ui.status (drawn above the status line); clear what a reload left there.
    void Promise.resolve().then(() => $.ui.status(undefined)).catch(() => {})
    await enqueue(async () => {
      await restore($, await $.session.id(), true)
      await prune($)
    }).catch(() => {}) // An unavailable store must not prevent startup or the worker scan.

    // Keep scans serial and retry incomplete files each tick. Only a root
    // failure retains the previous snapshot. Mock-clock coverage includes
    // overlap and recovery. Live visibility still depends on the writer
    // including the session id in specFile. Check that first for missing runs.
    let scanning = false
    $.clock.every(5_000, async () => {
      if (scanning) return
      scanning = true
      try {
        const home = (await $.env.get('HOME')) || (await $.env.get('USERPROFILE')) || 'C:/Users/ADMIN'
        const root = home.replace(/\\/g, '/').replace(/\/$/, '') + '/.claude/state/runs'
        const session = await $.session.id()
        const now = await $.clock.now()
        const names = recentFolders(await $.fs.list(root), now)
        const candidates = []
        for (const name of names) {
          const raw = await $.fs.read(root + '/' + name + '/run.json').catch(() => undefined)
          if (!raw) continue
          const run = parseRun(raw, session)
          // Only use a directory name actually returned by the listing.
          if (run?.runId === name) candidates.push(run)
        }
        const rows = await Promise.all(newest(candidates).map(async run => {
          const dir = root + '/' + run.runId
          const exit = await $.fs.read(dir + '/exit.txt').catch(() => undefined)
          const activity = exit ? undefined : await $.fs.read(dir + '/activity.txt').catch(() => undefined)
          return runRow(run, exit, activity, now)
        }))
        const previous = await read($, runs)
        if (previous.length !== rows.length || rows.some((row, i) =>
          row.text !== previous[i]?.text || row.finished !== previous[i]?.finished))
          await update($, runs, () => rows)
      } catch {
        // Home, session or run directory temporarily unavailable.
      } finally {
        scanning = false
      }
    })
    return next(e)
  })

  on('session.load', async ($, e, next) => {
    const result = await next(e)
    return enqueue(() => restoreLoaded($, result)).catch(() => result)
  })

  on('command.run', { command: 'progress' }, async $ => {
    const opened = await $.ui.open(OPEN)
    await update($, isOpen, () => opened.isPlaced)
    return { text: 'Progress pane opened.' }
  })

  // isOpen only wakes the band's redraw; $.ui.panes() stays the truth.
  on('ui.close', async ($, e, next) => {
    const closed = await next(e)
    if (e.id === PANE) await update($, isOpen, () => false)
    return closed
  })

  on('prompt.compose', async (_, e, next) => {
    const { sections } = await next(e)
    return { sections: [...sections, instructions] }
  })

  // Only the main loop owns the session-only activity. Keep its last rows until the next turn.
  on('turn.start', async ($, e, next) => {
    if (e.agentId === undefined) await update($, activity, () => ({ ...emptyActivity, active: true }))
    return next(e)
  })

  on('turn.complete', async ($, e, next) => {
    if (e.agentId === undefined) await update($, activity, a => ({ ...a, active: false }))
    return next(e)
  })

  // Count attempts at entry. Overlapping calls update shared atoms independently,
  // and finishing a call only removes its own label, even after a task reset.
  // A plain counter stands in for a missing tool_use_id: the module has no Node or DOM crypto.
  // Intent (Line, 2026-12-23): delay running labels by 1500 ms to reduce band jitter.
  let localCall = 0
  on('tool.call', async ($, e, next) => {
    const main = e.agentId === undefined
    if (e.tool === 'mcp__progress-board__progress') {
      if (main) await update($, activity, a => ({ ...a, progressCalls: a.progressCalls + 1 }))
      return next(e)
    }
    if (main) {
      const recent = activityLabel(e)
      await update($, activity, a => ({ ...a, calls: a.calls + 1, recent: [...a.recent, recent].slice(-5) }))
    }
    const group = e.tool === 'Skill' ? 'skills' : 'tools'
    const server = /^mcp__(.+?)__/.exec(e.tool)?.[1]
    const key = e.tool === 'Skill' ? e.skill || '?' : server?.replace(/^claude_ai_/, '') ?? e.tool
    const id = e.tool_use_id ?? 'local-' + ++localCall
    const label = group === 'skills' ? 'Skill ' + key : key
    await update($, usage, counts => {
      const bucket = counts[group]
      const previous = Object.hasOwn(bucket, key) ? bucket[key] ?? 0 : 0
      return { ...counts, [group]: { ...bucket, [key]: previous + 1 } }
    })
    let added: Promise<unknown> | undefined
    const timer = $.clock.after(LABEL_DELAY_MS, () => {
      added = update($, running, calls => [...calls, { id, label }])
      return added
    })
    let result
    try {
      result = await next(e)
    } finally {
      timer.cancel()
      if (added) {
        await added
        await update($, running, calls => calls.filter(call => call.id !== id))
      }
    }
    if (!main || result.deny !== undefined) return result
    const current = await read($, activity)
    if (!showAuto(current) || current.nudged) return result
    let claimed = false
    await update($, activity, a => {
      // A version conflict retries this callback. Only the final attempt owns the reminder.
      claimed = showAuto(a) && !a.nudged
      return claimed ? { ...a, nudged: true } : a
    })
    return claimed ? { ...result, context: [...(result.context ?? []), NUDGE] } : result
  })

  on('tool.run', { tool: 'mcp__progress-board__progress' }, ($, e) => {
    const apply = async () => {
      const { action, list, id, status, title, items, text, note } = e
      if (list !== undefined && list !== 'plan' && list !== 'task') return { deny: 'Invalid list' }
      if (note !== undefined && !validText(note)) return { deny: 'Invalid note' }
      if (text !== undefined && !validText(text)) return { deny: 'Invalid text' }
      if (items !== undefined && (!Array.isArray(items) || !items.length || items.length > maxItems ||
          !items.every(item => validText(item) && item.trim()))) return { deny: 'Invalid items' }

      async function save(name: 'plan' | 'task', value: Checklist) {
        if (name === 'plan') await update($, plan, () => value)
        else await update($, task, () => value)
        return name + ' "' + value.title + '": ' + fraction(value) + ' done'
      }
      let result: string
      if (action === 'set_plan' || action === 'set_task') {
        if (typeof title !== 'string' || !title.trim() || !Array.isArray(items))
          return { deny: 'Provide title and items' }
        const name = action === 'set_plan' ? 'plan' : 'task'
        const value: Checklist = {
          title: title.trim(),
          items: items.map((item: string, index) => ({
            id: name.charAt(0) + (index + 1), text: item.trim(), status: 'pending',
          })),
        }
        if (name === 'task') await update($, usage, () => emptyUsage)
        result = await save(name, value)
        if (name === 'task') result += roadmapCheck(await read($, plan))
      } else if (action === 'update') {
        if (!list || !validStatus(status)) return { deny: 'Provide list and status' }
        const value = list === 'plan' ? await read($, plan) : await read($, task)
        if (!value) return { deny: 'No ' + list + ' checklist' }
        if (!value.items.some(item => item.id === id)) return { deny: 'Unknown item id' }
        const changed = {
          ...value, items: value.items.map(item => item.id === id
            ? { ...item, status, ...(note === undefined ? {} : { note: note.trim() }) } : item),
        }
        result = await save(list, changed)
        if (list === 'task' && status === 'done' && count(value) < value.items.length &&
            count(changed) === changed.items.length)
          result += roadmapCheck(await read($, plan), value.title)
      } else if (action === 'wait_add') {
        if (!text?.trim()) return { deny: 'Provide text' }
        const nextId = 'w' + await update($, waitSequence, n => n + 1)
        await update($, waiting, rows => [...rows, { id: nextId, text: text.trim() }])
        result = 'Waiting: ' + nextId
      } else if (action === 'wait_done') {
        const waits = await read($, waiting)
        if (!waits.some(item => item.id === id)) return { deny: 'Unknown waiting id' }
        await update($, waiting, rows => rows.filter(item => item.id !== id))
        result = 'Done: ' + id
      } else if (action === 'clear') {
        if (list !== 'task') await update($, plan, () => null)
        if (list !== 'plan') {
          await update($, task, () => null)
          await update($, usage, () => emptyUsage)
        }
        if (!list) await update($, waiting, () => [])
        result = 'Cleared ' + (list ?? 'checklists and waits')
      } else return { deny: 'Unknown progress action' }

      await persist($)
      return { result }
    }
    return enqueue(apply)
  })

  on('ui.render', { component: 'Pane', requestId: PANE }, async ($, e) => {
    const { Box, Text, Button } = $.ui.resolve(e)
    const room = Math.max(1, Math.min(e.props.scroll.bodyRows, (e.viewport?.rows ?? 24) - 4))
    const state = await Promise.all([
      read($, plan), read($, task), read($, waiting), read($, runs), read($, folded), read($, usage),
      read($, activity),
    ])
    const list = layout(...state, e.props.bodyColumns, room)
    if (!list.length) return (
      <Box flexDirection="column">
        <Text dimColor>No checklist yet.</Text>
        <Text dimColor>Tasks with 3+ steps show up here.</Text>
      </Box>
    )
    // A click on a card's header folds or opens that card.
    return (
      <Box flexDirection="column">
        {list.map(card => (
          <Box flexDirection="column" borderStyle="round" borderColor={card.color} paddingX={1}>
            <Button key={card.key} label={card.label} plain
              onPress={() => enqueue(async () => {
                await update($, folded, folds => ({ ...folds, [card.key]: !folds[card.key] }))
                await persist($)
              })}>
              <Text color={card.color} bold>{(card.isFolded ? '▸ ' : '▾ ') + card.label}</Text>
              <Text color={palette.muted}>{'  ' + card.count}</Text>
            </Button>
            {!card.isFolded && card.lines.map(line => (
              <Text wrap="truncate-end">
                {line.map(part => <Text color={part.color} dimColor={part.dim} bold={part.bold}>{part.text}</Text>)}
              </Text>
            ))}
          </Box>
        ))}
      </Box>
    )
  })

  // The board line goes last under the status line; reading the atoms redraws it on each change.
  on('ui.render', { component: 'StatusLine' }, async ($, e, next) => {
    const ours = statusLine(...await Promise.all([read($, plan), read($, task), read($, waiting)]))
    if (!ours || e.props.maxRows < 1) return next(e)
    return next({ ...e, props: { ...e.props, text: footer(e.props.text, ours, e.props.maxRows) } })
  })

  // One line above the prompt: always in sight, and one click opens or hides the pane.
  on('ui.render', { component: 'AbovePrompt' }, async ($, e, next) => {
    if (e.props.hasSurvey) return next(e)
    const [planList, taskList, waits, calls, a] = await Promise.all([
      read($, plan), read($, task), read($, waiting), read($, running), read($, activity), read($, isOpen),
    ])
    const list = taskList ?? planList
    const shown = (await $.ui.panes()).some(pane => pane.id === PANE && pane.isShown)
    const { Box, Text, Button } = $.ui.resolve(e)
    const active = list?.items.find(item => item.status === 'in_progress')
    const label = active && singleLine(active.text)
    const latest = calls.at(-1)
    return (
      <Box gap="sm">
        {list && <Text color={palette.kafka} bold>{icons.in_progress + ' ' + fraction(list)}</Text>}
        {list && <Text>{bar(list, 10, false).map(part => <Text color={part.color}>{part.text}</Text>)}</Text>}
        {label && <Box flexShrink={1}><Text wrap="truncate-end">{label}</Text></Box>}
        {!list && showAuto(a) && <Box flexShrink={1}><Text color={palette.muted} wrap="truncate-end">{'◌ ' + a.recent.at(-1)}</Text></Box>}
        {latest && <Text color={palette.muted}>{'⚙ ' + latest.label}</Text>}
        {waits.length > 0 && <Text color={palette.mars}>{'⏳ ' + waits.length + ' awaiting Line'}</Text>}
        <Button key="toggle" label={shown ? 'Hide board' : 'Show board'} onPress={async () => {
          if (shown) return $.ui.close({ id: PANE })
          const opened = await $.ui.open(OPEN)
          await update($, isOpen, () => opened.isPlaced)
        }} />
      </Box>
    )
  })
}
