// Guardia de salida: una página con trabajo sin terminar (p. ej. el carrito de Ventas)
// puede registrarse para que el menú, el botón Inicio y Cerrar sesión le pregunten
// antes de cambiar de pestaña.
let guardia = null

// fn(continuar): la página decide si continúa (llamando a continuar) o se queda.
export function ponerGuardia(fn) {
  guardia = fn
  return () => {
    if (guardia === fn) guardia = null
  }
}

// Ejecuta "continuar" directamente o pasa primero por la guardia activa.
export function intentarSalir(continuar) {
  if (guardia) guardia(continuar)
  else continuar()
}

// Borrador de venta/cotización guardado en este navegador, por usuario.
const clave = (modo, usuarioId) => `borrador_${modo}_${usuarioId || 'x'}`

export function leerBorrador(modo, usuarioId) {
  try {
    const b = JSON.parse(localStorage.getItem(clave(modo, usuarioId)) || 'null')
    return b && Array.isArray(b.carrito) && b.carrito.length ? b : null
  } catch {
    return null
  }
}

export function guardarBorrador(modo, usuarioId, datos) {
  try {
    localStorage.setItem(clave(modo, usuarioId), JSON.stringify({ ...datos, guardado: new Date().toISOString() }))
  } catch {
    /* almacenamiento lleno o bloqueado: no es crítico */
  }
}

export function borrarBorrador(modo, usuarioId) {
  try {
    localStorage.removeItem(clave(modo, usuarioId))
  } catch {
    /* sin almacenamiento */
  }
}
