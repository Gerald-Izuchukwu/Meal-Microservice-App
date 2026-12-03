import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

// Local dev: the browser talks to http://localhost:3002 and Vite proxies /meal-api to the gateway,
// so there is no CORS to configure. In AWS the UI is served from the same ALB host as the API.
const GATEWAY = process.env.VITE_DEV_GATEWAY || 'http://localhost:8084'

export default defineConfig({
  plugins: [react()],
  server: {
    port: 3002,
    proxy: { '/meal-api': { target: GATEWAY, changeOrigin: true } },
  },
})
