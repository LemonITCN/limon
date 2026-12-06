// 交互组件的数据结构（docs/ui-components.md 2、3）。字段都按可能缺省处理。

export interface UiBlock {
  id: string
  key?: string
  component: Component
  interactive?: boolean
  answer?: any
  answer_text?: string
  answered_at?: number
}

export interface UiAnswerRef { ui_id: string; value: any }

export type ColorName = 'lemon' | 'green' | 'teal' | 'blue' | 'indigo' | 'purple' | 'pink' | 'red' | 'orange' | 'gray' | string

export interface Option { value: string; label: string; description?: string }

export interface ChoiceC { type: 'choice'; title?: string; question?: string; multiple?: boolean; options: Option[]; allow_other?: boolean; submit_label?: string; min?: number; max?: number }

export type FieldKind = 'text' | 'textarea' | 'number' | 'select' | 'multiselect' | 'date' | 'time' | 'datetime' | 'slider' | 'switch'
export interface Field {
  name: string; label?: string; kind?: FieldKind; required?: boolean; placeholder?: string
  min?: number; max?: number; step?: number; default?: any; options?: Option[]; description?: string
}
export interface FormC { type: 'form'; title?: string; description?: string; submit_label?: string; fields: Field[] }

export interface ConfirmC { type: 'confirm'; title?: string; message?: string; confirm_label?: string; cancel_label?: string; danger?: boolean }

export interface CardButton { value: string; label: string; primary?: boolean }
export interface CardC {
  type?: 'card'; title?: string; subtitle?: string; icon?: string; color?: ColorName; attachment?: string; body?: string
  fields?: { label: string; value: string }[]; links?: { label: string; url: string }[]; buttons?: CardButton[]
}
export interface CardsC { type: 'cards'; title?: string; layout?: 'grid' | 'list'; cards: CardC[] }

export interface StatsC { type: 'stats'; title?: string; items: { label: string; value: string; delta?: string; trend?: 'up' | 'down' | 'flat'; hint?: string }[] }
export interface KvC { type: 'kv'; title?: string; items: { key: string; value: string }[] }
export interface CalloutC { type: 'callout'; title?: string; level?: 'info' | 'success' | 'warning' | 'error'; text?: string }

export interface ProgressItem { label?: string; value?: number; max?: number; status?: 'running' | 'done' | 'error'; detail?: string }
export interface ProgressC extends ProgressItem { type: 'progress'; title?: string; key?: string; items?: ProgressItem[] }

export type StepStatus = 'done' | 'active' | 'pending' | 'error' | 'skipped'
export interface StepsC { type: 'steps'; title?: string; key?: string; direction?: 'horizontal' | 'vertical'; steps: { title: string; description?: string; status?: StepStatus }[] }

export interface ChecklistC { type: 'checklist'; title?: string; key?: string; interactive?: boolean; items: { text: string; done?: boolean }[]; submit_label?: string }

export interface TimelineC { type: 'timeline'; title?: string; items: { time?: string; title: string; description?: string; status?: 'done' | 'active' | 'pending' | 'error'; icon?: string }[] }

export type ColKind = 'text' | 'number' | 'date' | 'datetime' | 'percent' | 'link' | 'tag'
export interface Column { key: string; label?: string; kind?: ColKind; align?: 'left' | 'center' | 'right' }
export interface TableC {
  type: 'table'; title?: string; columns: Column[]; rows: Record<string, any>[]
  sortable?: boolean; filterable?: boolean; page_size?: number; select?: 'none' | 'single' | 'multiple'; submit_label?: string
}

export interface Series { name?: string; data: (number | null)[]; color?: ColorName }
export interface ChartC {
  type: 'chart'; title?: string; kind?: 'bar' | 'line' | 'area' | 'pie' | 'donut'
  x?: string[]; series: Series[]; unit?: string; stacked?: boolean; horizontal?: boolean
}

export interface CalEvent { title: string; start: string; end?: string; all_day?: boolean; color?: ColorName; location?: string; description?: string }
export interface CalendarC {
  type: 'calendar'; title?: string; view?: 'month' | 'week' | 'agenda'; date?: string; events?: CalEvent[]
  select?: 'none' | 'day' | 'slot' | 'event'; slot_minutes?: number; day_start?: string; day_end?: string; submit_label?: string
}

export type Component = ChoiceC | FormC | ConfirmC | CardC | CardsC | StatsC | KvC | CalloutC | ProgressC | StepsC | ChecklistC | TimelineC | TableC | ChartC | CalendarC

/** 组件的本地查看状态：整个会话期间按组件 ID 保留，消息被替换时不丢。 */
export interface View {
  pending: boolean
  error: string
  /** 表单、选择题等的输入 */
  sel: string[]
  otherOn: boolean
  other: string
  values: Record<string, any>
  errors: Record<string, string>
  tried: boolean
  done: number[] | null
  // 表格
  sortKey: string
  sortDir: 0 | 1 | -1
  filter: string
  page: number
  rows: number[]
  // 图表
  hidden: number[]
  // 日历
  cursor: string
  calSel: any
  dayOpen: string
  // 横向滚动位置（按 data-sk 记）
  scroll: Record<string, number>
  // 进度条上次的百分比（用于原位过渡）
  lastPct: Record<string, number>
  /** 下次重画后要聚焦的输入（data-f） */
  focus: string
}

export interface Ctx {
  ui: UiBlock
  view: View
  compact: boolean
  /** 可以操作：交互组件、未作答、不在提交中 */
  live: boolean
  answered: boolean
  interactive: boolean
}
