import { fileURLToPath, URL } from 'node:url'
import { defineConfig } from 'vite'
import vue from '@vitejs/plugin-vue'
import Components from 'unplugin-vue-components/vite'
import { AntdvNextResolver } from '@antdv-next/auto-import-resolver'

// 开发：npm run dev，把 /api（含 WebSocket）转给本机的 limon-server（自签证书，secure:false）。
// 网页聊天的事件流要求 https 的同源 Origin，所以纯 http 的开发服务器上事件流连不上，完整测试请用服务器直接加载 dist/。
// 例如 LIMON_API=https://127.0.0.1:18643 npm run dev
// 产物输出到 dist/，由服务器用 rust-embed 打包，前端用 history 路由。
const target = process.env.LIMON_API ?? 'https://127.0.0.1:8443'

export default defineConfig({
  base: '/',
  resolve: { alias: { '@': fileURLToPath(new URL('./src', import.meta.url)) } },
  plugins: [vue(), Components({ resolvers: [AntdvNextResolver()], dts: 'src/components.d.ts' })],
  server: {
    port: 5180,
    proxy: {
      '/api': { target, secure: false, changeOrigin: false, ws: true },
    },
  },
  build: {
    outDir: 'dist',
    emptyOutDir: true,
    target: 'es2022',
    sourcemap: false,
    chunkSizeWarningLimit: 2500,
    assetsInlineLimit: 0,
  },
})
