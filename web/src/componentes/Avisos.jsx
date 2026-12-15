import { useEffect, useState } from 'react'

// Avisos flotantes ("toasts"): aparecen abajo a la derecha unos segundos y se van solos.
// Uso desde cualquier parte:  avisar('Venta V2501 guardada')  ·  avisar('No se pudo…', 'error')
const EVENTO = 'aviso-flotante'
let siguiente = 1

export function avisar(texto, tipo = 'ok', segundos = 4) {
  window.dispatchEvent(new CustomEvent(EVENTO, { detail: { id: siguiente++, texto, tipo, segundos } }))
}

const ESTILO = {
  ok: 'border-green-200 bg-green-50 text-green-800',
  error: 'border-red-200 bg-red-50 text-red-800',
  info: 'border-blue-200 bg-blue-50 text-blue-800',
  aviso: 'border-amber-200 bg-amber-50 text-amber-800',
}
const ICONO = { ok: '✔', error: '⚠️', info: 'ℹ️', aviso: '⏳' }

export default function Avisos() {
  const [lista, setLista] = useState([])
  useEffect(() => {
    const llega = (e) => {
      const a = e.detail
      setLista((l) => [...l.slice(-3), a])
      setTimeout(() => setLista((l) => l.filter((x) => x.id !== a.id)), a.segundos * 1000)
    }
    window.addEventListener(EVENTO, llega)
    return () => window.removeEventListener(EVENTO, llega)
  }, [])
  return (
    <div className="pointer-events-none fixed bottom-20 right-4 z-[60] flex w-[min(24rem,calc(100vw-2rem))] flex-col gap-2 sm:bottom-24 sm:right-6" aria-live="polite">
      {lista.map((a) => (
        <div
          key={a.id}
          className={`aviso-flotante pointer-events-auto flex items-start gap-2 rounded-lg border px-4 py-3 text-sm shadow-lg ${ESTILO[a.tipo] || ESTILO.info}`}
          onClick={() => setLista((l) => l.filter((x) => x.id !== a.id))}
          role="status"
        >
          <span>{ICONO[a.tipo] || ICONO.info}</span>
          <span className="flex-1">{a.texto}</span>
        </div>
      ))}
    </div>
  )
}
