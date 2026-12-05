import { app } from '../../model/AppModel';
import { Lucide } from '../../theme/Lucide';

/** 页面顶栏左侧：手机非首页显示返回；平板首页显示侧边栏按钮（侧边栏收起 / 浮层时）。 */
export function leadingIcon(isRoot: boolean): string {
  if (app.compact || !isRoot) {
    return '';
  }
  if (app.wide && !app.sidebarCollapsed) {
    return '';
  }
  return Lucide.panelLeft;
}
