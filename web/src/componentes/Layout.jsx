import { useState } from 'react'
import { NavLink, Outlet, useLocation, useNavigate } from 'react-router-dom'
import { useSesion } from '../lib/sesion'
import { useCatalogo } from '../lib/catalogo'
import { intentarSalir } from '../lib/salida'

// Mismo menú, íconos, colores y descripciones del sistema anterior (dynamic-nav.js e index.html).
// Cada opción aparece solo si el rol tiene el permiso y el módulo está activo para el negocio.
export const MENU = [
  {
    a: '/ingresos', texto: 'Ingresos', icono: '📦', permiso: 'compras.ver', desc: 'Registro de compras y productos', colorIcono: 'text-blue-500',
    activo: 'bg-gradient-to-r from-blue-500 to-indigo-600 text-white shadow-md',
    inactivo: 'bg-white text-gray-700 border border-gray-200 shadow-sm hover:border-blue-300 hover:shadow-md hover:bg-gradient-to-r hover:from-blue-50 hover:to-indigo-50',
  },
  {
    a: '/ventas', texto: 'Ventas', icono: '🛒', permiso: 'ventas.crear', desc: 'Registro de ventas a clientes', colorIcono: 'text-green-500',
    activo: 'bg-gradient-to-r from-green-500 to-emerald-600 text-white shadow-md',
    inactivo: 'bg-white text-gray-700 border border-gray-200 shadow-sm hover:border-green-300 hover:shadow-md hover:bg-gradient-to-r hover:from-green-50 hover:to-emerald-50',
  },
  {
    a: '/envios/nuevo', texto: 'Crear Envío', icono: '📋', permiso: 'envios.gestionar', modulo: 'envios', desc: 'Generar y dar seguimiento a orden de envío', colorIcono: 'text-teal-500',
    activo: 'bg-gradient-to-r from-teal-500 to-emerald-600 text-white shadow-md',
    inactivo: 'bg-white text-gray-700 border border-gray-200 shadow-sm hover:border-teal-300 hover:shadow-md hover:bg-gradient-to-r hover:from-teal-50 hover:to-emerald-50',
  },
  {
    a: '/envios', texto: 'Envíos', icono: '🚚', permiso: 'envios.ver', modulo: 'envios', desc: 'Entrega de productos a domicilio', colorIcono: 'text-indigo-500',
    activo: 'bg-gradient-to-r from-indigo-500 to-purple-600 text-white shadow-md',
    inactivo: 'bg-white text-gray-700 border border-gray-200 shadow-sm hover:border-indigo-300 hover:shadow-md hover:bg-gradient-to-r hover:from-indigo-50 hover:to-purple-50',
  },
  {
    a: '/inventario', texto: 'Inventario', icono: '💾', permiso: 'inventario.ver', desc: 'Control de stock y productos', colorIcono: 'text-yellow-500',
    activo: 'bg-gradient-to-r from-yellow-500 to-amber-600 text-white shadow-md',
    inactivo: 'bg-white text-gray-700 border border-gray-200 shadow-sm hover:border-yellow-300 hover:shadow-md hover:bg-gradient-to-r hover:from-yellow-50 hover:to-amber-50',
  },
  {
    a: '/reportes', texto: 'Resumen', icono: '📊', permiso: 'reportes.ver', desc: 'Reportes y estadísticas sobre ventas', colorIcono: 'text-purple-500',
    activo: 'bg-gradient-to-r from-purple-500 to-violet-600 text-white shadow-md',
    inactivo: 'bg-white text-gray-700 border border-gray-200 shadow-sm hover:border-purple-300 hover:shadow-md hover:bg-gradient-to-r hover:from-purple-50 hover:to-violet-50',
  },
  {
    a: '/cotizaciones', texto: 'Cotizaciones', icono: '📄', permiso: 'cotizaciones.ver', modulo: 'cotizaciones', desc: 'Crear y gestionar cotizaciones', colorIcono: 'text-teal-500',
    activo: 'bg-gradient-to-r from-teal-500 to-cyan-600 text-white shadow-md',
    inactivo: 'bg-white text-gray-700 border border-gray-200 shadow-sm hover:border-teal-300 hover:shadow-md hover:bg-gradient-to-r hover:from-teal-50 hover:to-cyan-50',
  },
  {
    a: '/credito/cuentas', texto: 'Cuentas Crédito', icono: '💳', permiso: 'credito.ver', modulo: 'credito', desc: 'Gestionar cuentas de crédito', colorIcono: 'text-amber-500',
    activo: 'bg-gradient-to-r from-amber-500 to-orange-600 text-white shadow-md',
    inactivo: 'bg-white text-gray-700 border border-gray-200 shadow-sm hover:border-amber-300 hover:shadow-md hover:bg-gradient-to-r hover:from-amber-50 hover:to-orange-50',
  },
  {
    a: '/credito/pagos', texto: 'Pagos Crédito', icono: '💰', permiso: 'credito.abonar', modulo: 'credito', desc: 'Registrar pagos de crédito', colorIcono: 'text-emerald-500',
    activo: 'bg-gradient-to-r from-emerald-500 to-green-600 text-white shadow-md',
    inactivo: 'bg-white text-gray-700 border border-gray-200 shadow-sm hover:border-emerald-300 hover:shadow-md hover:bg-gradient-to-r hover:from-emerald-50 hover:to-green-50',
  },
  {
    a: '/credito/estado', texto: 'Estado Cuenta', icono: '📈', permiso: 'credito.ver', modulo: 'credito', desc: 'Ver estado por cliente', colorIcono: 'text-blue-500',
    activo: 'bg-gradient-to-r from-blue-600 to-indigo-700 text-white shadow-md',
    inactivo: 'bg-white text-gray-700 border border-gray-200 shadow-sm hover:border-blue-300 hover:shadow-md hover:bg-gradient-to-r hover:from-blue-50 hover:to-indigo-50',
  },
  {
    a: '/gastos', texto: 'Gastos', icono: '💸', permiso: 'gastos.ver', modulo: 'gastos', desc: 'Registro de gastos operativos y estadísticas', colorIcono: 'text-red-500',
    activo: 'bg-gradient-to-r from-red-500 to-pink-600 text-white shadow-md',
    inactivo: 'bg-white text-gray-700 border border-gray-200 shadow-sm hover:border-red-300 hover:shadow-md hover:bg-gradient-to-r hover:from-red-50 hover:to-pink-50',
  },
  {
    a: '/productos', texto: 'Productos', icono: '🔧', permiso: 'productos.editar', desc: 'Mantenimiento de productos y precios', colorIcono: 'text-orange-500',
    activo: 'bg-gradient-to-r from-orange-500 to-red-600 text-white shadow-md',
    inactivo: 'bg-white text-gray-700 border border-gray-200 shadow-sm hover:border-orange-300 hover:shadow-md hover:bg-gradient-to-r hover:from-orange-50 hover:to-red-50',
  },
  {
    a: '/usuarios', texto: 'Usuarios', icono: '👥', permiso: 'usuarios.gestionar', desc: 'Usuarios, roles y permisos', colorIcono: 'text-purple-500', admin: true,
    activo: 'bg-gradient-to-r from-purple-500 to-pink-600 text-white shadow-md',
    inactivo: 'bg-white text-gray-700 border border-gray-200 shadow-sm hover:border-purple-300 hover:shadow-md hover:bg-gradient-to-r hover:from-purple-50 hover:to-pink-50',
  },
  {
    a: '/configuracion', texto: 'Configuración', icono: '⚙️', permiso: 'config.editar', desc: 'Datos del negocio, recibos, cuotas y sucursales', colorIcono: 'text-red-500', admin: true,
    activo: 'bg-gradient-to-r from-red-500 to-orange-600 text-white shadow-md',
    inactivo: 'bg-white text-gray-700 border border-gray-200 shadow-sm hover:border-red-300 hover:shadow-md hover:bg-gradient-to-r hover:from-red-50 hover:to-orange-50',
  },
]

