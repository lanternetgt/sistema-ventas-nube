// Catálogo de productos y clientes guardado en el navegador.
// Primera carga: todo. Después solo lo modificado (updated_at > última sincronización).
// Así el autocompletado es instantáneo y casi no consume tráfico de Supabase.
import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState } from 'react'
import { rpc } from './supabase'
import { useSesion } from './sesion'
import { LEER_CLIENTES, LEER_PRODUCTOS, alguno } from './permisos'
import { prepararTexto } from './busqueda'

const Ctx = createContext(null)

function leer(clave) {
  try {
    return JSON.parse(localStorage.getItem(clave)) || { desde: null, items: [] }
  } catch {
    return { desde: null, items: [] }
  }
}

function fusionar(previos, nuevos) {
  const mapa = new Map(previos.map((x) => [x.id, x]))
  let desde = null
  for (const n of nuevos) {
    mapa.set(n.id, n)
    if (!desde || n.updated_at > desde) desde = n.updated_at
  }
  return { items: [...mapa.values()], desde }
}

export function ProveedorCatalogo({ children }) {
  const { negocio, sucursalId, puede } = useSesion()
  const [productos, setProductos] = useState([])
  const [clientes, setClientes] = useState([])
  const [stock, setStock] = useState({}) // producto_id -> cantidad (sucursal activa)
  const [sincronizando, setSincronizando] = useState(false)
  const estado = useRef({ p: null, c: null })

  const kP = negocio ? `cat_prod_${negocio.id}` : null
  const kC = negocio ? `cat_cli_${negocio.id}` : null

  const sincronizar = useCallback(async () => {
    if (!negocio) return
    setSincronizando(true)
    try {
      // Cuántos hay en la base: si no coincide con lo guardado (se borró algo
      // directamente en la base), se descarga todo de nuevo.
      let conteo = null
      try {
        conteo = await rpc('catalogo_conteo')
      } catch {
        conteo = null // base sin actualizar: se sigue con la sincronización normal
      }
      const sincronizarUno = async (clave, rpcNombre, kLocal, total, setItems) => {
        let prev = estado.current[clave] || leer(kLocal)
        let nuevos = await rpc(rpcNombre, { p_desde: prev.desde })
        let r = nuevos.length ? fusionar(prev.items, nuevos) : prev
        if (total != null && r.items.length !== Number(total)) {
          nuevos = await rpc(rpcNombre, { p_desde: null })
          r = fusionar([], nuevos)
          prev = { desde: null, items: [] }
        }
        const final = { items: r.items, desde: r.desde || prev.desde }
        estado.current[clave] = final
        localStorage.setItem(kLocal, JSON.stringify(final))
        setItems(final.items)
      }
      if (alguno(puede, LEER_PRODUCTOS)) await sincronizarUno('p', 'catalogo_productos', kP, conteo?.productos, setProductos)
      if (alguno(puede, LEER_CLIENTES)) await sincronizarUno('c', 'catalogo_clientes', kC, conteo?.clientes, setClientes)
    } catch (e) {
      console.warn('No se pudo sincronizar el catálogo:', e.message)
    } finally {
      setSincronizando(false)
    }
  }, [negocio, kP, kC, puede])

  const refrescarStock = useCallback(async () => {
    if (!sucursalId || !alguno(puede, LEER_PRODUCTOS)) return
    try {
      const filas = await rpc('stock_sucursal', { p_sucursal: sucursalId })
      setStock(Object.fromEntries(filas.map((f) => [f.producto_id, Number(f.cantidad)])))
    } catch (e) {
      console.warn('No se pudo leer el stock:', e.message)
    }
  }, [sucursalId, puede])

  // Carga inicial (primero lo guardado, luego lo nuevo) y cada 2 minutos
  useEffect(() => {
    if (!negocio) return
    estado.current = { p: leer(kP), c: leer(kC) }
    setProductos(estado.current.p.items)
    setClientes(estado.current.c.items)
    sincronizar()
    const t = setInterval(sincronizar, 120000)
    return () => clearInterval(t)
  }, [negocio, kP, kC, sincronizar])

  useEffect(() => {
    refrescarStock()
    const t = setInterval(refrescarStock, 60000)
    return () => clearInterval(t)
  }, [refrescarStock])

  const valor = useMemo(() => {
    const prods = productos.map((p) => ({
      ...p,
      precio_venta: Number(p.precio_venta),
      precio_minimo: p.precio_minimo == null ? null : Number(p.precio_minimo),
      _texto: prepararTexto(p.codigo, p.nombre, p.marca, p.codigo_barras),
    }))
    const clis = clientes.map((c) => ({ ...c, _texto: prepararTexto(c.codigo, c.nombre, c.nit, c.telefono, c.email) }))
    return {
      productos: prods,
      productosActivos: prods.filter((p) => p.activo),
      productoPorId: new Map(prods.map((p) => [p.id, p])),
      clientes: clis,
      clientesActivos: clis.filter((c) => c.activo),
      consumidorFinal: clis.find((c) => c.es_consumidor_final) || null,
      stock,
      sincronizando,
      sincronizar,
      refrescarStock,
      refrescarTodo: () => Promise.all([sincronizar(), refrescarStock()]),
    }
  }, [productos, clientes, stock, sincronizando, sincronizar, refrescarStock])

  return <Ctx.Provider value={valor}>{children}</Ctx.Provider>
}

export const useCatalogo = () => useContext(Ctx)
