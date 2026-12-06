import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';
import tailwindcss from '@tailwindcss/vite';
// The board the build carries, from the frame's own plugin, read from this app's root.
import { boardIntoBuild } from './skene/packages/frame/tools/vite-board.mjs';

export default defineConfig({
  plugins: [react(), tailwindcss(), boardIntoBuild()],
  resolve: { dedupe: ['react', 'react-dom', 'three', '@react-three/fiber'] },
  server: { port: 5296, strictPort: true },
  preview: { port: 5297, strictPort: true },
  build: { outDir: 'dist', emptyOutDir: true },
});
