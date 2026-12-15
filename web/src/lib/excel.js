// Exporta una tabla tal como se ve (filtros y orden aplicados) a un archivo .xlsx de Excel.
// - Fechas dd/mm/aaaa → fechas de Excel; montos Q1,234.50 y números → números (se pueden sumar).
// - Se omiten columnas de acciones o sin datos, y filas de detalle expandido o de "sin resultados".
// - La librería se descarga solo al exportar.

const SIN_DATOS = /^(acci[oó]n(es)?|detalle|ver|)$/i
const limpiar = (t) =>
  (t || '')
    .replace(/[▲▼↕]/g, '')
    .replace(/:[ \t]*\n\s*/g, ': ') // "Límite:\nQ1,000.00" → "Límite: Q1,000.00"
    .replace(/\s*\n\s*/g, ' · ')
    .replace(/[ \t]+/g, ' ')
    .replace(/^[\s·]+|[\s·]+$/g, '')
const tieneDatos = (t) => /[\p{L}\p{N}]/u.test(t)

function celda(t, moneda) {
  if (!t) return null
  const f = t.match(/^(\d{1,2})\/(\d{1,2})\/(\d{4})(?:[ ,]+(\d{1,2}):(\d{2})(?::(\d{2}))?)?$/)
  if (f) {
    const conHora = f[4] != null
    return { type: Date, value: new Date(Date.UTC(+f[3], +f[2] - 1, +f[1], +(f[4] || 0), +(f[5] || 0), +(f[6] || 0))), format: conHora ? 'dd/mm/yyyy hh:mm' : 'dd/mm/yyyy' }
  }
  const esMonto = /^[-−]?\s*(Q|\$|US\$)\s*[-−]?[\d,]+(\.\d+)?$/.test(t)
  const limpio = t.replace(/−/g, '-').replace(/^([-+]?)\s*(?:US\$|Q|\$)\s*/i, '$1').replace(/(?<=\d),(?=\d{3}\b)/g, '')
  if (/^[-+]?\d+(\.\d+)?$/.test(limpio) && !/^0\d/.test(limpio)) {
    return { type: Number, value: parseFloat(limpio), format: esMonto ? `"${moneda}"#,##0.00` : undefined }
  }
  return { type: String, value: t }
}

export async function exportarTablaExcel(tabla, nombre, moneda = 'Q') {
  const encabezado = tabla.tHead?.rows[tabla.tHead.rows.length - 1]
  if (!encabezado) throw new Error('La tabla no tiene encabezados')
  const titulos = [...encabezado.cells].map((c) => limpiar(c.innerText))
  const filas = []
  for (const cuerpo of tabla.tBodies) {
    for (const tr of cuerpo.rows) {
      // detalle expandido, "sin resultados", etc.: una sola celda que ocupa varias columnas
      if (tr.cells.length < Math.max(2, titulos.length / 2)) continue
      filas.push([...tr.cells].map((c) => limpiar(c.innerText)))
    }
  }
  const columnas = titulos
    .map((t, i) => i)
    .filter((i) => !SIN_DATOS.test(titulos[i]) && filas.some((f) => tieneDatos(f[i] || '')))
  if (!filas.length) throw new Error('No hay filas para exportar')

  const datos = [
    columnas.map((i) => ({ value: titulos[i], fontWeight: 'bold', backgroundColor: '#E5E7EB' })),
    ...filas.map((f) => columnas.map((i) => celda(f[i], moneda))),
  ]
  const anchos = columnas.map((i) => ({
    width: Math.min(50, Math.max(8, titulos[i].length + 2, ...filas.slice(0, 300).map((f) => (f[i] || '').length + 2))),
  }))
  const hoy = new Date()
  const marca = `${String(hoy.getDate()).padStart(2, '0')}-${String(hoy.getMonth() + 1).padStart(2, '0')}-${hoy.getFullYear()}`
  const { default: writeExcelFile } = await import('write-excel-file/browser')
  const blob = await writeExcelFile(datos, { columns: anchos, stickyRowsCount: 1, autoFilter: { from: { row: 1, column: 1 }, to: { row: datos.length, column: columnas.length } }, sheet: nombre.slice(0, 31), worker: false }).toBlob()
  // Descarga normal (igual que el respaldo), sin abrir el diálogo "Guardar como" del sistema
  const a = document.createElement('a')
  a.href = URL.createObjectURL(blob)
  a.download = `${nombre.replace(/[^\p{L}\p{N} _-]/gu, '')}-${marca}.xlsx`
  document.body.appendChild(a)
  a.click()
  a.remove()
  setTimeout(() => URL.revokeObjectURL(a.href), 10000)
  return filas.length
}
