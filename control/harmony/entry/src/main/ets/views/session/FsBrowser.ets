import { app } from '../../model/AppModel';
import { FileRef, FsEntry, FsListing, WorkerInfo } from '../../model/Types';
import { enc, errorText } from '../../core/Api';
import { formatBytes, formatTime, osIcon } from '../../core/Format';
import { theme, Type, Metrics } from '../../theme/Theme';
import { Lucide } from '../../theme/Lucide';
import { Icon, IconButton } from '../../components/Icon';
import { Btn, ButtonKind, StatusDot } from '../../components/Controls';

/**
 * worker 文件浏览器（docs/ui.md 6.2）：先选电脑（只列在线的，会话已引用的在前）→ 驱动器 → 逐级进入；
 * 多选文件和文件夹，或「选择当前文件夹」，选中的作为引用（refs）交给会话页。
 */
@ComponentV2
export struct FsBrowser {
  /** 会话已引用的 worker（排在前面） */
  @Param preferred: string[] = [];
  @Event onPick: (refs: FileRef[]) => void = (refs: FileRef[]) => {};
  @Event onClose: () => void = () => {};
  @Local workerId: string = '';
  @Local listing: FsListing | null = null;
  @Local loading: boolean = false;
  @Local error: string = '';
  @Local selected: FsEntry[] = [];

  private onlineWorkers(): WorkerInfo[] {
    const list = app.workers.filter((w: WorkerInfo) => w.online);
    return list.sort((a: WorkerInfo, b: WorkerInfo) => {
      const pa = this.preferred.includes(a.id) ? 0 : 1;
      const pb = this.preferred.includes(b.id) ? 0 : 1;
      return pa !== pb ? pa - pb : a.name.localeCompare(b.name);
    });
  }

