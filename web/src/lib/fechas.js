// Fechas en hora local del navegador (formato yyyy-mm-dd para <input type="date">)
export const hoyISO = (d = new Date()) => {
  const z = new Date(d.getTime() - d.getTimezoneOffset() * 60000)
  return z.toISOString().slice(0, 10)
}
export const sumarDias = (iso, n) => {
  const d = new Date(`${iso}T12:00:00`)
  d.setDate(d.getDate() + n)
  return hoyISO(d)
}
export const inicioDia = (iso, hora = 0) => new Date(`${iso}T${String(hora).padStart(2, '0')}:00:00`)
export const finDia = (iso) => inicioDia(sumarDias(iso, 1))
export const dma = (iso) => (iso ? iso.split('-').reverse().join('/') : '')
export const inicioMes = () => hoyISO().slice(0, 8) + '01'

// Atajos de rango usados en Envíos y Gastos
export const RANGOS = {
  hoy: () => [hoyISO(), hoyISO()],
  '3dias': () => [sumarDias(hoyISO(), -2), hoyISO()],
  '7dias': () => [sumarDias(hoyISO(), -6), hoyISO()],
  mes: () => [inicioMes(), hoyISO()],
  todos: () => ['', ''],
}
