import { Component, lazy } from 'react'

// Cuando se publica una versión nueva mientras la app está abierta, los archivos de las
// pantallas que se cargan aparte (Resumen, Estadísticas) cambian de nombre y los viejos
// dejan de existir. Al abrir una de esas pantallas, el navegador no encuentra el archivo
// viejo y la página quedaba en blanco hasta recargar. Aquí se recarga sola, una vez.

const CLAVE = 'recarga_por_version'

export function recargarPorVersion() {
  const ultima = Number(sessionStorage.getItem(CLAVE) || 0)
  // Evita un ciclo de recargas si el problema no es la versión (p. ej. sin internet)
  if (Date.now() - ultima < 30000) return false
  sessionStorage.setItem(CLAVE, String(Date.now()))
  window.location.reload()
  return true
}

export function lazyConRecarga(importar) {
  return lazy(() =>
    importar().catch((e) => {
      if (recargarPorVersion()) return new Promise(() => {}) // se queda esperando mientras recarga
      throw e
    }),
  )
}

// Vite avisa con este evento cuando falla la carga de un archivo de la app
if (typeof window !== 'undefined') {
  window.addEventListener('vite:preloadError', (ev) => {
    if (recargarPorVersion()) ev.preventDefault()
  })
}

// Si aun así una pantalla falla al cargar, se muestra un aviso con botón en vez de una página en blanco
export class ErrorDePantalla extends Component {
  constructor(props) {
    super(props)
    this.state = { error: null }
  }
  static getDerivedStateFromError(error) {
    return { error }
  }
  render() {
    if (!this.state.error) return this.props.children
    const sinRed = typeof navigator !== 'undefined' && navigator.onLine === false
    return (
      <div className="mx-auto mt-10 max-w-md rounded-2xl bg-white p-6 text-center shadow" data-error-pantalla>
        <div className="mb-2 text-3xl">🔄</div>
        <p className="mb-1 font-semibold text-gray-800">{sinRed ? 'Sin conexión' : 'No se pudo abrir esta pantalla'}</p>
        <p className="mb-4 text-sm text-gray-600">
          {sinRed ? 'Esta pantalla necesita internet la primera vez. Revisa la conexión y vuelve a intentar.' : 'Probablemente se publicó una versión nueva del sistema. Recarga para usarla.'}
        </p>
        <button className="rounded-lg bg-blue-600 px-4 py-2 text-white hover:bg-blue-700" onClick={() => window.location.reload()}>
          Recargar
        </button>
      </div>
    )
  }
}
