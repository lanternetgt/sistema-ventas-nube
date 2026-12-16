import { useEffect, useMemo, useState } from 'react'
import Autocompletar, { Resaltar } from './Autocompletar'
import { buscar, normalizar } from '../lib/busqueda'
import { useCatalogo } from '../lib/catalogo'
import { useSesion } from '../lib/sesion'
import { rpc } from '../lib/supabase'
import { Campo, Input } from './ui'

export const clienteVacio = () => ({ id: null, nombre: '', nit: '', telefono: '', direccion: '', original: null, esCF: false, soltado: null })

// Menos letras que esto al borrar el nombre de un cliente elegido = se deja de usar ese cliente (pasa a cliente nuevo)
const MIN_LETRAS = 3
const CAMPOS = { nombre: 'nombre', nit: 'NIT', telefono: 'teléfono', direccion: 'dirección' }
const limpio = (t) => (t || '').trim().replace(/\s+/g, ' ')
const nitLimpio = (t) => (limpio(t) || 'CF').toUpperCase().replace(/[\s-]/g, '')

/** Datos del cliente que se envían al registrar la venta o cotización. */
export function datosClienteParaVenta(c) {
  if (c.id) {
    return c.esCF ? { cliente_id: c.id } : { cliente_id: c.id, cliente: { nombre: limpio(c.nombre), nit: c.nit, telefono: c.telefono, direccion: c.direccion } }
  }
  return limpio(c.nombre) ? { cliente: { nombre: limpio(c.nombre), nit: c.nit, telefono: c.telefono, direccion: c.direccion } } : {}
}

/** Cliente elegido de la lista, con una copia de sus datos para saber qué cambió. */
export function clienteDesdeRegistro(c) {
  const d = { nombre: c.nombre, nit: c.nit || 'CF', telefono: c.telefono || '', direccion: c.direccion || '' }
  return { id: c.id, codigo: c.codigo, ...d, original: d, esCF: Boolean(c.es_consumidor_final), soltado: null }
}

/**
 * "Información del Cliente", con el mismo comportamiento del sistema anterior:
 *  - Elige de la lista para usar un cliente existente. Sus datos (incluido el nombre) se pueden corregir:
 *    al completar la venta se actualizan en el registro del cliente.
 *  - Si borras el nombre del cliente elegido y quedan menos de 3 letras, se deja de usar ese cliente
 *    y lo que escribas se toma como un cliente nuevo (se indica en pantalla).
 *  - Nombre escrito sin elegir: si coincide exactamente con un cliente existente (o con su NIT), se usa ese;
 *    si no, se crea uno nuevo al guardar.  Sin nombre = cliente general.
 *  - El recuadro de colores indica siempre qué va a pasar.
 */
