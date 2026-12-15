// Búsqueda flexible para el autocompletado (en el navegador, instantánea):
//  - sin importar mayúsculas ni tildes ("martillo" = "MARTÍLLO")
//  - palabras en cualquier orden ("18 cable" encuentra "Metro de cable calibre 18")
//  - singular/plural ("tornillos" encuentra "tornillo")
//  - código o código de barras exacto aparece primero

export function normalizar(t) {
  return (t ?? '')
    .toString()
    .toLowerCase()
    .normalize('NFD')
    .replace(/[̀-ͯ]/g, '')
    .replace(/\s+/g, ' ')
    .trim()
}

export function tokens(q) {
  return normalizar(q).split(' ').filter(Boolean)
}

function variantes(tok) {
  const v = [tok]
  if (tok.length > 4 && tok.endsWith('es')) v.push(tok.slice(0, -2))
  if (tok.length > 3 && tok.endsWith('s')) v.push(tok.slice(0, -1))
  return v
}

/**
 * @param {Array} items         lista de objetos
 * @param {string} q            texto escrito
 * @param {(it)=>string} texto  texto de búsqueda ya normalizado (ver prepararTexto)
 * @param {object} opciones     { limite, exactos: (it)=>string[] , nombre: (it)=>string }
 */
export function buscar(items, q, texto, { limite = 12, exactos = () => [], nombre = () => '' } = {}) {
  const toks = tokens(q)
  if (!toks.length) return []
  const qn = normalizar(q)
  const resultados = []
  for (const it of items) {
    const t = texto(it)
    let puntos = 0
    let ok = true
    for (const tok of toks) {
      const v = variantes(tok)
      const idx = v.map((x) => t.indexOf(x)).find((i) => i >= 0)
      if (idx === undefined) {
        ok = false
        break
      }
      // bonus si la palabra coincide al inicio de una palabra
      if (idx === 0 || t[idx - 1] === ' ') puntos += 5
    }
    if (!ok) continue
    if (exactos(it).some((e) => e && normalizar(e) === qn)) puntos += 1000
    const n = normalizar(nombre(it))
    if (n.startsWith(qn)) puntos += 50
    puntos -= n.length / 100 // a igualdad, nombres más cortos primero
    resultados.push({ it, puntos })
  }
  resultados.sort((a, b) => b.puntos - a.puntos)
  return resultados.slice(0, limite).map((r) => r.it)
}

export function prepararTexto(...partes) {
  return normalizar(partes.filter(Boolean).join(' '))
}
