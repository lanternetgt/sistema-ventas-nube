import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'
import { VitePWA } from 'vite-plugin-pwa'

// jsPDF trae dentro un enlace a cdnjs (pdfobject) para su opción "pdfobjectnewwindow",
// que este sistema no usa. Se quita al compilar para que la página publicada no tenga
// ninguna referencia a un CDN externo. La librería en node_modules no se modifica.
const sinCdnJspdf = {
  name: 'sin-cdn-jspdf',
  enforce: 'pre',
  transform(codigo, id) {
    if (!id.includes('jspdf') || !codigo.includes('cdnjs.cloudflare.com')) return null
    return { code: codigo.replace(/https:\/\/cdnjs\.cloudflare\.com\/ajax\/libs\/pdfobject\/[^"'`]+/g, ''), map: null }
  },
}

// base './' para que funcione en GitHub Pages dentro de cualquier repositorio
// Aplicación instalable que abre sin internet: el service worker guarda en el equipo los archivos
// de la página (no los datos: esos siempre vienen de Supabase o, sin conexión, de la copia local).
// Se actualiza solo cuando se publica una versión nueva. El manifiesto lo arma cada negocio (lib/negocio.js).
const pwa = VitePWA({
  registerType: 'autoUpdate',
  injectRegister: 'auto',
  manifest: false,
  workbox: {
    globPatterns: ['**/*.{js,css,html,svg,png,ico,woff2}'],
    navigateFallback: 'index.html',
    maximumFileSizeToCacheInBytes: 4 * 1024 * 1024,
    cleanupOutdatedCaches: true,
    clientsClaim: true,
    skipWaiting: true,
  },
})

// base './' para que funcione en GitHub Pages dentro de cualquier repositorio
export default defineConfig({
  plugins: [react(), sinCdnJspdf, pwa],
  base: './',
})
