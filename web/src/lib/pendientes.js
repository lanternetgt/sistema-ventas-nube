import { useEffect, useState } from 'react'
import { rpc } from './supabase'

// Ventas hechas sin conexión: se guardan en este navegador y se envían al volver el internet.
// Cada una lleva un id_local único: si se envía dos veces, el servidor devuelve la misma venta
// (nunca se duplica). Solo ventas al contado y con los precios de lista.

const clave = (uid) => `ventas_pendientes_${uid || 'x'}`
const EVENTO = 'ventas-pendientes'

export function leerPendientes(uid) {
  try {
    return JSON.parse(localStorage.getItem(clave(uid)) || '[]')
  } catch {
    return []
  }
}

function guardar(uid, lista) {
  localStorage.setItem(clave(uid), JSON.stringify(lista))
  window.dispatchEvent(new Event(EVENTO))
}

export function agregarPendiente(uid, venta) {
  guardar(uid, [...leerPendientes(uid), { ...venta, creada: new Date().toISOString(), intentos: 0, error: null }])
}

export function descartarPendiente(uid, idLocal) {
  guardar(uid, leerPendientes(uid).filter((v) => v.p.id_local !== idLocal))
}

let enCurso = null
// Envía las pendientes una por una. Si vuelve a fallar la red, se detiene y espera.
// Si el servidor rechaza una (p. ej. sin stock), queda marcada con el error para revisarla.
export function sincronizarPendientes(uid) {
  if (enCurso) return enCurso
  enCurso = (async () => {
    const enviadas = []
    for (const v of leerPendientes(uid)) {
      if (typeof navigator !== 'undefined' && navigator.onLine === false) break
      try {
        const r = await rpc('registrar_venta', { p: v.p })
        descartarPendiente(uid, v.p.id_local)
        enviadas.push({ ...r, id_local: v.p.id_local })
      } catch (e) {
        if (e.sinConexion) break
        guardar(
          uid,
          leerPendientes(uid).map((x) => (x.p.id_local === v.p.id_local ? { ...x, intentos: x.intentos + 1, error: e.message } : x)),
        )
      }
    }
    return enviadas
  })().finally(() => {
    enCurso = null
  })
  return enCurso
}

// Estado de la conexión del navegador
export function useConexion() {
  const [enLinea, setEnLinea] = useState(typeof navigator === 'undefined' ? true : navigator.onLine)
  useEffect(() => {
    const on = () => setEnLinea(true)
    const off = () => setEnLinea(false)
    window.addEventListener('online', on)
    window.addEventListener('offline', off)
    return () => {
      window.removeEventListener('online', on)
      window.removeEventListener('offline', off)
    }
  }, [])
  return enLinea
}

// Lista de pendientes que se actualiza sola (también si cambia en otra pestaña)
export function usePendientes(uid) {
  const [lista, setLista] = useState(() => leerPendientes(uid))
  useEffect(() => {
    const actualizar = () => setLista(leerPendientes(uid))
    actualizar()
    window.addEventListener(EVENTO, actualizar)
    window.addEventListener('storage', actualizar)
    return () => {
      window.removeEventListener(EVENTO, actualizar)
      window.removeEventListener('storage', actualizar)
    }
  }, [uid])
  return lista
}
