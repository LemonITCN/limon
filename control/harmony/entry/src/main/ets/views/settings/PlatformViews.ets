import { webview } from '@kit.ArkWeb';
import { util } from '@kit.ArkTS';
import { app, Route } from '../../model/AppModel';
import {
  AgentDef, AgentInput, EnabledReq, IdResp, Instructions, McpServer, Memory, MemoryInput, MemoryPatch, MemorySettings,
  MemorySettingsReq, ModelInfo, ModelRef, Skill, SkillFile, SkillInput, WorkerInfo
} from '../../model/Types';
import { enc, errorText } from '../../core/Api';
import { fileNameOf, mimeOf, pickFiles, readUri, saveBytes } from '../../core/Files';
import { formatBytes, formatTime, osIcon, PERMISSIONS, PermissionOption } from '../../core/Format';
import { theme, Type, Metrics } from '../../theme/Theme';
import { Lucide } from '../../theme/Lucide';
import { AGENT_COLORS, AGENT_ICONS, AgentColor, AgentIcon, agentColorHex, agentIconPath } from '../../theme/AgentStyle';
import { AgentBadge, Icon } from '../../components/Icon';
import {
  Area, Btn, ButtonKind, Card, EmptyState, Field, InfoButton, Label, PageBody, SectionHeader, Segmented, ToggleRow, TopBar
} from '../../components/Controls';
import { confirmDialog } from '../../components/Dialogs';

function modelKeyOf(m: ModelInfo): string {
  return m.provider_id + '|' + m.model_id;
}

/** 选择用的小胶囊（多选 / 单选）。 */
@Builder
function chipB(label: string, on: boolean, action: () => void) {
  Text(label)
    .fontSize(Type.sub)
    .fontColor(on ? theme.c.onBrand : theme.c.text)
    .height(30)
    .padding({ left: 12, right: 12 })
    .borderRadius(15)
    .backgroundColor(on ? theme.c.brand : theme.c.bg2)
    .margin({ right: 6, bottom: 6 })
    .onClick(action)
}

// =====================================================================
// 智能体
// =====================================================================

/** 设置 → 智能体：系统的只读（带「系统」标记），我的可编辑；每项可「开新会话」。 */
@ComponentV2
export struct AgentListSection {
  aboutToAppear(): void {
    app.loadAgents();
  }

