// El negocio se identifica por el enlace/ícono: https://.../?n=codigo
// La persona solo escribe usuario y contraseña.

const CLAVE = 'negocio_codigo'
// Dominio interno para Supabase Auth (nadie lo ve ni recibe correos ahí).
export const DOMINIO_INTERNO = 'pos.local'

export function normalizarUsuario(u) {
  return (u || '')
    .trim()
    .toLowerCase()
    .normalize('NFD')
    .replace(/[̀-ͯ]/g, '')
    .replace(/\s+/g, '.')
    .replace(/[^a-z0-9._-]/g, '')
}

// Nombre con el que se presenta la sucursal: el suyo propio si lo tiene
// (como si fuera otro negocio) o, si no, el del negocio.
export function nombreComercial(negocio, sucursal) {
  return sucursal?.nombre_comercial || negocio?.nombre_comercial || negocio?.nombre || ''
}

export function correoInterno(usuario, codigo) {
  return `${normalizarUsuario(usuario)}@${codigo}.${DOMINIO_INTERNO}`
}

// Lee ?n=codigo de la dirección; si viene, lo recuerda en este equipo.
export function codigoNegocioActual() {
  const params = new URLSearchParams(window.location.search)
  const n = (params.get('n') || '').trim().toLowerCase()
  if (n) {
    localStorage.setItem(CLAVE, n)
    return n
  }
  return localStorage.getItem(CLAVE) || ''
}

export function olvidarNegocio() {
  localStorage.removeItem(CLAVE)
}

export function enlaceNegocio(codigo) {
  const base = window.location.origin + window.location.pathname
  return `${base}?n=${encodeURIComponent(codigo)}`
}

// Aplica color, título e ícono del negocio, y publica un manifiesto propio
// para que "Instalar aplicación" cree un ícono con el código del negocio.
export function aplicarMarca(neg) {
  if (!neg) return
  const color = neg.color_primario || '#2563eb'
  document.documentElement.style.setProperty('--primario', hexARgb(color))
  document.querySelector('meta[name="theme-color"]')?.setAttribute('content', color)
  document.title = neg.nombre || 'Sistema de Ventas'

  const icono = neg.logo_url || new URL('./icono.svg', window.location.href).href
  let link = document.querySelector('link[rel="icon"]')
  if (link) link.href = icono

  const manifiesto = {
    name: neg.nombre,
    short_name: (neg.nombre || 'Ventas').slice(0, 12),
    start_url: enlaceNegocio(neg.codigo),
    scope: window.location.origin + window.location.pathname,
    display: 'standalone',
    background_color: '#f1f5f9',
    theme_color: color,
    // Con logo propio se usa el logo; si no, los íconos PNG del sistema (Chrome los pide para instalar)
    icons: neg.logo_url
      ? [
          { src: icono, sizes: '192x192', purpose: 'any' },
          { src: icono, sizes: '512x512', purpose: 'any' },
        ]
      : [
          { src: new URL('./icono-192.png', window.location.href).href, sizes: '192x192', type: 'image/png', purpose: 'any' },
          { src: new URL('./icono-512.png', window.location.href).href, sizes: '512x512', type: 'image/png', purpose: 'any' },
        ],
  }
  let m = document.querySelector('link[rel="manifest"]')
  if (!m) {
    m = document.createElement('link')
    m.rel = 'manifest'
    document.head.appendChild(m)
  }
  m.href = 'data:application/manifest+json,' + encodeURIComponent(JSON.stringify(manifiesto))
}

export function hexARgb(hex) {
  const h = hex.replace('#', '')
  const n = parseInt(h.length === 3 ? h.split('').map((c) => c + c).join('') : h, 16)
  return `${(n >> 16) & 255} ${(n >> 8) & 255} ${n & 255}`
}

// Botón "Instalar en este equipo" (Chrome/Edge)
let eventoInstalar = null
window.addEventListener('beforeinstallprompt', (e) => {
  e.preventDefault()
  eventoInstalar = e
})
export function puedeInstalar() {
  return Boolean(eventoInstalar)
}
export async function instalar() {
  if (!eventoInstalar) return false
  eventoInstalar.prompt()
  const r = await eventoInstalar.userChoice
  eventoInstalar = null
  return r.outcome === 'accepted'
}
