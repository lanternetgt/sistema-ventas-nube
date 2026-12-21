import { useEffect, useMemo, useRef, useState } from 'react'
import { useSesion } from '../lib/sesion'
import { htmlDocumento, imprimir } from '../lib/recibos'
import { descargarPdf, sinScripts } from '../lib/pdf'
import { dinero } from '../lib/formato'
import { Aviso, Campo, Input } from './ui'

/**
 * "Recibo de Venta - Nota de Envío" (igual que el sistema anterior):
 * vista previa del recibo tal como se imprime, dirección y teléfonos editables
 * solo para esta impresión, interruptor Normal / Térmica 80mm, Imprimir y Descargar PDF.
 * Se abre al completar una venta o cotización y desde el historial (🧾).
 */
// La vista previa nunca muestra barras de desplazamiento: el recuadro ya se ajusta al
// ancho y alto del documento (en Windows aparecían flechas al pie de algunos recibos)
// Solo en <html> (la ventana): en <body> recortaría el contenido, que en térmica es más ancho que el body
const SIN_BARRAS = '<style>html { overflow: hidden !important; }</style>'
const vistaPrevia = (html) => {
  const limpio = sinScripts(html)
  return limpio.includes('</head>') ? limpio.replace('</head>', `${SIN_BARRAS}</head>`) : SIN_BARRAS + limpio
}

