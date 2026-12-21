import { Suspense } from 'react'
import { HashRouter, Navigate, Route, Routes } from 'react-router-dom'
import { ProveedorSesion, useSesion } from './lib/sesion'
import { ProveedorCatalogo } from './lib/catalogo'
import Layout from './componentes/Layout'
import Inactividad from './componentes/Inactividad'
import { VerificarMfa } from './componentes/Mfa'
import Avisos from './componentes/Avisos'
import { Aviso, Boton, Cargando } from './componentes/ui'
import { ErrorDePantalla, lazyConRecarga } from './lib/versionNueva'
import Login from './paginas/Login'
import Inicio from './paginas/Inicio'
import Ventas from './paginas/Ventas'
import Ingresos from './paginas/Ingresos'
import Inventario from './paginas/Inventario'
import Productos from './paginas/Productos'
import Configuracion from './paginas/Configuracion'
import Usuarios from './paginas/Usuarios'
import Plataforma from './paginas/Plataforma'
import { CuentasCredito, EstadoCuenta, PagosCredito } from './paginas/Credito'
import Gastos from './paginas/Gastos'
import Caja from './paginas/Caja'
import Clientes from './paginas/Clientes'
import { CrearEnvio, GestionEnvios } from './paginas/Envios'

// El resumen usa chart.js: se descarga solo al abrir esa pantalla
const Reportes = lazyConRecarga(() => import('./paginas/Reportes'))
const Estadisticas = lazyConRecarga(() => import('./paginas/Estadisticas'))

function Protegida({ permiso, modulo, children }) {
  const s = useSesion()
  if ((permiso && !s.puede(permiso)) || (modulo && !s.modulo(modulo))) return <Navigate to="/" replace />
  return children
}

function Rutas() {
  const s = useSesion()
  if (s.cargando) return <Cargando />
  if (!s.autenticado) return <Login />
  if (!s.usuario) {
    if (s.esSuper) return <Navigate to="/plataforma" replace />
    return (
      <div className="mx-auto max-w-md space-y-3 p-6">
        <Aviso>{s.error || 'Tu usuario no está activo o el negocio está deshabilitado.'}</Aviso>
        <Boton onClick={s.salir}>Salir</Boton>
      </div>
    )
  }
  return (
    <ProveedorCatalogo>
      <Routes>
        <Route element={<Layout />}>
          <Route index element={<Inicio />} />
          <Route path="ventas" element={<Protegida permiso="ventas.crear"><Ventas modo="venta" key="venta" /></Protegida>} />
          <Route path="cotizaciones" element={<Protegida permiso="cotizaciones.ver" modulo="cotizaciones"><Ventas modo="cotizacion" key="cot" /></Protegida>} />
          <Route path="ingresos" element={<Protegida permiso="compras.ver"><Ingresos /></Protegida>} />
          <Route path="inventario" element={<Protegida permiso="inventario.ver"><Inventario /></Protegida>} />
          <Route path="productos" element={<Protegida permiso="productos.editar"><Productos /></Protegida>} />
          <Route path="credito" element={<Navigate to="/credito/cuentas" replace />} />
          <Route path="credito/cuentas" element={<Protegida permiso="credito.ver" modulo="credito"><CuentasCredito /></Protegida>} />
          <Route path="credito/pagos" element={<Protegida permiso="credito.abonar" modulo="credito"><PagosCredito /></Protegida>} />
          <Route path="credito/estado" element={<Protegida permiso="credito.ver" modulo="credito"><EstadoCuenta /></Protegida>} />
          <Route path="envios" element={<Protegida permiso="envios.ver" modulo="envios"><GestionEnvios /></Protegida>} />
          <Route path="envios/nuevo" element={<Protegida permiso="envios.gestionar" modulo="envios"><CrearEnvio /></Protegida>} />
          <Route path="gastos" element={<Protegida permiso="gastos.ver" modulo="gastos"><Gastos /></Protegida>} />
          <Route path="clientes" element={<Protegida permiso="clientes.ver"><Clientes /></Protegida>} />
          <Route path="caja" element={<Protegida permiso="caja.corte"><Caja /></Protegida>} />
          <Route path="reportes" element={<Protegida permiso="reportes.ver"><ErrorDePantalla><Suspense fallback={<Cargando />}><Reportes /></Suspense></ErrorDePantalla></Protegida>} />
          <Route path="estadisticas" element={<Protegida permiso="reportes.ver"><ErrorDePantalla><Suspense fallback={<Cargando />}><Estadisticas /></Suspense></ErrorDePantalla></Protegida>} />
          <Route path="usuarios" element={<Protegida permiso="usuarios.gestionar"><Usuarios /></Protegida>} />
          <Route path="configuracion" element={<Protegida permiso="config.editar"><Configuracion /></Protegida>} />
          <Route path="*" element={<Navigate to="/" replace />} />
        </Route>
      </Routes>
    </ProveedorCatalogo>
  )
}

// Antes de cualquier pantalla: si la cuenta tiene verificación en dos pasos, pedir el código
function Puerta({ children }) {
  const s = useSesion()
  if (s.autenticado && s.requiereMfa && !s.cargando) return <VerificarMfa />
  return children
}

export default function App() {
  return (
    <ProveedorSesion>
      <Inactividad />
      <Avisos />
      <Puerta>
        <HashRouter>
          <Routes>
            <Route path="/plataforma" element={<Plataforma />} />
            <Route path="/*" element={<Rutas />} />
          </Routes>
        </HashRouter>
      </Puerta>
    </ProveedorSesion>
  )
}