  @Builder
  row(a: AgentDef, last: boolean) {
    Column() {
      Row({ space: 12 }) {
        AgentBadge({ d: agentIconPath(a.icon), tint: agentColorHex(a.color), badgeSize: 34 })
        Column({ space: 2 }) {
          Row({ space: 6 }) {
            Text(a.name).fontSize(Type.body).fontWeight(FontWeight.Medium).fontColor(theme.c.text).maxLines(1)
            if (a.scope === 'global') {
              Text('系统').fontSize(10).fontColor(theme.c.text2)
                .padding({ left: 4, right: 4, top: 1, bottom: 1 }).borderRadius(4).backgroundColor(theme.c.bg2)
            }
          }
          if (a.description.length > 0) {
            Text(a.description).fontSize(Type.small).fontColor(theme.c.text2).maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Text('开新会话').fontSize(Type.sub).fontColor(theme.c.accent)
          .padding({ left: 8, top: 6, bottom: 6 })
          .onClick(() => { app.newSession('', a.id); })
      }
      .width('100%')
      .padding({ left: Metrics.margin, right: Metrics.margin, top: 10, bottom: 10 })
      .onClick(() => { app.push(new Route('agentEdit', a.id)); })
      if (!last) {
        Divider().strokeWidth(0.5).color(theme.c.separator).margin({ left: 62 })
      }
    }
  }

  @Builder
  addButton() {
    Text('新建').fontSize(Type.sub).fontColor(theme.c.accent).onClick(() => { app.push(new Route('agentEdit', '')); })
  }

  build() {
    Column() {
      SectionHeader({ text: '系统' })
      Card() {
        if (app.agents.filter((a: AgentDef) => a.scope === 'global').length === 0) {
          Text('没有').fontSize(Type.body).fontColor(theme.c.text2).padding(16)
        }
        ForEach(app.agents.filter((a: AgentDef) => a.scope === 'global'), (a: AgentDef, i: number) => {
          this.row(a, i === app.agents.filter((x: AgentDef) => x.scope === 'global').length - 1)
        }, (a: AgentDef) => a.id + a.updated_at)
      }
      SectionHeader({ text: '我的', trailing: () => { this.addButton(); } })
      Card() {
        if (app.agents.filter((a: AgentDef) => a.scope !== 'global').length === 0) {
          Text('还没有自己的智能体').fontSize(Type.body).fontColor(theme.c.text2).padding(16)
        }
        ForEach(app.agents.filter((a: AgentDef) => a.scope !== 'global'), (a: AgentDef, i: number) => {
          this.row(a, i === app.agents.filter((x: AgentDef) => x.scope !== 'global').length - 1)
        }, (a: AgentDef) => a.id + a.updated_at)
      }
    }
    .width('100%')
  }
}

@ObservedV2
class ExampleItem {
  id: number;
  @Trace text: string;

  constructor(id: number, text: string) {
    this.id = id;
    this.text = text;
  }
}

/** 智能体编辑页（docs/ui.md 6.3）。系统智能体只读。 */
@ComponentV2
export struct AgentEditPage {
  @Param agentId: string = '';
  @Local loaded: boolean = false;
  @Local editable: boolean = true;
  @Local isSystem: boolean = false;
  @Local name: string = '';
  @Local icon: string = 'bot';
  @Local color: string = 'lemon';
  @Local description: string = '';
  @Local prompt: string = '';
  @Local monoPrompt: boolean = false;
  @Local modelKey: string = '';
  @Local permission: string = '';
  @Local capComputer: boolean = true;
  @Local capWeb: boolean = true;
  @Local capDraw: boolean = true;
  @Local capMemory: boolean = true;
  @Local mcpAll: boolean = true;
  @Local mcpIds: string[] = [];
  @Local skillsAll: boolean = true;
  @Local skillIds: string[] = [];
  @Local workerIds: string[] = [];
  @Local greeting: string = '';
  @Local examples: ExampleItem[] = [];
  @Local mcpList: McpServer[] = [];
  @Local skillList: Skill[] = [];
  @Local busy: boolean = false;
  @Local error: string = '';
  private seq: number = 0;

  aboutToAppear(): void {
    this.loaded = this.agentId.length === 0;
    this.load();
  }

  private async load(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      if (this.agentId.length > 0) {
        const a = await api.get<AgentDef>('/api/agents/' + enc(this.agentId));
        this.editable = a.editable;
        this.isSystem = a.scope === 'global';
        this.name = a.name;
        this.icon = a.icon.length > 0 ? a.icon : 'bot';
        this.color = a.color.length > 0 ? a.color : 'lemon';
        this.description = a.description;
        this.prompt = a.prompt;
        const m = a.model;
        this.modelKey = m !== undefined && m !== null ? m.provider_id + '|' + m.model_id : '';
        this.permission = a.permission ?? '';
        this.capComputer = a.capabilities.computer;
        this.capWeb = a.capabilities.web;
        this.capDraw = a.capabilities.draw;
        this.capMemory = a.capabilities.memory;
        this.mcpAll = a.mcp === null || a.mcp === undefined;
        this.mcpIds = a.mcp ?? [];
        this.skillsAll = a.skills === null || a.skills === undefined;
        this.skillIds = a.skills ?? [];
        this.workerIds = a.workers;
        this.greeting = a.greeting;
        this.examples = a.examples.map((t: string) => {
          this.seq++;
          return new ExampleItem(this.seq, t);
        });
      }
      this.loaded = true;
      try {
        this.mcpList = (await api.get<McpServer[]>('/api/mcp')).filter((m: McpServer) => m.scope !== 'worker');
        this.skillList = await api.get<Skill[]>('/api/skills');
      } catch (e) {
        // 列表取不到时只能选「全部」
      }
    } catch (e) {
      app.showError(e as Object);
    }
  }

  private modelName(): string {
    if (this.modelKey.length === 0) {
      return '不指定（沿用上次）';
    }
    const m = app.models.find((x: ModelInfo) => modelKeyOf(x) === this.modelKey);
    return m !== undefined ? m.provider_name + ' · ' + (m.name.length > 0 ? m.name : m.model_id) : this.modelKey;
  }

  private input(): AgentInput {
    let model: ModelRef | null = null;
    if (this.modelKey.length > 0) {
      const i = this.modelKey.indexOf('|');
      const r: ModelRef = { provider_id: this.modelKey.substring(0, i), model_id: this.modelKey.substring(i + 1) };
      model = r;
    }
    const a: AgentInput = {
      name: this.name.trim(),
      icon: this.icon,
      color: this.color,
      description: this.description.trim(),
      prompt: this.prompt,
      model: model,
      permission: this.permission.length > 0 ? this.permission : null,
      capabilities: { computer: this.capComputer, web: this.capWeb, draw: this.capDraw, memory: this.capMemory },
      mcp: this.mcpAll ? null : this.mcpIds,
      skills: this.skillsAll ? null : this.skillIds,
      workers: this.workerIds,
      greeting: this.greeting,
      examples: this.examples.map((x: ExampleItem) => x.text.trim()).filter((t: string) => t.length > 0).slice(0, 6),
      all_users: true,
      users: []
    };
    return a;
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
    this.busy = true;
    this.error = '';
    try {
      if (this.agentId.length > 0) {
        await api.put<Object>('/api/agents/' + enc(this.agentId), this.input());
      } else {
        await api.post<Object>('/api/agents', this.input());
      }
      await app.loadAgents();
      app.showToast('已保存');
      app.pop();
    } catch (e) {
      this.error = errorText(e as Object);
    } finally {
      this.busy = false;
    }
  }

  private async remove(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    if (!(await confirmDialog('删除智能体', '删除「' + this.name + '」？已有的会话照常可用，按默认智能体处理。', '删除', true))) {
      return;
    }
    try {
      await api.del('/api/agents/' + enc(this.agentId));
      await app.loadAgents();
      app.pop();
    } catch (e) {
      app.showError(e as Object);
    }
  }

  private toggleIn(list: string[], id: string): string[] {
    return list.includes(id) ? list.filter((x: string) => x !== id) : list.concat([id]);
  }

  @Builder
  iconGrid() {
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(AGENT_ICONS, (ic: AgentIcon) => {
        Stack() {
          Icon({ d: ic.d, iconSize: 20, color: ic.name === this.icon ? theme.c.onBrand : theme.c.text })
        }
        .width(40).height(40).borderRadius(10)
        .backgroundColor(ic.name === this.icon ? theme.c.brand : theme.c.bg2)
        .margin({ right: 6, bottom: 6 })
        .onClick(() => { if (this.editable) { this.icon = ic.name; } })
      }, (ic: AgentIcon) => ic.name + (ic.name === this.icon))
    }
  }

  @Builder
  colorRow() {
    Flex({ wrap: FlexWrap.Wrap }) {
      ForEach(AGENT_COLORS, (c: AgentColor) => {
        Stack() {
          if (c.name === this.color) {
            Icon({ d: Lucide.check, iconSize: 16, color: Color.White, weight: 2.6 })
          }
        }
        .width(32).height(32).borderRadius(16).backgroundColor(c.hex)
        .margin({ right: 8, bottom: 6 })
        .onClick(() => { if (this.editable) { this.color = c.name; } })
      }, (c: AgentColor) => c.name + (c.name === this.color))
    }
  }

