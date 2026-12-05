import { app } from '../../model/AppModel';
import { KeyValue, McpServer, McpServerInput } from '../../model/Types';
import { enc, errorText } from '../../core/Api';
import { mcpStateText } from '../../core/Format';
import { theme, Type, Metrics } from '../../theme/Theme';
import { Lucide } from '../../theme/Lucide';
import { Icon } from '../../components/Icon';
import { Area, Btn, ButtonKind, Card, Field, Label, PageBody, Segmented, ToggleRow, TopBar } from '../../components/Controls';
import { confirmDialog } from '../../components/Dialogs';

@ObservedV2
class KV {
  @Trace key: string;
  @Trace value: string;
  id: number;

  constructor(id: number, key: string, value: string) {
    this.id = id;
    this.key = key;
    this.value = value;
  }
}

/** 键值对列表编辑（环境变量、请求头）。 */
@ComponentV2
struct KvEditor {
  @Param @Require items: KV[];
  @Param keyHint: string = '名称';
  @Event onAdd: () => void = () => {};
  @Event onRemove: (id: number) => void = (id: number) => {};

  build() {
    Column({ space: 6 }) {
      ForEach(this.items, (kv: KV) => {
        Row({ space: 6 }) {
          Field({ text: kv.key, placeholder: this.keyHint, mono: true, onChange: (v: string) => { kv.key = v; } }).layoutWeight(2)
          Field({ text: kv.value, placeholder: '值', mono: true, onChange: (v: string) => { kv.value = v; } }).layoutWeight(3)
          Icon({ d: Lucide.x, iconSize: 18, color: theme.c.text3 }).onClick(() => this.onRemove(kv.id))
        }
        .width('100%')
      }, (kv: KV) => String(kv.id))
      Row({ space: 4 }) {
        Icon({ d: Lucide.plus, iconSize: 16, color: theme.c.accent })
        Text('添加').fontSize(Type.sub).fontColor(theme.c.accent)
      }
      .onClick(() => this.onAdd())
      .padding({ top: 4, bottom: 4 })
    }
    .width('100%')
  }
}

/**
 * MCP 编辑（docs/ui.md 3.4）。owner 为 `worker:<id>`（worker 的 MCP，stdio / HTTP）或 `user`（我的私有 MCP，只能 HTTP）。
 * mcpId 为空是新增。
 */
@ComponentV2
export struct McpEditPage {
  @Param mcpId: string = '';
  @Param owner: string = 'user';
  @Local name: string = '';
  @Local transport: string = 'stdio';
  @Local command: string = '';
  @Local argsText: string = '';
  @Local env: KV[] = [];
  @Local cwd: string = '';
  @Local url: string = '';
  @Local headers: KV[] = [];
  @Local trusted: boolean = false;
  @Local isEnabled: boolean = true;
  @Local status: string = '';
  @Local statusError: string = '';
  @Local busy: boolean = false;
  @Local loaded: boolean = false;
  @Local error: string = '';
  private seq: number = 0;

  private isUser(): boolean {
    return this.owner === 'user';
  }

  private basePath(): string {
    if (this.isUser()) {
      return '/api/mcp';
    }
    return '/api/workers/' + enc(this.owner.substring('worker:'.length)) + '/mcp';
  }

  aboutToAppear(): void {
    if (this.isUser()) {
      this.transport = 'http';
    }
    if (this.mcpId.length > 0) {
      this.load();
    } else {
      this.loaded = true;
    }
  }

  private kvList(list: KeyValue[]): KV[] {
    return list.map((x: KeyValue) => {
      this.seq++;
      return new KV(this.seq, x.key, x.value);
    });
  }

