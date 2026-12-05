import { i18n } from '@kit.LocalizationKit';
import { app } from '../../model/AppModel';
import { prefs } from '../../model/Prefs';
import { McpServer, ModelInfo, ModelRef, RunTaskResp, Schedule, Task, TaskInput, TaskRun, WorkerInfo } from '../../model/Types';
import { enc, errorText } from '../../core/Api';
import { cronNext, formatDateTime, osIcon, PERMISSIONS, PermissionOption } from '../../core/Format';
import { theme, Type, Metrics } from '../../theme/Theme';
import { Lucide } from '../../theme/Lucide';
import { Icon } from '../../components/Icon';
import { Area, Btn, ButtonKind, Card, Field, Label, PageBody, SectionHeader, Segmented, ToggleRow, TopBar } from '../../components/Controls';
import { confirmDialog } from '../../components/Dialogs';
import { runStatusColor, runStatusIcon, runStatusText } from './TaskList';

const MODES: string[] = ['每天', '每周', '每小时', '间隔', 'Cron', '一次'];
const WEEKDAYS: string[] = ['一', '二', '三', '四', '五', '六', '日'];
/** WEEKDAYS 下标 → cron 的星期（0 = 周日） */
const WEEKDAY_CRON: number[] = [1, 2, 3, 4, 5, 6, 0];

function pad(n: number): string {
  return n < 10 ? '0' + n : String(n);
}

/** 定时任务编辑页 + 执行记录（docs/ui.md 3.7）。taskId 为空是新建。 */
@ComponentV2
export struct TaskEditPage {
  @Param taskId: string = '';
  @Local loaded: boolean = false;
  @Local name: string = '';
  @Local workers: string[] = [];
  @Local modelKey: string = '';
  @Local prompt: string = '';
  @Local permission: string = 'confirm';
  @Local disabledMcp: string[] = [];
  @Local mcpList: McpServer[] = [];
  @Local mode: number = 0;
  @Local hour: number = 9;
  @Local minute: number = 0;
  @Local weekdays: number[] = [0, 1, 2, 3, 4];
  @Local intervalText: string = '30';
  @Local cronText: string = '0 9 * * *';
  @Local onceAt: number = Date.now() + 3600000;
  @Local missed: string = 'catch_up';
  @Local reuseSession: boolean = false;
  @Local notifySuccess: boolean = false;
  @Local notifyFailure: boolean = true;
  @Local isEnabled: boolean = true;
  @Local runs: TaskRun[] = [];
  @Local busy: boolean = false;
  @Local error: string = '';

  aboutToAppear(): void {
    if (this.taskId.length > 0) {
      this.load();
    } else {
      this.modelKey = prefs.lastModel.length > 0 ? prefs.lastModel : (app.models.length > 0 ? modelKeyOf(app.models[0]) : '');
      this.loaded = true;
      this.loadMcp();
    }
  }

