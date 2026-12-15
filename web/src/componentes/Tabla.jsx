import { Children, Fragment, cloneElement, isValidElement, useRef, useState } from 'react'
import { useSesion } from '../lib/sesion'

/**
 * <Tabla> se usa igual que <table>. Agrega una sola cosa: al hacer clic en un
 * encabezado se ordenan las filas (ascendente → descendente → orden original).
 *
 * No toca los datos ni la lógica de la página: ordena las filas ya armadas, leyendo
 * el texto que muestra cada celda. Por eso:
 *  - una fila con su detalle expandible (Fragment) se mueve junto, como una unidad;
 *  - solo se ordenan las filas que vienen de una lista (.map); filas fijas como
 *    "sin resultados" o "TOTAL" se quedan en su lugar;
 *  - una columna sin datos ordenables (botones de acción, casillas) no se puede clicar;
 *  - un encabezado que ya tiene su propio onClick se respeta tal cual.
 *
 * alOrdenar(col, dir) (opcional): avisa a la página cuando cambia el orden (dir 0 = original);
 * sirve, por ejemplo, para mostrar todas las filas si la tabla tenía un "Mostrar más".
 *
 * exportar="Nombre" (opcional): muestra un botón "Excel" que descarga la tabla tal como se ve.
 * prepararExportacion() (opcional): se llama antes de exportar (p. ej. para mostrar todas las filas).
 * movil="tabla" (opcional): en celulares no convertir las filas en tarjetas.
 */
export default function Tabla({ children, alOrdenar, exportar, prepararExportacion, movil = 'tarjetas', className = '', ...props }) {
  const [orden, setOrden] = useState({ col: null, dir: 0 }) // dir: 1 asc, -1 desc, 0 original
  const ref = useRef(null)
  const sesion = useSesion()
  const [exportando, setExportando] = useState('')

  const partes = Children.toArray(children)
  const thead = partes.find((p) => isValidElement(p) && p.type === 'thead')
  const tbodys = partes.filter((p) => isValidElement(p) && p.type === 'tbody')

  // Valor de cada columna para cada fila de las listas del cuerpo
  const listas = []
  tbodys.forEach((tb) => trozos(tb.props.children).forEach((h) => Array.isArray(h) && listas.push(h)))
  const ordenable = new Set()
  if (thead) {
    const columnas = celdasEncabezado(thead).length
    for (let c = 0; c < columnas; c++) {
      const vistos = new Set()
      for (const lista of listas) for (const fila of lista) vistos.add(textoColumna(fila, c))
      vistos.delete('')
      if (vistos.size > 1) ordenable.add(c)
    }
  }

  // Nombre de cada columna, para mostrarlo junto al valor cuando la tabla se ve como tarjetas en el celular
  const etiquetas = thead ? celdasEncabezado(thead).map((th) => texto(th.props.children).replace(/\s+/g, ' ').trim()) : []
  const conEtiquetas = (fila) => {
    if (movil !== 'tarjetas' || !etiquetas.length) return fila
    const poner = (tr) => {
      let c = 0
      const celdas = Children.toArray(tr.props.children).map((td) => {
        if (!isValidElement(td)) return td
        const et = etiquetas[c++]
        return et && !td.props.colSpan ? cloneElement(td, { 'data-etiqueta': et }) : td
      })
      return cloneElement(tr, {}, ...celdas)
    }
    if (isValidElement(fila) && fila.type === 'tr') return poner(fila)
    if (isValidElement(fila) && fila.type === Fragment) {
      let hecho = false
      const hijos = Children.toArray(fila.props.children).map((h) => {
        if (!hecho && isValidElement(h) && h.type === 'tr') {
          hecho = true
          return poner(h)
        }
        return h
      })
      return cloneElement(fila, {}, ...hijos)
    }
    return fila
  }

  const clic = (c) => {
    const dir = orden.col !== c ? 1 : orden.dir === 1 ? -1 : orden.dir === -1 ? 0 : 1
    setOrden({ col: dir ? c : null, dir })
    alOrdenar?.(dir ? c : null, dir)
  }

  const nuevoThead = thead && cloneElement(thead, {}, mapearFilaEncabezado(thead, (th, c) => {
    if (!ordenable.has(c) || th.props.onClick) return th
    const activo = orden.col === c && orden.dir !== 0
    return cloneElement(
      th,
      {
        onClick: () => clic(c),
        title: th.props.title || 'Clic para ordenar',
        'aria-sort': activo ? (orden.dir === 1 ? 'ascending' : 'descending') : undefined,
        className: `${th.props.className || ''} cursor-pointer select-none transition-colors hover:bg-black/5 group`,
      },
      // La flecha va pegada al texto en la misma línea, para no bajar ni desalinear el encabezado
      <span className="inline-flex items-center gap-1 align-middle">
        <span className="whitespace-nowrap">{th.props.children}</span>
        <span
          aria-hidden="true"
          className={`shrink-0 text-[0.7em] leading-none transition-opacity ${activo ? 'text-blue-600 opacity-100' : 'opacity-0 group-hover:opacity-40'}`}
        >
          {activo ? (orden.dir === 1 ? '▲' : '▼') : '↕'}
        </span>
      </span>,
    )
  }))

  const ordenarLista = (lista) => {
    if (orden.col === null || !orden.dir) return lista
    const c = orden.col
    return lista
      .map((fila, i) => ({ fila, i, v: valor(textoColumna(fila, c)) }))
      .sort((a, b) => comparar(a.v, b.v, orden.dir) || a.i - b.i)
      .map((x) => x.fila)
  }

  const cuerpo = partes.map((p) => {
    if (p === thead) return nuevoThead
    if (isValidElement(p) && p.type === 'tbody') {
      const hijos = trozos(p.props.children).map((h) => (Array.isArray(h) ? ordenarLista(h).map(conEtiquetas) : h))
      return cloneElement(p, {}, ...hijos)
    }
    return p
  })

  const tabla = (
    <table ref={ref} className={`${className} ${movil === 'tarjetas' ? 'tabla-tarjetas' : ''}`} {...props}>
      {cuerpo}
    </table>
  )
  if (!exportar) return tabla

  const aExcel = async () => {
    setExportando('Preparando…')
    try {
      let deshacer
      try {
        if (prepararExportacion) {
          deshacer = await prepararExportacion() // puede devolver una función para dejar la tabla como estaba
          await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))) // esperar a que se dibujen todas las filas
        }
        const { exportarTablaExcel } = await import('../lib/excel')
        const n = await exportarTablaExcel(ref.current, exportar, sesion?.moneda || 'Q')
        setExportando(`✔ ${n} fila(s) exportada(s)`)
      } finally {
        if (typeof deshacer === 'function') deshacer()
      }
    } catch (e) {
      setExportando(e.message)
    }
    setTimeout(() => setExportando(''), 3500)
  }
  return (
    <>
      <BotonExcel onClick={aExcel} estado={exportando} />
      {tabla}
    </>
  )
}

