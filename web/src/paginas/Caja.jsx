import { useCallback, useEffect, useState } from 'react'
import { useSesion } from '../lib/sesion'
import { rpc } from '../lib/supabase'
import { dinero, escaparHtml as h, fechaHora, numero, redondear } from '../lib/formato'
import { Aviso, Boton, Campo, Cargando, Input, Modal, Tarjeta, claseTd, claseTh } from '../componentes/ui'
import Tabla from '../componentes/Tabla'

// Corte de caja: efectivo esperado (calculado por el servidor) contra el efectivo contado.
// Billetes y monedas de Guatemala para el contador opcional.
const DENOMINACIONES = [200, 100, 50, 20, 10, 5, 1, 0.5, 0.25, 0.1, 0.05]

export default function Caja() {
  const s = useSesion()
  const m = s.moneda
  const [prev, setPrev] = useState(null)
  const [cortes, setCortes] = useState(null)
  const [error, setError] = useState('')
  const [fondo, setFondo] = useState('')
  const [contado, setContado] = useState('')
  const [queda, setQueda] = useState('')
  const [notas, setNotas] = useState('')
  const [conteo, setConteo] = useState(null) // { 200: '3', ... } cuando se usa el contador
  const [confirmar, setConfirmar] = useState(false)
  const [guardando, setGuardando] = useState(false)
  const [hecho, setHecho] = useState(null)

  const cargar = useCallback(async () => {
    if (!s.sucursalId) return
    setError('')
    try {
      const [p, l] = await Promise.all([rpc('corte_preview', { p_sucursal: s.sucursalId }), rpc('lista_cortes', { p_sucursal: s.sucursalId, p_limite: 100 })])
      setPrev(p)
      setCortes(l || [])
      setFondo((f) => (f === '' ? String(Number(p.fondo_sugerido || 0)) : f))
    } catch (e) {
      setError(e.message)
    }
  }, [s.sucursalId])
  useEffect(() => {
    setFondo('')
    cargar()
  }, [cargar])

  // Con el contador, el efectivo contado es la suma de billetes y monedas
  const totalConteo = conteo ? redondear(DENOMINACIONES.reduce((t, d) => t + d * numero(conteo[d] || 0), 0)) : null
  const efectivoContado = conteo ? totalConteo : contado === '' ? null : numero(contado)
  const esperado = prev
    ? redondear(numero(fondo) + Number(prev.ventas_efectivo) + Number(prev.abonos_efectivo) - Number(prev.gastos_efectivo) - Number(prev.devoluciones) - Number(prev.anulaciones))
    : 0
  const diferencia = efectivoContado == null ? null : redondear(efectivoContado - esperado)

  const registrar = async () => {
    setGuardando(true)
    setError('')
    try {
      const r = await rpc('registrar_corte', {
        p: {
          sucursal_id: s.sucursalId,
          fondo_inicial: numero(fondo),
          contado: efectivoContado,
          queda_en_caja: numero(queda),
          notas,
          conteo: conteo ? Object.fromEntries(DENOMINACIONES.map((d) => [d, numero(conteo[d] || 0)]).filter(([, c]) => c)) : null,
        },
      })
      setHecho(r)
      setConfirmar(false)
      setContado('')
      setQueda('')
      setNotas('')
      setConteo(null)
      setFondo('')
      cargar()
    } catch (e) {
      setError(e.message)
      setConfirmar(false)
    } finally {
      setGuardando(false)
    }
  }

  if (!prev && !error) return <Cargando />

  const fila = (texto, valor, signo, n, clase = '') => (
    <div className={`flex items-center justify-between py-1.5 ${clase}`}>
      <span className="text-gray-600">
        {texto}
        {n != null && <span className="ml-1 text-xs text-gray-400">({n})</span>}
      </span>
      <span className="font-medium tabular-nums">
        {signo}
        {dinero(valor, m)}
      </span>
    </div>
  )
  const otros = Object.entries(prev?.otros_metodos || {})

  return (
    <div className="space-y-6">
      <Tarjeta titulo="Corte de caja" icono="💵" acciones={<Boton variante="secundario" onClick={cargar}>↻ Actualizar</Boton>}>
        <Aviso>{error}</Aviso>
        {prev && (
          <div className="grid gap-6 lg:grid-cols-2">
            <div>
              <p className="mb-3 text-sm text-gray-500">
                {s.sucursal?.nombre} · desde <b>{fechaHora(prev.desde)}</b> {prev.es_primero ? '(inicio del día; es el primer corte)' : '(último corte)'} hasta ahora.
              </p>
              <div className="divide-y rounded-lg border bg-gray-50 px-4 text-sm">
                <div className="flex items-center justify-between py-1.5">
                  <span className="text-gray-600">Fondo inicial</span>
                  <div className="w-32 shrink-0">
                    <Input inputMode="decimal" value={fondo} onChange={(e) => setFondo(e.target.value)} className="py-1 text-right" />
                  </div>
                </div>
                {fila('Ventas al contado en efectivo', prev.ventas_efectivo, '+ ', prev.n_ventas)}
                {fila('Abonos de crédito en efectivo', prev.abonos_efectivo, '+ ', prev.n_abonos)}
                {fila('Gastos pagados en efectivo', prev.gastos_efectivo, '− ', prev.n_gastos)}
                {fila('Devoluciones de ventas al contado', prev.devoluciones, '− ', prev.n_devoluciones)}
                {Number(prev.anulaciones) > 0 && fila('Anulaciones de cortes anteriores', prev.anulaciones, '− ')}
                {fila('Efectivo que debe haber en caja', esperado, '', null, 'text-base font-semibold text-gray-900')}
              </div>
              {otros.length > 0 && (
                <div className="mt-3 rounded-lg border px-4 py-2 text-sm">
                  <div className="mb-1 text-xs font-medium uppercase text-gray-400">Otras formas de pago (no van en la caja)</div>
                  {otros.map(([k, v]) => (
                    <div key={k} className="flex justify-between py-0.5 text-gray-600">
                      <span>{k.charAt(0) + k.slice(1).toLowerCase()}</span>
                      <span className="tabular-nums">{dinero(v, m)}</span>
                    </div>
                  ))}
                </div>
              )}
            </div>

            <div className="space-y-3">
              {conteo ? (
                <div className="rounded-lg border p-3">
                  <div className="mb-2 flex items-center justify-between">
                    <span className="text-sm font-medium text-gray-700">Billetes y monedas</span>
                    <Boton variante="texto" onClick={() => setConteo(null)}>Escribir el total</Boton>
                  </div>
                  <div className="grid grid-cols-2 gap-x-4 gap-y-1.5 sm:grid-cols-3">
                    {DENOMINACIONES.map((d) => (
                      <label key={d} className="flex items-center gap-2 text-sm">
                        <span className="w-14 text-right text-gray-500">{d >= 1 ? `${m}${d}` : `${m}${d.toFixed(2)}`}</span>
                        <span className="text-gray-400">×</span>
                        <Input inputMode="numeric" value={conteo[d] || ''} onChange={(e) => setConteo({ ...conteo, [d]: e.target.value.replace(/\D/g, '') })} className="w-16 py-1 text-center" />
                      </label>
                    ))}
                  </div>
                  <div className="mt-2 text-right text-sm">Total contado: <b>{dinero(totalConteo, m)}</b></div>
                </div>
              ) : (
                <Campo etiqueta="Efectivo contado en caja">
                  <div className="flex gap-2">
                    <Input inputMode="decimal" value={contado} onChange={(e) => setContado(e.target.value)} placeholder="0.00" className="text-lg" />
                    <Boton variante="secundario" onClick={() => setConteo({})} title="Contar por billetes y monedas">🧮 Contar</Boton>
                  </div>
                </Campo>
              )}

              {diferencia != null && (
                <div
                  className={`rounded-lg p-3 text-center font-semibold ${
                    diferencia === 0 ? 'bg-green-50 text-green-700' : diferencia > 0 ? 'bg-blue-50 text-blue-700' : 'bg-red-50 text-red-700'
                  }`}
                >
                  {diferencia === 0 ? '✔ La caja cuadra exacto' : diferencia > 0 ? `Sobran ${dinero(diferencia, m)}` : `Faltan ${dinero(-diferencia, m)}`}
                </div>
              )}

              <Campo etiqueta="Queda en caja para el siguiente turno" ayuda="El resto se retira. Será el fondo inicial del próximo corte.">
                <Input inputMode="decimal" value={queda} onChange={(e) => setQueda(e.target.value)} placeholder="0.00" />
              </Campo>
              {efectivoContado != null && numero(queda) <= efectivoContado && (
                <p className="text-sm text-gray-600">Se retira: <b>{dinero(redondear(efectivoContado - numero(queda)), m)}</b></p>
              )}
              <Campo etiqueta="Notas (opcional)">
                <Input value={notas} onChange={(e) => setNotas(e.target.value)} placeholder="Ej.: faltante por cambio mal dado" />
              </Campo>
              <div className="flex justify-end">
                <Boton
                  variante="exito"
                  disabled={efectivoContado == null || numero(queda) > efectivoContado}
                  onClick={() => setConfirmar(true)}
                >
                  ✓ Registrar corte
                </Boton>
              </div>
            </div>
          </div>
        )}
      </Tarjeta>

      <Tarjeta titulo="Cortes anteriores" icono="📒">
        {!cortes ? (
          <Cargando />
        ) : cortes.length === 0 ? (
          <p className="py-6 text-center text-gray-500">Todavía no hay cortes en esta sucursal.</p>
        ) : (
          <div className="overflow-x-auto">
            <Tabla className="w-full" exportar="Cortes de caja">
              <thead className="bg-gray-50">
                <tr>
                  <th className={claseTh}>Folio</th>
                  <th className={claseTh}>Fecha</th>
                  <th className={claseTh}>Usuario</th>
                  <th className={claseTh}>Esperado</th>
                  <th className={claseTh}>Contado</th>
                  <th className={claseTh}>Diferencia</th>
                  <th className={claseTh}>Retiro</th>
                  <th className={claseTh}></th>
                </tr>
              </thead>
              <tbody>
                {cortes.map((c) => (
                  <tr key={c.id} className="border-b hover:bg-gray-50">
                    <td className={`${claseTd} font-medium`}>{c.folio}</td>
                    <td className={claseTd}>{fechaHora(c.hasta)}</td>
                    <td className={claseTd}>{c.usuario}</td>
                    <td className={claseTd}>{dinero(c.esperado, m)}</td>
                    <td className={claseTd}>{dinero(c.contado, m)}</td>
                    <td className={`${claseTd} font-medium ${Number(c.diferencia) === 0 ? 'text-green-600' : Number(c.diferencia) > 0 ? 'text-blue-600' : 'text-red-600'}`}>
                      {dinero(c.diferencia, m)}
                    </td>
                    <td className={claseTd}>{dinero(Number(c.contado) - Number(c.queda_en_caja), m)}</td>
                    <td className={claseTd}>
                      <Boton variante="texto" onClick={() => imprimirCorte(c, s, m)}>🖨️</Boton>
                    </td>
                  </tr>
                ))}
              </tbody>
            </Tabla>
          </div>
        )}
      </Tarjeta>

      <Modal abierto={confirmar} titulo="Confirmar corte de caja" onCerrar={() => setConfirmar(false)}>
        <div className="space-y-1 text-gray-700">
          <p>Esperado: <b>{dinero(esperado, m)}</b></p>
          <p>Contado: <b>{dinero(efectivoContado, m)}</b></p>
          <p>
            Diferencia: <b className={diferencia < 0 ? 'text-red-600' : diferencia > 0 ? 'text-blue-600' : 'text-green-600'}>{dinero(diferencia, m)}</b>
          </p>
          <p>Queda en caja: <b>{dinero(numero(queda), m)}</b></p>
          <p className="pt-2 text-sm text-gray-500">El corte no se puede modificar después. El servidor vuelve a calcular el esperado al momento de guardar.</p>
        </div>
        <div className="mt-5 flex justify-end gap-2">
          <Boton variante="secundario" onClick={() => setConfirmar(false)}>Cancelar</Boton>
          <Boton variante="exito" onClick={registrar} disabled={guardando}>{guardando ? 'Guardando…' : 'Registrar'}</Boton>
        </div>
      </Modal>

      <Modal abierto={!!hecho} titulo={`✔ Corte ${hecho?.folio || ''} registrado`} onCerrar={() => setHecho(null)}>
        {hecho && (
          <div className="space-y-1 text-gray-700">
            <p>Esperado {dinero(hecho.esperado, m)} · Contado {dinero(hecho.contado, m)}</p>
            <p className={Number(hecho.diferencia) < 0 ? 'font-semibold text-red-600' : 'font-semibold text-green-700'}>
              {Number(hecho.diferencia) === 0 ? 'La caja cuadró exacto.' : `Diferencia: ${dinero(hecho.diferencia, m)}`}
            </p>
            <div className="flex justify-end gap-2 pt-4">
              <Boton variante="secundario" onClick={() => imprimirCorte({ ...hecho, usuario: hecho.usuario, sucursal: hecho.sucursal }, s, m)}>🖨️ Imprimir</Boton>
              <Boton onClick={() => setHecho(null)}>Listo</Boton>
            </div>
          </div>
        )}
      </Modal>
    </div>
  )
}

