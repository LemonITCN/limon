import { defineConfig } from 'vite'
import { viteSingleFile } from 'vite-plugin-singlefile'

export default defineConfig({
  plugins: [viteSingleFile()],
  build: { target: 'es2019', outDir: 'dist', assetsInlineLimit: 100_000_000, chunkSizeWarningLimit: 10_000 },
})
