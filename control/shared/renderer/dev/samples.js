// 开发用样例：每种组件的消息（只给 dev/components.html 用，不进构建产物）。
// 结构按 docs/ui-components.md：组件在 role=tool、tool_name=show_ui 的消息的 ui 字段上。

const T0 = Date.now() - 3600_000
let seq = 0
const msg = (role, extra) => ({
  id: 'm' + ++seq, session_id: 's1', seq, role, text: '', reasoning: '', tool_calls: [], tool_call_id: '', tool_name: '',
  ok: true, attachments: [], created_at: T0 + seq * 1000, ...extra,
})

/** 一组：一条助手消息（可带文字）调用 show_ui，加一条工具结果。answer 给了就是已作答，并附一条用户消息。 */
function group(name, text, component, opts = {}) {
  const callId = 'call_' + name + '_' + seq
  const uiId = 'ui_' + name + (opts.answer ? '_done' : '')
  const out = []
  if (opts.user) out.push(msg('user', { text: opts.user }))
  out.push(msg('assistant', { text: text || '', tool_calls: [{ id: callId, name: 'show_ui', arguments: JSON.stringify({ component }), summary: '' }] }))
  const ui = { id: uiId, component, interactive: opts.interactive ?? undefined, answer: opts.answer ?? null, answer_text: opts.answerText || '', answered_at: opts.answer ? Date.now() : 0 }
  if (component.key) ui.key = component.key
  out.push(msg('tool', { tool_call_id: callId, tool_name: 'show_ui', text: opts.answer ? '已显示' : '已显示，等待用户作答。', ui }))
  if (opts.answer) out.push(msg('user', { text: opts.answerText, ui_answer: { ui_id: uiId, value: opts.answer } }))
  return { name, msgs: out }
}

const choiceC = { type: 'choice', title: '什么时候开会？', question: '下面是三个人都空的时间段。', options: [
  { value: 'tue_am', label: '周二上午', description: '10:00–11:30' },
  { value: 'wed_pm', label: '周三下午', description: '14:00–16:00' },
  { value: 'thu_pm', label: '周四下午', description: '15:00–16:30' }], allow_other: true }
const multiC = { type: 'choice', title: '这次要带哪些材料？', multiple: true, min: 1, max: 3, options: [
  { value: 'slides', label: '方案幻灯片' }, { value: 'budget', label: '预算表' }, { value: 'contract', label: '合同草稿' }, { value: 'demo', label: '演示视频' }], allow_other: true, submit_label: '就这些' }
const formC = { type: 'form', title: '出差申请', submit_label: '提交', fields: [
  { name: 'city', label: '目的地', kind: 'text', required: true, placeholder: '城市' },
  { name: 'days', label: '天数', kind: 'number', min: 1, max: 30, default: 2, required: true },
  { name: 'date', label: '出发日期', kind: 'date', required: true },
  { name: 'time', label: '出发时间', kind: 'time' },
  { name: 'back', label: '返程', kind: 'datetime' },
  { name: 'class', label: '舱位', kind: 'select', options: [{ value: 'eco', label: '经济舱' }, { value: 'biz', label: '商务舱' }] },
  { name: 'with', label: '同行', kind: 'multiselect', options: [{ value: 'li', label: '李雷' }, { value: 'han', label: '韩梅梅' }, { value: 'wang', label: '王工' }] },
  { name: 'budget', label: '预算', kind: 'slider', min: 0, max: 10000, step: 500, default: 3000 },
  { name: 'hotel', label: '需要订酒店', kind: 'switch', default: true },
  { name: 'note', label: '备注', kind: 'textarea', placeholder: '可不填' }] }
const confirmC = { type: 'confirm', title: '清理下载文件夹', message: '将删除 **132** 个临时文件，共 4.2 GB。', confirm_label: '清理', cancel_label: '先不要', danger: true }
const confirmPlain = { type: 'confirm', title: '同步日历', message: '把这 3 个日程加到你的日历？', confirm_label: '加上', cancel_label: '不用' }
const cardC = { type: 'card', title: '蓝牙耳机 X2', subtitle: '¥399', icon: 'music', color: 'blue', attachment: 'att_photo1', body: '主动降噪、续航 30 小时，支持多设备切换。',
  fields: [{ label: '颜色', value: '黑' }, { label: '重量', value: '5.2 g' }, { label: '保修', value: '1 年' }],
  links: [{ label: '官网', url: 'https://example.com/x2' }, { label: '评测', url: 'https://example.com/review' }],
  buttons: [{ value: 'buy', label: '就选它', primary: true }, { value: 'more', label: '再看看' }] }
