import React from 'react'
import ReactDOM from 'react-dom/client'
import App from './App'
import './index.css'

// Dentro de otra página no se abre: así nadie la tapa con la suya para que alguien toque aquí sin darse cuenta
const incrustada = (() => { try { return window.top !== window.self } catch { return true } })()
if (incrustada && !/^(localhost|127\.|10\.|192\.168\.)/.test(location.hostname)) {
  document.getElementById('root').innerHTML =
    '<div style="display:flex;min-height:100vh;align-items:center;justify-content:center;font-family:system-ui;text-align:center;padding:24px"><div><p style="font-size:18px;margin-bottom:12px">Por seguridad, el sistema no funciona dentro de otra página.</p><a id="abrir" target="_blank" rel="noopener" style="color:#2563eb">Abrir en su propia ventana</a></div></div>'
  document.getElementById('abrir').href = location.href
  throw new Error('Abierto dentro de otra página')
}

ReactDOM.createRoot(document.getElementById('root')).render(
  <React.StrictMode>
    <App />
  </React.StrictMode>,
)