// Opción del menú que corresponde a la ruta (la más específica: /envios/nuevo antes que /envios)
export const opcionDeRuta = (lista, pathname) =>
  lista.filter((m) => pathname === m.a || pathname.startsWith(m.a + '/')).sort((a, b) => b.a.length - a.a.length)[0]

export function opcionesMenu(s) {
  return MENU.filter((m) => (!m.permiso || s.puede(m.permiso)) && (!m.modulo || s.modulo(m.modulo)))
}

const ROLES = { Administrador: 'admin', Gerente: 'gerente', Vendedor: 'vendedor', Cajero: 'cajero', Bodega: 'almacen', Repartidor: 'repartidor' }

// Fondo del negocio difuminado, igual que el sistema anterior
export function Fondo({ url }) {
  if (!url) return <div className="fixed inset-0 -z-10 bg-gradient-to-br from-blue-50 to-indigo-100" />
  return (
    <div className="fixed inset-0 -z-10 bg-gray-50">
      <div className="absolute inset-0 bg-cover bg-center bg-no-repeat opacity-50 blur-sm" style={{ backgroundImage: `url('${url}')` }} />
    </div>
  )
}

export function Logo({ negocio, className = 'h-10 w-10 md:h-12 md:w-12' }) {
  return <img src={negocio?.logo_url || './icono.svg'} alt="" className={`${className} object-contain`} />
}

