// Recibos con los MISMOS formatos del sistema actual:
//  - Normal: media carta (8.5 × 5.5 in), 20 productos por página.
//  - Térmica 80 mm: el largo de la hoja se mide del contenido justo antes de imprimir.
// Los datos del encabezado y las notas al pie salen de la configuración de cada negocio.
import { cantidad, escaparHtml as h, fechaHora } from './formato'

// Térmica 80 mm: al abrir la ventana de impresión se mide lo que ocupa el contenido ya
// dibujado (con sus fuentes) y la hoja se ajusta a ese largo exacto antes de imprimir.
// Antes se estimaba contando líneas: gastaba papel en lo corto (mínimo 14 cm) y podía
// cortar textos largos. margenMm: el margen vertical de @page (arriba + abajo).
export const MIN_TERMICA_MM = 50
export function scriptAltoTermica({ margenMm = 1, extraMm = 4 } = {}) {
  return `<style id="hoja-termica">@page { size: 80mm 200mm; margin: ${margenMm}mm 2mm; }</style>
<script>
(function () {
  var hecho = false
  function medir() {
    // Se mide hasta el borde inferior del último elemento impreso (no el alto de la ventana,
    // que en documentos cortos es mayor que el contenido)
    var fondo = 0, hijos = document.body.querySelectorAll('*')
    for (var i = 0; i < hijos.length; i++) {
      var el = hijos[i]
      if (el.tagName === 'SCRIPT' || el.tagName === 'STYLE') continue
      var r = el.getBoundingClientRect()
      if (r.height > 0 && r.bottom > fondo) fondo = r.bottom
    }
    var px = Math.ceil(fondo + window.scrollY)
    // 96 px = 1 pulgada = 25.4 mm; se suman los márgenes de la hoja y unos mm de holgura
    return Math.max(${MIN_TERMICA_MM}, Math.ceil(px * 25.4 / 96) + ${2 * margenMm} + ${extraMm})
  }
  function imprimir() {
    if (hecho) return
    hecho = true
    var mm = medir()
    document.getElementById('hoja-termica').textContent = '@page { size: 80mm ' + mm + 'mm; margin: ${margenMm}mm 2mm; }'
    document.documentElement.setAttribute('data-alto-mm', mm)
    setTimeout(function () {
      window.print()
      setTimeout(function () { window.close() }, 600)
    }, 50)
  }
  function listo() {
    if (document.fonts && document.fonts.ready) document.fonts.ready.then(imprimir, imprimir)
    else imprimir()
    setTimeout(imprimir, 1500) // por si las fuentes nunca avisan
  }
  if (document.readyState === 'complete') listo()
  else window.addEventListener('load', listo)
})()
</script>`
}