// Comprobante del corte en formato de ticket (80 mm)
function imprimirCorte(c, s, m) {
  const nombre = s.negocio?.nombre_comercial || s.negocio?.nombre || ''
  const r = (t, v, b = false) => `<tr${b ? ' style="font-weight:bold;border-top:1px dashed #000"' : ''}><td>${h(t)}</td><td style="text-align:right">${dinero(v, m)}</td></tr>`
  const otros = Object.entries(c.otros_metodos || {}).map(([k, v]) => r(k, v)).join('')
  const html = `<!DOCTYPE html><html><head><meta charset="utf-8"><title>Corte ${h(c.folio)}</title>
  <style>@page{size:80mm auto;margin:3mm} body{font-family:Arial,sans-serif;font-size:11px;width:74mm;margin:0 auto}
  h1{font-size:14px;text-align:center;margin:0} p{margin:2px 0;text-align:center} table{width:100%;border-collapse:collapse} td{padding:2px 0}
  .t{font-weight:bold;text-align:center;margin:6px 0;border-top:1px solid #000;border-bottom:1px solid #000;padding:3px 0}</style></head><body>
  <h1>${h(nombre)}</h1><p>${h(c.sucursal || s.sucursal?.nombre || '')}</p><div class="t">CORTE DE CAJA ${h(c.folio)}</div>
  <p>Desde ${fechaHora(c.desde)}<br>Hasta ${fechaHora(c.hasta)}</p><p>Realizado por: ${h(c.usuario || '')}</p>
  <table>${r('Fondo inicial', c.fondo_inicial)}${r('+ Ventas en efectivo', c.ventas_efectivo)}${r('+ Abonos en efectivo', c.abonos_efectivo)}
  ${r('− Gastos en efectivo', c.gastos_efectivo)}${r('− Devoluciones', c.devoluciones)}${Number(c.anulaciones) ? r('− Anulaciones', c.anulaciones) : ''}
  ${r('ESPERADO', c.esperado, true)}${r('CONTADO', c.contado, true)}${r('DIFERENCIA', c.diferencia, true)}
  ${r('Queda en caja', c.queda_en_caja)}${r('Retiro', Number(c.contado) - Number(c.queda_en_caja))}</table>
  ${otros ? `<div class="t">OTRAS FORMAS DE PAGO</div><table>${otros}</table>` : ''}
  ${c.notas ? `<p style="text-align:left">Notas: ${h(c.notas)}</p>` : ''}
  <p style="margin-top:28px">_______________________<br>Firma</p>
  <script>setTimeout(function(){window.print()},400)</script></body></html>`
  const win = window.open('', '_blank')
  if (!win) return alert('El navegador bloqueó la ventana de impresión. Permite las ventanas emergentes para este sitio.')
  win.document.write(html)
  win.document.close()
}
