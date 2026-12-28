import { createClient } from '@supabase/supabase-js'

const url = import.meta.env.VITE_SUPABASE_URL
const key = import.meta.env.VITE_SUPABASE_ANON_KEY

export const configurado = Boolean(url && key && !url.includes('TU-PROYECTO'))

export const supabase = createClient(url || 'http://localhost', key || 'sin-configurar', {
  auth: { persistSession: true, autoRefreshToken: true },
})

// Llama una función de la base de datos (RPC) y lanza un error legible si falla.
export async function rpc(nombre, params = {}) {
  const { data, error } = await supabase.rpc(nombre, params)
  if (error) throw convertirError(error)
  return data
}

export class ErrorSistema extends Error {
  constructor(mensaje, { hint, code } = {}) {
    super(mensaje)
    this.hint = hint
    this.code = code
  }
  get sinConexion() {
    return this.code === 'SIN_CONEXION'
  }
  get requiereAutorizacion() {
    return this.hint === 'requiere_autorizacion'
  }
}

export function convertirError(error) {
  if (error instanceof ErrorSistema) return error
  let msg = error?.message || 'Ocurrió un error inesperado'
  let code = error?.code
  if (/Failed to fetch|NetworkError|Load failed|network/i.test(msg) || (typeof navigator !== 'undefined' && navigator.onLine === false)) {
    msg = 'Sin conexión a internet o el servidor no responde.'
    code = 'SIN_CONEXION'
  }
  if (error?.code === '23505') msg = 'Ya existe un registro con ese código o nombre.'
  if (/JWT expired/i.test(msg)) msg = 'La sesión expiró. Vuelve a iniciar sesión.'
  // La base avisa así cuando la sesión ya se cerró (se salió, se cambió la contraseña o se desactivó la cuenta)
  if (code === 'PT401' || /Tu sesión se cerró/i.test(msg)) {
    msg = 'Tu sesión se cerró. Entra de nuevo.'
    if (typeof window !== 'undefined') window.dispatchEvent(new Event('sesion-cerrada'))
  }
  return new ErrorSistema(msg, { hint: error?.hint, code })
}