// Partes del <tbody>: las listas (.map) quedan como arreglos; lo demás, como elementos sueltos.
// <tbody>{lista.map(...)}</tbody> llega como un solo arreglo con keys: es una lista.
function trozos(hijos) {
  if (!Array.isArray(hijos)) return [hijos]
  const esLista = hijos.length > 0 && hijos.every((h) => !isValidElement(h) || h.key != null) && hijos.some(isValidElement)
  return esLista ? [hijos] : hijos
}

// ---------- encabezado ----------
function filasEncabezado(thead) {
  return Children.toArray(thead.props.children).filter((x) => isValidElement(x) && x.type === 'tr')
}
function celdasEncabezado(thead) {
  const filas = filasEncabezado(thead)
  const ultima = filas[filas.length - 1]
  return ultima ? Children.toArray(ultima.props.children).filter(isValidElement) : []
}
function mapearFilaEncabezado(thead, fn) {
  // (Children.toArray crea copias, así que la última fila se busca por posición)
  const hijos = Children.toArray(thead.props.children)
  let ultima = -1
  hijos.forEach((x, i) => isValidElement(x) && x.type === 'tr' && (ultima = i))
  return hijos.map((x, i) => {
    if (i !== ultima) return x
    let c = 0
    const celdas = Children.toArray(x.props.children).map((th) => (isValidElement(th) ? fn(th, c++) : th))
    return cloneElement(x, {}, ...celdas)
  })
}

