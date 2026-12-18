import { forwardRef, useEffect, useRef, useState } from 'react'

// Estilos tomados del sistema anterior (Tailwind): mismos botones, campos y tarjetas.

export function Boton({ variante = 'primario', className = '', ...props }) {
  const estilos = {
    // "➕ Agregar al Carrito" del sistema anterior
    primario: 'bg-gradient-to-r from-blue-500 to-indigo-600 text-white hover:shadow-lg hover:from-blue-600 hover:to-indigo-700',
    // "✓ Completar Orden de Contado"
    exito: 'bg-gradient-to-r from-green-500 to-emerald-600 text-white hover:shadow-lg hover:from-green-600 hover:to-emerald-700',
    // "💳 Completar Venta a Crédito"
    credito: 'bg-gradient-to-r from-purple-500 to-indigo-600 text-white hover:shadow-lg hover:from-purple-600 hover:to-indigo-700',
    secundario: 'bg-white text-gray-700 border border-gray-300 hover:bg-gray-50',
    gris: 'bg-gray-500 text-white hover:bg-gray-600',
    peligro: 'bg-red-500 text-white hover:bg-red-600',
    texto: 'text-blue-600 hover:text-blue-800 hover:underline px-1 !py-1',
  }
  return (
    <button
      className={`inline-flex items-center justify-center gap-1 rounded-lg px-4 py-2 text-sm font-medium transition-all disabled:cursor-not-allowed disabled:!bg-none disabled:!bg-gray-400 disabled:!text-gray-200 disabled:!shadow-none ${estilos[variante]} ${className}`}
      {...props}
    />
  )
}

export function Campo({ etiqueta, children, className = '', ayuda }) {
  return (
    <label className={`block ${className}`}>
      {etiqueta && <span className="mb-2 block text-sm font-medium text-gray-700">{etiqueta}</span>}
      {children}
      {ayuda && <span className="mt-1 block text-xs text-gray-500">{ayuda}</span>}
    </label>
  )
}

export const claseInput =
  'w-full rounded-lg border border-gray-300 bg-white px-4 py-2 outline-none transition-all focus:border-transparent focus:ring-2 focus:ring-blue-500 disabled:bg-gray-100'

export const Input = forwardRef(function Input(props, ref) {
  return <input ref={ref} {...props} className={`${claseInput} ${props.className || ''}`} />
})

export const Select = forwardRef(function Select(props, ref) {
  return <select ref={ref} {...props} className={`${claseInput} ${props.className || ''}`} />
})

// Modales abiertos, del más antiguo al más reciente: Esc cierra solo el de arriba
const pilaModales = []
export function Modal({ abierto, titulo, onCerrar, children, ancho = 'max-w-lg' }) {
  const cerrar = useRef(onCerrar)
  cerrar.current = onCerrar
  useEffect(() => {
    if (!abierto) return
    const yo = {}
    pilaModales.push(yo)
    const f = (e) => {
      if (e.key !== 'Escape' || pilaModales[pilaModales.length - 1] !== yo) return
      e.stopImmediatePropagation()
      cerrar.current?.()
    }
    window.addEventListener('keydown', f)
    return () => {
      window.removeEventListener('keydown', f)
      const i = pilaModales.indexOf(yo)
      if (i >= 0) pilaModales.splice(i, 1)
    }
  }, [abierto])
  if (!abierto) return null
  return (
    <div className="fixed inset-0 z-50 flex items-start justify-center overflow-y-auto bg-black/50 p-4 pt-16" onMouseDown={onCerrar}>
      <div className={`w-full ${ancho} rounded-2xl bg-white shadow-2xl`} onMouseDown={(e) => e.stopPropagation()}>
        <div className="flex items-center justify-between border-b px-6 py-4">
          <h2 className="text-lg font-bold text-gray-800">{titulo}</h2>
          <button className="text-2xl leading-none text-gray-400 hover:text-gray-700" onClick={onCerrar} aria-label="Cerrar">
            ×
          </button>
        </div>
        <div className="p-6">{children}</div>
      </div>
    </div>
  )
}

export function Aviso({ tipo = 'error', children }) {
  if (!children) return null
  const c = {
    error: 'bg-red-50 text-red-700 border-red-200',
    ok: 'bg-green-50 text-green-700 border-green-200',
    info: 'bg-blue-50 text-blue-700 border-blue-200',
    alerta: 'bg-amber-50 text-amber-800 border-amber-200',
  }[tipo]
  return <div className={`rounded-lg border px-4 py-3 text-sm ${c}`}>{children}</div>
}

