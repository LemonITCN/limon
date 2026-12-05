import dayjs from 'dayjs'
import type { Permission } from '@/api'

export function dateTime(ms: number | null | undefined, seconds = false): string {
  if (!ms) return '—'
  return dayjs(ms).format(seconds ? 'YYYY-MM-DD HH:mm:ss' : 'YYYY-MM-DD HH:mm')
}

export function ago(ms: number | null | undefined): string {
  if (!ms) return '从未'
  const d = Date.now() - ms
  if (d < 60_000) return '刚刚'
  if (d < 3600_000) return `${Math.floor(d / 60_000)} 分钟前`
  if (d < 86_400_000) return `${Math.floor(d / 3600_000)} 小时前`
  if (d < 30 * 86_400_000) return `${Math.floor(d / 86_400_000)} 天前`
  return dateTime(ms)
}

export function bytes(n: number): string {
  if (!n) return '0 B'
  const u = ['B', 'KB', 'MB', 'GB', 'TB']
  let i = 0
  let v = n
  while (v >= 1024 && i < u.length - 1) {
    v /= 1024
    i++
  }
  return `${v < 10 && i > 0 ? v.toFixed(1) : Math.round(v)} ${u[i]}`
}

export function num(n: number): string {
  return (n ?? 0).toLocaleString('zh-CN')
}

export const PERMISSIONS: { value: Permission; label: string }[] = [
  { value: 'readonly', label: '只读' },
  { value: 'confirm', label: '危险操作需确认' },
  { value: 'full', label: '完全信任' },
]

export function permissionLabel(p: string): string {
  return PERMISSIONS.find((x) => x.value === p)?.label ?? p
}

export function osLabel(os: string): string {
  const m: Record<string, string> = { macos: 'macOS', windows: 'Windows', linux: 'Linux' }
  return m[os] ?? os
}