// ---------- texto de una celda ----------
function primeraFila(fila) {
  if (!isValidElement(fila)) return null
  if (fila.type === 'tr') return fila
  if (fila.type === Fragment) {
    for (const h of Children.toArray(fila.props.children)) {
      const tr = primeraFila(h)
      if (tr) return tr
    }
  }
  return null
}
function textoColumna(fila, c) {
  const tr = primeraFila(fila)
  if (!tr) return ''
  const celdas = Children.toArray(tr.props.children).filter(isValidElement)
  if (!celdas[c]) return ''
  const t = texto(celdas[c]).replace(/\s+/g, ' ').trim()
  return /[\p{L}\p{N}]/u.test(t) ? t : '' // solo símbolos (▼, 🗑️…) no cuentan
}
const IGNORAR = new Set(['className', 'style', 'children', 'key', 'href', 'src', 'id', 'name', 'placeholder', 'variante', 'type', 'title', 'disabled'])
function texto(n) {
  if (n == null || typeof n === 'boolean') return ''
  if (typeof n === 'string' || typeof n === 'number') return String(n)
  if (Array.isArray(n)) return n.map(texto).join(' ')
  if (!isValidElement(n)) return ''
  const p = n.props || {}
  if (n.type === 'input' || n.type === 'select' || n.type === 'textarea') {
    if (p.type === 'checkbox' || p.type === 'radio') return ''
    return String(p.value ?? p.defaultValue ?? '')
  }
  if (p.children != null) return texto(p.children)
  // Componente sin hijos (p. ej. <Insignia estado="PENDIENTE" />): usar sus datos simples
  if (typeof n.type !== 'string') {
    return Object.entries(p)
      .filter(([k, v]) => !IGNORAR.has(k) && (typeof v === 'string' || typeof v === 'number'))
      .map(([, v]) => v)
      .join(' ')
  }
  return ''
}

// ---------- comparación ----------
// Convierte lo que se ve en pantalla en algo comparable: fechas dd/mm/aaaa, montos Q1,234.50, números, horas o texto.
function valor(t) {
  if (!t) return { tipo: 3 }
  const f = t.match(/^(\d{1,2})\/(\d{1,2})\/(\d{4})(?:[ ,]+(\d{1,2}):(\d{2})(?::(\d{2}))?)?/)
  if (f) return { tipo: 0, n: Date.UTC(+f[3], +f[2] - 1, +f[1], +(f[4] || 0), +(f[5] || 0), +(f[6] || 0)) }
  const h = t.match(/^(\d{1,2}):(\d{2})(?::(\d{2}))?$/)
  if (h) return { tipo: 0, n: +h[1] * 3600 + +h[2] * 60 + +(h[3] || 0) }
  const limpio = t.replace(/−/g, '-').replace(/^([-+]?)\s*(?:US\$|Q|\$|€|L|₡)\s*/i, '$1').replace(/(?<=\d),(?=\d{3}\b)/g, '').replace(/\s*(%|u|und\.?|unid\.?|uds\.?)$/i, '')
  if (/^[-+]?\d+(\.\d+)?$/.test(limpio)) return { tipo: 0, n: parseFloat(limpio) }
  // Número con una nota al lado o debajo ("5 (general)", "3 devuelto 1", "Q25.00 Q30.00"): manda el número
  const inicio = limpio.match(/^([-+]?\d+(?:\.\d+)?)\s/)
  if (inicio) return { tipo: 0, n: parseFloat(inicio[1]) }
  return { tipo: 1, s: t.replace(/(?<=\d),(?=\d{3}\b)/g, '') } // "Q1,000" se compara como 1000 dentro del texto
}
const intl = new Intl.Collator('es', { numeric: true, sensitivity: 'base' })
function comparar(a, b, dir) {
  // Las celdas vacías siempre al final, en cualquier dirección
  if (a.tipo === 3 || b.tipo === 3) return a.tipo === b.tipo ? 0 : a.tipo === 3 ? 1 : -1
  if (a.tipo !== b.tipo) return (a.tipo - b.tipo) * dir
  return (a.tipo === 0 ? a.n - b.n : intl.compare(a.s, b.s)) * dir
}

/** Botón "Excel" de las tablas (mismo estilo en todo el sistema). */
export function BotonExcel({ onClick, estado = '', className = 'mb-2' }) {
  return (
    <div className={`flex items-center justify-end gap-2 ${className}`}>
      {estado && <span className="text-xs text-gray-500">{estado}</span>}
      <button
        type="button"
        onClick={onClick}
        disabled={estado === 'Preparando…'}
        title="Descargar esta tabla en Excel (con el orden y los filtros que ves)"
        className="inline-flex items-center gap-1 rounded-lg border border-green-200 bg-green-50 px-2.5 py-1 text-xs font-medium text-green-700 transition-colors hover:bg-green-100 disabled:opacity-60"
      >
        <svg viewBox="0 0 24 24" className="h-4 w-4" fill="none" stroke="currentColor" strokeWidth="2" strokeLinecap="round" strokeLinejoin="round">
          <path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z" />
          <path d="M14 2v6h6" />
          <path d="m9 13 4 5M13 13l-4 5" />
        </svg>
        Excel
      </button>
    </div>
  )
}
