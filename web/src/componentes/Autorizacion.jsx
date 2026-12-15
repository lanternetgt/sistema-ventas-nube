import { useCallback, useRef, useState } from 'react'
import { rpc } from '../lib/supabase'
import { normalizarUsuario } from '../lib/negocio'
import { Aviso, Boton, Campo, Input, Modal } from './ui'

/**
 * Autorización de gerente, verificada en el servidor.
 *
 *   const autorizacion = useAutorizacion()
 *   await autorizacion.ejecutar('venta_precio', (pase) => rpc('registrar_venta', { p: { ..., autorizacion_id: pase } }))
 *   ...
 *   {autorizacion.modal}
 *
 * Si la acción no requiere autorización, se ejecuta directo. Si la requiere,
 * pide usuario y contraseña de quien autoriza y la reintenta con el pase.
 */
export function useAutorizacion() {
  const [pendiente, setPendiente] = useState(null) // { accion, mensaje }
  const resolver = useRef(null)

  const ejecutar = useCallback(async (accion, fn) => {
    try {
      return await fn(null)
    } catch (e) {
      if (!e.requiereAutorizacion) throw e
      const pase = await new Promise((res) => {
        resolver.current = res
        setPendiente({ accion, mensaje: e.message })
      })
      if (!pase) throw Object.assign(new Error('Autorización cancelada'), { cancelado: true })
      return await fn(pase)
    }
  }, [])

  const cerrar = (pase) => {
    setPendiente(null)
    resolver.current?.(pase)
    resolver.current = null
  }

  const modal = pendiente ? <ModalAutorizacion accion={pendiente.accion} mensaje={pendiente.mensaje} onListo={cerrar} /> : null
  return { ejecutar, modal }
}

function ModalAutorizacion({ accion, mensaje, onListo }) {
  const [usuario, setUsuario] = useState('')
  const [clave, setClave] = useState('')
  const [error, setError] = useState('')
  const [enviando, setEnviando] = useState(false)

  const enviar = async (e) => {
    e.preventDefault()
    setEnviando(true)
    setError('')
    try {
      const pase = await rpc('solicitar_autorizacion', { p_usuario: normalizarUsuario(usuario), p_password: clave, p_accion: accion })
      if (!pase) {
        setError('Usuario o contraseña incorrectos, o ese usuario no puede autorizar.')
        setClave('')
      } else onListo(pase)
    } catch (err) {
      setError(err.message)
    } finally {
      setEnviando(false)
    }
  }

  return (
    <Modal abierto titulo="🔐 Autorización requerida" onCerrar={() => onListo(null)} ancho="max-w-sm">
      <form onSubmit={enviar} className="space-y-3">
        <p className="text-sm text-gray-600">{mensaje.replace(/\s*\([a-z_.]+\)$/, '')}. Un gerente o administrador debe autorizar.</p>
        <Campo etiqueta="Usuario que autoriza">
          <Input value={usuario} onChange={(e) => setUsuario(e.target.value)} autoFocus autoComplete="off" />
        </Campo>
        <Campo etiqueta="Contraseña">
          <Input type="password" value={clave} onChange={(e) => setClave(e.target.value)} autoComplete="off" />
        </Campo>
        <Aviso>{error}</Aviso>
        <div className="flex justify-end gap-2">
          <Boton type="button" variante="secundario" onClick={() => onListo(null)}>
            Cancelar
          </Boton>
          <Boton type="submit" disabled={enviando || !usuario || !clave}>
            Autorizar
          </Boton>
        </div>
      </form>
    </Modal>
  )
}
