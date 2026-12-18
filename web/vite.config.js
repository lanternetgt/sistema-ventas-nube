import { defineConfig, loadEnv } from 'vite'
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

// Política de seguridad de contenido (CSP), solo en la versión publicada.
// Aunque se colara código malicioso en la página, el navegador no le dejaría cargar
// scripts de otros sitios ni enviar datos a otro servidor que no sea tu Supabase.
// ('unsafe-inline' en scripts se mantiene porque las ventanas de impresión de
// recibos y cortes llevan un pequeño script propio que lanza la impresión.)
const politicaSeguridad = (env) => {
  let supabase = ''
  try {
    const u = new URL(env.VITE_SUPABASE_URL)
    supabase = `${u.origin} wss://${u.host}`
  } catch {
    supabase = 'https://*.supabase.co wss://*.supabase.co'
  }
  const csp = [
    "default-src 'self'",
    "script-src 'self' 'unsafe-inline'",
    "style-src 'self' 'unsafe-inline'",
    "img-src 'self' data: blob: https:",
    "font-src 'self' data:",
    `connect-src 'self' ${supabase}`,
    "manifest-src 'self' blob: data:",
    "worker-src 'self' blob:",
    "frame-src 'self' blob:",
    "object-src 'none'",
    "base-uri 'self'",
    "form-action 'self'",
  ].join('; ')
  return {
    name: 'politica-seguridad',
    apply: 'build',
    transformIndexHtml: () => [{ tag: 'meta', attrs: { 'http-equiv': 'Content-Security-Policy', content: csp }, injectTo: 'head-prepend' },
                               { tag: 'meta', attrs: { name: 'referrer', content: 'strict-origin-when-cross-origin' }, injectTo: 'head' }],
  }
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
export default defineConfig(({ mode }) => {
  const env = { ...loadEnv(mode, process.cwd(), 'VITE_'), ...process.env }
  return {
    plugins: [react(), sinCdnJspdf, pwa, politicaSeguridad(env)],
    base: './',
  }
})