const IconoCasa = () => (
  <svg viewBox="0 0 24 24" className="h-5 w-5 md:h-6 md:w-6" fill="currentColor"><path d="M12 3 2 12h3v8h6v-6h2v6h6v-8h3L12 3z" /></svg>
)
const IconoSalir = () => (
  <svg viewBox="0 0 24 24" className="h-5 w-5 md:h-6 md:w-6" fill="none" stroke="currentColor" strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round">
    <path d="M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4" /><path d="m16 17 5-5-5-5" /><path d="M21 12H9" />
  </svg>
)

export function Encabezado({ titulo, subtitulo, derecha, mostrarInicio = true }) {
  const s = useSesion()
  const navegar = useNavigate()
  return (
    <header className="border-b bg-white shadow-sm">
      <div className="mx-auto flex max-w-7xl items-center justify-between px-4 py-3 md:py-4">
        <div className="flex min-w-0 items-center">
          <div className="mr-3 flex-shrink-0 md:mr-4">
            <Logo negocio={s.negocio} />
          </div>
          <div className="min-w-0">
            <h1 className="truncate text-lg font-bold text-gray-800 md:text-xl lg:text-2xl">{titulo}</h1>
            <p className="truncate text-sm text-gray-600 md:text-base">{subtitulo}</p>
          </div>
        </div>
        <div className="flex flex-shrink-0 items-center space-x-3 md:space-x-4">
          {derecha}
          {s.sucursales.length > 1 && (
            <select
              className="hidden rounded-lg border border-gray-300 px-2 py-2 text-sm text-gray-700 sm:block"
              value={s.sucursalId || ''}
              onChange={(e) => s.setSucursalId(e.target.value)}
              title="Sucursal"
            >
              {s.sucursales.map((x) => (
                <option key={x.id} value={x.id}>{x.nombre}</option>
              ))}
            </select>
          )}
          {mostrarInicio && (
            <button
              onClick={() => intentarSalir(() => navegar('/'))}
              className="flex h-10 w-10 items-center justify-center rounded-lg bg-blue-500 text-white transition-colors hover:bg-blue-600 md:h-12 md:w-12"
              title="Inicio"
            >
              <IconoCasa />
            </button>
          )}
          <button
            onClick={() => intentarSalir(s.salir)}
            className="flex h-10 w-10 items-center justify-center rounded-lg bg-red-500 text-white transition-colors hover:bg-red-600 md:h-12 md:w-12"
            title="Cerrar Sesión"
          >
            <IconoSalir />
          </button>
        </div>
      </div>
    </header>
  )
}