  build() {
    Column() {
      TopBar({ title: this.agentId.length === 0 ? '新建智能体' : (this.editable ? '编辑智能体' : '智能体'), showBack: true, onBack: () => { app.pop(); } })
      PageBody() {
        if (!this.loaded) {
          LoadingProgress().width(32).height(32).color(theme.c.text3).margin(40)
        } else {
          Column({ space: 8 }) {
            if (!this.editable) {
              Text('系统智能体由管理员维护，只能查看。').fontSize(Type.sub).fontColor(theme.c.text2).width('100%').padding({ top: 12 })
            }
            Row({ space: 12 }) {
              AgentBadge({ d: agentIconPath(this.icon), tint: agentColorHex(this.color), badgeSize: 48 })
              Column({ space: 4 }) {
                Label({ text: '名字' })
                Field({ text: this.name, placeholder: '如 翻译官', onChange: (v: string) => { this.name = v; } })
              }
              .layoutWeight(1)
            }
            .width('100%')
            .padding({ top: 8 })
            Label({ text: '图标' })
            this.iconGrid()
            Label({ text: '颜色' })
            this.colorRow()
            Label({ text: '简介' })
            Field({ text: this.description, placeholder: '一行说明', onChange: (v: string) => { this.description = v; } })
            Row() {
              Text('提示词').fontSize(Type.sub).fontColor(theme.c.text2).layoutWeight(1)
              Text('等宽').fontSize(Type.sub).fontColor(theme.c.text2).margin({ right: 6 })
              Toggle({ type: ToggleType.Switch, isOn: this.monoPrompt }).selectedColor(theme.c.green)
                .onChange((v: boolean) => { this.monoPrompt = v; })
            }
            .width('100%')
            .padding({ top: 4 })
            Area({ text: this.prompt, placeholder: '这个智能体的系统提示', mono: this.monoPrompt, minHeight: 200, onChange: (v: string) => { this.prompt = v; } })
            Label({ text: '默认模型' })
            Row() {
              Text(this.modelName()).fontSize(Type.body).fontColor(theme.c.text).layoutWeight(1).maxLines(1)
              Icon({ d: Lucide.chevronDown, iconSize: 16, color: theme.c.text3 })
            }
            .width('100%').height(46).padding({ left: 14, right: 12 })
            .borderRadius(Metrics.controlRadius).backgroundColor(theme.c.bg2)
            .bindMenu([{ value: '不指定（沿用上次）', action: () => { this.modelKey = ''; } } as MenuElement].concat(app.models.map((m: ModelInfo) => {
              const item: MenuElement = { value: m.provider_name + ' · ' + (m.name.length > 0 ? m.name : m.model_id), action: () => { this.modelKey = modelKeyOf(m); } };
              return item;
            })))
            Label({ text: '默认权限档位' })
            Segmented({
              items: ['不指定'].concat(PERMISSIONS.map((p: PermissionOption) => p.short)),
              selected: this.permission.length === 0 ? 0 : 1 + Math.max(0, PERMISSIONS.findIndex((p: PermissionOption) => p.key === this.permission)),
              onSelect: (i: number) => { this.permission = i === 0 ? '' : PERMISSIONS[i - 1].key; }
            })
            Label({ text: '能力' })
            Card() {
              ToggleRow({ title: '操作电脑', icon: Lucide.monitor, isOn: this.capComputer, active: this.editable, onToggle: (v: boolean) => { this.capComputer = v; } })
              ToggleRow({ title: '联网', icon: Lucide.globe, isOn: this.capWeb, active: this.editable, onToggle: (v: boolean) => { this.capWeb = v; } })
              ToggleRow({ title: '画图', icon: Lucide.image, isOn: this.capDraw, active: this.editable, onToggle: (v: boolean) => { this.capDraw = v; } })
              ToggleRow({ title: '记忆', icon: Lucide.bookmark, isOn: this.capMemory, active: this.editable, divider: false, onToggle: (v: boolean) => { this.capMemory = v; } })
            }
            Label({ text: 'MCP' })
            Segmented({ items: ['我能用的全部', '指定'], selected: this.mcpAll ? 0 : 1, onSelect: (i: number) => { this.mcpAll = i === 0; } })
            if (!this.mcpAll) {
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(this.mcpList, (m: McpServer) => {
                  chipB(m.name, this.mcpIds.includes(m.id), () => { this.mcpIds = this.toggleIn(this.mcpIds, m.id); })
                }, (m: McpServer) => m.id + this.mcpIds.includes(m.id))
              }
              .margin({ top: 6 })
            }
            Label({ text: 'Skills' })
            Segmented({ items: ['我启用的全部', '指定'], selected: this.skillsAll ? 0 : 1, onSelect: (i: number) => { this.skillsAll = i === 0; } })
            if (!this.skillsAll) {
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(this.skillList, (k: Skill) => {
                  chipB(k.title.length > 0 ? k.title : k.name, this.skillIds.includes(k.id), () => { this.skillIds = this.toggleIn(this.skillIds, k.id); })
                }, (k: Skill) => k.id + this.skillIds.includes(k.id))
              }
              .margin({ top: 6 })
            }
            if (!this.isSystem && this.capComputer) {
              Label({ text: '默认引用的 Worker' })
              Flex({ wrap: FlexWrap.Wrap }) {
                ForEach(app.workers, (w: WorkerInfo) => {
                  chipB(w.name, this.workerIds.includes(w.id), () => { this.workerIds = this.toggleIn(this.workerIds, w.id); })
                }, (w: WorkerInfo) => w.id + this.workerIds.includes(w.id))
              }
            }
            Label({ text: '开场白' })
            Area({ text: this.greeting, placeholder: '新会话空白页显示', minHeight: 72, onChange: (v: string) => { this.greeting = v; } })
            Label({ text: '示例问题（最多 6 条）' })
            ForEach(this.examples, (x: ExampleItem) => {
              Row({ space: 6 }) {
                Field({ text: x.text, onChange: (v: string) => { x.text = v; } }).layoutWeight(1)
                Icon({ d: Lucide.x, iconSize: 18, color: theme.c.text3 })
                  .onClick(() => { this.examples = this.examples.filter((y: ExampleItem) => y.id !== x.id); })
              }
              .width('100%')
            }, (x: ExampleItem) => String(x.id))
            if (this.examples.length < 6 && this.editable) {
              Row({ space: 4 }) {
                Icon({ d: Lucide.plus, iconSize: 16, color: theme.c.accent })
                Text('添加').fontSize(Type.sub).fontColor(theme.c.accent)
              }
              .width('100%')
              .onClick(() => { this.seq++; this.examples = this.examples.concat([new ExampleItem(this.seq, '')]); })
            }
            if (this.error.length > 0) {
              Text(this.error).fontSize(Type.sub).fontColor(theme.c.danger).width('100%')
            }
            Blank().height(8)
            if (this.editable) {
              Btn({ label: '保存', loading: this.busy, onTap: () => { this.save(); } })
            }
            if (this.agentId.length > 0) {
              Btn({ label: '开新会话', kind: ButtonKind.SECONDARY, icon: Lucide.squarePen, onTap: () => { app.newSession('', this.agentId); } })
            }
            if (this.agentId.length > 0 && this.editable) {
              Btn({ label: '删除', kind: ButtonKind.DANGER, onTap: () => { this.remove(); } })
            }
          }
          .width('100%')
          .enabled(this.editable)
        }
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg2)
  }
}