// Estilos de la impresión normal (copiados del sistema actual)
const CSS_NORMAL = `
      @media print {
          @page {
              size: 8.5in 5.5in;
              margin: 0.1in 0.15in;
          }
          body { 
              font-family: 'Courier New', monospace;
              margin: 0;
              padding: 0;
              color: #000;
              font-size: 7.5pt;
              line-height: 1;
              width: 8.2in;
          }
          .recibo-container {
              width: 100%;
              max-width: 100%;
              margin: 0;
              padding: 0;
          }
          .header {
              text-align: center;
              margin-bottom: 3px;
          }
          .header h1 {
              margin: 0 0 0px 0;
              font-size: 11pt;
              font-weight: bold;
          }
          .header .direccion {
              margin: 0;
              font-size: 6.5pt;
          }
          .header .titulo {
              margin: 1px 0 2px 0;
              font-size: 7.5pt;
              font-weight: normal;
          }
          .info-section {
              margin-bottom: 4px;
              font-size: 6.5pt;
          }
          .info-row {
              margin-bottom: 0.5px;
          }
          .info-label {
              font-weight: bold;
              display: inline-block;
              width: 35px;
          }
          .encabezados-productos {
              display: flex;
              font-weight: bold;
              font-size: 7pt;
              margin-bottom: 1px;
              padding: 0 1px;
          }
          .col-cantidad {
              width: 8%;
              text-align: center;
          }
          .col-producto {
              width: 45%;
              padding: 0 2px;
          }
          .col-punit {
              width: 17%;
              text-align: right;
              padding: 0 2px;
          }
          .col-subtotal {
              width: 30%;
              text-align: right;
          }
          .productos-container {
              margin: 0;
          }
          .producto-row {
              display: flex;
              margin-bottom: 1px;
              padding: 0 1px;
          }
          .marca {
              font-size: 5.5pt;
              color: #666;
              font-style: italic;
              margin-left: 2px;
          }
          .total {
              text-align: right;
              font-weight: bold;
              font-size: 8pt;
              margin: 2px 0 1px 0;
          }
          .gracias {
              text-align: center;
              font-size: 7pt;
              margin: 1px 0;
              color: #666;
          }
          .notas {
              margin-top: 2px;
              font-size: 6pt;
              color: #333;
          }
          .pagina {
              position: absolute;
              bottom: 2px;
              right: 5px;
              font-size: 5.5pt;
              color: #999;
          }
          .saltopagina {
              page-break-before: always;
              padding-top: 10px;
          }
      }
      @media screen {
          body { 
              font-family: 'Courier New', monospace;
              margin: 10px; 
              color: #333;
          }
          .recibo-container {
              width: 8.5in;
              height: 5.5in;
              margin: 0 auto;
              border: 1px solid #ddd;
              padding: 10px;
              box-shadow: 0 0 10px rgba(0,0,0,0.1);
          }
          .header {
              text-align: center;
              margin-bottom: 5px;
          }
          .header h1 {
              margin: 0 0 1px 0;
              font-size: 12pt;
              font-weight: bold;
          }
          .header .direccion {
              margin: 0;
              font-size: 7pt;
          }
          .header .titulo {
              margin: 2px 0 3px 0;
              font-size: 8pt;
          }
          .info-section {
              margin-bottom: 6px;
              font-size: 7pt;
          }
          .info-row {
              margin-bottom: 1px;
          }
          .info-label {
              font-weight: bold;
              display: inline-block;
              width: 40px;
          }
          .encabezados-productos {
              display: flex;
              font-weight: bold;
              font-size: 7.5pt;
              margin-bottom: 2px;
          }
          .col-cantidad {
              width: 8%;
              text-align: center;
          }
          .col-producto {
              width: 45%;
              padding: 0 3px;
          }
          .col-punit {
              width: 17%;
              text-align: right;
              padding: 0 3px;
          }
          .col-subtotal {
              width: 30%;
              text-align: right;
          }
          .productos-container {
              margin: 0;
          }
          .producto-row {
              display: flex;
              margin-bottom: 2px;
          }
          .marca {
              font-size: 6pt;
              color: #666;
              font-style: italic;
          }
          .total {
              text-align: right;
              font-weight: bold;
              font-size: 9pt;
              margin: 4px 0;
          }
          .gracias {
              text-align: center;
              font-size: 8pt;
              margin: 3px 0;
              color: #666;
          }
          .notas {
              margin-top: 4px;
              font-size: 6.5pt;
              color: #666;
          }
          .pagina {
              position: absolute;
              bottom: 5px;
              right: 10px;
              font-size: 6pt;
              color: #999;
          }
          .saltopagina {
              margin-top: 20px;
          }
      }
  .validez { margin: 2px 0 1px 0; font-size: 6.5pt; background-color: #fffbeb; padding: 2px 4px; border: 0.5px dashed #f59e0b; }
  .col-total { width: 47%; text-align: right; }

          .anulado { border: 2px solid #c00; color: #c00; text-align: center; font-weight: bold; font-size: 9pt; letter-spacing: 1px; padding: 2px 4px; margin: 2px 0 3px; }
          .anulado span { font-size: 6.5pt; letter-spacing: 0; font-weight: normal; color: #000; }
`

