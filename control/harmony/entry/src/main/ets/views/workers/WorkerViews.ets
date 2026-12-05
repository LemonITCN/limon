import { app, Route } from '../../model/AppModel';
import { McpServer, McpServerInput, WorkerInfo } from '../../model/Types';
import { enc } from '../../core/Api';
import { formatTime, mcpStateText, osIcon, osLabel, permissionOf, workerStatusText } from '../../core/Format';
import { theme, Type, Metrics } from '../../theme/Theme';
import { Lucide } from '../../theme/Lucide';
import { Icon, IconButton } from '../../components/Icon';
import { Btn, Card, EmptyState, PageBody, SectionHeader, StatusDot, TopBar } from '../../components/Controls';
import { leadingIcon } from '../main/Nav';

export function mcpInputOf(m: McpServer, enabled: boolean): McpServerInput {
  const i: McpServerInput = {
    name: m.name, enabled: enabled, trusted: m.trusted, transport: m.transport, command: m.command, args: m.args,
    env: m.env, cwd: m.cwd, url: m.url, headers: m.headers
  };
  return i;
}

export function mcpDotColor(state: string): string {
  if (state === 'connected') {
    return theme.c.green;
  }
  if (state === 'error') {
    return theme.c.danger;
  }
  if (state === 'connecting') {
    return theme.c.warning;
  }
  return theme.c.text3;
}

/** MCP 列表的一行：名字、传输方式、状态点、工具数，右侧启用开关；出错时显示错误原文。 */
@ComponentV2
export struct McpRow {
  @Param @Require m: McpServer;
  @Param editable: boolean = true;
  @Param divider: boolean = true;
  @Event onToggle: (v: boolean) => void = (v: boolean) => {};
  @Event onTap: () => void = () => {};