const cardsC = { type: 'cards', title: '三个方案', layout: 'grid', cards: [
  { title: '经济方案', subtitle: '¥2,180 / 年', icon: 'wallet', color: 'green', body: '基础配置，适合 5 人以内团队。', fields: [{ label: '存储', value: '1 TB' }, { label: '支持', value: '工作日' }], buttons: [{ value: 'pick', label: '选这个', primary: true }] },
  { title: '标准方案', subtitle: '¥5,800 / 年', icon: 'star', color: 'lemon', body: '多数团队的选择。', fields: [{ label: '存储', value: '5 TB' }, { label: '支持', value: '7×12' }], buttons: [{ value: 'pick', label: '选这个', primary: true }] },
  { title: '企业方案', subtitle: '¥16,000 / 年', icon: 'building', color: 'indigo', body: '专属部署与审计日志。', fields: [{ label: '存储', value: '不限' }, { label: '支持', value: '7×24' }], buttons: [{ value: 'pick', label: '选这个', primary: true }] }] }
const statsC = { type: 'stats', title: '本月经营', items: [
  { label: '营收', value: '¥12.4 万', delta: '+8%', trend: 'up', hint: '较上月' },
  { label: '订单', value: '1,284', delta: '-3%', trend: 'down', hint: '较上月' },
  { label: '客单价', value: '¥96.6', delta: '0%', trend: 'flat' },
  { label: '退款率', value: '1.2%', hint: '行业平均 2.5%' }] }
const kvC = { type: 'kv', title: '这台电脑', items: [{ key: 'CPU', value: 'Apple M4 Pro，14 核' }, { key: '内存', value: '48 GB' }, { key: '硬盘', value: '1 TB（剩 312 GB）' }, { key: '系统', value: 'macOS 27.2' }, { key: '主机名', value: 'studio-mac.local' }] }
const callouts = ['info', 'success', 'warning', 'error'].map((lv, i) => ({ type: 'callout', level: lv, title: ['说明', '已完成', '注意', '失败'][i], text: ['工作日 **9:00–18:00** 之外的请求会排队。', '3 个文件已上传，共 18.2 MB。', '磁盘剩余空间不足 10%，建议先清理。', '没有连上数据库：`connection refused`。'][i] }))
const progressC = { type: 'progress', key: 'dl', label: '下载模型', value: 42, max: 100, status: 'running', detail: '2.1 GB / 5 GB' }
const progressMulti = { type: 'progress', title: '上传文件', key: 'up', items: [
  { label: '报告.pdf', value: 100, status: 'done', detail: '4.2 MB' }, { label: '录屏.mov', value: 63, detail: '312 MB / 496 MB' },
  { label: '照片.zip', value: 8, status: 'error', detail: '网络中断' }, { label: '准备中', status: 'running' }] }
const stepsH = { type: 'steps', title: '发布进度', key: 'deploy', direction: 'horizontal', steps: [
  { title: '构建', status: 'done', description: '2 分 13 秒' }, { title: '测试', status: 'done' }, { title: '上传', status: 'active', description: '43%' }, { title: '灰度', status: 'pending' }, { title: '全量', status: 'pending' }] }
const stepsV = { type: 'steps', title: '迁移数据库', direction: 'vertical', steps: [
  { title: '备份', status: 'done', description: '已备份到 `/backup/2026-12-06.sql`' }, { title: '停写', status: 'done' }, { title: '迁移表结构', status: 'error', description: '`orders` 表有 3 行违反新约束' }, { title: '回填数据', status: 'skipped' }, { title: '恢复写入', status: 'pending' }] }
const checklistShow = { type: 'checklist', title: '上线前检查', key: 'todo', items: [{ text: '备份数据库', done: true }, { text: '更新配置', done: true }, { text: '通知客服', done: false }, { text: '观察监控 30 分钟', done: false }] }
const checklistInt = { type: 'checklist', title: '哪些已经做完了？', interactive: true, items: [{ text: '备份数据库' }, { text: '更新配置' }, { text: '通知客服' }, { text: '观察监控 30 分钟' }], submit_label: '完成' }
const timelineC = { type: 'timeline', title: '事故时间线', items: [
  { time: '2026-12-06T09:00', title: '告警触发', description: '接口错误率超过 **5%**', status: 'error', icon: 'bell' },
  { time: '2026-12-06T09:12', title: '定位到数据库连接池耗尽', status: 'done' },
  { time: '2026-12-06T09:30', title: '扩容并重启', status: 'done', icon: 'rocket' },
  { time: '2026-12-06T10:00', title: '观察中', status: 'active' },
  { time: '2026-12-07', title: '复盘会', status: 'pending', icon: 'users' }] }