const NOTAS_VENTA = ['Sujeto a cambios sin previo aviso.']
const NOTAS_COTIZACION = [
  'Sujeto a cambios sin previo aviso.',
  'Esta cotización no constituye una orden de compra.',
  'Entrega sujeta a disponibilidad de stock al momento de la confirmación.',
]

// Sucursal del documento (o la elegida en pantalla). Su dirección y teléfono
// reemplazan los del negocio; si la sucursal no los tiene, se usan los del negocio.
export function sucursalDe(negocio, doc) {
  const lista = negocio?.sucursales_datos || []
  return lista.find((x) => x.id === (doc?.sucursal_id || negocio?.sucursal_actual)) || null
}

function config(negocio, doc) {
  const r = negocio?.recibo || {}
  const suc = sucursalDe(negocio, doc)
  const varias = (negocio?.sucursales_datos || []).length > 1
  const direccion = suc?.direccion || negocio?.direccion
  const telefono = suc?.telefono || negocio?.telefono
  return {
    // Con nombre comercial propio la sucursal se presenta como otro negocio
    nombre: (suc?.nombre_comercial || negocio?.nombre_comercial || negocio?.nombre || '').toUpperCase(),
    lineas: [
      varias && suc && !suc.es_principal && !suc.nombre_comercial ? `Sucursal ${suc.nombre}` : null,
      direccion,
      ...(r.lineas_extra || []),
      telefono ? `Teléfonos: ${telefono}` : null,
    ].filter(Boolean),
    tituloVenta: r.titulo_venta || 'Recibo de Venta - Nota de Envío',
    notasVenta: r.notas_venta?.length ? r.notas_venta : NOTAS_VENTA,
    notasCotizacion: r.notas_cotizacion?.length ? r.notas_cotizacion : NOTAS_COTIZACION,
    gracias: r.gracias ?? '¡Gracias por su compra!',
    tamanoTermica: Number.isFinite(r.tamano_termica) ? r.tamano_termica : 2,
    moneda: negocio?.moneda || 'Q',
  }
}

const tipoTexto = (doc) =>
  doc.tipo_pago === 'CREDITO' ? '💳 CRÉDITO' : doc.tipo_pago === 'CUOTAS' ? `💳 ${doc.cuotas || ''} CUOTAS` : '💰 CONTADO'

const fmt = (n, m) => `${m}${Number(n || 0).toFixed(2)}`

/**
 * doc: { tipo: 'venta'|'cotizacion', folio, fecha, cliente:{nombre,nit,telefono,direccion},
 *        tipo_pago, cuotas, recargo, total, saldo_pendiente, validez_dias, notas, vendedor,
 *        items: [{descripcion, marca, cantidad, precio_final, subtotal}] }
 */
// Si la venta tuvo devoluciones, el recibo las indica y muestra el total neto
export function conDevoluciones(doc, moneda = 'Q') {
  if (doc.tipo !== 'venta' || !doc.items?.some((i) => Number(i.cantidad_devuelta) > 0)) return doc
  const devuelto = doc.items.reduce((a, i) => a + Math.round(Number(i.cantidad_devuelta || 0) * Number(i.precio_final) * 100) / 100, 0)
  const cant = (n) => String(Number(Number(n).toFixed(3)))
  return {
    ...doc,
    items: doc.items.map((i) => (Number(i.cantidad_devuelta) > 0 ? { ...i, descripcion: `${i.descripcion} (devuelto ${cant(i.cantidad_devuelta)})` } : i)),
    lineasFinales: [...(doc.lineasFinales || []), `Devuelto: -${fmt(devuelto, moneda)}`, `TOTAL NETO: ${fmt(Number(doc.total) - devuelto, moneda)}`],
  }
}

// HTML listo para imprimir (también se usa para la vista previa y el PDF)
export function htmlDocumento(doc, negocio, formato = 'normal') {
  doc = conDevoluciones(doc, negocio?.moneda || 'Q')
  return formato === 'termica80' ? htmlTermica(doc, negocio) : htmlNormal(doc, negocio)
}

