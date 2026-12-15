import { useEffect, useMemo, useState } from 'react'
import Autocompletar, { Resaltar } from './Autocompletar'
import { buscar } from '../lib/busqueda'
import { useCatalogo } from '../lib/catalogo'
import { rpc } from '../lib/supabase'
import { Campo, Input } from './ui'

export const clienteVacio = () => ({ id: null, nombre: '', nit: '', telefono: '', direccion: '' })

/**
 * "Información del Cliente" como en el sistema anterior:
 *  - Escribe el nombre (o NIT, teléfono, código) y elige de la lista para usar uno existente.
 *  - Si no existe, se crea al guardar con el NIT, teléfono y dirección que se escriban.
 *  - Sin nombre = Consumidor final.
 *  - Avisa si ya hay un cliente parecido o con el mismo NIT (evita duplicados).
 */
export default function ClienteVenta({ valor, onCambio, children }) {
  const { clientesActivos, consumidorFinal } = useCatalogo()
  const [similares, setSimilares] = useState([])
  const existente = Boolean(valor.id)

  const resultados = useMemo(
    () =>
      existente
        ? []
        : buscar(clientesActivos, valor.nombre, (c) => c._texto, {
            limite: 10,
            exactos: (c) => [c.nit !== 'CF' ? c.nit : null, c.codigo, c.telefono],
            nombre: (c) => c.nombre,
          }),
    [clientesActivos, valor.nombre, existente],
  )

  // Aviso de duplicados para clientes nuevos
  useEffect(() => {
    if (existente || (valor.nombre.trim().length < 3 && valor.nit.trim().length < 5)) return setSimilares([])
    const t = setTimeout(() => {
      rpc('clientes_similares', { p_nombre: valor.nombre, p_nit: valor.nit })
        .then(setSimilares)
        .catch(() => setSimilares([]))
    }, 400)
    return () => clearTimeout(t)
  }, [valor.nombre, valor.nit, existente])

  const elegir = (c) =>
    onCambio({ id: c.id, nombre: c.nombre, nit: c.nit, telefono: c.telefono || '', direccion: c.direccion || '', codigo: c.codigo })
  const cambiar = (k) => (e) => onCambio({ ...valor, [k]: e.target.value })

  return (
    <div className="space-y-4">
      <Campo etiqueta="Nombre Cliente">
        {existente ? (
          <div className="flex items-center justify-between rounded-lg border-2 border-green-300 bg-green-50 px-4 py-2">
            <span>
              <span className="font-medium">{valor.nombre}</span> <span className="text-sm text-gray-500">({valor.codigo})</span>
            </span>
            <button type="button" className="text-sm text-red-500 hover:text-red-700" onClick={() => onCambio(clienteVacio())}>
              ✕ Quitar
            </button>
          </div>
        ) : (
          <Autocompletar
            valor={valor.nombre}
            onCambio={(t) => onCambio({ ...valor, id: null, nombre: t })}
            resultados={resultados}
            onElegir={elegir}
            placeholder={`Escriba el nombre, NIT o teléfono del cliente (vacío = ${consumidorFinal?.nombre || 'Consumidor final'})`}
            renderItem={(c) => (
              <div>
                <div className="font-medium">
                  <Resaltar texto={c.nombre} q={valor.nombre} />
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
        )}
      </Campo>

      {!existente && similares.length > 0 && (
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
          <Input value={valor.nit} onChange={cambiar('nit')} placeholder="NIT o CF" disabled={existente} />
        </Campo>
        <Campo etiqueta="Teléfono">
          <Input value={valor.telefono} onChange={cambiar('telefono')} placeholder="Teléfono" disabled={existente} />
        </Campo>
      </div>
      <Campo etiqueta="Dirección">
        <Input value={valor.direccion} onChange={cambiar('direccion')} placeholder="Dirección" disabled={existente} />
      </Campo>
    </div>
  )
}
