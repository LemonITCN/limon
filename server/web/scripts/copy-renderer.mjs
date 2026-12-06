// 构建前把对话渲染器（control/shared/renderer）复制到 public/renderer.html，网页聊天以同源 iframe 加载它（docs/renderer.md）。
// 还没构建过渲染器时先跑 scripts/build-renderer.sh。这个副本不入库（.gitignore）。
import { copyFileSync, existsSync } from 'node:fs'
import { execFileSync } from 'node:child_process'
import { dirname, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const root = resolve(here, '../../..')
const src = resolve(root, 'control/shared/renderer/dist/renderer.html')
const dst = resolve(here, '../public/renderer.html')

if (!existsSync(src)) {
  console.log('渲染器还没构建，先运行 scripts/build-renderer.sh')
  execFileSync('bash', [resolve(root, 'scripts/build-renderer.sh')], { stdio: 'inherit' })
}
copyFileSync(src, dst)
console.log('已复制渲染器 → public/renderer.html')
