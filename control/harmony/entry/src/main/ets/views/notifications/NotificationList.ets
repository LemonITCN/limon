import { app } from '../../model/AppModel';
import { Notification } from '../../model/Types';
import { formatTime } from '../../core/Format';
import { theme, Type, Metrics } from '../../theme/Theme';
import { Lucide } from '../../theme/Lucide';
import { Icon } from '../../components/Icon';
import { EmptyState, TopBar } from '../../components/Controls';
import { leadingIcon } from '../main/Nav';

function kindIcon(kind: string): string {
  switch (kind) {
    case 'task_done': return Lucide.circleCheck;
    case 'task_failed': return Lucide.circleX;
    case 'confirm': return Lucide.shieldCheck;
    case 'session_error': return Lucide.triangleAlert;
    default: return Lucide.bell;
  }
}

function kindColor(kind: string): string {
  switch (kind) {
    case 'task_done': return theme.c.green;
    case 'task_failed':
    case 'session_error': return theme.c.danger;
    case 'confirm': return theme.c.warning;
    default: return theme.c.text2;
  }
}

/** 通知列表（docs/ui.md 3.8）：未读加粗 + 左侧主色竖条；点进入对应会话并标为已读。 */
@ComponentV2
export struct NotificationListPage {
  @Param isRoot: boolean = true;
  @Local refreshing: boolean = false;

  aboutToAppear(): void {
    app.loadNotifications(true);
  }

  private open(n: Notification): void {
    if (!n.read) {
      app.markRead([n.id], false);
    }
    const sid = n.session_id ?? '';
    if (sid.length > 0) {
      app.openSession(sid);
    }
  }

  @Builder
  readAll() {
    if (app.unread > 0) {
      Text('全部已读').fontSize(Type.body).fontColor(theme.c.accent).padding({ left: 8, right: 8 })
        .onClick(() => { app.markRead([], true); })
    }
  }

  build() {
    Column() {
      TopBar({
        title: '通知',
        leadingIcon: leadingIcon(this.isRoot),
        showBack: !this.isRoot,
        actions: () => { this.readAll(); },
        onBack: () => { app.pop(); },
        onLeading: () => { app.toggleSidebar(); }
      })
      Refresh({ refreshing: this.refreshing }) {
        if (app.notifications.length === 0) {
          Scroll() {
            EmptyState({ icon: Lucide.bell, title: '没有通知' })
          }
          .width('100%')
          .height('100%')
        } else {
          List() {
            ForEach(app.notifications, (n: Notification) => {
              ListItem() {
                Row({ space: 12 }) {
                  Column()
                    .width(3)
                    .height(36)
                    .borderRadius(2)
                    .backgroundColor(n.read ? Color.Transparent : theme.c.brand)
                  Icon({ d: kindIcon(n.kind), iconSize: 20, color: kindColor(n.kind) })
                  Column({ space: 3 }) {
                    Row() {
                      Text(n.title)
                        .fontSize(Type.body)
                        .fontWeight(n.read ? FontWeight.Normal : FontWeight.Bold)
                        .fontColor(theme.c.text)
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                        .layoutWeight(1)
                      Text(formatTime(n.created_at)).fontSize(Type.small).fontColor(theme.c.text3)
                    }
                    .width('100%')
                    if (n.body.length > 0) {
                      Text(n.body).fontSize(Type.sub).fontColor(theme.c.text2).maxLines(3)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                    }
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                }
                .width('100%')
                .padding({ left: 6, right: Metrics.margin, top: 12, bottom: 12 })
                .alignItems(VerticalAlign.Top)
                .onClick(() => this.open(n))
              }
            }, (n: Notification) => n.id + ':' + n.read)
          }
          .width('100%')
          .height('100%')
          .divider({ strokeWidth: 0.5, color: theme.c.separator, startMargin: 50 })
          .onReachEnd(() => {
            if (app.notifications.length >= 50 && app.notifications.length % 50 === 0) {
              app.loadNotifications(false);
            }
          })
        }
      }
      .layoutWeight(1)
      .onRefreshing(async () => {
        this.refreshing = true;
        await app.loadNotifications(true);
        this.refreshing = false;
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg)
  }
}
