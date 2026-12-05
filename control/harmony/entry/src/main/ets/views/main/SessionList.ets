import { app, Route } from '../../model/AppModel';
import { PatchPinned, PatchTitle, Session, WorkerInfo } from '../../model/Types';
import { enc } from '../../core/Api';
import { formatTime, dayGroup, osIcon, shortName } from '../../core/Format';
import { theme, Type, Metrics } from '../../theme/Theme';
import { Lucide } from '../../theme/Lucide';
import { AgentBadge, Icon, IconButton, Mascot } from '../../components/Icon';
import { agentColorHex, agentIconPath } from '../../theme/AgentStyle';
import { EmptyState, StatusDot, TopBar } from '../../components/Controls';
import { askText, confirmDialog } from '../../components/Dialogs';

/** 会话操作：置顶、重命名、删除。 */
export async function togglePin(s: Session): Promise<void> {
  const api = app.api;
  if (api === null) {
    return;
  }
  try {
    const body: PatchPinned = { pinned: !s.pinned };
    const r = await api.patch<Session>('/api/sessions/' + enc(s.id), body);
    if (r !== undefined && r.id !== undefined) {
      app.upsertSession(r);
    } else {
      app.loadSessions(true);
    }
  } catch (e) {
    app.showError(e as Object);
  }
}

export async function renameSession(s: Session): Promise<void> {
  const api = app.api;
  if (api === null) {
    return;
  }
  const title = await askText('重命名', s.title, '会话标题');
  if (title === null || title.length === 0 || title === s.title) {
    return;
  }
  try {
    const body: PatchTitle = { title: title };
    const r = await api.patch<Session>('/api/sessions/' + enc(s.id), body);
    if (r !== undefined && r.id !== undefined) {
      app.upsertSession(r);
    } else {
      app.loadSessions(true);
    }
  } catch (e) {
    app.showError(e as Object);
  }
}

export async function deleteSession(s: Session): Promise<void> {
  const ok = await confirmDialog('删除会话', '「' + (s.title.length > 0 ? s.title : '新会话') + '」的消息与附件会一起删除，不能恢复。', '删除', true);
  if (ok) {
    await app.deleteSession(s.id);
  }
}

/** 会话列表的一行（docs/ui.md 3.5）。 */
@ComponentV2
export struct SessionRow {
  @Param @Require s: Session;
  @Param selected: boolean = false;
  @Param dense: boolean = false;

  private workerTags(): WorkerInfo[] {
    const out: WorkerInfo[] = [];
    for (const id of this.s.workers) {
      const w = app.workerById(id);
      if (w !== undefined) {
        out.push(w);
      }
    }
    return out;
  }

  @Builder
  statusMark() {
    if (this.s.status === 'running') {
      LoadingProgress().width(14).height(14).color(theme.c.text2)
    } else if (this.s.status === 'waiting_confirm') {
      StatusDot({ color: theme.c.warning })
    } else if (this.s.status === 'error') {
      StatusDot({ color: theme.c.danger })
    }
  }

  build() {
    Column({ space: 3 }) {
      Row({ space: 6 }) {
        if (this.s.pinned) {
          Icon({ d: Lucide.pin, iconSize: 13, color: theme.c.text3 })
        }
        if (this.s.source === 'task') {
          Icon({ d: Lucide.clock, iconSize: 13, color: theme.c.text3 })
        }
        if ((this.s.agent_id ?? '').length === 0) {
          // 默认智能体 Limon：柠檬宝宝（透明底，比色块大一点才显得一样大）
          Mascot({ mascotSize: 18 })
        } else if (app.agentById(this.s.agent_id) !== undefined) {
          AgentBadge({ d: agentIconPath(app.agentById(this.s.agent_id)?.icon ?? ''), tint: agentColorHex(app.agentById(this.s.agent_id)?.color ?? ''), badgeSize: 16 })
        }
        Text(this.s.title.length > 0 ? this.s.title : '新会话')
          .fontSize(Type.body)
          .fontWeight(FontWeight.Medium)
          .fontColor(theme.c.text)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        this.statusMark()
        Text(formatTime(this.s.updated_at)).fontSize(Type.small).fontColor(theme.c.text3)
      }
      .width('100%')
      Row({ space: 4 }) {
        ForEach(this.workerTags().slice(0, 2), (w: WorkerInfo) => {
          Row({ space: 2 }) {
            Icon({ d: osIcon(w.os), iconSize: 12, color: theme.c.text2 })
            Text(shortName(w.name)).fontSize(Type.small).fontColor(theme.c.text2).maxLines(1)
          }
        }, (w: WorkerInfo) => w.id)
        if (this.s.workers.length > 2) {
          Text('+' + (this.s.workers.length - 2)).fontSize(Type.small).fontColor(theme.c.text2)
        }
        Text(this.s.last_message_preview)
          .fontSize(Type.sub)
          .fontColor(theme.c.text2)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: this.dense ? 12 : Metrics.margin, right: this.dense ? 12 : Metrics.margin, top: 10, bottom: 10 })
    .borderRadius(this.dense ? Metrics.controlRadius : 0)
    .backgroundColor(this.selected ? theme.c.selected : Color.Transparent)
  }
}