  private async load(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      const list = await api.get<McpServer[]>(this.basePath());
      const m = list.find((x: McpServer) => x.id === this.mcpId);
      if (m === undefined) {
        app.showToast('这个 MCP 已不存在', true);
        app.pop();
        return;
      }
      this.name = m.name;
      this.transport = m.transport;
      this.command = m.command;
      this.argsText = m.args.join('\n');
      this.env = this.kvList(m.env);
      this.cwd = m.cwd;
      this.url = m.url;
      this.headers = this.kvList(m.headers);
      this.trusted = m.trusted;
      this.isEnabled = m.enabled;
      this.status = m.status.state;
      this.statusError = m.status.error;
      this.loaded = true;
    } catch (e) {
      app.showError(e as Object);
    }
  }

  private input(): McpServerInput {
    const toKv = (list: KV[]): KeyValue[] => list.filter((x: KV) => x.key.trim().length > 0).map((x: KV) => {
      const kv: KeyValue = { key: x.key.trim(), value: x.value };
      return kv;
    });
    const i: McpServerInput = {
      name: this.name.trim(),
      enabled: this.isEnabled,
      trusted: this.trusted,
      transport: this.transport,
      command: this.transport === 'stdio' ? this.command.trim() : '',
      args: this.transport === 'stdio' ? this.argsText.split('\n').map((s: string) => s.trim()).filter((s: string) => s.length > 0) : [],
      env: this.transport === 'stdio' ? toKv(this.env) : [],
      cwd: this.transport === 'stdio' ? this.cwd.trim() : '',
      url: this.transport === 'http' ? this.url.trim() : '',
      headers: this.transport === 'http' ? toKv(this.headers) : []
    };
    return i;
  }

  private async save(): Promise<void> {
    const api = app.api;
    if (api === null || this.busy) {
      return;
    }
    this.busy = true;
    this.error = '';
    try {
      if (this.mcpId.length > 0) {
        await api.put<Object>(this.basePath() + '/' + enc(this.mcpId), this.input());
      } else {
        await api.post<Object>(this.basePath(), this.input());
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
    if (!(await confirmDialog('删除 MCP', '删除「' + this.name + '」？', '删除', true))) {
      return;
    }
    try {
      await api.del(this.basePath() + '/' + enc(this.mcpId));
      app.showToast('已删除');
      app.pop();
    } catch (e) {
      app.showError(e as Object);
    }
  }

  build() {
    Column() {
      TopBar({ title: this.mcpId.length > 0 ? '编辑 MCP' : '新增 MCP', showBack: true, onBack: () => { app.pop(); } })
      PageBody() {
        if (this.loaded) {
          Column({ space: 8 }) {
            if (this.status.length > 0) {
              Row({ space: 6 }) {
                Text('状态：' + mcpStateText(this.status)).fontSize(Type.sub).fontColor(theme.c.text2)
              }
              .width('100%')
              .padding({ top: 12 })
              if (this.statusError.length > 0) {
                Text(this.statusError).fontSize(Type.sub).fontColor(theme.c.danger).width('100%').copyOption(CopyOptions.LocalDevice)
              }
            }
            Label({ text: '名字' })
            Field({ text: this.name, placeholder: '如 filesystem', onChange: (v: string) => { this.name = v; } })
            if (!this.isUser()) {
              Label({ text: '传输方式' })
              Segmented({
                items: ['stdio', 'HTTP'],
                selected: this.transport === 'http' ? 1 : 0,
                onSelect: (i: number) => { this.transport = i === 1 ? 'http' : 'stdio'; }
              })
            }
            if (this.transport === 'stdio') {
              Label({ text: '命令' })
              Field({ text: this.command, placeholder: 'npx', mono: true, onChange: (v: string) => { this.command = v; } })
              Label({ text: '参数（每行一个）' })
              Area({ text: this.argsText, mono: true, onChange: (v: string) => { this.argsText = v; } })
              Label({ text: '环境变量' })
              KvEditor({
                items: this.env,
                keyHint: '变量名',
                onAdd: () => { this.seq++; this.env = this.env.concat([new KV(this.seq, '', '')]); },
                onRemove: (id: number) => { this.env = this.env.filter((x: KV) => x.id !== id); }
              })
              Label({ text: '工作目录' })
              Field({ text: this.cwd, placeholder: '可不填', mono: true, onChange: (v: string) => { this.cwd = v; } })
            } else {
              Label({ text: 'URL' })
              Field({ text: this.url, placeholder: 'https://…', mono: true, onChange: (v: string) => { this.url = v; } })
              Label({ text: '请求头' })
              KvEditor({
                items: this.headers,
                keyHint: '名称',
                onAdd: () => { this.seq++; this.headers = this.headers.concat([new KV(this.seq, '', '')]); },
                onRemove: (id: number) => { this.headers = this.headers.filter((x: KV) => x.id !== id); }
              })
            }
            Blank().height(6)
            Card() {
              ToggleRow({ title: '信任，不用确认', isOn: this.trusted, onToggle: (v: boolean) => { this.trusted = v; } })
              ToggleRow({ title: '启用', isOn: this.isEnabled, divider: false, onToggle: (v: boolean) => { this.isEnabled = v; } })
            }
            if (this.error.length > 0) {
              Text(this.error).fontSize(Type.sub).fontColor(theme.c.danger).width('100%')
            }
            Blank().height(10)
            Btn({ label: '保存', loading: this.busy, onTap: () => { this.save(); } })
            if (this.mcpId.length > 0) {
              Btn({ label: '删除', kind: ButtonKind.DANGER, onTap: () => { this.remove(); } })
            }
          }
          .width('100%')
        } else {
          LoadingProgress().width(32).height(32).color(theme.c.text3).margin(40)
        }
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg2)
  }
}

export { Metrics };