// Tarjeta principal: "bg-white rounded-2xl shadow-lg p-6" con título "🛒 Registro de Ventas"
export function Tarjeta({ titulo, icono, acciones, children, className = '' }) {
  return (
    <section className={`rounded-2xl bg-white p-6 shadow-lg ${className}`}>
      {(titulo || acciones) && (
        <div className="mb-6 flex flex-wrap items-center justify-between gap-2">
          {titulo && (
            <h2 className="flex items-center gap-2 text-2xl font-bold text-gray-800">
              {icono && <span className="text-xl">{icono}</span>} {titulo}
            </h2>
          )}
          {acciones}
        </div>
      )}
      {children}
    </section>
  )
}

// Panel gris interno: "Agregar Producto al Carrito", "Carrito de Compra"
export function Panel({ titulo, children, className = '', acciones }) {
  return (
    <div className={`rounded-xl bg-gray-50 p-6 ${className}`}>
      {(titulo || acciones) && (
        <div className="mb-4 flex items-center justify-between gap-2">
          {titulo && <h3 className="text-lg font-semibold">{titulo}</h3>}
          {acciones}
        </div>
      )}
      {children}
    </div>
  )
}

// Subtítulo de sección: "Información del Cliente", "Historial de Ventas (por Orden)"
export function Seccion({ titulo, acciones, children, className = '' }) {
  return (
    <div className={`mt-8 ${className}`}>
      <div className="mb-4 flex flex-wrap items-center justify-between gap-2">
        <h3 className="text-xl font-bold text-gray-800">{titulo}</h3>
        {acciones}
      </div>
      {children}
    </div>
  )
}

export function Cargando({ texto = 'Cargando…' }) {
  return (
    <div className="flex flex-col items-center justify-center py-12">
      <div className="h-10 w-10 animate-spin rounded-full border-4 border-blue-200 border-t-blue-600" />
      <p className="mt-4 text-gray-600">{texto}</p>
    </div>
  )
}

// Tabla con el encabezado gris del sistema anterior
export const claseTh = 'px-4 py-3 text-left text-sm font-medium text-gray-600'
export const claseTd = 'px-4 py-2 text-sm'

// Fecha siempre como día/mes/año (dd/mm/aaaa), sin depender del idioma del navegador.
// value y onChange usan aaaa-mm-dd (igual que <input type="date">) para no cambiar la lógica.
const aDma = (iso) => (/^\d{4}-\d{2}-\d{2}$/.test(iso || '') ? `${iso.slice(8, 10)}/${iso.slice(5, 7)}/${iso.slice(0, 4)}` : '')
function aIso(t) {
  const m = /^(\d{1,2})[/.-](\d{1,2})[/.-](\d{2}|\d{4})$/.exec((t || '').trim())
  if (!m) return null
  const a = m[3].length === 2 ? 2000 + Number(m[3]) : Number(m[3])
  const d = new Date(a, Number(m[2]) - 1, Number(m[1]))
  if (d.getDate() !== Number(m[1]) || d.getMonth() !== Number(m[2]) - 1) return null
  return `${a}-${String(m[2]).padStart(2, '0')}-${String(m[1]).padStart(2, '0')}`
}

export function InputFecha({ value, onChange, className = '', disabled, permitirVacio = false, ...resto }) {
  const [texto, setTexto] = useState(aDma(value))
  const nativo = useRef(null)
  useEffect(() => setTexto(aDma(value)), [value])
  const emitir = (iso) => onChange?.({ target: { value: iso } })
  const escribir = (e) => {
    // máscara: solo números y "/" automáticas → dd/mm/aaaa
    let t = e.target.value.replace(/[^\d/]/g, '')
    const solo = t.replace(/\//g, '')
    if (!t.includes('/') && solo.length > 2) t = solo.slice(0, 2) + '/' + solo.slice(2, 4) + (solo.length > 4 ? '/' + solo.slice(4, 8) : '')
    setTexto(t.slice(0, 10))
    const iso = aIso(t)
    if (iso) emitir(iso)
    else if (t === '' && permitirVacio) emitir('')
  }
  const abrir = () => {
    const n = nativo.current
    if (!n) return
    try {
      n.showPicker()
    } catch {
      n.focus()
      n.click()
    }
  }
  return (
    <div className={`relative ${className.includes('!w-') ? className : ''}`}>
      <input
        {...resto}
        type="text"
        inputMode="numeric"
        placeholder="dd/mm/aaaa"
        value={texto}
        disabled={disabled}
        onChange={escribir}
        onBlur={() => setTexto(aDma(value))}
        className={`${claseInput} pr-10 ${className.includes('!w-') ? '' : className}`}
      />
      <button type="button" tabIndex={-1} disabled={disabled} onClick={abrir} className="absolute inset-y-0 right-0 flex w-10 items-center justify-center text-gray-500 hover:text-blue-600" title="Elegir en el calendario">
        📅
      </button>
      <input ref={nativo} type="date" tabIndex={-1} aria-hidden="true" value={value || ''} onChange={(e) => (e.target.value || permitirVacio) && emitir(e.target.value)} className="pointer-events-none absolute bottom-0 right-0 h-0 w-0 opacity-0" />
    </div>
  )
}
