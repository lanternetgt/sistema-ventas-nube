import { useCallback, useEffect, useMemo, useState } from 'react'
import { useSesion } from '../lib/sesion'
import { useCatalogo } from '../lib/catalogo'
import { rpc, supabase } from '../lib/supabase'
import { buscar, normalizar } from '../lib/busqueda'
import { dinero, fecha } from '../lib/formato'
import { Aviso, Boton, Campo, Cargando, Input, Modal, Tarjeta, claseTd, claseTh } from '../componentes/ui'
import Tabla from '../componentes/Tabla'
import { avisar } from '../componentes/Avisos'

const vacio = { id: null, nombre: '', nit: '', telefono: '', email: '', direccion: '', notas: '' }

// Pantalla Clientes: buscar, crear, corregir datos y desactivar (sin borrar, para conservar su historial)
export default function Clientes() {
  const s = useSesion()
  const cat = useCatalogo()
  const puedeEditar = s.puede('clientes.editar')
  const [lista, setLista] = useState(null)
  const [q, setQ] = useState('')
  const [inactivos, setInactivos] = useState(false)
  const [error, setError] = useState('')
  const [form, setForm] = useState(null)

  const cargar = useCallback(async () => {
    try {
      setLista((await rpc('lista_clientes', { p_incluir_inactivos: inactivos })) || [])
    } catch (e) {
      setError(e.message)
    }
  }, [inactivos])
  useEffect(() => {
    cargar()
  }, [cargar])

  const visibles = useMemo(() => {
    if (!lista) return []
    if (!q.trim()) return lista
    const conTexto = lista.map((c) => ({ ...c, _t: normalizar([c.codigo, c.nombre, c.nit, c.telefono, c.email, c.direccion].join(' ')) }))
    return buscar(conTexto, q, (c) => c._t, { limite: 500, exactos: (c) => [c.nit !== 'CF' ? c.nit : null, c.codigo, c.telefono], nombre: (c) => c.nombre })
  }, [lista, q])

  const alternarActivo = async (c) => {
    if (c.activo && !window.confirm(`¿Desactivar a ${c.nombre}? Ya no aparecerá al vender, pero se conserva su historial. Puedes reactivarlo después.`)) return
    const { error: e } = await supabase.from('clientes').update({ activo: !c.activo }).eq('id', c.id)
    if (e) return setError(e.message)
    avisar(`${c.nombre} ${c.activo ? 'desactivado' : 'reactivado'}`)
    cargar()
    cat.refrescarTodo()
  }

  return (
    <Tarjeta
      titulo="Clientes"
      icono="👥"
      acciones={puedeEditar && <Boton onClick={() => setForm({ ...vacio })}>+ Nuevo cliente</Boton>}
    >
      <div className="mb-4 flex flex-wrap items-center gap-3">
        <div className="min-w-[16rem] flex-1">
          <Input value={q} onChange={(e) => setQ(e.target.value)} placeholder="Buscar por nombre, código, NIT, teléfono o correo" />
        </div>
        <label className="flex items-center gap-2 text-sm text-gray-600">
          <input type="checkbox" checked={inactivos} onChange={(e) => setInactivos(e.target.checked)} /> Mostrar desactivados
        </label>
      </div>
      <Aviso>{error}</Aviso>
      {!lista ? (
        <Cargando />
      ) : (
        <>
          <p className="mb-2 text-sm text-gray-600">
            {visibles.length} cliente{visibles.length === 1 ? '' : 's'}
          </p>
          <div className="overflow-x-auto">
            <Tabla className="w-full text-sm" exportar="Clientes">
              <thead className="bg-gray-50">
                <tr>
                  <th className={claseTh}>Código</th>
                  <th className={claseTh}>Nombre</th>
                  <th className={claseTh}>NIT</th>
                  <th className={claseTh}>Teléfono</th>
                  <th className={claseTh}>Dirección</th>
                  <th className={claseTh}>Compras</th>
                  <th className={claseTh}>Total comprado</th>
                  <th className={claseTh}>Última compra</th>
                  <th className={claseTh}>Saldo crédito</th>
                  <th className={claseTh}>Acciones</th>
                </tr>
              </thead>
              <tbody>
                {visibles.length === 0 && (
                  <tr>
                    <td colSpan={10} className="py-6 text-center text-gray-500">No hay clientes que coincidan.</td>
                  </tr>
                )}
                {visibles.map((c) => (
                  <tr key={c.id} className={`border-b hover:bg-gray-50 ${c.activo ? '' : 'opacity-60'}`}>
                    <td className={`${claseTd} font-medium`}>{c.codigo}</td>
                    <td className={claseTd}>
                      {c.nombre}
                      {c.es_consumidor_final && <span className="ml-2 rounded bg-gray-100 px-1.5 py-0.5 text-xs text-gray-600">cliente general</span>}
                      {!c.activo && <span className="ml-2 rounded bg-red-100 px-1.5 py-0.5 text-xs text-red-700">desactivado</span>}
                      {c.email && <div className="text-xs text-gray-500">{c.email}</div>}
                    </td>
                    <td className={claseTd}>{c.nit}</td>
                    <td className={claseTd}>{c.telefono}</td>
                    <td className={claseTd}>{c.direccion}</td>
                    <td className={claseTd}>{c.compras}</td>
                    <td className={claseTd}>{dinero(c.total_comprado, s.moneda)}</td>
                    <td className={claseTd}>{c.ultima_compra ? fecha(c.ultima_compra) : ''}</td>
                    <td className={`${claseTd} ${Number(c.saldo) > 0 ? 'font-medium text-red-600' : ''}`}>{Number(c.saldo) > 0 ? dinero(c.saldo, s.moneda) : ''}</td>
                    <td className={`${claseTd} whitespace-nowrap`}>
                      {puedeEditar && !c.es_consumidor_final && (
                        <>
                          <button className="mr-1 rounded bg-yellow-500 px-2 py-1 text-white hover:bg-yellow-600" title="Editar" onClick={() => setForm({ ...vacio, ...c })}>
                            ✏️
                          </button>
                          <button
                            className="rounded border px-2 py-1 text-gray-600 hover:bg-gray-100"
                            title={c.activo ? 'Desactivar (se conserva su historial)' : 'Reactivar'}
                            onClick={() => alternarActivo(c)}
                          >
                            {c.activo ? '🚫' : '♻️'}
                          </button>
                        </>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </Tabla>
          </div>
        </>
      )}

      <FormCliente
        form={form}
        onCerrar={() => setForm(null)}
        onGuardado={(c, nuevo) => {
          setForm(null)
          avisar(`Cliente ${c.codigo} ${nuevo ? 'creado' : 'actualizado'}: ${c.nombre}`)
          cargar()
          cat.refrescarTodo()
        }}
      />
    </Tarjeta>
  )
}

function FormCliente({ form, onCerrar, onGuardado }) {
  const s = useSesion()
  const [f, setF] = useState(form)
  const [error, setError] = useState('')
  const [guardando, setGuardando] = useState(false)
  const [similares, setSimilares] = useState([])
  useEffect(() => {
    setF(form)
    setError('')
    setSimilares([])
  }, [form])

  // Aviso de posibles duplicados al crear
  useEffect(() => {
    if (!f || f.id || (f.nombre.trim().length < 3 && (f.nit || '').trim().length < 5)) return setSimilares([])
    const t = setTimeout(() => {
      rpc('clientes_similares', { p_nombre: f.nombre, p_nit: f.nit }).then(setSimilares).catch(() => setSimilares([]))
    }, 400)
    return () => clearTimeout(t)
  }, [f])

  if (!f) return null
  const c = (k) => (e) => setF({ ...f, [k]: e.target.value })

  const guardar = async () => {
    if (!f.nombre.trim()) return setError('Escribe el nombre del cliente.')
    setGuardando(true)
    setError('')
    const datos = {
      nombre: f.nombre.trim(),
      nit: f.nit?.trim() || 'CF',
      telefono: f.telefono?.trim() || null,
      email: f.email?.trim() || null,
      direccion: f.direccion?.trim() || null,
      notas: f.notas?.trim() || null,
    }
    const r = f.id
      ? await supabase.from('clientes').update(datos).eq('id', f.id).select('id, codigo, nombre').single()
      : await supabase.from('clientes').insert({ ...datos, negocio_id: s.negocio.id, codigo: '' }).select('id, codigo, nombre').single()
    setGuardando(false)
    if (r.error) return setError(r.error.message)
    onGuardado(r.data, !f.id)
  }

  return (
    <Modal abierto titulo={f.id ? `Editar cliente ${f.codigo}` : 'Nuevo cliente'} onCerrar={onCerrar}>
      <div className="space-y-3">
        <Campo etiqueta="Nombre *">
          <Input autoFocus value={f.nombre} onChange={c('nombre')} />
        </Campo>
        {similares.length > 0 && (
          <div className="rounded-lg border border-amber-200 bg-amber-50 p-2 text-sm text-amber-800">
            ⚠️ Ya existen clientes parecidos:
            {similares.map((x) => (
              <div key={x.id}>
                · {x.nombre} · NIT {x.nit} <span className="text-xs">({x.motivo})</span>
              </div>
            ))}
          </div>
        )}
        <div className="grid gap-3 sm:grid-cols-2">
          <Campo etiqueta="NIT">
            <Input value={f.nit} onChange={c('nit')} placeholder="CF" />
          </Campo>
          <Campo etiqueta="Teléfono">
            <Input value={f.telefono || ''} onChange={c('telefono')} />
          </Campo>
        </div>
        <Campo etiqueta="Correo">
          <Input type="email" value={f.email || ''} onChange={c('email')} />
        </Campo>
        <Campo etiqueta="Dirección">
          <Input value={f.direccion || ''} onChange={c('direccion')} />
        </Campo>
        <Campo etiqueta="Notas">
          <Input value={f.notas || ''} onChange={c('notas')} />
        </Campo>
        <Aviso>{error}</Aviso>
        <div className="flex justify-end gap-2 pt-2">
          <Boton variante="secundario" onClick={onCerrar}>Cancelar</Boton>
          <Boton onClick={guardar} disabled={guardando}>{guardando ? 'Guardando…' : 'Guardar'}</Boton>
        </div>
      </div>
    </Modal>
  )
}
