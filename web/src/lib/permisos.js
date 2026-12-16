// Permisos que dan acceso a cada pantalla y a los datos de apoyo que esa pantalla necesita.
// Deben coincidir con la migración 0030 (puede_alguno en el servidor).

// Catálogo de productos y existencias (sin costos)
export const LEER_PRODUCTOS = ['productos.ver', 'productos.editar', 'ventas.crear', 'cotizaciones.crear', 'compras.ver', 'compras.crear', 'inventario.ver', 'envios.gestionar']
// Catálogo de clientes
export const LEER_CLIENTES = ['clientes.ver', 'clientes.editar', 'ventas.crear', 'cotizaciones.crear', 'credito.ver', 'credito.abonar', 'credito.gestionar']

export const alguno = (puede, lista) => lista.some((p) => puede(p))

// Pantalla que abre cada permiso (se muestra en el editor de roles)
export const PANTALLAS = {
  'ventas.crear': 'Ventas',
  'cotizaciones.ver': 'Cotizaciones',
  'compras.ver': 'Ingresos',
  'inventario.ver': 'Inventario',
  'productos.editar': 'Productos',
  'clientes.ver': 'Clientes',
  'credito.ver': 'Cuentas Crédito y Estado de Cuenta',
  'credito.abonar': 'Pagos Crédito',
  'envios.ver': 'Envíos',
  'envios.gestionar': 'Crear Envío',
  'gastos.ver': 'Gastos',
  'caja.corte': 'Caja',
  'reportes.ver': 'Resumen y Estadísticas',
  'usuarios.gestionar': 'Usuarios',
  'config.editar': 'Configuración',
}

// Lo que cada permiso necesita para poder usarse (al marcarlo se marcan también estos)
export const REQUISITOS = {
  'ventas.modificar_precio': ['ventas.crear'],
  'ventas.precio_bajo_minimo': ['ventas.crear'],
  'ventas.anular': ['ventas.ver'],
  'cotizaciones.crear': ['cotizaciones.ver'],
  'cotizaciones.convertir': ['cotizaciones.ver', 'ventas.crear'],
  'cotizaciones.anular': ['cotizaciones.ver'],
  'compras.crear': ['compras.ver'],
  'compras.anular': ['compras.ver'],
  'inventario.ver_costos': ['inventario.ver'],
  'inventario.ajustar': ['inventario.ver'],
  'inventario.trasladar': ['inventario.ver'],
  'productos.precios': ['productos.editar'],
  'proveedores.editar': ['proveedores.ver'],
  'credito.vender': ['ventas.crear'],
  'credito.exceder_limite': ['credito.vender'],
  'credito.gestionar': ['credito.ver'],
  'credito.anular_abono': ['credito.abonar'],
  'envios.gestionar': ['envios.ver'],
  'envios.entregar': ['envios.ver'],
  'gastos.editar': ['gastos.ver'],
}

// Marca un permiso con todo lo que necesita
export function conRequisitos(clave, actuales) {
  const res = new Set(actuales)
  const poner = (c) => {
    if (res.has(c)) return
    res.add(c)
    ;(REQUISITOS[c] || []).forEach(poner)
  }
  poner(clave)
  return [...res]
}

// Quita un permiso y los que dependían de él
export function sinDependientes(clave, actuales) {
  const res = new Set(actuales)
  const quitar = (c) => {
    if (!res.has(c)) return
    res.delete(c)
    Object.entries(REQUISITOS).forEach(([d, req]) => req.includes(c) && quitar(d))
  }
  quitar(clave)
  return [...res]
}