  build() {
    Column() {
      Row({ space: 10 }) {
        StatusDot({ color: mcpDotColor(this.m.status.state) })
        Column({ space: 2 }) {
          Text(this.m.name).fontSize(Type.body).fontColor(theme.c.text).maxLines(1)
          Text((this.m.transport === 'http' ? 'HTTP' : 'stdio') + ' · ' + mcpStateText(this.m.status.state) + ' · ' + this.m.status.tools.length + ' 个工具')
            .fontSize(Type.small).fontColor(theme.c.text2).maxLines(1)
          if (this.m.status.state === 'error' && this.m.status.error.length > 0) {
            Text(this.m.status.error).fontSize(Type.small).fontColor(theme.c.danger).maxLines(4).copyOption(CopyOptions.LocalDevice)
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        if (this.editable) {
          Toggle({ type: ToggleType.Switch, isOn: this.m.enabled })
            .selectedColor(theme.c.green)
            .onChange((v: boolean) => {
              if (v !== this.m.enabled) {
                this.onToggle(v);
              }
            })
        }
      }
      .width('100%')
      .padding({ left: Metrics.margin, right: Metrics.margin, top: 10, bottom: 10 })
      if (this.divider) {
        Divider().strokeWidth(0.5).color(theme.c.separator).margin({ left: Metrics.margin })
      }
    }
    .onClick(() => this.onTap())
  }
}

/** Worker 列表（docs/ui.md 3.3）。 */
@ComponentV2
export struct WorkerListPage {
  @Param isRoot: boolean = true;
  @Local refreshing: boolean = false;

  aboutToAppear(): void {
    app.loadWorkers();
  }

  build() {
    Column() {
      TopBar({ title: 'Worker', leadingIcon: leadingIcon(this.isRoot), showBack: !this.isRoot, onBack: () => { app.pop(); }, onLeading: () => { app.toggleSidebar(); } })
      Refresh({ refreshing: this.refreshing }) {
        if (app.workers.length === 0) {
          Scroll() {
            EmptyState({ icon: Lucide.monitor, title: '没有分配给你的 Worker', message: '请联系管理员分配' })
          }
          .width('100%')
          .height('100%')
        } else {
          List() {
            ForEach(app.workers, (w: WorkerInfo) => {
              ListItem() {
                Row({ space: 12 }) {
                  Icon({ d: osIcon(w.os), iconSize: 26, color: w.online ? theme.c.text : theme.c.text3 })
                  Column({ space: 3 }) {
                    Text(w.name).fontSize(Type.body).fontWeight(FontWeight.Medium).fontColor(theme.c.text).maxLines(1)
                    Row({ space: 5 }) {
                      StatusDot({ color: w.online ? theme.c.green : theme.c.text3, dotSize: 7 })
                      Text(workerStatusText(w)).fontSize(Type.sub).fontColor(theme.c.text2)
                    }
                    Text(osLabel(w.os) + ' · ' + w.hostname).fontSize(Type.small).fontColor(theme.c.text3).maxLines(1)
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  if (w.mcp_count > 0) {
                    Row({ space: 3 }) {
                      Icon({ d: Lucide.puzzle, iconSize: 14, color: theme.c.text2 })
                      Text(String(w.mcp_count)).fontSize(Type.sub).fontColor(theme.c.text2)
                    }
                  }
                  Icon({ d: Lucide.chevronRight, iconSize: 16, color: theme.c.text3 })
                }
                .width('100%')
                .padding({ left: Metrics.margin, right: Metrics.margin, top: 12, bottom: 12 })
                .onClick(() => { app.push(new Route('worker', w.id)); })
              }
            }, (w: WorkerInfo) => w.id + ':' + w.online + ':' + w.name + ':' + w.mcp_count + ':' + w.last_seen)
          }
          .width('100%')
          .height('100%')
          .divider({ strokeWidth: 0.5, color: theme.c.separator, startMargin: 54 })
        }
      }
      .layoutWeight(1)
      .onRefreshing(async () => {
        this.refreshing = true;
        await app.loadWorkers();
        this.refreshing = false;
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg)
  }
}

/** Worker 详情（docs/ui.md 3.4）：信息、用它开新会话、这台的 MCP。 */
@ComponentV2
export struct WorkerDetailPage {
  @Param workerId: string = '';
  @Param isRoot: boolean = false;
  @Local mcp: McpServer[] = [];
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
      this.mcp = await api.get<McpServer[]>('/api/workers/' + enc(this.workerId) + '/mcp');
    } catch (e) {
      app.showError(e as Object);
    } finally {
      this.loading = false;
    }
  }

  private async toggle(m: McpServer, v: boolean): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      await api.put<Object>('/api/workers/' + enc(this.workerId) + '/mcp/' + enc(m.id), mcpInputOf(m, v));
      this.load();
    } catch (e) {
      app.showError(e as Object);
      this.load();
    }
  }

  @Builder
  info(label: string, value: string) {
    Row() {
      Text(label).fontSize(Type.body).fontColor(theme.c.text2).width(96)
      Text(value).fontSize(Type.body).fontColor(theme.c.text).layoutWeight(1).textAlign(TextAlign.End).maxLines(2)
        .copyOption(CopyOptions.LocalDevice)
    }
    .width('100%')
    .padding({ left: Metrics.margin, right: Metrics.margin, top: 12, bottom: 12 })
  }

  @Builder
  addButton() {
    Text('新增').fontSize(Type.sub).fontColor(theme.c.accent)
      .onClick(() => { app.push(new Route('mcpEdit', '', 'worker:' + this.workerId)); })
  }

  build() {
    Column() {
      TopBar({
        title: app.workerById(this.workerId)?.name ?? 'Worker',
        showBack: !this.isRoot || app.compact,
        onBack: () => { app.pop(); }
      })
      PageBody() {
        if (app.workerById(this.workerId) !== undefined) {
          SectionHeader({ text: '信息' })
          Card() {
            this.info('状态', workerStatusText(app.workerById(this.workerId) as WorkerInfo))
            this.info('主机名', app.workerById(this.workerId)?.hostname ?? '')
            this.info('系统', osLabel(app.workerById(this.workerId)?.os ?? '') + ' / ' + (app.workerById(this.workerId)?.arch ?? ''))
            this.info('版本', app.workerById(this.workerId)?.version ?? '')
            this.info('图形界面', app.workerById(this.workerId)?.has_gui === true ? '有' : '无')
            this.info('权限上限', permissionOf(app.workerById(this.workerId)?.max_permission ?? 'full').label)
            if ((app.workerById(this.workerId)?.last_seen ?? 0) > 0) {
              this.info('最后在线', formatTime(app.workerById(this.workerId)?.last_seen ?? 0))
            }
          }
          Blank().height(14)
          Btn({ label: '用它开新会话', icon: Lucide.squarePen, onTap: () => { app.newSession(this.workerId); } })
        }
        SectionHeader({ text: 'MCP 服务器', trailing: () => { this.addButton(); } })
        Card() {
          if (this.loading) {
            LoadingProgress().width(28).height(28).color(theme.c.text3).margin(16)
          } else if (this.mcp.length === 0) {
            Text('还没有 MCP').fontSize(Type.body).fontColor(theme.c.text2).padding(16)
          } else {
            ForEach(this.mcp, (m: McpServer, i: number) => {
              McpRow({
                m: m,
                divider: i < this.mcp.length - 1,
                onToggle: (v: boolean) => { this.toggle(m, v); },
                onTap: () => { app.push(new Route('mcpEdit', m.id, 'worker:' + this.workerId)); }
              })
            }, (m: McpServer) => m.id + ':' + m.enabled + ':' + m.status.state + ':' + m.status.tools.length + ':' + m.name)
          }
        }
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg2)
  }
}

export { IconButton };
