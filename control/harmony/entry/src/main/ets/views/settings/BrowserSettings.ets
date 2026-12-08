import { app, Route } from '../../model/AppModel';
import { SavedCredential } from '../../model/Types';
import { enc } from '../../core/Api';
import { formatTime } from '../../core/Format';
import { theme, Type, Metrics } from '../../theme/Theme';
import { Lucide } from '../../theme/Lucide';
import { Icon, IconButton } from '../../components/Icon';
import { Card, EmptyState, NavRow, SectionHeader, ToggleRow } from '../../components/Controls';
import { confirmDialog } from '../../components/Dialogs';
import { browser } from '../../browser/BrowserModel';

/** 设置 > 内置浏览器：本机开关、清除数据、「一直允许」的网站。 */
@ComponentV2
export struct BrowserSettingsPage {
  aboutToAppear(): void {
    browser.loadPrefs();
  }

  private async clear(): Promise<void> {
    if (await confirmDialog('清除内置浏览器数据', '会清除 Cookie、缓存和网站登录状态。', '清除', true)) {
      browser.clearData();
      app.showToast('已清除');
    }
  }

  build() {
    Column() {
      Blank().height(16)
      Card() {
        ToggleRow({
          title: '内置浏览器',
          icon: Lucide.globe,
          isOn: browser.enabled,
          divider: false,
          onToggle: (v: boolean) => { browser.setEnabled(v); }
        })
      }
      SectionHeader({ text: '已允许的网站' })
      Card() {
        if (browser.alwaysSites.length === 0) {
          Text('没有').fontSize(Type.body).fontColor(theme.c.text3)
            .width('100%').height(Metrics.rowHeight).padding({ left: Metrics.margin })
        }
        ForEach(browser.alwaysSites, (site: string, i: number) => {
          Column() {
            Row({ space: 12 }) {
              Icon({ d: Lucide.globe, iconSize: 20, color: theme.c.text2 })
              Text(site).fontSize(Type.body).fontColor(theme.c.text).layoutWeight(1).maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              IconButton({ d: Lucide.trash, iconSize: 18, btnSize: 36, color: theme.c.text2, onTap: () => { browser.removeAlwaysSite(site); } })
            }
            .width('100%')
            .height(Metrics.rowHeight)
            .padding({ left: Metrics.margin, right: 8 })
            if (i < browser.alwaysSites.length - 1) {
              Divider().strokeWidth(0.5).color(theme.c.separator).margin({ left: 48 })
            }
          }
        }, (site: string, i: number) => site + ':' + i + ':' + browser.alwaysSites.length)
      }
      Blank().height(20)
      Card() {
        NavRow({ title: '已保存的网站密码', icon: Lucide.keyRound, divider: false, onTap: () => { app.push(new Route('settingsPage', '', 'credentials')); } })
      }
      Blank().height(20)
      Card() {
        NavRow({ title: '清除内置浏览器数据', icon: Lucide.trash, danger: true, chevron: false, divider: false, onTap: () => { this.clear(); } })
      }
    }
    .width('100%')
  }
}

/** 设置 > 内置浏览器 > 已保存的网站密码：worker 内置浏览器填写登录信息时保存的账号（不含密码）。 */
@ComponentV2
export struct SavedCredentialsPage {
  @Local list: SavedCredential[] = [];
  @Local loaded: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  private async load(): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    try {
      this.list = await api.get<SavedCredential[]>('/api/me/credentials');
    } catch (e) {
      app.showError(e as Object);
    }
    this.loaded = true;
  }

  private async remove(c: SavedCredential): Promise<void> {
    const api = app.api;
    if (api === null) {
      return;
    }
    if (!(await confirmDialog('删除密码', '删除 ' + c.origin + ' 上「' + c.username + '」的密码？', '删除', true))) {
      return;
    }
    try {
      await api.del('/api/me/credentials/' + enc(c.id));
      this.load();
    } catch (e) {
      app.showError(e as Object);
    }
  }

  build() {
    Column() {
      if (this.loaded && this.list.length === 0) {
        EmptyState({ title: '没有保存的密码' })
      } else {
        Blank().height(16)
        Card() {
          ForEach(this.list, (c: SavedCredential, i: number) => {
            Column() {
              Row({ space: 12 }) {
                Icon({ d: Lucide.keyRound, iconSize: 20, color: theme.c.text2 })
                Column({ space: 2 }) {
                  Text(c.origin).fontSize(Type.body).fontColor(theme.c.text).maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(c.last_used_at > 0 ? c.username + ' · ' + formatTime(c.last_used_at) : c.username)
                    .fontSize(Type.small).fontColor(theme.c.text2).maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                IconButton({ d: Lucide.trash, iconSize: 18, btnSize: 36, color: theme.c.text2, onTap: () => { this.remove(c); } })
              }
              .width('100%')
              .padding({ left: Metrics.margin, right: 8, top: 10, bottom: 10 })
              if (i < this.list.length - 1) {
                Divider().strokeWidth(0.5).color(theme.c.separator).margin({ left: 48 })
              }
            }
          }, (c: SavedCredential, i: number) => c.id + ':' + i + ':' + this.list.length)
        }
      }
    }
    .width('100%')
  }
}