// =====================================================================
// Skills
// =====================================================================

/** 设置 → Skills：分「系统」「我的」，启用开关、新建、导入 zip。 */
@ComponentV2
export struct SkillListSection {
  @Local list: Skill[] = [];
  @Local loading: boolean = true;

  aboutToAppear(): void {
    this.load();
  }

  private async load(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      this.list = await api.get<Skill[]>('/api/skills');
    } catch (e) {
      app.showError(e as Object);
    } finally {
      this.loading = false;
    }
  }

  private async setEnabled(k: Skill, v: boolean): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      const body: EnabledReq = { enabled: v };
      await api.put<Object>('/api/skills/' + enc(k.id) + '/enabled', body);
    } catch (e) {
      app.showError(e as Object);
    }
    this.load();
  }

  private async importZip(): Promise<void> {
    const api = app.api;
    const ctx = app.context;
    if (api === null || ctx === null) {
      return;
    }
    try {
      const uris = await pickFiles(ctx, 1);
      if (uris.length === 0) {
        return;
      }
      const r = await api.putBytes<IdResp>('POST', '/api/skills/import', 'application/zip', readUri(uris[0]));
      app.showToast('已导入');
      await this.load();
      if (r.id !== undefined && r.id.length > 0) {
        app.push(new Route('skillEdit', r.id));
      }
    } catch (e) {
      app.showError(e as Object);
    }
  }

  @Builder
  row(k: Skill, last: boolean) {
    Column() {
      Row({ space: 12 }) {
        Column({ space: 2 }) {
          Row({ space: 6 }) {
            Text(k.title.length > 0 ? k.title : k.name).fontSize(Type.body).fontWeight(FontWeight.Medium).fontColor(theme.c.text).maxLines(1)
            Text('/' + k.name).fontSize(Type.small).fontFamily('monospace').fontColor(theme.c.text3).maxLines(1)
          }
          if (k.description.length > 0) {
            Text(k.description).fontSize(Type.small).fontColor(theme.c.text2).maxLines(2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          if (k.files.length > 0) {
            Row({ space: 3 }) {
              Icon({ d: Lucide.paperclip, iconSize: 12, color: theme.c.text3 })
              Text(k.files.length + ' 个附件').fontSize(Type.small).fontColor(theme.c.text3)
            }
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: k.enabled })
          .selectedColor(theme.c.green)
          .onChange((v: boolean) => {
            if (v !== k.enabled) {
              this.setEnabled(k, v);
            }
          })
      }
      .width('100%')
      .padding({ left: Metrics.margin, right: Metrics.margin, top: 10, bottom: 10 })
      .onClick(() => { app.push(new Route('skillEdit', k.id)); })
      if (!last) {
        Divider().strokeWidth(0.5).color(theme.c.separator).margin({ left: Metrics.margin })
      }
    }
  }

  @Builder
  actions() {
    Row({ space: 14 }) {
      Text('导入').fontSize(Type.sub).fontColor(theme.c.accent).onClick(() => { this.importZip(); })
      Text('新建').fontSize(Type.sub).fontColor(theme.c.accent).onClick(() => { app.push(new Route('skillEdit', '')); })
    }
  }

  build() {
    Column() {
      SectionHeader({ text: '系统' })
      Card() {
        if (!this.loading && this.list.filter((k: Skill) => k.scope === 'global').length === 0) {
          Text('没有').fontSize(Type.body).fontColor(theme.c.text2).padding(16)
        }
        ForEach(this.list.filter((k: Skill) => k.scope === 'global'), (k: Skill, i: number) => {
          this.row(k, i === this.list.filter((x: Skill) => x.scope === 'global').length - 1)
        }, (k: Skill) => k.id + k.enabled + k.updated_at)
      }
      SectionHeader({ text: '我的', trailing: () => { this.actions(); } })
      Card() {
        if (!this.loading && this.list.filter((k: Skill) => k.scope !== 'global').length === 0) {
          Text('还没有自己的 Skill').fontSize(Type.body).fontColor(theme.c.text2).padding(16)
        }
        ForEach(this.list.filter((k: Skill) => k.scope !== 'global'), (k: Skill, i: number) => {
          this.row(k, i === this.list.filter((x: Skill) => x.scope !== 'global').length - 1)
        }, (k: Skill) => k.id + k.enabled + k.updated_at)
      }
    }
    .width('100%')
  }
}

class PreviewTheme {
  dark: boolean;
  platform: string = 'harmony';
  fontSize: number = 15;
  compact: boolean;

  constructor(dark: boolean, compact: boolean) {
    this.dark = dark;
    this.compact = compact;
  }
}

class PreviewMessage {
  id: string = 'preview';
  session_id: string = '';
  seq: number = 1;
  role: string = 'assistant';
  text: string;
  reasoning: string = '';
  tool_calls: string[] = [];
  tool_call_id: string = '';
  tool_name: string = '';
  ok: boolean = true;
  attachments: string[] = [];
  created_at: number = 0;

  constructor(text: string) {
    this.text = text;
  }
}

class PreviewBridge {
  handler: (s: string) => void;

  constructor(handler: (s: string) => void) {
    this.handler = handler;
  }

  postMessage(s: string): void {
    this.handler(s);
  }
}

/** Markdown 预览：借对话渲染器显示一条助手消息。 */
@ComponentV2
struct MarkdownPreview {
  @Param @Require markdown: string;
  private controller: webview.WebviewController = new webview.WebviewController();
  private bridge: PreviewBridge = new PreviewBridge((s: string) => this.onMsg(s));

  private onMsg(s: string): void {
    if (s.indexOf('"ready"') < 0) {
      return;
    }
    try {
      this.controller.runJavaScript('window.limon.setTheme(' + JSON.stringify(new PreviewTheme(theme.dark, app.compact)) + ')');
      this.controller.runJavaScript('window.limon.setMessages(' + JSON.stringify([new PreviewMessage(this.markdown)]) + ', false)');
    } catch (e) {
      // 网页还没好
    }
  }

  build() {
    Web({ src: $rawfile('renderer.html'), controller: this.controller })
      .width('100%')
      .height(360)
      .backgroundColor(theme.c.bg)
      .javaScriptAccess(true)
      .fileAccess(false)
      .onlineImageAccess(false)
      .javaScriptProxy({ object: this.bridge, name: 'limonHarmony', methodList: ['postMessage'], controller: this.controller })
      .onLoadIntercept((event) => {
        const u = event.data.getRequestUrl();
        return !(u.startsWith('resource://rawfile/') || u.startsWith('about:') || u.startsWith('data:') || u.startsWith('blob:'));
      })
  }
}

/** 路径按段编码（附件路径里可以有 /）。 */
function encPath(p: string): string {
  return p.split('/').map((x: string) => encodeURIComponent(x)).join('/');
}

/** Skill 新建 / 编辑：名字、显示名、描述、正文（带预览）、附件、导出。 */
@ComponentV2
export struct SkillEditPage {
  @Param skillId: string = '';
  @Local loaded: boolean = false;
  @Local editable: boolean = true;
  @Local name: string = '';
  @Local title: string = '';
  @Local description: string = '';
  @Local body: string = '';
  @Local files: SkillFile[] = [];
  @Local preview: boolean = false;
  @Local previewKey: number = 0;
  @Local busy: boolean = false;
  @Local error: string = '';

  aboutToAppear(): void {
    if (this.skillId.length > 0) {
      this.load();
    } else {
      this.loaded = true;
    }
  }

  private async load(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      const k = await api.get<Skill>('/api/skills/' + enc(this.skillId));
      this.editable = k.editable;
      this.name = k.name;
      this.title = k.title;
      this.description = k.description;
      this.body = k.body;
      this.files = k.files;
      this.loaded = true;
    } catch (e) {
      app.showError(e as Object);
    }
  }

  private input(): SkillInput {
    const i: SkillInput = {
      name: this.name.trim(), title: this.title.trim(), description: this.description.trim(), body: this.body,
      all_users: true, users: []
    };
    return i;
  }

  private async save(): Promise<void> {
    const api = app.api;
    if (api === null || this.busy) {
      return;
    }
    if (!/^[a-z0-9-]{1,64}$/.test(this.name.trim())) {
      this.error = '名字只能用小写字母、数字和 -';
      return;
    }
    this.busy = true;
    this.error = '';
    try {
      if (this.skillId.length > 0) {
        await api.put<Object>('/api/skills/' + enc(this.skillId), this.input());
        app.showToast('已保存');
        app.pop();
      } else {
        const r = await api.post<Skill>('/api/skills', this.input());
        app.showToast('已保存');
        app.pop();
        if (r.id !== undefined) {
          app.push(new Route('skillEdit', r.id));
        }
      }
    } catch (e) {
      this.error = errorText(e as Object);
    } finally {
      this.busy = false;
    }
  }

  private async addFiles(): Promise<void> {
    const api = app.api;
    const ctx = app.context;
    if (api === null || ctx === null) {
      return;
    }
    try {
      const uris = await pickFiles(ctx, 9);
      for (const u of uris) {
        const n = fileNameOf(u);
        await api.putBytes<Object>('PUT', '/api/skills/' + enc(this.skillId) + '/files/' + encPath(n), mimeOf(n), readUri(u));
      }
      if (uris.length > 0) {
        app.showToast('已上传');
        this.load();
      }
    } catch (e) {
      app.showError(e as Object);
      this.load();
    }
  }

  private async downloadFile(f: SkillFile): Promise<void> {
    const api = app.api;
    const ctx = app.context;
    if (api === null || ctx === null) {
      return;
    }
    try {
      const data = await api.download('/api/skills/' + enc(this.skillId) + '/files/' + encPath(f.path));
      const i = f.path.lastIndexOf('/');
      if (await saveBytes(ctx, i >= 0 ? f.path.substring(i + 1) : f.path, data)) {
        app.showToast('已保存');
      }
    } catch (e) {
      app.showError(e as Object);
    }
  }

  private async deleteFile(f: SkillFile): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    if (!(await confirmDialog('删除附件', '删除「' + f.path + '」？', '删除', true))) {
      return;
    }
    try {
      await api.del('/api/skills/' + enc(this.skillId) + '/files/' + encPath(f.path));
      this.load();
    } catch (e) {
      app.showError(e as Object);
    }
  }

  private async exportZip(): Promise<void> {
    const api = app.api;
    const ctx = app.context;
    if (api === null || ctx === null) {
      return;
    }
    try {
      const data = await api.download('/api/skills/' + enc(this.skillId) + '/export');
      if (await saveBytes(ctx, this.name + '.zip', data)) {
        app.showToast('已导出');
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
    if (!(await confirmDialog('删除 Skill', '删除「' + this.name + '」和它的附件？', '删除', true))) {
      return;
    }
    try {
      await api.del('/api/skills/' + enc(this.skillId));
      app.pop();
    } catch (e) {
      app.showError(e as Object);
    }
  }

  build() {
    Column() {
      TopBar({ title: this.skillId.length === 0 ? '新建 Skill' : (this.editable ? '编辑 Skill' : 'Skill'), showBack: true, onBack: () => { app.pop(); } })
      PageBody() {
        if (!this.loaded) {
          LoadingProgress().width(32).height(32).color(theme.c.text3).margin(40)
        } else {
          Column({ space: 8 }) {
            if (!this.editable) {
              Text('系统 Skill 由管理员维护，只能查看与停用。').fontSize(Type.sub).fontColor(theme.c.text2).width('100%').padding({ top: 12 })
            }
            Label({ text: '名字（小写字母、数字、-，也是 /名字 的调用名）' })
            Field({ text: this.name, placeholder: 'weekly-report', mono: true, maxLength: 64, onChange: (v: string) => { this.name = v; } })
            Label({ text: '显示名' })
            Field({ text: this.title, placeholder: '周报', onChange: (v: string) => { this.title = v; } })
            Row({ space: 4 }) {
              Text('描述').fontSize(Type.sub).fontColor(theme.c.text2)
              InfoButton({ text: '写清楚做什么、什么时候用，模型靠它判断要不要用这个 Skill。' })
            }
            .width('100%')
            Area({ text: this.description, minHeight: 72, onChange: (v: string) => { this.description = v; } })
            Row() {
              Text('正文（Markdown）').fontSize(Type.sub).fontColor(theme.c.text2).layoutWeight(1)
              Segmented({ items: ['编辑', '预览'], selected: this.preview ? 1 : 0, onSelect: (i: number) => {
                this.preview = i === 1;
                this.previewKey++;
              } }).width(140)
            }
            .width('100%')
            .padding({ top: 4 })
            if (this.preview) {
              ForEach([this.previewKey], (k: number) => {
                MarkdownPreview({ markdown: this.body })
              }, (k: number) => 'pv' + k)
            } else {
              Area({ text: this.body, mono: true, minHeight: 240, onChange: (v: string) => { this.body = v; } })
            }
            if (this.skillId.length > 0) {
              SectionHeader({ text: '附件' })
              Card() {
                if (this.files.length === 0) {
                  Text('没有附件').fontSize(Type.body).fontColor(theme.c.text2).padding(16)
                }
                ForEach(this.files, (f: SkillFile, i: number) => {
                  Column() {
                    Row({ space: 10 }) {
                      Icon({ d: Lucide.file, iconSize: 18, color: theme.c.text2 })
                      Column({ space: 2 }) {
                        Text(f.path).fontSize(Type.body).fontFamily('monospace').fontColor(theme.c.text).maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                        Text(formatBytes(f.size)).fontSize(Type.small).fontColor(theme.c.text3)
                      }
                      .alignItems(HorizontalAlign.Start)
                      .layoutWeight(1)
                      Icon({ d: Lucide.download, iconSize: 18, color: theme.c.text2 }).onClick(() => { this.downloadFile(f); })
                      if (this.editable) {
                        Icon({ d: Lucide.trash, iconSize: 18, color: theme.c.danger }).margin({ left: 12 })
                          .onClick(() => { this.deleteFile(f); })
                      }
                    }
                    .width('100%')
                    .padding({ left: Metrics.margin, right: Metrics.margin, top: 10, bottom: 10 })
                    if (i < this.files.length - 1) {
                      Divider().strokeWidth(0.5).color(theme.c.separator).margin({ left: 44 })
                    }
                  }
                }, (f: SkillFile) => f.path + f.size)
              }
              if (this.editable) {
                Btn({ label: '上传附件', kind: ButtonKind.SECONDARY, icon: Lucide.upload, onTap: () => { this.addFiles(); } })
              }
            }
            if (this.error.length > 0) {
              Text(this.error).fontSize(Type.sub).fontColor(theme.c.danger).width('100%')
            }
            Blank().height(8)
            if (this.editable) {
              Btn({ label: '保存', loading: this.busy, onTap: () => { this.save(); } })
            }
            if (this.skillId.length > 0) {
              Btn({ label: '导出 zip', kind: ButtonKind.SECONDARY, icon: Lucide.fileArchive, onTap: () => { this.exportZip(); } })
            }
            if (this.skillId.length > 0 && this.editable) {
              Btn({ label: '删除', kind: ButtonKind.DANGER, onTap: () => { this.remove(); } })
            }
          }
          .width('100%')
        }
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg2)
  }
}

// =====================================================================
// 记忆
// =====================================================================

export class MemoryType {
  key: string;
  label: string;

  constructor(key: string, label: string) {
    this.key = key;
    this.label = label;
  }
}

export const MEMORY_TYPES: MemoryType[] = [
  new MemoryType('user', '关于我'),
  new MemoryType('feedback', '做法与纠正'),
  new MemoryType('project', '进行中的事'),
  new MemoryType('reference', '资料位置'),
];

function memoryTypeLabel(t: string): string {
  const m = MEMORY_TYPES.find((x: MemoryType) => x.key === t);
  return m !== undefined ? m.label : t;
}

function memorySourceLabel(s: string): string {
  switch (s) {
    case 'user': return '你让它记的';
    case 'model': return '模型记的';
    case 'background': return '后台整理';
    case 'manual': return '手动添加';
    default: return s;
  }
}

function ownerLabel(agentId: string | null | undefined): string {
  if (agentId === null || agentId === undefined || agentId.length === 0) {
    return '共享';
  }
  const a = app.agentById(agentId);
  return a !== undefined ? a.name : '已删除的智能体';
}

/** 设置 → 记忆：两个开关、筛选与搜索、列表、新增、清空全部。 */
@ComponentV2
export struct MemorySection {
  @Local settings: MemorySettings | null = null;
  @Local list: Memory[] = [];
  @Local loading: boolean = true;
  @Local typeFilter: string = '';
  /** '' 全部，'shared' 共享，否则智能体 ID */
  @Local ownerFilter: string = '';
  @Local query: string = '';

  aboutToAppear(): void {
    this.loadSettings();
    this.load();
  }

  private async loadSettings(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      this.settings = await api.get<MemorySettings>('/api/me/memory-settings');
    } catch (e) {
      // 忽略
    }
  }

  private async load(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      this.list = await api.get<Memory[]>('/api/memories?q=' + enc(this.query.trim()) + '&type=' + enc(this.typeFilter) + '&agent_id=' + enc(this.ownerFilter));
    } catch (e) {
      app.showError(e as Object);
    } finally {
      this.loading = false;
    }
  }

  private async setSettings(auto: boolean, background: boolean): Promise<void> {
    const api = app.api;
    const cur = this.settings;
    if (api === null || cur === null) {
      return;
    }
    try {
      const body: MemorySettingsReq = { auto: auto, background: background };
      await api.put<Object>('/api/me/memory-settings', body);
    } catch (e) {
      app.showError(e as Object);
    }
    this.loadSettings();
  }

  private async clearAll(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    if (!(await confirmDialog('清空全部记忆', '所有智能体的全部记忆都会删除，不能恢复。', '继续', true))) {
      return;
    }
    if (!(await confirmDialog('再确认一次', '确定清空全部记忆？', '清空', true))) {
      return;
    }
    try {
      await api.post<Object>('/api/memories/clear');
      app.showToast('已清空');
      this.load();
    } catch (e) {
      app.showError(e as Object);
    }
  }

  @Builder
  addButton() {
    Text('新增').fontSize(Type.sub).fontColor(theme.c.accent).onClick(() => { app.push(new Route('memoryEdit', '')); })
  }

  build() {
    Column() {
      SectionHeader({ text: '设置' })
      if (this.settings !== null) {
        Card() {
          ToggleRow({
            title: '对话中自动记忆',
            isOn: this.settings.auto && this.settings.server_enabled !== false,
            active: this.settings.server_enabled !== false,
            onToggle: (v: boolean) => {
              const s = this.settings;
              if (s !== null) {
                this.setSettings(v, s.background);
              }
            }
          })
          ToggleRow({
            title: '后台整理',
            isOn: this.settings.background && this.settings.server_background !== false && this.settings.server_enabled !== false,
            active: this.settings.server_background !== false && this.settings.server_enabled !== false,
            divider: false,
            onToggle: (v: boolean) => {
              const s = this.settings;
              if (s !== null) {
                this.setSettings(s.auto, v);
              }
            }
          })
        }
        if (this.settings.server_enabled === false || this.settings.server_background === false) {
          Row({ space: 4 }) {
            Text(this.settings.server_enabled === false ? '服务器关闭了记忆功能' : '服务器关闭了后台整理')
              .fontSize(Type.small).fontColor(theme.c.text2)
            InfoButton({ text: '管理员在 Web 后台的设置里可以打开。' })
          }
          .width('100%')
          .padding({ left: 4, top: 4 })
        }
      }
      SectionHeader({ text: '记忆', trailing: () => { this.addButton(); } })
      Field({ text: this.query, placeholder: '搜索', onChange: (v: string) => { this.query = v; }, onSubmit: () => { this.load(); } })
      Scroll() {
        Row() {
          chipB('全部类型', this.typeFilter.length === 0, () => { this.typeFilter = ''; this.load(); })
          ForEach(MEMORY_TYPES, (t: MemoryType) => {
            chipB(t.label, this.typeFilter === t.key, () => { this.typeFilter = t.key; this.load(); })
          }, (t: MemoryType) => t.key + (this.typeFilter === t.key))
        }
      }
      .scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%').margin({ top: 8 })
      Scroll() {
        Row() {
          chipB('全部归属', this.ownerFilter.length === 0, () => { this.ownerFilter = ''; this.load(); })
          chipB('共享', this.ownerFilter === 'shared', () => { this.ownerFilter = 'shared'; this.load(); })
          ForEach(app.agents, (a: AgentDef) => {
            chipB(a.name, this.ownerFilter === a.id, () => { this.ownerFilter = a.id; this.load(); })
          }, (a: AgentDef) => a.id + (this.ownerFilter === a.id))
        }
      }
      .scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%')
      Blank().height(4)
      Card() {
        if (!this.loading && this.list.length === 0) {
          EmptyState({ icon: Lucide.bookmark, title: '没有记忆' })
        }
        ForEach(this.list, (m: Memory, i: number) => {
          Column() {
            Column({ space: 4 }) {
              Row({ space: 6 }) {
                Text(memoryTypeLabel(m.type)).fontSize(10).fontColor(theme.c.onBrand)
                  .padding({ left: 5, right: 5, top: 1, bottom: 1 }).borderRadius(4).backgroundColor(theme.c.brand)
                if (m.pinned) {
                  Icon({ d: Lucide.pin, iconSize: 13, color: theme.c.text2 })
                }
                Text(m.title).fontSize(Type.body).fontWeight(FontWeight.Medium).fontColor(theme.c.text).maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis }).layoutWeight(1)
              }
              .width('100%')
              if (m.content.length > 0) {
                Text(m.content).fontSize(Type.sub).fontColor(theme.c.text2).maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              Text(memorySourceLabel(m.source) + ' · ' + ownerLabel(m.agent_id) + ' · ' + formatTime(m.updated_at))
                .fontSize(Type.small).fontColor(theme.c.text3)
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding({ left: Metrics.margin, right: Metrics.margin, top: 10, bottom: 10 })
            if (i < this.list.length - 1) {
              Divider().strokeWidth(0.5).color(theme.c.separator).margin({ left: Metrics.margin })
            }
          }
          .onClick(() => { app.push(new Route('memoryEdit', m.id)); })
        }, (m: Memory) => m.id + m.updated_at + m.pinned)
      }
      Blank().height(16)
      Btn({ label: '清空全部记忆', kind: ButtonKind.DANGER, onTap: () => { this.clearAll(); } })
    }
    .width('100%')
  }
}

