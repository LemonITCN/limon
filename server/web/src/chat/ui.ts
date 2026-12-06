// 网页聊天的界面状态：窄屏（侧栏收进抽屉）、侧栏收起、重命名对话框、看图。
import { reactive } from 'vue'

function readCollapsed() {
  try {
    return localStorage.getItem('limon-web-sider') === '1'
  } catch {
    return false
  }
}

export const ui = reactive({
  width: window.innerWidth,
  /** < 1000：侧栏收进抽屉 */
  narrow: window.innerWidth < 1000,
  /** < 600：手机布局 */
  compact: window.innerWidth < 600,
  drawer: false,
  sideCollapsed: readCollapsed(),
  rename: { open: false, id: '', title: '' },
  viewer: { open: false, id: '', name: '' },
})

window.addEventListener('resize', () => {
  ui.width = window.innerWidth
  ui.narrow = ui.width < 1000
  ui.compact = ui.width < 600
  if (!ui.narrow) ui.drawer = false
})

export function setSideCollapsed(v: boolean) {
  ui.sideCollapsed = v
  try {
    localStorage.setItem('limon-web-sider', v ? '1' : '0')
  } catch {
    /* 忽略 */
  }
}

/** 打开侧栏：窄屏是抽屉，宽屏是展开 */
export function openSide() {
  if (ui.narrow) ui.drawer = true
  else setSideCollapsed(false)
}
