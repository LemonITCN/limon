# 交互组件（show_ui）

AI 的回复除了 Markdown，还可以插入交互组件：卡片、选择题、表单、进度条、步骤条、数据表、图表、日历等。组件由模型调用工具 `show_ui` 产出，服务器按本文校验，存进消息，由共用渲染器（control/shared/renderer）画出来，六个客户端与网页聊天一处实现、全端生效。

## 1. 流程

1. 模型调用 `show_ui({component: {...}})`。服务器校验：不合格就把错误原文作为工具结果退回，模型改了再调；合格就生成组件 ID（`ui_` 开头），存进这次工具调用的工具结果消息 `Message.ui`。
2. 工具结果给模型的文字：展示类组件是「已显示」；交互类组件是「已显示，等待用户作答。作答会作为用户的下一条消息到达；现在结束这一轮，不要替用户作答」。
3. 用户在组件上作答（点按钮、提交表单等）→ 渲染器发 `uiAnswer` 给宿主 → 宿主调 `POST /api/sessions/{sid}/ui/{ui_id}/answer`，请求体 `{value}`。
4. 服务器校验作答是否符合这个组件（选项存在、必填项都有、类型对），把 `Message.ui.answer` 与 `answered_at` 写回组件消息并推送更新（组件变成只读、显示所作答案），再以这个用户的身份发一条用户消息：`text` 是一句中文摘要（如「选了：周三下午」），`ui_answer` 带结构化结果；照常开始新的一轮。会话正在运行时照普通消息排队。
5. 每个组件只能作答一次。

**实时更新**：组件可以带 `key`（会话内唯一的短名）。之后再次调用 `show_ui` 且 `key` 相同，服务器不新建组件，而是替换原组件的内容并推送更新（适合进度条、步骤条、任务清单在长任务中逐步推进）；这次调用的工具结果消息不带 `ui`，渲染器不显示。已作答的组件不能再更新。

## 2. 数据结构

`Message.ui`（只出现在 `role = tool`、`tool_name = show_ui` 的消息上；`interactive` 由服务器按组件内容算出，总是给出）：

```json
{"id": "ui_xxx", "key": "deploy", "component": {...}, "interactive": true, "answer": null, "answer_text": "", "answered_at": 0}
```

`Message.ui_answer`（只出现在用户消息上）：`{"ui_id": "ui_xxx", "value": {...}}`。

共用规则：
- 所有文字字段都是纯文本，`description`、`text`、`body` 这类正文字段支持 Markdown（不支持原始 HTML）。
- `title` 可选，显示在组件顶部；所有组件都可以带 `title`。
- 颜色只用名字：`lemon` `green` `teal` `blue` `indigo` `purple` `pink` `red` `orange` `gray`（docs/platform.md 1.1）。
- 图标用 Lucide 名（渲染器内置一组常用图标，不认识的不显示）。
- 链接只接受 `http://`、`https://`，点开由宿主用系统浏览器打开。
- 图片只能是本会话的附件 ID（`attachment`），不能直接给外部图片地址（网页聊天的渲染器不能联网）。
- 时间：日期 `YYYY-MM-DD`，时刻 `HH:MM`，带时间的用 `YYYY-MM-DDTHH:MM`（按用户本地时间理解，不带时区）。
- 整个 `component` 序列化后不超过 64 KB。

## 3. 组件

`component.type` 取下面之一。标「交互」的会等待用户作答。

### 3.1 选择与表单

**choice 选择题（交互）**

```json
{"type": "choice", "title": "什么时候开会？", "question": "可选可不填", "multiple": false,
 "options": [{"value": "wed_pm", "label": "周三下午", "description": "14:00–16:00"}],
 "allow_other": true, "submit_label": "确定"}
```
- 2–12 个选项，`value` 不重复。单选时点选项即提交；多选时勾选后点提交（`min` / `max` 可选，限制选几个）。
- `allow_other`：多一个「其他」，可以填文字。
- 作答 `{"selected": ["wed_pm"], "other": ""}`；摘要「选了：周三下午」。单选题选「其他」时是 `{"selected": [], "other": "文字"}`（填写后点提交）。

**form 表单（交互）**

