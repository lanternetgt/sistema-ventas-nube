import { forwardRef, useMemo, useState } from 'react'
import Autocompletar, { Resaltar } from './Autocompletar'
import { buscar, normalizar } from '../lib/busqueda'
import { useCatalogo } from '../lib/catalogo'
import { useSesion } from '../lib/sesion'
import { cantidad, dinero } from '../lib/formato'

/**
 * Buscador de productos con stock y precio.
 *  - Lector de código de barras: si el texto coincide exacto con un código, Enter lo agrega.
 *  - onCrear(texto): si se pasa, muestra "+ Nuevo producto" (útil en Ingresos).
 */
const BuscadorProducto = forwardRef(function BuscadorProducto({ onElegir, onEscaneo, onCrear, incluirInactivos = false, mostrarStock = true, placeholder, ...props }, ref) {
  const { productos, productosActivos, stock } = useCatalogo()
  const { moneda, negocio } = useSesion()
  const general = Number(negocio?.stock_minimo_general ?? 5)
  const [q, setQ] = useState('')
  const base = incluirInactivos ? productos : productosActivos

  const resultados = useMemo(
    () =>
      buscar(base, q, (p) => p._texto, {
        limite: 15,
        exactos: (p) => [p.codigo, p.codigo_barras],
        nombre: (p) => p.nombre,
      }),
    [base, q],
  )

  const elegir = (p) => {
    onElegir(p)
    setQ('')
  }

  const porCodigo = (texto) => {
    const t = normalizar(texto)
    const p = base.find((x) => normalizar(x.codigo) === t || (x.codigo_barras && normalizar(x.codigo_barras) === t))
    if (p) {
      // Lector de código de barras: agrega directo si la pantalla lo permite
      if (onEscaneo) {
        onEscaneo(p)
        setQ('')
      } else elegir(p)
    }
    else if (resultados.length === 1) elegir(resultados[0])
  }

  return (
    <Autocompletar
      ref={ref}
      valor={q}
      onCambio={setQ}
      resultados={resultados}
      onElegir={elegir}
      onEnterSinSeleccion={porCodigo}
      placeholder={placeholder || "Escriba el nombre o ID del producto (o escanee el código)"}
      renderItem={(p) => {
        const s = stock[p.id] ?? 0
        return (
          <div className="flex items-center justify-between gap-3">
            <div className="min-w-0">
              <div className="truncate font-medium">
                <Resaltar texto={p.nombre} q={q} />
              </div>
              <div className="text-xs text-gray-500">
                {p.codigo}
                {p.marca ? ` · ${p.marca}` : ''}
                {!p.activo ? ' · INACTIVO' : ''}
              </div>
            </div>
            <div className="shrink-0 text-right">
              <div className="font-semibold">{dinero(p.precio_venta, moneda)}</div>
              {mostrarStock && (
                <div className={`text-xs ${s <= 0 ? 'text-red-600' : s < (Number(p.stock_minimo) > 0 ? Number(p.stock_minimo) : general) ? 'text-amber-600' : 'text-gray-500'}`}>
                  {s <= 0 ? 'Sin stock' : `Stock: ${cantidad(s)}`}
                </div>
              )}
            </div>
          </div>
        )
      }}
      extra={
        onCrear && q.trim().length > 1 ? (
          <button
            className="w-full px-3 py-2 text-left text-sm text-primario hover:bg-primario/10"
            onMouseDown={(e) => {
              e.preventDefault()
              onCrear(q.trim())
              setQ('')
            }}
          >
            + Nuevo producto “{q.trim()}”
          </button>
        ) : null
      }
      {...props}
    />
  )
})

export default BuscadorProducto
