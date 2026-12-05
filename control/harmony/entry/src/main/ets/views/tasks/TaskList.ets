import { app, Route } from '../../model/AppModel';
import { Task, TaskInput } from '../../model/Types';
import { enc } from '../../core/Api';
import { describeSchedule, formatDateTime } from '../../core/Format';
import { theme, Type, Metrics } from '../../theme/Theme';
import { Lucide } from '../../theme/Lucide';
import { Icon } from '../../components/Icon';
import { EmptyState, TopBar } from '../../components/Controls';
import { leadingIcon } from '../main/Nav';

export function taskInputOf(t: Task, enabled: boolean): TaskInput {
  const i: TaskInput = {
    name: t.name, workers: t.workers, model: t.model, prompt: t.prompt, permission: t.permission, disabled_mcp: t.disabled_mcp,
    schedule: t.schedule, missed: t.missed, reuse_session: t.reuse_session, notify: t.notify, enabled: enabled
  };
  return i;
}

export function runStatusIcon(status: string): string {
  switch (status) {
    case 'success': return Lucide.circleCheck;
    case 'failed': return Lucide.circleX;
    case 'running': return Lucide.loader;
    default: return Lucide.circleAlert;
  }
}

export function runStatusColor(status: string): string {
  switch (status) {
    case 'success': return theme.c.green;
    case 'failed': return theme.c.danger;
    default: return theme.c.text3;
  }
}

export function runStatusText(status: string): string {
  switch (status) {
    case 'success': return '成功';
    case 'failed': return '失败';
    case 'skipped': return '跳过';
    case 'cancelled': return '已停止';
    case 'running': return '运行中';
    default: return status;
  }
}

/** 定时任务列表（docs/ui.md 3.7）。 */
@ComponentV2
export struct TaskListPage {
  @Param isRoot: boolean = true;
  @Local tasks: Task[] = [];
  @Local loading: boolean = true;
  @Local refreshing: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  private async load(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      this.tasks = await api.get<Task[]>('/api/tasks');
    } catch (e) {
      app.showError(e as Object);
    } finally {
      this.loading = false;
    }
  }

  private async toggle(t: Task, v: boolean): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      await api.put<Object>('/api/tasks/' + enc(t.id), taskInputOf(t, v));
    } catch (e) {
      app.showError(e as Object);
    }
    this.load();
  }

  private workerNames(t: Task): string {
    return t.workers.map((id: string) => app.workerName(id)).join('、');
  }

  @Builder
  newButton() {
    Text('新建').fontSize(Type.body).fontColor(theme.c.accent).padding({ left: 8, right: 8 })
      .onClick(() => { app.push(new Route('task', '')); })
  }

  build() {
    Column() {
      TopBar({
        title: '定时任务',
        leadingIcon: leadingIcon(this.isRoot),
        showBack: !this.isRoot,
        actions: () => { this.newButton(); },
        onBack: () => { app.pop(); },
        onLeading: () => { app.toggleSidebar(); }
      })
      Refresh({ refreshing: this.refreshing }) {
        if (this.tasks.length === 0 && !this.loading) {
          Scroll() {
            EmptyState({ icon: Lucide.calendarClock, title: '还没有定时任务' })
          }
          .width('100%')
          .height('100%')
        } else {
          List() {
            ForEach(this.tasks, (t: Task) => {
              ListItem() {
                Row({ space: 12 }) {
                  Column({ space: 3 }) {
                    Text(t.name).fontSize(Type.body).fontWeight(FontWeight.Medium).fontColor(theme.c.text).maxLines(1)
                    Text(describeSchedule(t.schedule) + (t.workers.length > 0 ? ' · ' + this.workerNames(t) : ''))
                      .fontSize(Type.sub).fontColor(theme.c.text2).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    Row({ space: 6 }) {
                      if (t.last_run !== undefined && t.last_run !== null) {
                        Icon({ d: runStatusIcon(t.last_run.status), iconSize: 13, color: runStatusColor(t.last_run.status) })
                      }
                      if (t.enabled && (t.next_run_at ?? 0) > 0) {
                        Text('下次 ' + formatDateTime(t.next_run_at ?? 0)).fontSize(Type.small).fontColor(theme.c.text3)
                      }
                    }
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: t.enabled })
                    .selectedColor(theme.c.green)
                    .onChange((v: boolean) => {
                      if (v !== t.enabled) {
                        this.toggle(t, v);
                      }
                    })
                }
                .width('100%')
                .padding({ left: Metrics.margin, right: Metrics.margin, top: 12, bottom: 12 })
                .onClick(() => { app.push(new Route('task', t.id)); })
              }
            }, (t: Task) => t.id + ':' + t.enabled + ':' + (t.next_run_at ?? 0) + ':' + t.name)
          }
          .width('100%')
          .height('100%')
          .divider({ strokeWidth: 0.5, color: theme.c.separator, startMargin: Metrics.margin })
        }
      }
      .layoutWeight(1)
      .onRefreshing(async () => {
        this.refreshing = true;
        await this.load();
        this.refreshing = false;
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg)
  }
}
