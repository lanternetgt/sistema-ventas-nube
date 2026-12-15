import { useEffect, useRef, useState } from 'react'
import { useSesion } from '../lib/sesion'
import { Boton, Modal } from './ui'

// Cierra la sesión tras un tiempo sin usar el sistema (mouse, teclado, toque o desplazamiento).
// - El tiempo lo define el negocio (negocios.inactividad_min; 0 = nunca). El superadmin: 15 min.
// - Un minuto antes avisa con una cuenta regresiva y la opción de seguir trabajando.
// - La actividad en otra pestaña del mismo navegador también cuenta.
// - El carrito en proceso ya se guarda solo, así que se recupera al volver a entrar.
const CLAVE = 'ultima_actividad'
const AVISO_SEG = 60 // o la mitad del límite, si el límite es muy corto

const ahora = () => Date.now()
const leerUltima = () => Number(localStorage.getItem(CLAVE)) || ahora()

export default function Inactividad() {
  const s = useSesion()
  const minutos = s.usuario ? Number(s.negocio?.inactividad_min ?? 30) : s.esSuper ? 15 : 0
  const limiteMs = minutos * 60 * 1000
  const [restante, setRestante] = useState(null) // segundos que quedan mientras se muestra el aviso
  const escrito = useRef(0)
  const salir = useRef(s.salir)
  salir.current = s.salir

  useEffect(() => {
    if (!s.autenticado || !limiteMs) return
    const marcar = () => {
      const t = ahora()
      if (t - escrito.current > 5000) {
        escrito.current = t
        try {
          localStorage.setItem(CLAVE, String(t))
        } catch {
          /* sin almacenamiento */
        }
      }
    }
    marcar()
    const eventos = ['mousemove', 'mousedown', 'keydown', 'touchstart', 'wheel', 'scroll']
    eventos.forEach((e) => window.addEventListener(e, marcar, { passive: true }))
    const revisar = () => {
      const quieto = ahora() - leerUltima()
      if (quieto >= limiteMs) {
        setRestante(null)
        salir.current()
      } else if (quieto >= limiteMs - Math.min(AVISO_SEG * 1000, limiteMs / 2)) {
        setRestante(Math.ceil((limiteMs - quieto) / 1000))
      } else {
        setRestante(null)
      }
    }
    const reloj = setInterval(revisar, 1000)
    return () => {
      eventos.forEach((e) => window.removeEventListener(e, marcar))
      clearInterval(reloj)
    }
  }, [s.autenticado, limiteMs])

  const seguir = () => {
    escrito.current = ahora()
    localStorage.setItem(CLAVE, String(escrito.current))
    setRestante(null)
  }

  return (
    <Modal abierto={restante !== null} titulo="⏳ ¿Sigues ahí?" onCerrar={seguir}>
      <p className="text-gray-700">
        Por seguridad, la sesión se cerrará en <b className="text-red-600">{restante} s</b> por falta de actividad.
      </p>
      <p className="mt-2 text-sm text-gray-500">Si tienes una venta en proceso, queda guardada y la recuperas al volver a entrar.</p>
      <div className="mt-5 flex justify-end gap-2">
        <Boton variante="secundario" onClick={s.salir}>Cerrar sesión ahora</Boton>
        <Boton onClick={seguir}>Seguir trabajando</Boton>
      </div>
    </Modal>
  )
}