/** 一条记忆的查看与编辑。memoryId 为空是新增。 */
@ComponentV2
export struct MemoryEditPage {
  @Param memoryId: string = '';
  @Local loaded: boolean = false;
  @Local mtype: string = 'user';
  @Local title: string = '';
  @Local content: string = '';
  @Local pinned: boolean = false;
  @Local owner: string = '';
  @Local meta: string = '';
  @Local busy: boolean = false;
  @Local error: string = '';

  aboutToAppear(): void {
    if (this.memoryId.length > 0) {
      this.load();
    } else {
      this.loaded = true;
    }
  }

  private async load(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      const list = await api.get<Memory[]>('/api/memories');
      const m = list.find((x: Memory) => x.id === this.memoryId);
      if (m === undefined) {
        app.showToast('这条记忆已不存在', true);
        app.pop();
        return;
      }
      this.mtype = m.type;
      this.title = m.title;
      this.content = m.content;
      this.pinned = m.pinned;
      this.owner = m.agent_id ?? '';
      this.meta = memorySourceLabel(m.source) + ' · 创建 ' + formatTime(m.created_at) + ' · 更新 ' + formatTime(m.updated_at) +
        (m.last_used_at > 0 ? ' · 最近读取 ' + formatTime(m.last_used_at) : '');
      this.loaded = true;
    } catch (e) {
      app.showError(e as Object);
    }
  }

  private async save(): Promise<void> {
    const api = app.api;
    if (api === null || this.busy) {
      return;
    }
    if (this.title.trim().length === 0) {
      this.error = '请填写标题';
      return;
    }
    this.busy = true;
    this.error = '';
    try {
      if (this.memoryId.length > 0) {
        const body: MemoryPatch = { type: this.mtype, title: this.title.trim(), content: this.content, pinned: this.pinned, agent_id: this.owner };
        await api.put<Object>('/api/memories/' + enc(this.memoryId), body);
      } else {
        const body: MemoryInput = { type: this.mtype, title: this.title.trim(), content: this.content, pinned: this.pinned };
        if (this.owner.length > 0) {
          body.agent_id = this.owner;
        }
        await api.post<Object>('/api/memories', body);
      }
      app.showToast('已保存');
      app.pop();
    } catch (e) {
      this.error = errorText(e as Object);
    } finally {
      this.busy = false;
    }
  }

  private async remove(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    if (!(await confirmDialog('删除记忆', '删除「' + this.title + '」？', '删除', true))) {
      return;
    }
    try {
      await api.del('/api/memories/' + enc(this.memoryId));
      app.pop();
    } catch (e) {
      app.showError(e as Object);
    }
  }

  build() {
    Column() {
      TopBar({ title: this.memoryId.length > 0 ? '记忆' : '新增记忆', showBack: true, onBack: () => { app.pop(); } })
      PageBody() {
        if (!this.loaded) {
          LoadingProgress().width(32).height(32).color(theme.c.text3).margin(40)
        } else {
          Column({ space: 8 }) {
            if (this.meta.length > 0) {
              Text(this.meta).fontSize(Type.small).fontColor(theme.c.text3).width('100%').padding({ top: 12 })
            }
            Label({ text: '类型' })
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(MEMORY_TYPES, (t: MemoryType) => {
                chipB(t.label, this.mtype === t.key, () => { this.mtype = t.key; })
              }, (t: MemoryType) => t.key + (this.mtype === t.key))
            }
            Label({ text: '标题' })
            Field({ text: this.title, placeholder: '一行摘要', onChange: (v: string) => { this.title = v; } })
            Label({ text: '正文' })
            Area({ text: this.content, minHeight: 160, onChange: (v: string) => { this.content = v; } })
            Label({ text: '归属' })
            Flex({ wrap: FlexWrap.Wrap }) {
              chipB('共享', this.owner.length === 0, () => { this.owner = ''; })
              ForEach(app.agents, (a: AgentDef) => {
                chipB(a.name, this.owner === a.id, () => { this.owner = a.id; })
              }, (a: AgentDef) => a.id + (this.owner === a.id))
            }
            Card() {
              ToggleRow({ title: '置顶', icon: Lucide.pin, isOn: this.pinned, divider: false, onToggle: (v: boolean) => { this.pinned = v; } })
            }
            if (this.error.length > 0) {
              Text(this.error).fontSize(Type.sub).fontColor(theme.c.danger).width('100%')
            }
            Blank().height(8)
            Btn({ label: '保存', loading: this.busy, onTap: () => { this.save(); } })
            if (this.memoryId.length > 0) {
              Btn({ label: '删除', kind: ButtonKind.DANGER, onTap: () => { this.remove(); } })
            }
          }
          .width('100%')
        }
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg2)
  }
}

