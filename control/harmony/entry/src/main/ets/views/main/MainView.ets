import { app, Route, Tab } from '../../model/AppModel';
import { Session } from '../../model/Types';
import { theme, Type, Metrics } from '../../theme/Theme';
import { Lucide } from '../../theme/Lucide';
import { Icon, IconButton } from '../../components/Icon';
import { CountBadge, Btn, EmptyState } from '../../components/Controls';
import { SessionListPage, SessionRow, SessionGroup, groupSessions, sessionMenu } from './SessionList';
import { SessionView } from '../session/SessionView';
import { WorkerListPage, WorkerDetailPage } from '../workers/WorkerViews';
import { McpEditPage } from '../workers/McpEdit';
import { TaskListPage } from '../tasks/TaskList';
import { TaskEditPage } from '../tasks/TaskEdit';
import { NotificationListPage } from '../notifications/NotificationList';
import { SettingsHomePage, SettingsSubPage } from '../settings/SettingsViews';
import { AgentEditPage, MemoryEditPage, SkillEditPage } from '../settings/PlatformViews';

class TabDef {
  label: string;
  icon: string;
  tab: number;

  constructor(label: string, icon: string, tab: number) {
    this.label = label;
    this.icon = icon;
    this.tab = tab;
  }
}

const TABS: TabDef[] = [
  new TabDef('对话', Lucide.messageSquare, Tab.CHAT),
  new TabDef('Worker', Lucide.monitor, Tab.WORKERS),
  new TabDef('任务', Lucide.calendarClock, Tab.TASKS),
  new TabDef('通知', Lucide.bell, Tab.NOTIFICATIONS),
  new TabDef('设置', Lucide.settings, Tab.SETTINGS),
];

/** 某个路由对应的页面。isRoot：导航栈的第一页（手机不显示返回，宽屏显示侧边栏按钮）。 */
@ComponentV2
export struct RouteView {
  @Param @Require route: Route;
  @Param isRoot: boolean = false;

  build() {
    if (this.route.kind === 'sessions') {
      SessionListPage()
    } else if (this.route.kind === 'session') {
      SessionView({ sessionId: this.route.id, presetWorkers: this.route.arg, presetAgent: this.route.extra, isRoot: this.isRoot })
    } else if (this.route.kind === 'workers') {
      WorkerListPage({ isRoot: this.isRoot })
    } else if (this.route.kind === 'worker') {
      WorkerDetailPage({ workerId: this.route.id, isRoot: this.isRoot })
    } else if (this.route.kind === 'mcpEdit') {
      McpEditPage({ mcpId: this.route.id, owner: this.route.arg })
    } else if (this.route.kind === 'tasks') {
      TaskListPage({ isRoot: this.isRoot })
    } else if (this.route.kind === 'task') {
      TaskEditPage({ taskId: this.route.id })
    } else if (this.route.kind === 'notifications') {
      NotificationListPage({ isRoot: this.isRoot })
    } else if (this.route.kind === 'settings') {
      SettingsHomePage({ isRoot: this.isRoot })
    } else if (this.route.kind === 'settingsPage') {
      SettingsSubPage({ page: this.route.arg })
    } else if (this.route.kind === 'agentEdit') {
      AgentEditPage({ agentId: this.route.id })
    } else if (this.route.kind === 'skillEdit') {
      SkillEditPage({ skillId: this.route.id })
    } else if (this.route.kind === 'memoryEdit') {
      MemoryEditPage({ memoryId: this.route.id })
    }
  }
}

/** 显示一个导航栈的栈顶页（按路由 key 重建页面）。 */
@ComponentV2
export struct StackView {
  @Param @Require stack: Route[];

  build() {
    Stack() {
      ForEach([this.stack[this.stack.length - 1]], (r: Route) => {
        RouteView({ route: r, isRoot: this.stack.length <= 1 })
      }, (r: Route) => r.key)
    }
    .width('100%')
    .height('100%')
  }
}

/**
 * 主界面。手机（< 600）：底部五个标签，每个标签一个导航栈；会话页隐藏标签栏。
 * 平板 / 宽屏：左侧边栏（280，可收起）+ 右侧主区；600–1000 侧边栏默认收起、展开为浮层（docs/ui.md 2）。
 */
@ComponentV2
export struct MainView {
  @Builder
  tabBar() {
    Row() {
      ForEach(TABS, (t: TabDef) => {
        Column({ space: 2 }) {
          Stack({ alignContent: Alignment.TopEnd }) {
            Icon({ d: t.icon, iconSize: 22, color: app.tab === t.tab ? theme.c.accent : theme.c.text2 })
              .margin({ left: 8, right: 8, top: 2 })
            if (t.tab === Tab.NOTIFICATIONS) {
              CountBadge({ count: app.unread })
            }
          }
          Text(t.label)
            .fontSize(10)
            .fontWeight(app.tab === t.tab ? FontWeight.Medium : FontWeight.Normal)
            .fontColor(app.tab === t.tab ? theme.c.accent : theme.c.text2)
        }
        .layoutWeight(1)
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .onClick(() => app.goRoot(t.tab))
      }, (t: TabDef) => t.label)
    }
    .width('100%')
    .height(56)
    .backgroundColor(theme.c.bg)
    .border({ width: { top: 0.5 }, color: theme.c.separator })
  }