export default function ModalRecibo({ doc, onCerrar, formato, setFormato, textoCerrar = 'Cerrar', aviso }) {
  const s = useSesion()
  const [dir, setDir] = useState('')
  const [tel1, setTel1] = useState('')
  const [tel2, setTel2] = useState('')
  const [pdf, setPdf] = useState('')
  const [error, setError] = useState('')
  const caja = useRef(null)
  const marco = useRef(null)
  const [escala, setEscala] = useState(1)
  const [alto, setAlto] = useState(400)

  useEffect(() => {
    if (!doc) return
    const tels = (doc.cliente?.telefono || '').split(',').map((x) => x.trim())
    setDir(doc.cliente?.direccion || '')
    setTel1(tels[0] || '')
    setTel2(tels.slice(1).join(', '))
    setError('')
  }, [doc])

  useEffect(() => {
    if (!doc) return
    const f = (e) => {
      if (e.key === 'Escape') onCerrar()
    }
    window.addEventListener('keydown', f)
    return () => window.removeEventListener('keydown', f)
  }, [doc, onCerrar])

  const termica = formato === 'termica80'
  const [anchoMedido, setAnchoMedido] = useState(null)
  const anchoPx = anchoMedido || (termica ? 302 : 816)
  const final = useMemo(
    () => (doc ? { ...doc, cliente: { ...(doc.cliente || {}), direccion: dir.trim() || null, telefono: [tel1, tel2].map((x) => x.trim()).filter(Boolean).join(', ') || null } } : null),
    [doc, dir, tel1, tel2],
  )
  const html = useMemo(() => (final ? htmlDocumento(final, s.negocio, formato) : ''), [final, s.negocio, formato])
  useEffect(() => setAnchoMedido(null), [formato])

  // Escalar la hoja para que quepa en el modal
  useEffect(() => {
    if (!caja.current) return
    const ro = new ResizeObserver(([e]) => setEscala(Math.min(1, (e.contentRect.width - 16) / anchoPx)))
    ro.observe(caja.current)
    return () => ro.disconnect()
  }, [anchoPx, doc])
  const medir = () => {
    const d = marco.current?.contentDocument
    if (!d?.body) return
    const ajustar = () => {
      // Alto hasta el último elemento dibujado (también si las fuentes cargan después)
      let fondo = 0
      d.body.querySelectorAll('*').forEach((el) => {
        const r = el.getBoundingClientRect()
        if (r.height > 0 && r.bottom > fondo) fondo = r.bottom
      })
      setAlto(Math.ceil(fondo) + 24)
      // Ancho hasta el borde derecho del elemento que más sobresale
      let derecha = Math.max(d.documentElement.scrollWidth, d.body.scrollWidth)
      d.body.querySelectorAll('*').forEach((el) => {
        const r = el.getBoundingClientRect()
        // scrollWidth incluye el texto que se sale de su celda (p. ej. "Subtotal" en una columna angosta)
        const borde = Math.max(r.right, r.left + el.scrollWidth)
        if (r.width > 0 && borde > derecha) derecha = borde
      })
      const w = Math.ceil(derecha)
      // Cualquier exceso, aunque sea de 1 px (redondeo de mm a px en Windows), agranda la vista previa
      if (w > anchoPx) setAnchoMedido(w + 4)
    }
    ajustar()
    d.fonts?.ready?.then(ajustar).catch(() => {})
  }

  if (!doc) return null
  const esCot = doc.tipo === 'cotizacion'
  const esAbono = doc.tipo === 'abono'
  const titulo = esCot ? 'Cotización' : esAbono ? 'Recibo de Pago - Abono a Crédito' : 'Recibo de Venta - Nota de Envío'
  const nombrePdf = `${esCot ? 'Cotizacion' : esAbono ? 'Recibo-Pago' : 'Recibo'}-${doc.folio}${termica ? '-80mm' : ''}.pdf`

  const bajarPdf = async () => {
    setPdf('Generando PDF…')
    setError('')
    try {
      await descargarPdf(html, formato, nombrePdf)
    } catch (e) {
      setError(`No se pudo generar el PDF: ${e.message}`)
    } finally {
      setPdf('')
    }
  }

  return (
    <div className="fixed inset-0 z-50 flex items-center justify-center bg-black/50 p-2 sm:p-4" onMouseDown={onCerrar}>
      <div className="flex max-h-[95vh] w-full max-w-4xl flex-col overflow-hidden rounded-xl bg-white shadow-2xl" onMouseDown={(e) => e.stopPropagation()}>
        <div className="border-b p-4 sm:p-6">
          <div className="flex items-center justify-between">
            <h2 className="text-xl font-bold text-gray-800 sm:text-2xl">{titulo}</h2>
            <button onClick={onCerrar} className="text-xl text-gray-500 hover:text-gray-700" aria-label="Cerrar">
              ✕
            </button>
          </div>
          <div className="mt-3 flex flex-wrap items-center gap-2">
            <span className="text-sm font-medium text-gray-700">Modo de impresión actual:</span>
            <span className={`rounded-full px-3 py-1 text-xs font-medium ${termica ? 'bg-green-100 text-green-800' : 'bg-blue-100 text-blue-800'}`}>
              {termica ? '🧾 Térmica 80mm' : '🖨️ Impresión Normal'}
            </span>
            <span className="ml-auto text-sm text-gray-600">
              {doc.folio} · <strong>{dinero(doc.total, s.moneda)}</strong>
            </span>
          </div>
          {aviso && <div className="mt-3"><Aviso tipo="ok">{aviso}</Aviso></div>}
        </div>

        <div className="flex-grow overflow-y-auto p-4 sm:p-6">
          {!esAbono && (
            <>
          <Campo etiqueta="Dirección (opcional)" className="mb-4">
            <Input value={dir} onChange={(e) => setDir(e.target.value)} placeholder="Ingrese la dirección del cliente" />
          </Campo>
          <div className="mb-4 grid grid-cols-1 gap-4 md:grid-cols-2">
            <Campo etiqueta="Teléfono 1 (opcional)">
              <Input value={tel1} onChange={(e) => setTel1(e.target.value)} placeholder="Ingrese el primer teléfono" />
            </Campo>
            <Campo etiqueta="Teléfono 2 (opcional)">
              <Input value={tel2} onChange={(e) => setTel2(e.target.value)} placeholder="Ingrese el segundo teléfono" />
            </Campo>
          </div>
          <p className="mb-2 text-xs text-gray-500">Estos datos solo cambian lo que se imprime; no modifican al cliente.</p>
            </>
          )}

          <div ref={caja} className="rounded-lg border bg-gray-100 p-2">
            <div style={{ width: anchoPx * escala, height: alto * escala, margin: '0 auto', overflow: 'hidden' }}>
              <iframe
                ref={marco}
                title="Vista previa del recibo"
                sandbox="allow-same-origin"
                srcDoc={vistaPrevia(html)}
                onLoad={medir}
                style={{ width: anchoPx, height: alto, border: 0, background: '#fff', transform: `scale(${escala})`, transformOrigin: 'top left' }}
              />
            </div>
          </div>
          {error && <div className="mt-3"><Aviso>{error}</Aviso></div>}
        </div>

        <div className="flex flex-col gap-3 border-t bg-gray-50 p-4 sm:flex-row sm:items-center sm:justify-between sm:p-6">
          <label className="inline-flex cursor-pointer items-center gap-3">
            <span className="text-sm font-medium text-gray-700">Tipo de impresión:</span>
            <input type="checkbox" className="peer sr-only" checked={termica} onChange={(e) => setFormato(e.target.checked ? 'termica80' : 'normal')} />
            <span className="relative h-6 w-11 rounded-full bg-gray-300 transition after:absolute after:left-0.5 after:top-0.5 after:h-5 after:w-5 after:rounded-full after:bg-white after:transition peer-checked:bg-blue-600 peer-checked:after:translate-x-5" />
            <span className="text-sm font-medium text-gray-700">{termica ? 'Térmica 80mm' : 'Normal'}</span>
          </label>
          <div className="flex flex-wrap gap-2">
            <button onClick={onCerrar} className="rounded-lg bg-gray-500 px-4 py-2 text-white hover:bg-gray-600">
              {textoCerrar}
            </button>
            <button onClick={() => imprimir(final, s.negocio, formato)} className="flex items-center gap-2 rounded-lg bg-blue-500 px-4 py-2 text-white hover:bg-blue-600" autoFocus>
              {termica ? '🧾 Imprimir Térmica' : '🖨️ Imprimir'}
            </button>
            <button onClick={bajarPdf} disabled={Boolean(pdf)} className="flex items-center gap-2 rounded-lg bg-green-500 px-4 py-2 text-white hover:bg-green-600 disabled:opacity-60">
              📄 {pdf || 'Descargar PDF'}
            </button>
          </div>
        </div>
      </div>
    </div>
  )
}