export function imprimir(doc, negocio, formato = 'normal') {
  doc = conDevoluciones(doc, negocio?.moneda || 'Q')
  const html = formato === 'termica80' ? htmlTermica(doc, negocio) : htmlNormal(doc, negocio)
  const win = window.open('', '_blank', formato === 'termica80' ? 'width=400' : undefined)
  if (!win) {
    alert('El navegador bloqueó la ventana de impresión. Permite las ventanas emergentes para este sitio.')
    return
  }
  win.document.write(html)
  win.document.close()
}

// Documento anulado (venta, cotización, pago) o envío cancelado: texto para el aviso
function anulacionDe(doc) {
  const a = doc.anulacion
  if (!a) return null
  const palabra = a.estado || 'ANULADO'
  const detalle = [a.fecha ? `${palabra === 'CANCELADO' ? 'Cancelado' : 'Anulado'} el ${fechaHora(a.fecha)}` : null, a.motivo ? `Motivo: ${a.motivo}` : null]
    .filter(Boolean)
    .join(' · ')
  const cosa = { venta: 'VENTA', cotizacion: 'COTIZACIÓN', abono: 'PAGO', envio: 'ENVÍO' }[doc.tipo] || 'DOCUMENTO'
  return { palabra, aviso: `${cosa} ${palabra}`, detalle }
}