/** 侧滑 / 长按菜单。 */
@Builder
export function sessionMenu(s: Session) {
  Menu() {
    MenuItem({ content: s.pinned ? '取消置顶' : '置顶' }).onClick(() => { togglePin(s); })
    MenuItem({ content: '重命名' }).onClick(() => { renameSession(s); })
    MenuItem({ content: '删除' }).onClick(() => { deleteSession(s); })
  }
}

/** 手机：对话标签首页（会话列表）。 */
@ComponentV2
export struct SessionListPage {
  @Local refreshing: boolean = false;

  @Builder
  swipeActions(s: Session) {
    Row() {
      this.swipeBtn(s.pinned ? '取消置顶' : '置顶', Lucide.pin, theme.c.warning, () => { togglePin(s); })
      this.swipeBtn('重命名', Lucide.pencil, '#6B7280', () => { renameSession(s); })
      this.swipeBtn('删除', Lucide.trash, theme.c.danger, () => { deleteSession(s); })
    }
    .height('100%')
  }

  @Builder
  swipeBtn(label: string, icon: string, color: string, action: () => void) {
    Column({ space: 4 }) {
      Icon({ d: icon, iconSize: 18, color: Color.White })
      Text(label).fontSize(Type.small).fontColor(Color.White)
    }
    .width(72)
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(color)
    .onClick(action)
  }

  @Builder
  newButton() {
    IconButton({ d: Lucide.squarePen, onTap: () => { app.newSession(); } })
  }

  build() {
    Column() {
      TopBar({ title: '对话', actions: () => { this.newButton(); } })
      Refresh({ refreshing: this.refreshing }) {
        if (app.sessions.length === 0 && !app.sessionsLoading) {
          Scroll() {
            EmptyState({ title: '还没有会话' })
          }
          .width('100%')
          .height('100%')
        } else {
          List() {
            ForEach(app.sessions, (s: Session) => {
              ListItem() {
                SessionRow({ s: s })
                  .onClick(() => { app.openSession(s.id); })
              }
              .swipeAction({ end: { builder: () => { this.swipeActions(s); } } })
            }, (s: Session) => s.id + ':' + s.updated_at + ':' + s.status + ':' + s.pinned + ':' + s.title)
            if (app.sessionsHasMore) {
              ListItem() {
                LoadingProgress().width(24).height(24).color(theme.c.text3)
              }
              .width('100%')
              .padding(12)
            }
          }
          .width('100%')
          .height('100%')
          .divider({ strokeWidth: 0.5, color: theme.c.separator, startMargin: Metrics.margin })
          .onReachEnd(() => {
            if (app.sessionsHasMore && !app.sessionsLoading) {
              app.loadSessions(false);
            }
          })
        }
      }
      .layoutWeight(1)
      .onRefreshing(async () => {
        this.refreshing = true;
        await app.loadSessions(true);
        this.refreshing = false;
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg)
  }
}

export class SessionGroup {
  title: string;
  items: Session[];

  constructor(title: string, items: Session[]) {
    this.title = title;
    this.items = items;
  }
}

/** 侧边栏用：置顶在前，其余按今天 / 昨天 / 7 天内 / 更早分组。 */
export function groupSessions(list: Session[]): SessionGroup[] {
  const groups: SessionGroup[] = [];
  const pinned = list.filter((s: Session) => s.pinned);
  if (pinned.length > 0) {
    groups.push(new SessionGroup('置顶', pinned));
  }
  for (const s of list) {
    if (s.pinned) {
      continue;
    }
    const g = dayGroup(s.updated_at);
    let grp = groups.find((x: SessionGroup) => x.title === g);
    if (grp === undefined) {
      grp = new SessionGroup(g, []);
      groups.push(grp);
    }
    grp.items.push(s);
  }
  return groups;
}

export { Route };