```json
{"type": "form", "title": "出差申请", "submit_label": "提交", "fields": [
  {"name": "city", "label": "目的地", "kind": "text", "required": true, "placeholder": "城市"},
  {"name": "days", "label": "天数", "kind": "number", "min": 1, "max": 30, "default": 2},
  {"name": "date", "label": "出发日期", "kind": "date"},
  {"name": "class", "label": "舱位", "kind": "select", "options": [{"value": "eco", "label": "经济舱"}]},
  {"name": "budget", "label": "预算", "kind": "slider", "min": 0, "max": 10000, "step": 500},
  {"name": "hotel", "label": "需要订酒店", "kind": "switch"},
  {"name": "note", "label": "备注", "kind": "textarea"}]}
```
- `kind`：`text` `textarea` `number` `select` `multiselect` `date` `time` `datetime` `slider` `switch`，1–20 个字段，`name` 不重复。
- 作答 `{"values": {"city": "上海", "days": 2, ...}}`；没填的选填项可以不出现，开关总是 `true` / `false`，多选总是数组（可以为空）。摘要「提交了「出差申请」：目的地 上海；天数 2；…」。

**confirm 确认（交互）**

```json
{"type": "confirm", "title": "清理下载文件夹", "message": "将删除 132 个临时文件。", "confirm_label": "清理", "cancel_label": "先不要", "danger": true}
```
- 作答 `{"confirmed": true}`；摘要「确认：清理」或「取消：先不要」。

### 3.2 卡片与展示

**card 信息卡片（有按钮时为交互）**

```json
{"type": "card", "title": "蓝牙耳机 X2", "subtitle": "¥399", "icon": "music", "color": "blue",
 "attachment": "附件 ID，可选", "body": "降噪、续航 30 小时",
 "fields": [{"label": "颜色", "value": "黑"}],
 "links": [{"label": "官网", "url": "https://..."}],
 "buttons": [{"value": "buy", "label": "就选它", "primary": true}]}
```
- 一次可以给多张卡片：`{"type": "cards", "layout": "grid" | "list", "cards": [ ...card... ]}`（最多 12 张；任一张有按钮就是交互，点任一按钮即作答）。
- 作答 `{"button": "buy", "card": 0}`；摘要「点了：就选它（蓝牙耳机 X2）」。

**stats 统计数字**：`{"type": "stats", "items": [{"label": "本月营收", "value": "¥12.4 万", "delta": "+8%", "trend": "up" | "down" | "flat", "hint": "较上月"}]}`，1–8 项。

**kv 键值清单**：`{"type": "kv", "items": [{"key": "CPU", "value": "8 核"}]}`，1–50 项。

**callout 提示框**：`{"type": "callout", "level": "info" | "success" | "warning" | "error", "text": "Markdown"}`。

### 3.3 进度与流程（都可以带 `key` 实时更新）

**progress 进度条**：`{"type": "progress", "key": "dl", "label": "下载模型", "value": 42, "max": 100, "status": "running" | "done" | "error", "detail": "2.1 GB / 5 GB"}`。可以给多条：`{"type": "progress", "items": [{"label", "value", "max", "status", "detail"}]}`。

**steps 步骤条**：`{"type": "steps", "key": "deploy", "direction": "horizontal" | "vertical", "steps": [{"title": "构建", "description": "可选", "status": "done" | "active" | "pending" | "error" | "skipped"}]}`，2–12 步。

**checklist 任务清单（`interactive: true` 时为交互）**：`{"type": "checklist", "key": "todo", "interactive": false, "items": [{"text": "备份数据库", "done": true}], "submit_label": "完成"}`，1–50 项。交互时用户勾选后提交；作答 `{"done": [0, 2]}`（勾上的序号）；摘要「勾选了：备份数据库、…」。

**timeline 时间线**：`{"type": "timeline", "items": [{"time": "2026-12-06T09:00", "title": "上线", "description": "Markdown", "status": "done" | "active" | "pending" | "error", "icon": "rocket"}]}`，1–50 项。

### 3.4 数据与日程

**table 数据表（`select` 时为交互）**