export function htmlNormal(doc, negocio) {
  const c = config(negocio, doc)
  const m = c.moneda
  const esCot = doc.tipo === 'cotizacion'
  const esAbono = doc.tipo === 'abono'
  const titulo = doc.titulo || (esCot ? 'COTIZACIÓN' : c.tituloVenta)
  const etiqueta = doc.etiqueta || (esCot ? 'No.:' : 'Venta:')
  const porPagina = 20
  const paginas = Math.max(1, Math.ceil(doc.items.length / porPagina))
  const an = anulacionDe(doc)
  let x = `<!DOCTYPE html><html><head><meta charset="utf-8"><title>${h(titulo)} - ${h(doc.folio)}</title>
<style>${CSS_NORMAL}</style></head><body><div class="recibo-container">`

  for (let pg = 0; pg < paginas; pg++) {
    const items = doc.items.slice(pg * porPagina, (pg + 1) * porPagina)
    if (pg > 0) x += `<div class="saltopagina">`
    if (pg === 0) {
      x += `<div class="header"><h1>${h(c.nombre)}</h1>
        ${c.lineas.map((l) => `<p class="direccion">${h(l)}</p>`).join('')}
        <p class="titulo">${h(titulo)}</p></div>
        ${an ? `<div class="anulado" data-anulado>*** ${h(an.aviso)} ***${an.detalle ? `<br/><span>${h(an.detalle)}</span>` : ''}</div>` : ''}
        <div class="info-section">
          <div class="info-row"><span class="info-label">${h(etiqueta)}</span> ${h(doc.folio)}</div>
          <div class="info-row"><span class="info-label">Fecha:</span> ${fechaHora(doc.fecha)}</div>
          <div style="margin-top: 1px;"></div>
          <div class="info-row"><span class="info-label">Cliente:</span> ${h(doc.cliente?.nombre)}</div>
          ${doc.cliente?.nit && doc.cliente.nit !== 'CF' ? `<div class="info-row"><span class="info-label">NIT:</span> ${h(doc.cliente.nit)}</div>` : ''}
          ${!esCot && !esAbono && doc.tipo !== 'envio' ? `<div class="info-row"><span class="info-label">Tipo:</span> ${tipoTexto(doc)}</div>` : ''}
          ${doc.vendedor ? `<div class="info-row"><span class="info-label">Atendió:</span> ${h(doc.vendedor)}</div>` : ''}
          ${doc.cliente?.telefono ? `<div class="info-row"><span class="info-label">Tel:</span> ${h(doc.cliente.telefono)}</div>` : ''}
          ${doc.cliente?.direccion ? `<div class="info-row"><span class="info-label">Dir:</span> ${h(doc.cliente.direccion)}</div>` : ''}
        </div>`
    } else {
      x += `<div class="header" style="margin-bottom: 2px;">
        <p class="titulo">${h(titulo)} (Continuación)${an ? ` — ${h(an.palabra)}` : ''}</p>
        <p class="direccion">${esCot ? 'No.' : 'Venta'}: ${h(doc.folio)} - Cliente: ${h(doc.cliente?.nombre)}</p></div>`
    }
    x += `<div class="encabezados-productos"><div class="col-cantidad">C</div><div class="col-producto">Producto</div>
      <div class="col-punit">P. Unit</div><div class="col-subtotal">Subtotal</div></div><div class="productos-container">`
    for (const it of items) {
      x += `<div class="producto-row"><div class="col-cantidad">${cantidad(it.cantidad)}</div>
        <div class="col-producto">${h(it.descripcion)}${it.marca ? ` <span class="marca">[${h(it.marca)}]</span>` : ''}</div>
        <div class="col-punit">${fmt(it.precio_final, m)}</div><div class="col-subtotal">${fmt(it.subtotal, m)}</div></div>`
    }
    x += `</div>`
    if (pg === paginas - 1) {
      if (Number(doc.recargo) > 0) {
        x += `<div class="info-row" style="text-align:right;font-size:6.5pt;">Incluye recargo por ${doc.cuotas || ''} cuotas: ${fmt(doc.recargo, m)}</div>`
      }
      x += `<div class="total">${esAbono ? 'TOTAL PAGADO' : 'TOTAL'}: ${fmt(doc.total, m)}${an ? ` (${h(an.palabra)})` : ''}</div>`
      for (const l of doc.lineasFinales || []) x += `<div class="info-row" style="text-align:right;font-weight:bold;">${h(l)}</div>`
      if (!esCot && !esAbono && doc.tipo_pago === 'CREDITO') {
        x += `<div class="info-section" style="margin-top: 2px; padding: 1px; background-color: #f0f0f0; border-left: 3px solid #9c27b0;">
          <div class="info-row"><span style="font-weight: bold; color: #9c27b0;">💳 ESTA VENTA FUE REALIZADA A CRÉDITO</span></div>
          <div class="info-row"><span style="font-weight: bold; color: #9c27b0;">Saldo pendiente: ${fmt(doc.saldo_pendiente ?? doc.total, m)}</span></div></div>`
      }
      if (esCot && doc.validez_dias) {
        const vence = new Date(doc.fecha)
        vence.setDate(vence.getDate() + Number(doc.validez_dias))
        x += `<div class="validez">Válida por ${doc.validez_dias} días (hasta el ${fechaHora(vence).slice(0, 10)})</div>`
      }
      if (doc.notas) x += `<div class="notas"><strong>NOTAS:</strong><br/>${h(doc.notas)}</div>`
      if (!esCot && c.gracias) x += `<div class="gracias">${h(c.gracias)}</div>`
      const notas = doc.notasPie || (esAbono ? [] : esCot ? c.notasCotizacion : c.notasVenta)
      if (notas.length) x += `<div class="notas">${notas.map((n) => `*${h(n)}`).join('<br/>')}</div>`
    }
    x += `<div class="pagina">Página ${pg + 1} de ${paginas}</div>`
    if (pg > 0) x += `</div>`
  }
  x += `</div><script>setTimeout(function(){window.print()},500)</script></body></html>`
  return x
}

