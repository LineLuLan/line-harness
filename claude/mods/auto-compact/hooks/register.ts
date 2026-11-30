// Intent: compact the main session by itself after a large task (Line 2026-11-22: "phai biet tu compact").
// The model ends its final answer with a line "[auto-compact]" after it has written the handoff; this mod then
// calls $.session.compact() once the turn has ended. Status: new. Next: watch precompact.log for trigger=plugin.
// Blockers: none. Confidence: types of build 2.1.330.
import type { Register } from 'claude-code'

const MARKER = /^\s*\[auto-compact\]\s*$/m
const INSTRUCTIONS =
  'Keep the current task and its next step, every in-flight runId, packet path and worktree path, ' +
  'decisions waiting for Line, commits not yet pushed, and the rules Line gave in this session. ' +
  'Include the newest .handoff file path.'
const FIRST_WAIT_MS = 1500
const RETRY_WAIT_MS = 3000
const MAX_TRIES = 5

export const register: Register = (on) => {
  on('turn.complete', async ($, e, next) => {
    const result = await next(e)
    // Main loop only, a finished answer only, and only when the model asked for it.
    if (e.agentId !== undefined || e.isAborted || e.reason !== 'answer' || !MARKER.test(e.answer)) return result

    const attempt = async (tryNumber: number): Promise<void> => {
      try {
        const outcome = await $.session.compact({ instructions: INSTRUCTIONS })
        if (outcome.skip) $.ui.toast(`auto-compact skipped: ${outcome.skip}`)
        else $.ui.toast('auto-compact: session compacted')
      } catch {
        // compact() rejects while a turn runs (Line typed again); try a few more times, then hand it back.
        if (tryNumber < MAX_TRIES) $.clock.after(RETRY_WAIT_MS, () => { void attempt(tryNumber + 1) })
        else $.ui.toast('auto-compact: the session stayed busy; it will compact at the 400k threshold')
      }
    }
    $.clock.after(FIRST_WAIT_MS, () => { void attempt(1) })
    return result
  })
}