  private async open(path: string): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    this.loading = true;
    this.error = '';
    try {
      const l = await api.get<FsListing>('/api/workers/' + enc(this.workerId) + '/fs?path=' + enc(path));
      // 文件夹在前；驱动器列表里主目录在最前
      l.entries.sort((a: FsEntry, b: FsEntry) => {
        if (l.path.length === 0) {
          const ha = a.path === l.home ? 0 : 1;
          const hb = b.path === l.home ? 0 : 1;
          if (ha !== hb) {
            return ha - hb;
          }
        }
        if (a.is_dir !== b.is_dir) {
          return a.is_dir ? -1 : 1;
        }
        return a.name.localeCompare(b.name);
      });
      this.listing = l;
    } catch (e) {
      this.error = errorText(e as Object);
    } finally {
      this.loading = false;
    }
  }

  private isSelected(e: FsEntry): boolean {
    return this.selected.some((x: FsEntry) => x.path === e.path);
  }

  private toggle(e: FsEntry): void {
    this.selected = this.isSelected(e) ? this.selected.filter((x: FsEntry) => x.path !== e.path) : this.selected.concat([e]);
  }

  private done(extra: FsEntry | null): void {
    const list = extra !== null && !this.isSelected(extra) ? this.selected.concat([extra]) : this.selected;
    const refs = list.map((e: FsEntry) => {
      const r: FileRef = { worker_id: this.workerId, path: e.path, is_dir: e.is_dir };
      return r;
    });
    this.onPick(refs);
  }

  private back(): void {
    const l = this.listing;
    if (l === null || l.path.length === 0) {
      this.workerId = '';
      this.listing = null;
      this.selected = [];
      return;
    }
    this.open(l.parent ?? '');
  }

  /** 面包屑：路径按分隔符拆开，点哪段进哪段。 */
  private crumbs(): string[][] {
    const l = this.listing;
    if (l === null || l.path.length === 0) {
      return [];
    }
    const sep = l.path.includes('\\') ? '\\' : '/';
    const parts = l.path.split(sep).filter((x: string) => x.length > 0);
    const out: string[][] = [];
    let acc = l.path.startsWith('/') ? '' : '';
    for (let i = 0; i < parts.length; i++) {
      if (i === 0 && sep === '\\') {
        acc = parts[0] + '\\';
      } else if (sep === '/') {
        acc = acc + '/' + parts[i];
      } else {
        acc = acc + (acc.endsWith('\\') ? '' : '\\') + parts[i];
      }
      out.push([parts[i], acc]);
    }
    return out;
  }

  @Builder
  workerList() {
    Column() {
      Text('选择电脑').fontSize(Type.title).fontWeight(FontWeight.Medium).fontColor(theme.c.text)
        .width('100%').padding({ left: 16, top: 4, bottom: 8 })
      if (this.onlineWorkers().length === 0) {
        Text('没有在线的电脑').fontSize(Type.body).fontColor(theme.c.text2).padding(24)
      }
      List() {
        ForEach(this.onlineWorkers(), (w: WorkerInfo) => {
          ListItem() {
            Row({ space: 12 }) {
              Icon({ d: osIcon(w.os), iconSize: 22, color: theme.c.text2 })
              Column({ space: 2 }) {
                Text(w.name).fontSize(Type.body).fontColor(theme.c.text)
                Text(w.hostname).fontSize(Type.small).fontColor(theme.c.text3)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              if (this.preferred.includes(w.id)) {
                Text('已引用').fontSize(Type.small).fontColor(theme.c.text2)
              }
              StatusDot({ color: theme.c.green, dotSize: 7 })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 12, bottom: 12 })
            .onClick(() => {
              this.workerId = w.id;
              this.open('');
            })
          }
        }, (w: WorkerInfo) => w.id)
      }
      .layoutWeight(1)
      .divider({ strokeWidth: 0.5, color: theme.c.separator, startMargin: 50 })
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  entryRow(e: FsEntry) {
    Row({ space: 10 }) {
      Checkbox().select(this.isSelected(e)).selectedColor(theme.c.accent).width(20).height(20)
        .onChange((v: boolean) => {
          if (v !== this.isSelected(e)) {
            this.toggle(e);
          }
        })
      Icon({ d: e.is_drive ? Lucide.hardDrive : (e.is_dir ? Lucide.folder : Lucide.file), iconSize: 20, color: e.is_dir ? theme.c.accent : theme.c.text2 })
      Column({ space: 2 }) {
        Text(e.name.length > 0 ? e.name : e.path).fontSize(Type.body).fontColor(theme.c.text).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (!e.is_dir || e.modified > 0) {
          Text((e.is_dir ? '' : formatBytes(e.size) + (e.modified > 0 ? ' · ' : '')) + (e.modified > 0 ? formatTime(e.modified) : ''))
            .fontSize(Type.small).fontColor(theme.c.text3)
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      if (e.is_dir) {
        Icon({ d: Lucide.chevronRight, iconSize: 16, color: theme.c.text3 })
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 10, bottom: 10 })
    .onClick(() => {
      if (e.is_dir) {
        this.open(e.path);
      } else {
        this.toggle(e);
      }
    })
  }

  @Builder
  browser() {
    Column() {
      Row({ space: 4 }) {
        IconButton({ d: Lucide.chevronLeft, btnSize: 36, onTap: () => this.back() })
        Scroll() {
          Row({ space: 2 }) {
            Text(app.workerName(this.workerId)).fontSize(Type.sub).fontColor(theme.c.accent)
              .onClick(() => { this.open(''); })
            ForEach(this.crumbs(), (c: string[]) => {
              Text('/').fontSize(Type.sub).fontColor(theme.c.text3)
              Text(c[0]).fontSize(Type.sub).fontColor(theme.c.text).onClick(() => { this.open(c[1]); })
            }, (c: string[]) => c[1])
          }
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 8, right: 12 })
      if (this.loading) {
        LoadingProgress().width(28).height(28).color(theme.c.text3).margin(24)
      } else if (this.error.length > 0) {
        Text(this.error).fontSize(Type.sub).fontColor(theme.c.danger).padding(16)
      } else if (this.listing !== null) {
        List() {
          ForEach(this.listing.entries, (e: FsEntry) => {
            ListItem() {
              this.entryRow(e)
            }
          }, (e: FsEntry) => e.path + this.isSelected(e))
          if (this.listing.truncated) {
            ListItem() {
              Text('只显示了前一部分').fontSize(Type.small).fontColor(theme.c.text3).padding(12)
            }
          }
        }
        .layoutWeight(1)
        .divider({ strokeWidth: 0.5, color: theme.c.separator, startMargin: 76 })
      }
      Row({ space: 10 }) {
        if (this.listing !== null && this.listing.path.length > 0) {
          Btn({ label: '选择当前文件夹', kind: ButtonKind.SECONDARY, full: false, small: true, onTap: () => {
            const l = this.listing;
            if (l !== null) {
              const cur: FsEntry = { name: l.path, path: l.path, is_dir: true, size: 0, modified: 0, is_drive: false };
              this.done(cur);
            }
          } })
        }
        Blank()
        Btn({ label: this.selected.length > 0 ? '引用（' + this.selected.length + '）' : '引用', full: false, small: true,
          active: this.selected.length > 0, onTap: () => this.done(null) })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 8, bottom: 12 })
      .border({ width: { top: 0.5 }, color: theme.c.separator })
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Column() {
      if (this.workerId.length === 0) {
        this.workerList()
      } else {
        this.browser()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(theme.c.bg)
  }
}

export { Metrics };