export function htmlTermica(doc, negocio) {
  const c = config(negocio, doc)
  const m = c.moneda
  const esCot = doc.tipo === 'cotizacion'
  const esAbono = doc.tipo === 'abono'
  const titulo = doc.titulo || (esCot ? 'COTIZACIÓN' : c.tituloVenta)
  const T = c.tamanoTermica
  const an = anulacionDe(doc)
  const fs = { base: 11 + T, enc: 13 + T, datos: 10 + T, total: 12 + T, gracias: 12 + T, notas: 12 + T, marca: 10 + T }

  const datos = [
    `<div><strong>${h(doc.etiqueta || (esCot ? 'Cotización:' : 'Venta:'))}</strong> ${h(doc.folio)}</div>`,
    `<div><strong>Fecha:</strong> ${fechaHora(doc.fecha)}</div>`,
    `<div style="margin-top:4px;"></div>`,
    `<div><strong>Cliente:</strong> ${h(doc.cliente?.nombre)}</div>`,
  ]
  if (doc.cliente?.nit && doc.cliente.nit !== 'CF') { datos.push(`<div><strong>NIT:</strong> ${h(doc.cliente.nit)}</div>`) }
  if (!esCot && !esAbono && doc.tipo !== 'envio') datos.push(`<div><strong>Tipo:</strong> ${tipoTexto(doc)}</div>`)
  if (doc.vendedor) { datos.push(`<div><strong>Atendido por:</strong> ${h(doc.vendedor)}</div>`) }
  if (doc.cliente?.telefono) { datos.push(`<div><strong>Teléfono:</strong> ${h(doc.cliente.telefono)}</div>`) }
  if (doc.cliente?.direccion) { datos.push(`<div><strong>Dirección:</strong> ${h(doc.cliente.direccion)}</div>`) }

  const filas = doc.items.map((it) => {
    const nombreConPrecio = `${it.descripcion} (${fmt(it.precio_final, m)})`
    return `<tr><td style="text-align:center; vertical-align:top; font-weight:bold;">${cantidad(it.cantidad)}</td>
      <td style="vertical-align:top; overflow:hidden; word-wrap:break-word; font-weight:bold;">${h(nombreConPrecio)}
        ${it.marca ? `<div style="font-size:${fs.marca}px; color:#666; font-weight:bold;">Marca: ${h(it.marca)}</div>` : ''}</td>
      <td style="text-align:right; vertical-align:top; white-space:nowrap; font-weight:bold;">${fmt(it.subtotal, m)}</td></tr>`
  })

  const notas = doc.notasPie || (esAbono ? [] : esCot ? c.notasCotizacion : c.notasVenta)

  let vence = ''
  if (esCot && doc.validez_dias) {
    const d = new Date(doc.fecha)
    d.setDate(d.getDate() + Number(doc.validez_dias))
    vence = fechaHora(d).slice(0, 10)
  }

  const contenido = `<div style="font-family:'Courier New', monospace; font-size:${fs.base}px; width:76mm; margin:0 auto; padding:0 2mm; line-height:1.2; font-weight:bold;">
    <h2 style="text-align:center; margin:4px 0 2px; font-size:${fs.enc}px; font-weight:bold;">${h(c.nombre)}</h2>
    ${c.lineas.map((l) => `<p style="text-align:center; margin:0; font-size:${fs.datos}px; font-weight:bold;">${h(l)}</p>`).join('')}
    <p style="text-align:center; margin:2px 0 6px; font-size:${fs.datos}px; font-weight:bold;">${h(titulo)}</p>
    ${an ? `<div data-anulado style="text-align:center; border:2px solid #000; padding:3px; margin:0 0 6px; font-size:${fs.total}px; font-weight:bold;">*** ${h(an.aviso)} ***${an.detalle ? `<div style="font-size:${fs.datos}px;">${h(an.detalle)}</div>` : ''}</div>` : ''}
    <div style="font-size:${fs.datos}px; margin-bottom:6px; font-weight:bold;">${datos.join('')}</div>
    <table style="width:100%; border-collapse:collapse; font-size:${fs.datos}px; table-layout:fixed; font-weight:bold;">
      <thead><tr><th style="width:12%; text-align:center;">C</th><th style="width:66%; text-align:left;">Producto</th><th style="width:24%; text-align:right;">Subtotal</th></tr></thead>
      <tbody>${filas.join('')}</tbody></table>
    ${Number(doc.recargo) > 0 ? `<div style="text-align:right; font-size:${fs.datos}px; margin-top:6px;">Recargo ${doc.cuotas || ''} cuotas: ${fmt(doc.recargo, m)}</div>` : ''}
    <div style="text-align:right; font-weight:bold; font-size:${fs.total}px; margin:8px 0;">${esAbono ? 'TOTAL PAGADO' : 'TOTAL'}: ${fmt(doc.total, m)}${an ? ` (${h(an.palabra)})` : ''}</div>
    ${(doc.lineasFinales || []).map((l) => `<div style="text-align:right; font-size:${fs.datos}px;">${h(l)}</div>`).join('')}
    ${!esCot && !esAbono && doc.tipo_pago === 'CREDITO' ? `<div style="font-size:${fs.datos}px; margin-bottom:6px; border:1px dashed #000; padding:2px 4px;">VENTA AL CRÉDITO<br/>Saldo pendiente: ${fmt(doc.saldo_pendiente ?? doc.total, m)}</div>` : ''}
    ${vence ? `<div style="font-size:${fs.datos}px; margin-bottom:6px; border:1px dashed #000; padding:2px 4px;">Válida por ${doc.validez_dias} días (hasta el ${vence})</div>` : ''}
    ${doc.notas ? `<div style="font-size:${fs.datos}px; margin-bottom:6px;">NOTAS: ${h(doc.notas)}</div>` : ''}
    ${!esCot && c.gracias ? `<div style="text-align:center; font-size:${fs.gracias}px; color:#666; margin-bottom:4px; font-weight:bold;">${h(c.gracias)}</div>` : ''}
    ${notas.length ? `<div style="text-align:left; font-size:${fs.notas}px; color:#333; margin-top:6px; border-top:1px dashed #ccc; padding-top:4px; font-weight:bold;">
      ${notas.map((n) => `*${h(n)}`).join('<br/>')}</div>` : ''}</div>`

  return `<html><head><meta charset="utf-8"><style>
    body { margin:0; width:76mm; font-family:'Courier New', monospace; font-size:${fs.base}px; font-weight: bold; }
  </style></head><body>${contenido}${scriptAltoTermica({ margenMm: 1 })}</body></html>`
}

