// 界面偏好：主题（跟随系统 / 浅色 / 深色）、侧栏折叠。只存本机浏览器，读写失败用默认值。
import { computed, reactive, ref, watch } from 'vue'

export type ThemeMode = 'system' | 'light' | 'dark'

const THEME_KEY = 'limon-admin-theme'
const SIDER_KEY = 'limon-admin-sider'

function read(key: string): string | null {
  try {
    return localStorage.getItem(key)
  } catch {
    return null
  }
}

function write(key: string, value: string) {
  try {
    localStorage.setItem(key, value)
  } catch {
    /* 隐私模式 */
  }
}

const saved = read(THEME_KEY)
export const prefs = reactive({
  theme: (saved === 'light' || saved === 'dark' ? saved : 'system') as ThemeMode,
  siderCollapsed: read(SIDER_KEY) === '1',
})

const media = window.matchMedia?.('(prefers-color-scheme: dark)')
const systemDark = ref(media?.matches ?? false)
media?.addEventListener?.('change', (e) => (systemDark.value = e.matches))

export const isDark = computed(() => (prefs.theme === 'system' ? systemDark.value : prefs.theme === 'dark'))

watch(
  isDark,
  (d) => {
    document.documentElement.dataset.theme = d ? 'dark' : 'light'
    document.documentElement.style.colorScheme = d ? 'dark' : 'light'
  },
  { immediate: true },
)
watch(
  () => prefs.theme,
  (t) => write(THEME_KEY, t),
)
watch(
  () => prefs.siderCollapsed,
  (v) => write(SIDER_KEY, v ? '1' : '0'),
)