  private hideTabBar(): boolean {
    const s = app.stacks[app.tab];
    return s[s.length - 1].kind === 'session';
  }

  @Builder
  phone() {
    Column() {
      Stack() {
        ForEach(TABS, (t: TabDef) => {
          StackView({ stack: app.stacks[t.tab] })
            .visibility(app.tab === t.tab ? Visibility.Visible : Visibility.None)
        }, (t: TabDef) => 'tab' + t.tab)
      }
      .layoutWeight(1)
      .width('100%')
      if (!this.hideTabBar()) {
        this.tabBar()
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  tablet() {
    Stack({ alignContent: Alignment.Start }) {
      Row() {
        if (app.wide && !app.sidebarCollapsed) {
          Sidebar()
            .width(Metrics.sidebarWidth)
            .height('100%')
            .border({ width: { right: 0.5 }, color: theme.c.separator })
        }
        Stack() {
          StackView({ stack: app.mainStack })
        }
        .layoutWeight(1)
        .height('100%')
      }
      .width('100%')
      .height('100%')
      if (!app.wide && app.sidebarOverlay) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(theme.c.scrim)
          .onClick(() => { app.sidebarOverlay = false; })
          .transition(TransitionEffect.OPACITY.animation({ duration: 200 }))
        Sidebar()
          .width(Metrics.sidebarWidth)
          .height('100%')
          .shadow({ radius: 24, color: theme.c.shadow })
          .transition(TransitionEffect.translate({ x: -Metrics.sidebarWidth }).animation({ duration: 220 }))
      }
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Stack() {
      if (app.compact) {
        this.phone()
      } else {
        this.tablet()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg)
  }
}

/** 平板 / 宽屏的左侧边栏：新会话、分组的会话列表、底部四个入口。 */
@ComponentV2
struct Sidebar {
  private currentSessionId(): string {
    const top = app.mainStack[app.mainStack.length - 1];
    return top.kind === 'session' ? top.id : '';
  }

  @Builder
  entry(label: string, icon: string, tab: number, badge: number) {
    Row({ space: 12 }) {
      Icon({ d: icon, iconSize: 20, color: app.tab === tab ? theme.c.accent : theme.c.text2 })
      Text(label).fontSize(Type.body).fontColor(theme.c.text).layoutWeight(1)
      CountBadge({ count: badge })
    }
    .width('100%')
    .height(44)
    .padding({ left: 12, right: 12 })
    .borderRadius(Metrics.controlRadius)
    .backgroundColor(app.tab === tab ? theme.c.selected : Color.Transparent)
    .onClick(() => app.goRoot(tab))
  }

  build() {
    Column() {
      Row({ space: 8 }) {
        Btn({ label: '新会话', icon: Lucide.squarePen, full: false, small: true, onTap: () => { app.newSession(); } })
          .layoutWeight(1)
        IconButton({ d: Lucide.panelLeft, onTap: () => { app.toggleSidebar(); } })
      }
      .width('100%')
      .padding({ left: 12, right: 8, top: 8, bottom: 8 })
      List({ space: 2 }) {
        if (app.sessions.length === 0 && !app.sessionsLoading) {
          ListItem() {
            EmptyState({ title: '还没有会话' })
          }
        }
        ForEach(groupSessions(app.sessions), (g: SessionGroup) => {
          ListItemGroup({ header: this.groupHeader(g.title) }) {
            ForEach(g.items, (s: Session) => {
              ListItem() {
                SessionRow({ s: s, selected: s.id === this.currentSessionId(), dense: true })
                  .onClick(() => { app.openSession(s.id); })
              }
              .bindContextMenu(() => { sessionMenu(s); }, ResponseType.LongPress)
            }, (s: Session) => s.id + ':' + s.updated_at + ':' + s.status + ':' + s.pinned + ':' + s.title)
          }
        }, (g: SessionGroup) => g.title + g.items.length)
      }
      .layoutWeight(1)
      .width('100%')
      .padding({ left: 8, right: 8 })
      .scrollBar(BarState.Auto)
      .onReachEnd(() => {
        if (app.sessionsHasMore && !app.sessionsLoading) {
          app.loadSessions(false);
        }
      })
      Column({ space: 2 }) {
        this.entry('Worker', Lucide.monitor, Tab.WORKERS, 0)
        this.entry('定时任务', Lucide.calendarClock, Tab.TASKS, 0)
        this.entry('通知', Lucide.bell, Tab.NOTIFICATIONS, app.unread)
        this.entry('设置', Lucide.settings, Tab.SETTINGS, 0)
      }
      .width('100%')
      .padding(8)
      .border({ width: { top: 0.5 }, color: theme.c.separator })
    }
    .height('100%')
    .backgroundColor(theme.c.bg2)
  }

  @Builder
  groupHeader(title: string) {
    Text(title)
      .fontSize(Type.small)
      .fontColor(theme.c.text3)
      .padding({ left: 12, top: 12, bottom: 4 })
      .width('100%')
      .backgroundColor(theme.c.bg2)
  }
}