// Recibo de pago (abono a crédito), en el mismo formato de los recibos de venta
export function documentoAbono(abono, cliente, saldoAnterior, saldoNuevo, vendedor, moneda = 'Q') {
  return {
    tipo: 'abono',
    sucursal_id: abono.sucursal_id || null,
    anulacion: abono.estado === 'ANULADO' ? { estado: 'ANULADO', motivo: abono.motivo_anulacion || null, fecha: abono.anulado_en || null } : null,
    titulo: 'RECIBO DE PAGO - ABONO A CRÉDITO',
    etiqueta: 'Pago:',
    folio: abono.folio,
    fecha: abono.fecha || new Date().toISOString(),
    cliente,
    vendedor,
    total: abono.monto,
    notas: [abono.metodo_pago && `Forma de pago: ${abono.metodo_pago}`, abono.referencia && `Referencia: ${abono.referencia}`, abono.notas].filter(Boolean).join(' · ') || null,
    items: (abono.aplicado || []).map((a) => ({ descripcion: `Abono a venta ${a.venta}`, cantidad: 1, precio_final: a.monto, subtotal: a.monto })),
    lineasFinales: [
      saldoAnterior != null ? `Saldo anterior: ${moneda}${Number(saldoAnterior).toFixed(2)}` : null,
      saldoNuevo != null ? `Saldo actual: ${moneda}${Number(saldoNuevo).toFixed(2)}` : null,
    ].filter(Boolean),
  }
}

