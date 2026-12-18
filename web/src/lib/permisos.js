// Permisos organizados por pestaña.
// El cheque principal de cada grupo muestra la pestaña y le da todo lo que necesita
// para funcionar (en el servidor: migraciones 0030 a 0032). Los cheques de abajo son
// opciones adicionales: acciones o información sensible (costos, historial, anulaciones…).

// Catálogo de productos y existencias (sin costos)
export const LEER_PRODUCTOS = ['productos.ver', 'productos.editar', 'ventas.crear', 'cotizaciones.crear', 'compras.ver', 'compras.crear', 'inventario.ver', 'envios.gestionar']
// Catálogo de clientes
export const LEER_CLIENTES = ['clientes.ver', 'clientes.editar', 'ventas.crear', 'cotizaciones.crear', 'credito.ver', 'credito.abonar', 'credito.gestionar']

export const alguno = (puede, lista) => lista.some((p) => puede(p))

export const GRUPOS = [
  {
    pantalla: 'Ingresos', icono: '📦', principal: 'compras.ver',
    desc: 'Ver los ingresos de mercadería',
    extras: [
      ['compras.crear', 'Registrar ingresos (crea productos y proveedores nuevos)'],
      ['compras.editar', 'Corregir ingresos (dentro del tiempo de Configuración)'],
      ['compras.anular', 'Anular ingresos o líneas de un ingreso'],
      ['productos.precios', 'Cambiar el precio público de un producto existente'],
    ],
  },
  {
    pantalla: 'Ventas', icono: '🛒', principal: 'ventas.crear',
    desc: 'Registrar ventas: busca productos con su stock, elige o crea clientes',
    extras: [
      ['ventas.ver', 'Ver el historial de ventas'],
      ['ventas.modificar_precio', 'Cambiar el precio al vender'],
      ['ventas.precio_bajo_minimo', 'Vender bajo el precio mínimo o a Q0'],
      ['ventas.anular', 'Anular ventas y hacer devoluciones'],
      ['clientes.editar', 'Corregir los datos de un cliente existente'],
      ['credito.vender', 'Vender al crédito', 'credito'],
      ['credito.exceder_limite', 'Vender por encima del límite de crédito', 'credito'],
    ],
  },
  {
    pantalla: 'Envíos', icono: '🚚', principal: 'envios.ver', modulo: 'envios',
    desc: 'Ver los envíos y su estado',
    extras: [
      ['envios.gestionar', 'Crear y cancelar envíos (muestra la pestaña Crear Envío)'],
      ['envios.entregar', 'Marcar entregas y subir fotos'],
    ],
  },
  {
    pantalla: 'Inventario', icono: '💾', principal: 'inventario.ver',
    desc: 'Ver existencias, kardex y alertas de stock',
    extras: [
      ['inventario.ver_costos', 'Ver costos, inversión y márgenes'],
      ['inventario.ajustar', 'Ajustar existencias (conteo, merma)'],
      ['inventario.trasladar', 'Trasladar entre sucursales'],
    ],
  },
  { pantalla: 'Resumen y Estadísticas', icono: '📊', principal: 'reportes.ver', desc: 'Resumen del período, mejores clientes y productos', extras: [] },
  {
    pantalla: 'Cotizaciones', icono: '📄', principal: 'cotizaciones.ver', modulo: 'cotizaciones',
    desc: 'Ver las cotizaciones',
    extras: [
      ['cotizaciones.crear', 'Crear y editar cotizaciones'],
      ['cotizaciones.convertir', 'Convertir una cotización en venta'],
      ['cotizaciones.anular', 'Anular cotizaciones'],
    ],
  },
  {
    pantalla: 'Cuentas Crédito y Estado de Cuenta', icono: '💳', principal: 'credito.ver', modulo: 'credito',
    desc: 'Ver cuentas, saldos y estados de cuenta',
    extras: [['credito.gestionar', 'Abrir cuentas y cambiar límites']],
  },
  {
    pantalla: 'Pagos Crédito', icono: '💰', principal: 'credito.abonar', modulo: 'credito',
    desc: 'Registrar pagos de clientes',
    extras: [['credito.anular_abono', 'Anular pagos']],
  },
  {
    pantalla: 'Gastos', icono: '💸', principal: 'gastos.ver', modulo: 'gastos',
    desc: 'Ver los gastos',
    extras: [['gastos.editar', 'Registrar y anular gastos']],
  },
  {
    pantalla: 'Clientes', icono: '👥', principal: 'clientes.ver',
    desc: 'Ver clientes con sus compras y saldo',
    extras: [['clientes.editar', 'Crear, editar y desactivar clientes']],
  },
  { pantalla: 'Caja', icono: '💵', principal: 'caja.corte', desc: 'Hacer y ver cortes de caja', extras: [] },
  {
    pantalla: 'Productos', icono: '🔧', principal: 'productos.editar',
    desc: 'Crear y editar productos',
    extras: [['productos.precios', 'Cambiar precios (individual y masivo)']],
  },
  { pantalla: 'Usuarios', icono: '👥', principal: 'usuarios.gestionar', desc: 'Usuarios, roles y permisos', extras: [] },
  {
    pantalla: 'Configuración', icono: '⚙️', principal: 'config.editar',
    desc: 'Datos del negocio, sucursales y cuotas',
    extras: [['config.respaldo', 'Descargar el respaldo del negocio']],
  },
  {
    pantalla: 'Encargado', icono: '🔐', principal: 'autorizar', sinPestana: true,
    desc: 'Autorizar con su usuario y contraseña lo que otros no pueden (precios, límite de crédito…)',
    extras: [],
  },
]

// Opciones que dependen de otra opción de la misma pestaña
export const REQUISITOS = {
  'ventas.anular': ['ventas.ver'],
  'credito.exceder_limite': ['credito.vender'],
}

// Opción disponible si está en alguna pestaña marcada
export const disponible = (clave, permisos) => GRUPOS.some((g) => permisos.includes(g.principal) && g.extras.some(([c]) => c === clave))
export const gruposDe = (clave) => GRUPOS.filter((g) => g.extras.some(([c]) => c === clave)).map((g) => g.pantalla)
const esExtra = (clave) => GRUPOS.some((g) => g.extras.some(([c]) => c === clave))
const esPrincipal = (clave) => GRUPOS.some((g) => g.principal === clave)

// Quita las opciones que quedaron sin pestaña (y las que dependían de ellas)
export function normalizar(permisos) {
  let res = [...new Set(permisos)]
  let cambio = true
  while (cambio) {
    cambio = false
    for (const c of [...res]) {
      if (esPrincipal(c) || !esExtra(c)) continue
      const sinPestana = !disponible(c, res)
      const sinRequisito = (REQUISITOS[c] || []).some((r) => !res.includes(r))
      if (sinPestana || sinRequisito) {
        res = res.filter((x) => x !== c)
        cambio = true
      }
    }
  }
  return res
}

export function marcarOpcion(clave, permisos) {
  return [...new Set([...permisos, clave, ...(REQUISITOS[clave] || [])])]
}
export function quitarOpcion(clave, permisos) {
  return normalizar(permisos.filter((c) => c !== clave))
}