```json
{"type": "table", "title": "待办工单",
 "columns": [{"key": "id", "label": "编号"}, {"key": "amount", "label": "金额", "kind": "number", "align": "right"}, {"key": "due", "label": "截止", "kind": "date"}],
 "rows": [{"id": "A-1", "amount": 1200, "due": "2026-12-10"}],
 "sortable": true, "filterable": true, "page_size": 20, "select": "none" | "single" | "multiple", "submit_label": "处理所选"}
```
- 1–20 列，最多 500 行；`sortable` 默认可排序，`filterable` 默认在行数超过一页时显示搜索框，`page_size` 默认 20（5–100）；`percent` 列的值用 0–1 的比例（0.125 显示为 12.5%）；`kind`：`text` `number` `date` `datetime` `percent` `link`（值是 `{"label", "url"}`）`tag`（值是文字或 `{"label", "color"}`）。
- 渲染器负责点表头排序、搜索框过滤、分页。
- 作答 `{"rows": [0, 3]}`（原始行序号）；摘要「选中了 2 行：A-1、B-4」（用第一列）。

**chart 图表**

```json
{"type": "chart", "kind": "bar" | "line" | "area" | "pie" | "donut", "title": "月度营收",
 "x": ["1月", "2月", "3月"], "series": [{"name": "2026", "data": [12, 15, 9], "color": "blue"}],
 "unit": "万元", "stacked": false, "horizontal": false}
```
- `pie` / `donut` 只用第一组 `series`，`x` 是各扇区的名字。最多 12 组、每组 500 个点。
- 渲染器用 SVG 自己画：坐标轴、图例、悬停或点按显示数值，深浅色都清楚。

**calendar 日历与日程（`select` 时为交互）**

```json
{"type": "calendar", "title": "下周安排", "view": "month" | "week" | "agenda", "date": "2026-12-07",
 "events": [{"title": "评审会", "start": "2026-12-08T14:00", "end": "2026-12-08T15:30", "all_day": false, "color": "indigo", "location": "3 号会议室", "description": "Markdown"}],
 "select": "none" | "day" | "slot" | "event", "slot_minutes": 30, "day_start": "08:00", "day_end": "20:00", "submit_label": "就这个时间"}
```
- `month` 月视图、`week` 周视图（按时间轴排，周一开头）、`agenda` 按天分组的日程列表；手机上 `week` 自动改成 `agenda`，但 `select = slot` 时改成可以逐天翻的单日时间轴。选择后点提交按钮才算作答。可以切换上一 / 下一周期浏览，最多 500 个事件。
- `select`：`day` 选一天，`slot` 在周视图里选一个空闲时段（长度 `slot_minutes`），`event` 选一个事件。
- 作答 `{"date": "2026-12-09"}`、`{"start": "2026-12-09T10:00", "end": "2026-12-09T10:30"}` 或 `{"event": 0}`；摘要「选了：12月9日（周三）10:00–10:30」。

## 4. 渲染器

- `role = tool` 且 `tool_name = show_ui`：带 `ui` 的画成组件（不画成工具步骤卡片）；不带 `ui` 的（更新、校验失败）不显示。助手消息里 `show_ui` 的工具调用也不进步骤卡片。
- 组件与正文一样宽，跟随深浅色与平台字号；手机布局（`compact`）下表格横向滚动、日历周视图改日程列表、卡片网格改单列。
- 交互组件未作答时可操作；作答后变只读，显示「已作答：……」并高亮所选；会话正在运行时按钮可点（作答会排队）。
- 作答：`post({type: "uiAnswer", id: <ui_id>, value: {...}})`。宿主调用作答接口；失败时宿主调用 `window.limon.uiAnswerFailed(id, 原因)`，渲染器恢复可操作并提示原因。
- 有 `ui_answer` 的用户消息：气泡里显示摘要文字（可以加一个小的「来自组件」标记）。
- 链接点击：照现有 `openLink`；附件图片：照现有 `needImage`。

## 5. 给模型的说明（系统提示里的要点）

- 需要用户从几个明确选项里选、填几项信息、确认一个操作时，用交互组件，而不是让用户打字回答；调用后结束这一轮等用户作答。
- 列数据多于 5 行、对比多个对象的多项属性时用 `table`；有趋势或占比时用 `chart`；讲时间安排用 `calendar` 或 `timeline`；长任务用 `steps` / `progress` 并带 `key` 随进度更新。
- 简单的回答直接用文字，不要为了用组件而用组件；一条回复里组件一般不超过 3 个。
- 不要编造数据填进组件。