const cities = ['上海', '北京', '深圳', '杭州', '成都', '武汉', '西安', '南京']
const states = [{ label: '待处理', color: 'orange' }, { label: '处理中', color: 'blue' }, { label: '已完成', color: 'green' }, { label: '已退回', color: 'red' }]
const rows = Array.from({ length: 46 }, (_, i) => ({
  id: 'A-' + String(i + 1).padStart(3, '0'), city: cities[(i * 5) % 8], amount: Math.round(((i * 7919) % 9000) + 300 + (i % 3) * 0.5),
  rate: ((i * 37) % 100) / 1000 + 0.01, due: `2026-12-${String(((i * 3) % 28) + 1).padStart(2, '0')}`, state: states[i % 4],
  link: { label: '工单 ' + (i + 1), url: 'https://example.com/t/' + (i + 1) },
}))
const tableC = { type: 'table', title: '待办工单', columns: [
  { key: 'id', label: '编号' }, { key: 'city', label: '城市' }, { key: 'amount', label: '金额', kind: 'number', align: 'right' }, { key: 'rate', label: '占比', kind: 'percent' },
  { key: 'due', label: '截止', kind: 'date' }, { key: 'state', label: '状态', kind: 'tag' }, { key: 'link', label: '链接', kind: 'link' }],
  rows, sortable: true, filterable: true, page_size: 8, select: 'multiple', submit_label: '处理所选' }
const tableSingle = { ...tableC, title: '选一个工单', rows: rows.slice(0, 5), select: 'single', filterable: false, submit_label: '就它' }
const tableShow = { type: 'table', title: '各城市汇总', columns: [{ key: 'city', label: '城市' }, { key: 'n', label: '单数', kind: 'number' }, { key: 'sum', label: '金额', kind: 'number' }], rows: cities.map((c, i) => ({ city: c, n: 10 + i * 3, sum: 12000 + i * 4321 })) }

const months = ['1月', '2月', '3月', '4月', '5月', '6月', '7月', '8月', '9月', '10月', '11月', '12月']
const barC = { type: 'chart', kind: 'bar', title: '月度营收', x: months, series: [{ name: '2025', data: [12, 15, 9, 14, 18, 21, 19, 22, 17, 16, 20, 25], color: 'gray' }, { name: '2026', data: [14, 17, 11, 16, 22, 24, 23, 27, 21, 19, 24, 31], color: 'blue' }], unit: '万元' }
const stackC = { type: 'chart', kind: 'bar', title: '渠道构成（堆叠）', x: ['第一季度', '第二季度', '第三季度', '第四季度'], series: [{ name: '线上', data: [32, 41, 45, 52] }, { name: '门店', data: [28, 26, 30, 33] }, { name: '分销', data: [12, 15, 11, 18] }], unit: '万元', stacked: true }
const hbarC = { type: 'chart', kind: 'bar', title: '各城市单量（横向）', x: cities, series: [{ name: '单量', data: [320, 280, 260, 190, 150, 120, 98, 75], color: 'teal' }], horizontal: true, unit: '单' }
const lineC = { type: 'chart', kind: 'line', title: '日活跃用户', x: Array.from({ length: 30 }, (_, i) => `12/${i + 1}`), series: [{ name: '网页', data: Array.from({ length: 30 }, (_, i) => Math.round(1200 + 300 * Math.sin(i / 3) + i * 12)) }, { name: '手机', data: Array.from({ length: 30 }, (_, i) => Math.round(2100 + 400 * Math.cos(i / 4) + i * 20)) }] }
const areaC = { type: 'chart', kind: 'area', title: '带宽（堆叠面积）', x: ['00', '04', '08', '12', '16', '20', '24'], series: [{ name: '下行', data: [20, 12, 45, 80, 72, 95, 40], color: 'indigo' }, { name: '上行', data: [5, 3, 12, 22, 18, 30, 9], color: 'pink' }], stacked: true, unit: 'Mbps' }
const pieC = { type: 'chart', kind: 'pie', title: '支出构成', x: ['房租', '餐饮', '交通', '娱乐', '其他'], series: [{ data: [4500, 2100, 600, 800, 450] }], unit: '元' }
const donutC = { type: 'chart', kind: 'donut', title: '磁盘占用', x: ['应用', '文档', '照片', '系统', '可用'], series: [{ data: [120, 86, 210, 40, 312] }], unit: 'GB' }