export default function ClienteVenta({ valor, onCambio, children }) {
  const { clientesActivos, consumidorFinal } = useCatalogo()
  const puedeEditar = useSesion().puede('clientes.editar')
  const [similares, setSimilares] = useState([])
  const existente = Boolean(valor.id)
  const nombre = valor.nombre || ''

  // Sugerencias mientras se escribe un cliente que aún no está elegido
  const resultados = useMemo(
    () =>
      existente
        ? []
        : buscar(clientesActivos, nombre, (c) => c._texto, {
            limite: 10,
            exactos: (c) => [c.nit !== 'CF' ? c.nit : null, c.codigo, c.telefono],
            nombre: (c) => c.nombre,
          }),
    [clientesActivos, nombre, existente],
  )

  // Cliente nuevo cuyo nombre exacto (o NIT) ya existe: el servidor usará ese
  const coincide = useMemo(() => {
    if (existente || !limpio(nombre)) return null
    const nit = nitLimpio(valor.nit)
    if (nit !== 'CF') {
      const porNit = clientesActivos.find((c) => c.nit === nit)
      if (porNit) return { cliente: porNit, por: 'NIT' }
    }
    const n = normalizar(limpio(nombre))
    const iguales = clientesActivos.filter((c) => !c.es_consumidor_final && normalizar(c.nombre) === n)
    return iguales.length === 1 ? { cliente: iguales[0], por: 'nombre' } : null
  }, [existente, nombre, valor.nit, clientesActivos])

  // Aviso de duplicados para clientes nuevos (parecidos, no idénticos)
  useEffect(() => {
    if (existente || coincide || (limpio(nombre).length < 3 && limpio(valor.nit).length < 5)) return setSimilares([])
    const t = setTimeout(() => {
      rpc('clientes_similares', { p_nombre: nombre, p_nit: valor.nit })
        .then(setSimilares)
        .catch(() => setSimilares([]))
    }, 400)
    return () => clearTimeout(t)
  }, [nombre, valor.nit, existente, coincide])

  const elegir = (c) => onCambio(clienteDesdeRegistro(c))

  const cambiarNombre = (t) => {
    if (!existente) return onCambio({ ...valor, nombre: t, soltado: limpio(t) ? valor.soltado : null })
    // Cliente elegido: corregir el nombre lo actualiza; borrarlo casi todo lo suelta (cliente nuevo)
    if (valor.esCF || limpio(t).length < MIN_LETRAS) {
      return onCambio({ ...clienteVacio(), nombre: t, soltado: valor.original?.nombre || valor.nombre })
    }
    onCambio({ ...valor, nombre: t })
  }
  const cambiar = (k) => (e) => onCambio({ ...valor, [k]: e.target.value })

  // Qué campos cambiaron respecto al registro del cliente
  const cambios = existente && valor.original && !valor.esCF
    ? Object.keys(CAMPOS).filter((k) => (k === 'nit' ? nitLimpio(valor[k]) !== nitLimpio(valor.original[k]) : limpio(valor[k]) !== limpio(valor.original[k])))
    : []

  let modo = null
  if (existente) modo = valor.esCF ? 'general' : cambios.length ? 'actualizar' : 'existente'
  else if (limpio(nombre)) modo = coincide ? 'coincide' : 'nuevo'

  const ESTILO = {
    existente: 'border-blue-200 bg-blue-50 text-blue-800',
    general: 'border-gray-200 bg-gray-50 text-gray-700',
    actualizar: 'border-yellow-300 bg-yellow-50 text-yellow-800',
    coincide: 'border-blue-200 bg-blue-50 text-blue-800',
    nuevo: 'border-green-200 bg-green-50 text-green-800',
  }

  return (
    <div className="space-y-4">
      <Campo etiqueta="Nombre Cliente">
        <div className="relative">
          <Autocompletar
            valor={nombre}
            onCambio={cambiarNombre}
            resultados={resultados}
            onElegir={elegir}
            placeholder={`Escriba el nombre, NIT o teléfono del cliente (vacío = ${consumidorFinal?.nombre || 'Consumidor final'})`}
            renderItem={(c) => (
              <div>
                <div className="font-medium">
                  <Resaltar texto={c.nombre} q={nombre} />
                  {c.es_consumidor_final && (
                    <span className="ml-2 rounded bg-gray-100 px-1.5 py-0.5 text-xs font-normal text-gray-600">cliente general · solo contado</span>
                  )}
                </div>
                <div className="text-xs text-gray-500">
                  {c.codigo} · NIT {c.nit}
                  {c.telefono ? ` · Tel. ${c.telefono}` : ''}
                  {c.direccion ? ` · ${c.direccion}` : ''}
                </div>
              </div>
            )}
          />
          {existente && (
            <button
              type="button"
              title="Quitar cliente"
              className="absolute right-2 top-1/2 -translate-y-1/2 rounded px-1.5 text-gray-400 hover:bg-gray-100 hover:text-red-600"
              onClick={() => onCambio(clienteVacio())}
            >
              ✕
            </button>
          )}
        </div>
      </Campo>

      {modo && (
        <div className={`rounded-lg border p-3 text-sm ${ESTILO[modo]}`} data-modo-cliente={modo}>
          {modo === 'existente' && (
            <p>
              👤 <b>Cliente existente</b> {valor.codigo && <span className="text-xs">({valor.codigo})</span>}: se usará sin cambios.{' '}
              {puedeEditar ? 'Puedes corregir sus datos aquí y se actualizarán al completar.' : 'Para corregir sus datos se necesita el permiso "Crear y editar clientes".'}
            </p>
          )}
          {modo === 'general' && <p>👤 <b>Cliente general</b>: solo ventas al contado; sus datos no se modifican.</p>}
          {modo === 'actualizar' && !puedeEditar && (
            <p data-sin-permiso-cliente>
              ⚠️ <b>Cambiaste el nombre de {valor.original.nombre}</b>, pero no tienes permiso para modificar clientes: la venta se rechazará.
              Deja el nombre como estaba, o bórralo para escribir un cliente nuevo.
            </p>
          )}
          {modo === 'actualizar' && puedeEditar && (
            <p>
              ✏️ <b>Actualizando cliente</b> {valor.codigo && <span className="text-xs">({valor.codigo})</span>}: al completar se guardará el cambio de{' '}
              <b>{cambios.map((k) => CAMPOS[k]).join(', ')}</b>
              {cambios.includes('nombre') && (
                <>
                  {' '}
                  (antes: <i>{valor.original.nombre}</i>)
                </>
              )}
              .
            </p>
          )}
          {modo === 'coincide' && (
            <p>
              👤 <b>Cliente existente por {coincide.por}</b>: se usará <b>{coincide.cliente.nombre}</b> ({coincide.cliente.codigo})
              {puedeEditar ? ' y se actualizarán sus datos con lo que escribas.' : ' con sus datos registrados.'}
            </p>
          )}
          {modo === 'nuevo' && (
            <p>
              ✨ <b>Nuevo cliente</b>: se creará con los datos ingresados al completar.
              {valor.soltado && (
                <>
                  {' '}
                  Ya no se usa a <i>{valor.soltado}</i>.
                </>
              )}
            </p>
          )}
          <p className="mt-1 text-xs opacity-75">
            Elige de la lista para usar un cliente existente. Para cambiar de cliente, borra el nombre (deja menos de {MIN_LETRAS} letras) o presiona ✕.
          </p>
        </div>
      )}

      {!existente && !coincide && similares.length > 0 && (
        <div className="rounded-lg border border-amber-200 bg-amber-50 p-3 text-sm text-amber-800">
          <div className="mb-1 font-medium">⚠️ ¿Es alguno de estos clientes? Elígelo para no duplicarlo:</div>
          {similares.map((s) => (
            <button key={s.id} type="button" className="block w-full rounded px-2 py-1 text-left hover:bg-amber-100" onClick={() => elegir(s)}>
              {s.nombre} · NIT {s.nit} {s.telefono ? `· ${s.telefono}` : ''} <span className="text-xs">({s.motivo})</span>
            </button>
          ))}
        </div>
      )}

      {children}

      <div className="grid grid-cols-1 gap-4 md:grid-cols-2">
        <Campo etiqueta="NIT">
          <Input value={valor.nit} onChange={cambiar('nit')} placeholder="NIT o CF" disabled={valor.esCF || (existente && !puedeEditar)} />
        </Campo>
        <Campo etiqueta="Teléfono">
          <Input value={valor.telefono} onChange={cambiar('telefono')} placeholder="Teléfono" disabled={valor.esCF || (existente && !puedeEditar)} />
        </Campo>
      </div>
      <Campo etiqueta="Dirección">
        <Input value={valor.direccion} onChange={cambiar('direccion')} placeholder="Dirección" disabled={valor.esCF || (existente && !puedeEditar)} />
      </Campo>
    </div>
  )
}