// Estado de cuenta imprimible (media carta, mismo estilo)
export function imprimirEstadoCuenta(ec, movimientos, negocio) {
  const c = config(negocio)
  const m = c.moneda
  const cu = ec.cuenta || {}
  const filas = movimientos
    .map((x) => `<tr><td>${fechaHora(x.fecha).slice(0, 10)}</td><td>${h(x.documento)}</td><td>${h(x.detalle || '')}</td>
      <td style="text-align:right">${x.cargo ? fmt(x.cargo, m) : ''}</td><td style="text-align:right">${x.abono ? fmt(x.abono, m) : ''}</td>
      <td style="text-align:right">${fmt(x.saldo, m)}</td></tr>`)
    .join('')
  const html = `<!DOCTYPE html><html><head><meta charset="utf-8"><title>Estado de cuenta - ${h(ec.cliente.nombre)}</title>
  <style>${CSS_NORMAL}
    table.ec { width:100%; border-collapse:collapse; font-size:7pt; } table.ec th { text-align:left; border-bottom:1px solid #000; }
    table.ec td { padding:1px 2px; } @media screen { table.ec { font-size:9pt; } }
  </style></head><body><div class="recibo-container">
  <div class="header"><h1>${h(c.nombre)}</h1>${c.lineas.map((l) => `<p class="direccion">${h(l)}</p>`).join('')}<p class="titulo">ESTADO DE CUENTA</p></div>
  <div class="info-section">
    <div class="info-row"><span class="info-label">Cliente:</span> ${h(ec.cliente.nombre)} (${h(ec.cliente.codigo)}) — NIT ${h(ec.cliente.nit)}</div>
    <div class="info-row"><span class="info-label">Fecha:</span> ${fechaHora(new Date())}</div>
    <div class="info-row"><span class="info-label">Límite:</span> ${cu.limite == null ? 'Sin límite' : fmt(cu.limite, m)} · Saldo: ${fmt(cu.saldo, m)}${cu.disponible != null ? ` · Disponible: ${fmt(cu.disponible, m)}` : ''}</div>
  </div>
  <table class="ec"><thead><tr><th>Fecha</th><th>Documento</th><th>Detalle</th><th style="text-align:right">Cargo</th><th style="text-align:right">Abono</th><th style="text-align:right">Saldo</th></tr></thead>
  <tbody>${filas}</tbody></table>
  <div class="total">SALDO PENDIENTE: ${fmt(cu.saldo, m)}</div>
  </div><script>setTimeout(function(){window.print()},500)</script></body></html>`
  const win = window.open('', '_blank')
  if (!win) return alert('El navegador bloqueó la ventana de impresión. Permite las ventanas emergentes para este sitio.')
  win.document.write(html)
  win.document.close()
}

// NOTA DE ENVÍO (normal o térmica), con espacio para la firma de quien recibe
export function documentoEnvio(e, moneda = 'Q') {
  return {
    tipo: 'envio',
    sucursal_id: e.sucursal_id || null,
    anulacion: e.estado === 'CANCELADO' ? { estado: 'CANCELADO', motivo: e.motivo_cancelacion || null, fecha: null } : null,
    titulo: 'NOTA DE ENVÍO',
    etiqueta: 'Envío:',
    folio: e.folio,
    fecha: e.created_at,
    vendedor: e.creado_por,
    cliente: { nombre: e.cliente, telefono: e.telefono, direccion: e.direccion },
    items: e.productos.map((p) => ({ ...p, descripcion: p.mostrador ? `${p.descripcion} (entregado en mostrador)` : p.descripcion })),
    total: e.total,
    lineasFinales: [
      `Venta: ${e.venta}`,
      `Vehículo: ${e.vehiculo === 'AJENO' ? 'Ajeno' : 'Propio'}`,
      Number(e.costo_envio) > 0 ? `Costo de envío: ${moneda}${Number(e.costo_envio).toFixed(2)}` : null,
    ].filter(Boolean),
    notas: e.observaciones || null,
    notasPie: ['Recibí conforme: ______________________________', 'Nombre y DPI: _________________________________'],
  }
}