// =====================================================================
// 指令
// =====================================================================

const INSTRUCTIONS_MAX: number = 20 * 1024;

/** 设置 → 指令：个人指令，每次对话都会带上，模型不会改它。 */
@ComponentV2
export struct InstructionsSection {
  @Local text: string = '';
  @Local loaded: boolean = false;
  @Local busy: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  private async load(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      const r = await api.get<Instructions>('/api/me/instructions');
      this.text = r.instructions ?? '';
      this.loaded = true;
    } catch (e) {
      app.showError(e as Object);
    }
  }

  private bytes(): number {
    return new util.TextEncoder().encodeInto(this.text).length;
  }

  private async save(): Promise<void> {
    const api = app.api;
    if (api === null || this.busy) {
      return;
    }
    if (this.bytes() > INSTRUCTIONS_MAX) {
      app.showToast('超过 20 KB 上限', true);
      return;
    }
    this.busy = true;
    try {
      const body: Instructions = { instructions: this.text };
      await api.put<Object>('/api/me/instructions', body);
      app.showToast('已保存');
    } catch (e) {
      app.showError(e as Object);
    } finally {
      this.busy = false;
    }
  }

  build() {
    Column({ space: 8 }) {
      Text('每次对话都会带上，模型不会改它。').fontSize(Type.sub).fontColor(theme.c.text2).width('100%').padding({ top: 16 })
      if (this.loaded) {
        Area({ text: this.text, placeholder: '比如：回答尽量简短；我在北京，用公制单位', minHeight: 280, onChange: (v: string) => { this.text = v; } })
      } else {
        LoadingProgress().width(32).height(32).color(theme.c.text3).margin(40)
      }
      Text(formatBytes(this.bytes()) + ' / 20 KB')
        .fontSize(Type.small)
        .fontColor(this.bytes() > INSTRUCTIONS_MAX ? theme.c.danger : theme.c.text3)
        .width('100%')
        .textAlign(TextAlign.End)
      Btn({ label: '保存', loading: this.busy, active: this.loaded, onTap: () => { this.save(); } })
    }
    .width('100%')
  }
}

export { osIcon };