const cal = (view, select, extra = {}) => ({ type: 'calendar', title: extra.title || '下周安排', view, date: '2026-12-07', select, slot_minutes: 30, day_start: '09:00', day_end: '19:00', submit_label: '就这个时间', events: [
  { title: '评审会', start: '2026-12-08T14:00', end: '2026-12-08T15:30', color: 'indigo', location: '3 号会议室', description: '带上**季度数据**' },
  { title: '客户电话', start: '2026-12-08T14:30', end: '2026-12-08T15:00', color: 'orange' },
  { title: '站会', start: '2026-12-07T09:30', end: '2026-12-07T09:45', color: 'teal' },
  { title: '站会', start: '2026-12-09T09:30', end: '2026-12-09T09:45', color: 'teal' },
  { title: '出差 · 上海', start: '2026-12-10', end: '2026-12-11', all_day: true, color: 'pink' },
  { title: '面试', start: '2026-12-09T16:00', end: '2026-12-09T17:00', color: 'blue', location: '线上' },
  { title: '周会', start: '2026-12-11T10:00', end: '2026-12-11T11:00', color: 'green' },
  { title: '季度复盘', start: '2026-12-15T13:00', end: '2026-12-15T16:00', color: 'purple' },
  { title: '年会彩排', start: '2026-12-24T18:00', end: '2026-12-24T20:00', color: 'red' }], ...extra })

export const GROUPS = [
  group('intro', '下面用到全部组件。先选个开会时间：', choiceC, { user: '帮我约个会，顺便把各种组件都展示一下' }),
  group('choice', '', choiceC, { answer: { selected: ['wed_pm'], other: '' }, answerText: '选了：周三下午' }),
  group('multi', '', multiC),
  group('multi', '', multiC, { answer: { selected: ['slides', 'budget'], other: '样品' }, answerText: '选了：方案幻灯片、预算表、其他：样品' }),
  group('form', '填一下出差信息：', formC),
  group('form', '', formC, { answer: { values: { city: '上海', days: 3, date: '2026-12-10', class: 'eco', with: ['li'], budget: 4500, hotel: true } }, answerText: '提交了出差申请：目的地 上海；天数 3；出发日期 2026-12-10；舱位 经济舱；同行 李雷；预算 4500；需要订酒店 是' }),
  group('confirm', '', confirmC),
  group('confirm', '', confirmC, { answer: { confirmed: false }, answerText: '取消：先不要' }),
  group('confirm2', '', confirmPlain, { answer: { confirmed: true }, answerText: '确认：加上' }),
  group('card', '找到一款比较合适的：', cardC),
  group('card', '', cardC, { answer: { button: 'buy', card: 0 }, answerText: '点了：就选它（蓝牙耳机 X2）' }),
  group('cards', '', cardsC),
  group('cards', '', cardsC, { answer: { button: 'pick', card: 1 }, answerText: '点了：选这个（标准方案）' }),
  group('stats', '本月数据如下。', statsC),
  group('kv', '', kvC),
  ...callouts.map((c, i) => group('callout' + i, '', c)),
  group('progress', '开始下载：', progressC),
  group('progressm', '', progressMulti),
  group('stepsh', '', stepsH),
  group('stepsv', '', stepsV),
  group('checklist', '', checklistShow),
  group('checklisti', '', checklistInt),
  group('checklisti', '', checklistInt, { answer: { done: [0, 1] }, answerText: '勾选了：备份数据库、更新配置' }),
  group('timeline', '', timelineC),
  group('table', '这些工单还没处理：', tableC),
  group('table', '', tableSingle, { answer: { rows: [2] }, answerText: '选中了 1 行：A-003' }),
  group('table2', '', tableShow),
  group('bar', '', barC),
  group('stack', '', stackC),
  group('hbar', '', hbarC),
  group('line', '', lineC),
  group('area', '', areaC),
  group('pie', '', pieC),
  group('donut', '', donutC),
  group('calmonth', '这是十二月的安排，选一天：', cal('month', 'day', { title: '十二月' })),
  group('calmonth', '', cal('month', 'day', { title: '十二月' }), { answer: { date: '2026-12-09' }, answerText: '选了：12月9日（周三）' }),
  group('calweek', '选一个空闲的半小时：', cal('week', 'slot')),
  group('calweek', '', cal('week', 'slot'), { answer: { start: '2026-12-09T10:00', end: '2026-12-09T10:30' }, answerText: '选了：12月9日（周三）10:00–10:30' }),
  group('calevent', '', cal('week', 'event', { title: '选一个要改期的会' })),
  group('calagenda', '', cal('agenda', 'none', { title: '日程' })),
]