  private async load(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      const t = await api.get<Task>('/api/tasks/' + enc(this.taskId));
      this.name = t.name;
      this.workers = t.workers;
      this.modelKey = t.model.provider_id + '|' + t.model.model_id;
      this.prompt = t.prompt;
      this.permission = t.permission;
      this.disabledMcp = t.disabled_mcp;
      this.missed = t.missed;
      this.reuseSession = t.reuse_session;
      this.notifySuccess = t.notify.on_success;
      this.notifyFailure = t.notify.on_failure;
      this.isEnabled = t.enabled;
      this.applySchedule(t.schedule);
      this.loaded = true;
      this.loadMcp();
      this.runs = await api.get<TaskRun[]>('/api/tasks/' + enc(this.taskId) + '/runs?limit=50');
    } catch (e) {
      app.showError(e as Object);
    }
  }

  private async loadMcp(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      let list = await api.get<McpServer[]>('/api/mcp');
      for (const w of this.workers) {
        try {
          list = list.concat(await api.get<McpServer[]>('/api/workers/' + enc(w) + '/mcp'));
        } catch (e) {
          // 跳过
        }
      }
      this.mcpList = list;
    } catch (e) {
      // 忽略
    }
  }

  /** 已有计划 → 分段控件的模式。 */
  private applySchedule(s: Schedule): void {
    if (s.kind === 'interval') {
      this.mode = 3;
      this.intervalText = String(s.minutes ?? 30);
      return;
    }
    if (s.kind === 'once') {
      this.mode = 5;
      this.onceAt = s.at ?? Date.now();
      return;
    }
    const expr = (s.expr ?? '').trim();
    this.cronText = expr;
    const f = expr.split(/\s+/);
    const isNum = (x: string): boolean => /^\d+$/.test(x);
    if (f.length === 5 && f[2] === '*' && f[3] === '*') {
      if (isNum(f[0]) && f[1] === '*' && f[4] === '*') {
        this.mode = 2;
        this.minute = Number(f[0]);
        return;
      }
      if (isNum(f[0]) && isNum(f[1])) {
        this.minute = Number(f[0]);
        this.hour = Number(f[1]);
        if (f[4] === '*') {
          this.mode = 0;
          return;
        }
        if (/^[0-7](,[0-7])*$/.test(f[4])) {
          this.mode = 1;
          const days = f[4].split(',').map((x: string) => Number(x) % 7);
          this.weekdays = [0, 1, 2, 3, 4, 5, 6].filter((i: number) => days.includes(WEEKDAY_CRON[i]));
          return;
        }
      }
    }
    this.mode = 4;
  }

  private schedule(): Schedule {
    let tz = '';
    try {
      tz = i18n.getTimeZone().getID();
    } catch (e) {
      tz = '';
    }
    switch (this.mode) {
      case 0: {
        const s: Schedule = { kind: 'cron', expr: this.minute + ' ' + this.hour + ' * * *', tz: tz };
        return s;
      }
      case 1: {
        const days = this.weekdays.slice().sort((a: number, b: number) => a - b).map((i: number) => WEEKDAY_CRON[i]).join(',');
        const s: Schedule = { kind: 'cron', expr: this.minute + ' ' + this.hour + ' * * ' + (days.length > 0 ? days : '*'), tz: tz };
        return s;
      }
      case 2: {
        const s: Schedule = { kind: 'cron', expr: this.minute + ' * * * *', tz: tz };
        return s;
      }
      case 3: {
        const s: Schedule = { kind: 'interval', minutes: Math.max(1, Math.floor(Number(this.intervalText) || 0)) };
        return s;
      }
      case 4: {
        const s: Schedule = { kind: 'cron', expr: this.cronText.trim(), tz: tz };
        return s;
      }
      default: {
        const s: Schedule = { kind: 'once', at: this.onceAt };
        return s;
      }
    }
  }

  private modelRef(): ModelRef {
    const i = this.modelKey.indexOf('|');
    const r: ModelRef = { provider_id: this.modelKey.substring(0, i), model_id: this.modelKey.substring(i + 1) };
    return r;
  }

  private modelName(): string {
    const m = app.models.find((x: ModelInfo) => modelKeyOf(x) === this.modelKey);
    return m !== undefined ? (m.name.length > 0 ? m.name : m.model_id) : '选择模型';
  }

  private input(): TaskInput {
    const i: TaskInput = {
      name: this.name.trim(),
      workers: this.workers,
      model: this.modelRef(),
      prompt: this.prompt,
      permission: this.permission,
      disabled_mcp: this.disabledMcp,
      schedule: this.schedule(),
      missed: this.missed,
      reuse_session: this.reuseSession,
      notify: { on_success: this.notifySuccess, on_failure: this.notifyFailure },
      enabled: this.isEnabled
    };
    return i;
  }

  private async save(): Promise<void> {
    const api = app.api;
    if (api === null || this.busy) {
      return;
    }
    if (this.name.trim().length === 0) {
      this.error = '请填写名字';
      return;
    }
    if (this.modelKey.length === 0) {
      this.error = '请选择模型';
      return;
    }
    if (this.mode === 4 && cronNext(this.cronText, 1) === null) {
      this.error = 'Cron 表达式不对';
      return;
    }
    this.busy = true;
    this.error = '';
    try {
      if (this.taskId.length > 0) {
        await api.put<Object>('/api/tasks/' + enc(this.taskId), this.input());
      } else {
        await api.post<Object>('/api/tasks', this.input());
      }
      app.showToast('已保存');
      app.pop();
    } catch (e) {
      this.error = errorText(e as Object);
    } finally {
      this.busy = false;
    }
  }

  private async runNow(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      const r = await api.post<RunTaskResp>('/api/tasks/' + enc(this.taskId) + '/run');
      if (r.session_id !== undefined && r.session_id.length > 0) {
        app.openSession(r.session_id);
      }
    } catch (e) {
      app.showError(e as Object);
    }
  }

  private async remove(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    if (!(await confirmDialog('删除定时任务', '删除「' + this.name + '」？执行记录对应的会话会保留。', '删除', true))) {
      return;
    }
    try {
      await api.del('/api/tasks/' + enc(this.taskId));
      app.showToast('已删除');
      app.pop();
    } catch (e) {
      app.showError(e as Object);
    }
  }

  private toggleWorker(id: string): void {
    this.workers = this.workers.includes(id) ? this.workers.filter((x: string) => x !== id) : this.workers.concat([id]);
    this.loadMcp();
  }

  private toggleMcp(m: McpServer): void {
    const on = m.enabled && !this.disabledMcp.includes(m.id);
    this.disabledMcp = on ? this.disabledMcp.concat([m.id]) : this.disabledMcp.filter((x: string) => x !== m.id);
  }

  private visibleMcp(): McpServer[] {
    return this.mcpList.filter((m: McpServer) => m.scope !== 'worker' || this.workers.includes(m.worker_id ?? ''));
  }

  @Builder
  chip(label: string, on: boolean, icon: string, action: () => void) {
    Row({ space: 4 }) {
      if (icon.length > 0) {
        Icon({ d: icon, iconSize: 14, color: on ? theme.c.onBrand : theme.c.text2 })
      }
      Text(label).fontSize(Type.sub).fontColor(on ? theme.c.onBrand : theme.c.text)
    }
    .height(32)
    .padding({ left: 12, right: 12 })
    .borderRadius(16)
    .backgroundColor(on ? theme.c.brand : theme.c.bg2)
    .margin({ right: 6, bottom: 6 })
    .onClick(action)
  }

  @Builder
  timeRow() {
    TimePicker({ selected: new Date(2000, 0, 1, this.hour, this.minute) })
      .useMilitaryTime(true)
      .height(120)
      .width('100%')
      .onChange((v: TimePickerResult) => {
        this.hour = v.hour ?? this.hour;
        this.minute = v.minute ?? this.minute;
      })
  }

  @Builder
  scheduleEditor() {
    Segmented({ items: MODES, selected: this.mode, onSelect: (i: number) => { this.mode = i; } })
    if (this.mode === 0) {
      this.timeRow()
    } else if (this.mode === 1) {
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(WEEKDAYS, (d: string, i: number) => {
          this.chip('周' + d, this.weekdays.includes(i), '', () => {
            this.weekdays = this.weekdays.includes(i) ? this.weekdays.filter((x: number) => x !== i) : this.weekdays.concat([i]);
          })
        }, (d: string, i: number) => d + this.weekdays.includes(i))
      }
      .margin({ top: 8 })
      this.timeRow()
    } else if (this.mode === 2) {
      Label({ text: '每小时的第几分钟' })
      Field({ text: String(this.minute), numeric: true, onChange: (v: string) => { this.minute = Math.min(59, Math.max(0, Number(v) || 0)); } })
    } else if (this.mode === 3) {
      Label({ text: '间隔（分钟）' })
      Field({ text: this.intervalText, numeric: true, onChange: (v: string) => { this.intervalText = v; } })
    } else if (this.mode === 4) {
      Label({ text: 'Cron 表达式（分 时 日 月 周）' })
      Field({ text: this.cronText, mono: true, onChange: (v: string) => { this.cronText = v; } })
      if (cronNext(this.cronText, 3) === null) {
        Text('表达式不对').fontSize(Type.small).fontColor(theme.c.danger).width('100%')
      } else {
        ForEach(cronNext(this.cronText, 3) ?? [], (t: number) => {
          Text(formatDateTime(t)).fontSize(Type.small).fontColor(theme.c.text2).width('100%')
        }, (t: number) => String(t))
      }
    } else {
      DatePicker({ start: new Date(), end: new Date(2100, 0, 1), selected: new Date(this.onceAt) })
        .height(120)
        .width('100%')
        .onDateChange((d: Date) => {
          const cur = new Date(this.onceAt);
          d.setHours(cur.getHours(), cur.getMinutes(), 0, 0);
          this.onceAt = d.getTime();
        })
      TimePicker({ selected: new Date(this.onceAt) })
        .useMilitaryTime(true)
        .height(120)
        .width('100%')
        .onChange((v: TimePickerResult) => {
          const d = new Date(this.onceAt);
          d.setHours(v.hour ?? d.getHours(), v.minute ?? d.getMinutes(), 0, 0);
          this.onceAt = d.getTime();
        })
    }
  }

  build() {
    Column() {
      TopBar({ title: this.taskId.length > 0 ? '编辑定时任务' : '新建定时任务', showBack: true, onBack: () => { app.pop(); } })
      PageBody() {
        if (!this.loaded) {
          LoadingProgress().width(32).height(32).color(theme.c.text3).margin(40)
        } else {
          Column({ space: 8 }) {
            Label({ text: '名字' })
            Field({ text: this.name, placeholder: '如 每日巡检', onChange: (v: string) => { this.name = v; } })
            Label({ text: '引用的 Worker（可不选）' })
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(app.workers, (w: WorkerInfo) => {
                this.chip(w.name, this.workers.includes(w.id), osIcon(w.os), () => { this.toggleWorker(w.id); })
              }, (w: WorkerInfo) => w.id + this.workers.includes(w.id))
            }
            Label({ text: '模型' })
            Row() {
              Text(this.modelName()).fontSize(Type.body).fontColor(theme.c.text).layoutWeight(1)
              Icon({ d: Lucide.chevronDown, iconSize: 16, color: theme.c.text3 })
            }
            .width('100%')
            .height(46)
            .padding({ left: 14, right: 12 })
            .borderRadius(Metrics.controlRadius)
            .backgroundColor(theme.c.bg2)
            .bindMenu(app.models.map((m: ModelInfo) => {
              const item: MenuElement = {
                value: m.provider_name + ' · ' + (m.name.length > 0 ? m.name : m.model_id),
                action: () => { this.modelKey = modelKeyOf(m); }
              };
              return item;
            }))
            Label({ text: '提示词' })
            Area({ text: this.prompt, placeholder: '每次执行时发给 Limon 的话', minHeight: 120, onChange: (v: string) => { this.prompt = v; } })
            Label({ text: '权限档位' })
            Segmented({
              items: PERMISSIONS.map((p: PermissionOption) => p.label),
              selected: Math.max(0, PERMISSIONS.findIndex((p: PermissionOption) => p.key === this.permission)),
              onSelect: (i: number) => { this.permission = PERMISSIONS[i].key; }
            })
            if (this.visibleMcp().length > 0) {
              Label({ text: 'MCP' })
              Card() {
                ForEach(this.visibleMcp(), (m: McpServer, i: number) => {
                  ToggleRow({
                    title: m.name,
                    subtitle: m.scope === 'worker' ? app.workerName(m.worker_id ?? '') : '服务器',
                    isOn: m.enabled && !this.disabledMcp.includes(m.id),
                    active: m.enabled,
                    divider: i < this.visibleMcp().length - 1,
                    onToggle: (v: boolean) => { this.toggleMcp(m); }
                  })
                }, (m: McpServer) => m.id + this.disabledMcp.includes(m.id))
              }
            }
            Label({ text: '计划' })
            this.scheduleEditor()
            Label({ text: '错过时' })
            Segmented({
              items: ['上线后补跑', '跳过'],
              selected: this.missed === 'skip' ? 1 : 0,
              onSelect: (i: number) => { this.missed = i === 1 ? 'skip' : 'catch_up'; }
            })
            Label({ text: '会话' })
            Segmented({
              items: ['每次新开会话', '沿用同一会话'],
              selected: this.reuseSession ? 1 : 0,
              onSelect: (i: number) => { this.reuseSession = i === 1; }
            })
            Blank().height(6)
            Card() {
              ToggleRow({ title: '成功时通知', isOn: this.notifySuccess, onToggle: (v: boolean) => { this.notifySuccess = v; } })
              ToggleRow({ title: '失败时通知', isOn: this.notifyFailure, onToggle: (v: boolean) => { this.notifyFailure = v; } })
              ToggleRow({ title: '启用', isOn: this.isEnabled, divider: false, onToggle: (v: boolean) => { this.isEnabled = v; } })
            }
            if (this.error.length > 0) {
              Text(this.error).fontSize(Type.sub).fontColor(theme.c.danger).width('100%')
            }
            Blank().height(8)
            Btn({ label: '保存', loading: this.busy, onTap: () => { this.save(); } })
            if (this.taskId.length > 0) {
              Btn({ label: '立即执行一次', kind: ButtonKind.SECONDARY, icon: Lucide.play, onTap: () => { this.runNow(); } })
              Btn({ label: '删除', kind: ButtonKind.DANGER, onTap: () => { this.remove(); } })
            }
          }
          .width('100%')
          if (this.taskId.length > 0) {
            SectionHeader({ text: '执行记录' })
            Card() {
              if (this.runs.length === 0) {
                Text('还没有执行过').fontSize(Type.body).fontColor(theme.c.text2).padding(16)
              }
              ForEach(this.runs, (r: TaskRun, i: number) => {
                Column() {
                  Row({ space: 10 }) {
                    Icon({ d: runStatusIcon(r.status), iconSize: 18, color: runStatusColor(r.status) })
                    Column({ space: 2 }) {
                      Text(formatDateTime(r.started_at) + ' · ' + runStatusText(r.status)).fontSize(Type.body).fontColor(theme.c.text)
                      if ((r.error.length > 0 ? r.error : r.summary).length > 0) {
                        Text(r.error.length > 0 ? r.error : r.summary).fontSize(Type.small).fontColor(r.error.length > 0 ? theme.c.danger : theme.c.text2).maxLines(2)
                      }
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)
                    if ((r.session_id ?? '').length > 0) {
                      Icon({ d: Lucide.chevronRight, iconSize: 16, color: theme.c.text3 })
                    }
                  }
                  .width('100%')
                  .padding({ left: Metrics.margin, right: Metrics.margin, top: 10, bottom: 10 })
                  if (i < this.runs.length - 1) {
                    Divider().strokeWidth(0.5).color(theme.c.separator).margin({ left: 44 })
                  }
                }
                .onClick(() => {
                  const sid = r.session_id ?? '';
                  if (sid.length > 0) {
                    app.openSession(sid);
                  }
                })
              }, (r: TaskRun) => r.id + r.status)
            }
          }
        }
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg2)
  }
}

function modelKeyOf(m: ModelInfo): string {
  return m.provider_id + '|' + m.model_id;
}

export { pad };
