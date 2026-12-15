import { useEffect, useState } from 'react'
import { useSesion } from '../lib/sesion'
import { descartarPendiente, leerPendientes, sincronizarPendientes, useConexion, usePendientes } from '../lib/pendientes'
import { dinero, fechaHora } from '../lib/formato'
import { avisar } from './Avisos'
import { Boton, Modal } from './ui'

// Franja de estado: sin conexión, ventas por enviar y ventas que el servidor rechazó.
// También envía las ventas pendientes al volver el internet (y cada 30 s mientras haya).
export default function Conexion() {
  const s = useSesion()
  const uid = s.usuario?.id
  const enLinea = useConexion()
  const pendientes = usePendientes(uid)
  const [revisar, setRevisar] = useState(false)
  const conError = pendientes.filter((v) => v.error)
  const porEnviar = pendientes.length - conError.length

  const enviar = async (manual = false) => {
    if (!uid || !leerPendientes(uid).length) return
    const enviadas = await sincronizarPendientes(uid)
    if (enviadas.length) {
      avisar(`${enviadas.length === 1 ? 'Venta sin conexión registrada' : `${enviadas.length} ventas sin conexión registradas`}: ${enviadas.map((v) => v.folio).join(', ')}`, 'ok', 7)
      window.dispatchEvent(new Event('ventas-sincronizadas'))
    } else if (manual && navigator.onLine === false) {
      avisar('Todavía no hay conexión a internet.', 'aviso')
    }
  }

  useEffect(() => {
    if (!enLinea || !porEnviar) return
    enviar()
    const t = setInterval(() => enviar(), 30000)
    return () => clearInterval(t)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [enLinea, porEnviar, uid])

  if (enLinea && !pendientes.length) return null

  return (
    <>
      <div className="mx-auto max-w-7xl px-4 pt-3">
        {!enLinea && (
          <div className="mb-2 flex flex-wrap items-center gap-2 rounded-lg border border-amber-300 bg-amber-50 px-4 py-2.5 text-sm text-amber-900">
            <span className="text-lg">📡</span>
            <span className="flex-1">
              <b>Sin conexión a internet.</b> Puedes seguir vendiendo <b>al contado</b>: las ventas se guardan en este equipo y se envían solas al volver la
              conexión.
            </span>
            {porEnviar > 0 && <span className="rounded-full bg-amber-200 px-2 py-0.5 text-xs font-semibold">{porEnviar} por enviar</span>}
          </div>
        )}
        {enLinea && porEnviar > 0 && (
          <div className="mb-2 flex flex-wrap items-center gap-2 rounded-lg border border-blue-200 bg-blue-50 px-4 py-2.5 text-sm text-blue-900">
            <span className="text-lg">⏳</span>
            <span className="flex-1">Enviando {porEnviar} venta(s) hecha(s) sin conexión…</span>
            <Boton variante="secundario" onClick={() => enviar(true)}>Enviar ahora</Boton>
          </div>
        )}
        {conError.length > 0 && (
          <div className="mb-2 flex flex-wrap items-center gap-2 rounded-lg border border-red-200 bg-red-50 px-4 py-2.5 text-sm text-red-800">
            <span className="text-lg">⚠️</span>
            <span className="flex-1">
              {conError.length === 1 ? 'Una venta hecha sin conexión no se pudo registrar.' : `${conError.length} ventas hechas sin conexión no se pudieron registrar.`}
            </span>
            <Boton variante="secundario" onClick={() => setRevisar(true)}>Revisar</Boton>
          </div>
        )}
      </div>

      <Modal abierto={revisar} titulo="Ventas sin conexión por revisar" onCerrar={() => setRevisar(false)}>
        <div className="space-y-3">
          {conError.length === 0 && <p className="text-sm text-gray-600">No hay ventas por revisar.</p>}
          {conError.map((v) => (
            <div key={v.p.id_local} className="rounded-lg border p-3 text-sm">
              <div className="flex justify-between font-medium">
                <span>Hecha el {fechaHora(v.creada)}</span>
                <span>{dinero(v.total, s.moneda)}</span>
              </div>
              <ul className="mt-1 text-gray-600">
                {v.resumen.map((l, i) => (
                  <li key={i}>
                    {l.cantidad} × {l.nombre}
                  </li>
                ))}
              </ul>
              <p className="mt-2 rounded bg-red-50 px-2 py-1 text-red-700">{v.error}</p>
              <p className="mt-1 text-xs text-gray-500">
                Si ya cobraste esta venta, corrige lo que indica el error (por ejemplo, registra el ingreso del producto) y presiona Reintentar.
              </p>
              <div className="mt-2 flex justify-end gap-2">
                <Boton
                  variante="peligro"
                  onClick={() => {
                    if (window.confirm('¿Descartar esta venta? No quedará registrada en el sistema.')) descartarPendiente(uid, v.p.id_local)
                  }}
                >
                  Descartar
                </Boton>
                <Boton
                  onClick={async () => {
                    const r = await sincronizarPendientes(uid)
                    if (r.length) avisar(`Registrada: ${r.map((x) => x.folio).join(', ')}`)
                  }}
                >
                  Reintentar
                </Boton>
              </div>
            </div>
          ))}
        </div>
      </Modal>
    </>
  )
}
