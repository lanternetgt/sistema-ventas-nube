export const dinero = (n, moneda = 'Q') =>
  `${moneda}${Number(n || 0).toLocaleString('es-GT', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`

// Cantidades: hasta 3 decimales, sin ceros de más (12.5, 3, 0.125)
export const cantidad = (n) =>
  Number(n || 0).toLocaleString('es-GT', { minimumFractionDigits: 0, maximumFractionDigits: 3 })

export const fechaHora = (f) => {
  if (!f) return ''
  const d = new Date(f)
  const p = (x) => String(x).padStart(2, '0')
  return `${p(d.getDate())}/${p(d.getMonth() + 1)}/${d.getFullYear()} ${p(d.getHours())}:${p(d.getMinutes())}`
}

// Fechas sin hora ("2026-12-14") se muestran tal cual, sin desfase por zona horaria
export const fecha = (f) => {
  if (!f) return ''
  if (typeof f === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(f)) return `${f.slice(8, 10)}/${f.slice(5, 7)}/${f.slice(0, 4)}`
  return fechaHora(f).slice(0, 10)
}

export const numero = (v) => {
  const n = parseFloat(String(v ?? '').replace(',', '.'))
  return Number.isFinite(n) ? n : 0
}

export const redondear = (n, d = 2) => Math.round((Number(n) + Number.EPSILON) * 10 ** d) / 10 ** d

export const escaparHtml = (s) =>
  String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c])