function BarraNavegacion() {
  const s = useSesion()
  const [abierto, setAbierto] = useState(false)
  const { pathname } = useLocation()
  const opciones = opcionesMenu(s)
  const actual = opcionDeRuta(opciones, pathname)
  const navegar = useNavigate()

  const boton = (m, movil, i) => {
    const activo = actual?.a === m.a
    const base = movil
      ? 'flex items-center gap-3 px-4 py-3 rounded-lg font-medium text-base w-full text-left transition-all duration-200 ease-out'
      : 'flex items-center gap-2 px-3 py-2.5 rounded-xl font-medium text-sm transition-all duration-200 ease-out'
    return (
      <NavLink
        key={m.a}
        to={m.a}
        onClick={(e) => {
          e.preventDefault()
          setAbierto(false)
          intentarSalir(() => navegar(m.a))
        }}
        style={{ animationDelay: `${i * (movil ? 0.03 : 0.05)}s` }}
        className={`nav-btn ${base} ${activo ? `${m.activo} active active-shimmer pointer-events-none` : m.inactivo}`}
      >
        <span className={`nav-icon ${activo ? 'text-lg' : 'text-base'}`}>{m.icono}</span>
        <span className={activo ? 'font-semibold' : ''}>{m.texto}</span>
      </NavLink>
    )
  }

  return (
    <div className="mb-6 rounded-2xl bg-white p-2 shadow-lg">
      {/* Móvil: botón de menú + módulo actual */}
      <div className="flex items-center gap-2 sm:hidden">
        <button
          onClick={() => setAbierto(!abierto)}
          className="flex h-12 w-12 items-center justify-center rounded-xl border bg-gradient-to-r from-blue-50 to-indigo-100 text-xl text-gray-700"
          aria-label="Menú de navegación"
        >
          {abierto ? '✕' : '☰'}
        </button>
        {actual && (
          <div className={`relative flex flex-1 items-center gap-3 overflow-hidden rounded-xl px-4 py-3 ${actual.activo} active-shimmer`}>
            <span className="relative z-10 text-xl">{actual.icono}</span>
            <span className="relative z-10 font-semibold">{actual.texto}</span>
          </div>
        )}
      </div>
      {abierto && <div className="mobile-menu-open mt-2 flex flex-col gap-1 sm:hidden">{opciones.map((m, i) => boton(m, true, i))}</div>}
      {/* Escritorio */}
      <div className="hidden flex-wrap gap-1 sm:flex">{opciones.map((m, i) => boton(m, false, i))}</div>
    </div>
  )
}

// Página de módulo: encabezado "Negocio - Módulo", barra de navegación y contenido
export default function Layout() {
  const s = useSesion()
  const { sincronizando } = useCatalogo()
  const { pathname } = useLocation()
  const actual = opcionDeRuta(MENU, pathname)
  const nombre = s.negocio?.nombre_comercial || s.negocio?.nombre
  const esInicio = pathname === '/'

  return (
    <div className="min-h-screen">
      <Fondo url={s.negocio?.fondo_url} />
      {esInicio ? (
        <Encabezado
          titulo={nombre}
          mostrarInicio={false}
          subtitulo="Sistema de Ventas"
          derecha={
            <div className="hidden text-right sm:block">
              <div className="font-medium text-gray-800">{s.usuario?.nombre}</div>
              <div className="text-xs text-gray-500">{s.usuario?.rol}</div>
            </div>
          }
        />
      ) : (
        <Encabezado
          titulo={`${nombre} - ${actual?.texto || ''}`}
          subtitulo={`Bienvenido, ${s.usuario?.nombre} (${ROLES[s.usuario?.rol] || s.usuario?.rol})${sincronizando ? ' · sincronizando…' : ''}`}
        />
      )}
      <main className="mx-auto max-w-7xl px-4 py-4 sm:py-4">
        {!esInicio && <BarraNavegacion />}
        <Outlet />
      </main>
    </div>
  )
}
