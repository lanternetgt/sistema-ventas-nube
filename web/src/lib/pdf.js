// Convierte el HTML de un recibo en PDF (misma apariencia que la impresión).
// Las librerías se cargan solo al usarlas.
const sinScripts = (html) => html.replace(/<script[\s\S]*?<\/script>/gi, '').replace(/\sonload="[^"]*"/i, '')

export async function descargarPdf(html, formato, nombre) {
  const [{ default: html2canvas }, { jsPDF }] = await Promise.all([import('html2canvas'), import('jspdf')])
  const termica = formato === 'termica80'
  const anchoPx = termica ? 302 : 816 // 80 mm / 8.5 in a 96 ppp
  const marco = document.createElement('iframe')
  marco.style.cssText = `position:fixed;left:-10000px;top:0;width:${anchoPx}px;height:1200px;border:0;background:#fff`
  document.body.appendChild(marco)
  try {
    await new Promise((ok) => {
      marco.onload = ok
      marco.srcdoc = sinScripts(html)
    })
    const d = marco.contentDocument
    await d.fonts?.ready
    // html2canvas encima líneas cuando el texto se parte en dos renglones: dar un poco de interlineado
    const est = d.createElement('style')
    est.textContent = 'td, th, div, span { line-height: 1.3 !important; } td { overflow: visible !important; }'
    d.head.appendChild(est)
    d.body.style.margin = '0'
    d.body.style.background = '#fff'
    const captura = (el) => html2canvas(el, { scale: 2, backgroundColor: '#ffffff', windowWidth: anchoPx, useCORS: true })

    if (termica) {
      marco.style.height = `${d.body.scrollHeight + 20}px`
      const c = await captura(d.body)
      const alto = (c.height / c.width) * 80
      const pdf = new jsPDF({ unit: 'mm', format: [80, Math.max(alto, 40)] })
      pdf.addImage(c.toDataURL('image/jpeg', 0.92), 'JPEG', 0, 0, 80, alto)
      pdf.save(nombre)
      return
    }
    // Media carta horizontal (8.5 × 5.5 in), una página por cada hoja del recibo
    const cont = d.querySelector('.recibo-container') || d.body
    const hojas = [...cont.children].filter((x) => x.classList.contains('saltopagina'))
    const pdf = new jsPDF({ unit: 'in', format: [8.5, 5.5], orientation: 'landscape' })
    const paginas = [null, ...hojas]
    for (let i = 0; i < paginas.length; i++) {
      for (const hijo of cont.children) {
        const esHoja = hijo.classList.contains('saltopagina')
        hijo.style.display = paginas[i] === null ? (esHoja ? 'none' : '') : hijo === paginas[i] ? '' : 'none'
      }
      marco.style.height = `${d.body.scrollHeight + 20}px`
      const c = await captura(cont)
      const ancho = 8.5
      const alto = Math.min(5.5, (c.height / c.width) * ancho)
      if (i > 0) pdf.addPage([8.5, 5.5], 'landscape')
      pdf.addImage(c.toDataURL('image/jpeg', 0.92), 'JPEG', 0, 0, ancho, alto)
    }
    pdf.save(nombre)
  } finally {
    marco.remove()
  }
}

export { sinScripts }
