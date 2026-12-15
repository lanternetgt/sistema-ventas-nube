import { forwardRef, useEffect, useImperativeHandle, useRef, useState } from 'react'
import { claseInput } from './ui'

/**
 * Autocompletado genérico, manejable con teclado:
 *  ↑ ↓ para moverse, Enter para elegir, Esc para cerrar.
 *  onEnterSinSeleccion: útil para el lector de código de barras (escribe + Enter).
 *
 * props:
 *  valor, onCambio(texto), resultados (array), renderItem(item, activo),
 *  onElegir(item), extra (nodo al final de la lista, ej. "+ Crear nuevo"),
 *  onEnterSinSeleccion(texto)
 */
const Autocompletar = forwardRef(function Autocompletar(
  { valor, onCambio, resultados, renderItem, onElegir, extra, onEnterSinSeleccion, placeholder, autoFocus, className = '', ...resto },
  ref,
) {
  const [abierto, setAbierto] = useState(false)
  const [activo, setActivo] = useState(0)
  const input = useRef(null)
  const lista = useRef(null)

  useImperativeHandle(ref, () => ({ focus: () => input.current?.focus(), select: () => input.current?.select() }))

  useEffect(() => setActivo(0), [valor])

  useEffect(() => {
    lista.current?.querySelector(`[data-i="${activo}"]`)?.scrollIntoView({ block: 'nearest' })
  }, [activo])

  const elegir = (it) => {
    onElegir(it)
    setAbierto(false)
  }

  const teclas = (e) => {
    if (e.key === 'ArrowDown') {
      e.preventDefault()
      setAbierto(true)
      setActivo((a) => Math.min(a + 1, resultados.length - 1))
    } else if (e.key === 'ArrowUp') {
      e.preventDefault()
      setActivo((a) => Math.max(a - 1, 0))
    } else if (e.key === 'Enter') {
      e.preventDefault()
      if (abierto && resultados[activo]) elegir(resultados[activo])
      else onEnterSinSeleccion?.(valor)
    } else if (e.key === 'Escape') {
      setAbierto(false)
    }
  }

  const mostrar = abierto && valor && (resultados.length > 0 || extra)

  return (
    <div className={`relative ${className}`}>
      <input
        ref={input}
        className={claseInput}
        value={valor}
        placeholder={placeholder}
        autoFocus={autoFocus}
        autoComplete="off"
        onChange={(e) => {
          onCambio(e.target.value)
          setAbierto(true)
        }}
        onFocus={() => setAbierto(true)}
        onBlur={() => setTimeout(() => setAbierto(false), 150)}
        onKeyDown={teclas}
        {...resto}
      />
      {mostrar && (
        <ul ref={lista} className="absolute z-40 mt-1 max-h-80 w-full overflow-y-auto rounded-lg border border-gray-200 bg-white py-1 shadow-lg">
          {resultados.map((it, i) => (
            <li
              key={it.id ?? i}
              data-i={i}
              onMouseDown={(e) => {
                e.preventDefault()
                elegir(it)
              }}
              onMouseEnter={() => setActivo(i)}
              className={`cursor-pointer px-3 py-2 text-sm ${i === activo ? 'bg-primario/10' : ''}`}
            >
              {renderItem(it, i === activo)}
            </li>
          ))}
          {extra && <li className="border-t">{extra}</li>}
        </ul>
      )}
    </div>
  )
})

export default Autocompletar

// Resalta las palabras buscadas dentro del texto
export function Resaltar({ texto, q }) {
  if (!q) return texto
  const quitar = (s) => s.normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase()
  const toks = quitar(q).split(/\s+/).filter((t) => t.length > 0)
  const base = quitar(texto)
  const marcas = new Array(texto.length).fill(false)
  for (const t of toks) {
    let i = base.indexOf(t)
    while (i >= 0) {
      for (let k = i; k < i + t.length; k++) marcas[k] = true
      i = base.indexOf(t, i + 1)
    }
  }
  const partes = []
  let actual = ''
  let modo = marcas[0]
  for (let i = 0; i < texto.length; i++) {
    if (marcas[i] !== modo) {
      partes.push([modo, actual])
      actual = ''
      modo = marcas[i]
    }
    actual += texto[i]
  }
  partes.push([modo, actual])
  return partes.map(([m, s], i) => (m ? <mark key={i} className="bg-yellow-200 rounded-sm">{s}</mark> : <span key={i}>{s}</span>))
}
