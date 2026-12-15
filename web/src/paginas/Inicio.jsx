import { Link } from 'react-router-dom'
import { useSesion } from '../lib/sesion'
import { opcionesMenu } from '../componentes/Layout'

// "Panel de Control" del sistema anterior: tarjetas de vidrio con ícono, título y descripción
export default function Inicio() {
  const s = useSesion()
  const opciones = opcionesMenu(s)
  const modulos = opciones.filter((m) => !m.admin)
  const admin = opciones.filter((m) => m.admin)

  const tarjeta = (m, i) => (
    <Link key={m.a} to={m.a} className="glass-card card-stagger block rounded-xl p-6 text-center shadow-lg hover:shadow-xl" style={{ animationDelay: `${i * 0.08}s` }}>
      <div className={`mb-4 text-4xl ${m.colorIcono}`}>{m.icono}</div>
      <h2 className="mb-2 text-xl font-semibold text-gray-800">{m.texto}</h2>
      <p className="text-gray-600">{m.desc}</p>
    </Link>
  )

  return (
    <div className="py-4">
      <div className="mb-8 text-center">
        <h2 className="mb-2 text-3xl font-bold text-gray-800">Panel de Control</h2>
        <p className="text-gray-600">Selecciona un módulo para comenzar</p>
      </div>
      <div className="mx-auto grid max-w-6xl grid-cols-1 gap-6 md:grid-cols-2 lg:grid-cols-4">{modulos.map(tarjeta)}</div>
      {admin.length > 0 && (
        <div className="mx-auto mt-12 max-w-6xl">
          <h3 className="mb-6 text-center text-2xl font-bold text-gray-800">Administración</h3>
          <div className="grid grid-cols-1 gap-6 md:grid-cols-2 lg:grid-cols-3">{admin.map((m, i) => tarjeta(m, modulos.length + i))}</div>
        </div>
      )}
      {s.negocio?.eslogan && (
        <div className="mt-12 text-center text-sm text-gray-500">
          <p className="italic">“{s.negocio.nombre_comercial || s.negocio.nombre}: {s.negocio.eslogan}”</p>
        </div>
      )}
    </div>
  )
}
