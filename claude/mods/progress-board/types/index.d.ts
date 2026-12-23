export type Item = {
  id: string
  text: string
  status: 'pending' | 'in_progress' | 'done' | 'blocked'
  note?: string
}

export type Checklist = { title: string; items: Item[] }
export type Waiting = { id: string; text: string }
export type Run = { text: string; finished: boolean }
export type Usage = { tools: Record<string, number>; skills: Record<string, number> }
export type Running = { id: string; label: string }
export type Activity = { calls: number; progressCalls: number; nudged: boolean; recent: string[]; active: boolean }
// Sections Line folded by clicking their header; absent = open.
export type Folds = { plan?: boolean; task?: boolean; tools?: boolean; auto?: boolean; waits?: boolean; runs?: boolean }

declare module 'claude-code' {
  interface PluginState {
    'progress-board': {
      plan: Shaped<Checklist | null>
      task: Shaped<Checklist | null>
      usage: Shaped<Usage>
      running: Shaped<Running[]>
      activity: Shaped<Activity>
      waiting: Shaped<Waiting[]>
      waitSequence: Shaped<number>
      runs: Shaped<Run[]>
      folded: Shaped<Folds>
      isOpen: Shaped<boolean>
    }
  }
}
