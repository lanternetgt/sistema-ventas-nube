import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'

// jsPDF trae dentro un enlace a cdnjs (pdfobject) para su opción "pdfobjectnewwindow",
// que este sistema no usa. Se quita al compilar para que la página publicada no tenga
// ninguna referencia a un CDN externo. La librería en node_modules no se modifica.
const sinCdnJspdf = {
  name: 'sin-cdn-jspdf',
  enforce: 'pre',
  transform(codigo, id) {
    if (!id.includes('jspdf') || !codigo.includes('cdnjs.cloudflare.com')) return null
    return { code: codigo.replace(/https:\/\/cdnjs\.cloudflare\.com\/ajax\/libs\/pdfobject\/[^"'`]+/g, ''), map: null }
  },
}

// base './' para que funcione en GitHub Pages dentro de cualquier repositorio
export default defineConfig({
  plugins: [react(), sinCdnJspdf],
  base: './',
})
