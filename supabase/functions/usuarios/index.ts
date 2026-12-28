// Edge Function "usuarios": crear usuarios, cambiar contraseñas y activar/desactivar.
// Desde la 0036: la contraseña de un administrador solo la cambia el superadmin o él mismo.
// Desde la 0041: para cambiar la propia hay que escribir la actual (una sesión abierta no basta).
// Cambiar una contraseña cierra todas las sesiones de esa cuenta (Supabase lo hace solo).
// Necesita la llave de servicio, por eso vive en el servidor y no en el navegador.
// Supabase provee las llaves automáticamente: las nuevas (SUPABASE_PUBLISHABLE_KEYS y
// SUPABASE_SECRET_KEYS) o las anteriores (SUPABASE_ANON_KEY y SUPABASE_SERVICE_ROLE_KEY).
// IMPORTANTE: con llaves sb_publishable/sb_secret, desactiva "Verify JWT" en esta función;
// la verificación de quién llama la hace el propio código (auth.getUser).
import { createClient } from 'npm:@supabase/supabase-js@2'

const DOMINIO_INTERNO = 'pos.local' // igual que web/src/lib/negocio.js

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
}
// Junta todas las llaves posibles: nuevas (JSON {"default": "sb_..."}), anteriores y una manual.
function llaves(nueva: string, anterior: string, manual: string): string[] {
  const lista: string[] = []
  const m = Deno.env.get(manual)
  if (m) lista.push(m.trim())
  try {
    const json = JSON.parse(Deno.env.get(nueva) ?? '{}')
    if (json && typeof json === 'object') {
      if (json.default) lista.push(json.default)
      for (const v of Object.values(json)) if (typeof v === 'string' && !lista.includes(v)) lista.push(v)
    }
  } catch { /* no es JSON */ }
  const a = Deno.env.get(anterior)
  if (a && !lista.includes(a)) lista.push(a)
  return lista
}

// Devuelve un cliente administrador con la primera llave secreta que funcione de verdad
async function clienteAdmin(url: string) {
  const candidatas = llaves('SUPABASE_SECRET_KEYS', 'SUPABASE_SERVICE_ROLE_KEY', 'CLAVE_SERVICIO')
  const errores: string[] = []
  for (const k of candidatas) {
    const c = createClient(url, k, { auth: { persistSession: false, autoRefreshToken: false } })
    const { error } = await c.from('negocios').select('id').limit(1)
    if (!error) return { cliente: c, error: null }
    errores.push(`${k.slice(0, 10)}…: ${error.message}`)
  }
  return {
    cliente: null,
    error:
      'La función no tiene una llave secreta válida. En Supabase → Edge Functions → Secrets agrega ' +
      'CLAVE_SERVICIO con tu llave sb_secret_… (Project Settings → API Keys). Detalle: ' +
      (errores.join(' | ') || 'no hay llaves en el entorno'),
  }
}

const responder = (cuerpo: unknown, status = 200) =>
  new Response(JSON.stringify(cuerpo), { status, headers: { ...cors, 'Content-Type': 'application/json' } })

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  try {
    const url = Deno.env.get('SUPABASE_URL')!
    const anon = llaves('SUPABASE_PUBLISHABLE_KEYS', 'SUPABASE_ANON_KEY', 'CLAVE_PUBLICA')[0]
    if (!anon) return responder({ error: 'Falta la llave pública del proyecto en la función' }, 500)
    const authHeader = req.headers.get('Authorization') ?? ''

    // Cliente con la sesión de quien llama (respeta RLS) y cliente administrador
    const llamador = createClient(url, anon, { global: { headers: { Authorization: authHeader } } })

    const { data: quien, error: eQuien } = await llamador.auth.getUser()
    if (eQuien || !quien?.user) return responder({ error: 'Sesión no válida: ' + (eQuien?.message ?? 'sin usuario') }, 401)

    const { cliente: admin, error: eAdmin } = await clienteAdmin(url)
    if (!admin) return responder({ error: eAdmin }, 500)

    const { data: esSuper } = await llamador.rpc('es_superadmin')
    const { data: miNegocio } = await llamador.rpc('mi_negocio')
    const { data: puedeGestionar } = await llamador.rpc('tengo_permiso', { p_permiso: 'usuarios.gestionar' })
    if (!esSuper && !puedeGestionar) return responder({ error: 'No tienes permiso para gestionar usuarios' }, 403)

    const body = await req.json()
    const accion = body.accion as string

    // ¿El usuario que llama es administrador de su negocio?
    let llamadorEsAdmin = Boolean(esSuper)
    if (!esSuper) {
      const { data } = await admin.from('usuarios').select('roles(es_admin)').eq('id', quien.user.id).maybeSingle()
      llamadorEsAdmin = Boolean((data as any)?.roles?.es_admin)
    }

    if (accion === 'crear') {
      const negocioId = esSuper && body.negocio_id ? body.negocio_id : miNegocio
      if (!negocioId) return responder({ error: 'Negocio no válido' }, 400)
      const usuario = String(body.usuario || '').trim().toLowerCase()
      if (!/^[a-z0-9._-]{2,40}$/.test(usuario)) return responder({ error: 'Usuario no válido (solo letras, números, punto, guion)' }, 400)
      if (String(body.password || '').length < 6) return responder({ error: 'La contraseña debe tener al menos 6 caracteres' }, 400)

      const { data: neg, error: eNeg } = await admin.from('negocios').select('id, codigo').eq('id', negocioId).maybeSingle()
      if (eNeg) return responder({ error: 'Error leyendo el negocio: ' + eNeg.message }, 500)
      if (!neg) return responder({ error: `Negocio no encontrado (${negocioId})` }, 404)
      let rolId = body.rol_id
      if (!rolId && body.rol_nombre) {
        const { data: r } = await admin.from('roles').select('id').eq('negocio_id', negocioId).eq('nombre', body.rol_nombre).maybeSingle()
        rolId = r?.id
      }
      const { data: rol, error: eRol } = await admin.from('roles').select('id, es_admin').eq('id', rolId).eq('negocio_id', negocioId).maybeSingle()
      if (eRol) return responder({ error: 'Error leyendo el rol: ' + eRol.message }, 500)
      if (!rol) return responder({ error: 'Rol no válido para este negocio' }, 400)
      if (rol.es_admin && !llamadorEsAdmin) return responder({ error: 'Solo un administrador puede crear administradores' }, 403)
      let sucursalId = body.sucursal_id || null
      if (sucursalId) {
        const { data: suc } = await admin.from('sucursales').select('id').eq('id', sucursalId).eq('negocio_id', negocioId).maybeSingle()
        if (!suc) sucursalId = null
      }
      if (!sucursalId) {
        const { data: principal } = await admin.from('sucursales').select('id').eq('negocio_id', negocioId).eq('es_principal', true).maybeSingle()
        sucursalId = principal?.id ?? null
      }

      const { data: creado, error: eCrear } = await admin.auth.admin.createUser({
        email: `${usuario}@${neg.codigo}.${DOMINIO_INTERNO}`,
        password: body.password,
        email_confirm: true,
        user_metadata: { negocio: neg.codigo, usuario },
      })
      if (eCrear) {
        const msg = /already|registered|exists/i.test(eCrear.message) ? 'Ese usuario ya existe en este negocio' : eCrear.message
        return responder({ error: msg }, 400)
      }
      const { error: eIns } = await admin.from('usuarios').insert({
        id: creado.user.id, negocio_id: negocioId, usuario, nombre: body.nombre || usuario,
        rol_id: rol.id, sucursal_id: sucursalId, todas_sucursales: Boolean(body.todas_sucursales),
      })
      if (eIns) {
        await admin.auth.admin.deleteUser(creado.user.id)
        const msg = /plan .* permite/i.test(eIns.message) ? eIns.message : 'No se pudo registrar el usuario: ' + eIns.message
        return responder({ error: msg }, 400)
      }
      await admin.from('auditoria').insert({ negocio_id: negocioId, usuario_id: quien.user.id, accion: 'crear_usuario', tabla: 'usuarios', registro_id: creado.user.id, detalle: { usuario, rol: rol.id } })
      return responder({ id: creado.user.id, usuario })
    }

    // Acciones sobre un usuario existente: debe ser del mismo negocio (o superadmin)
    const { data: objetivo } = await admin.from('usuarios').select('id, negocio_id, roles(es_admin)').eq('id', body.usuario_id).maybeSingle()
    if (!objetivo || (!esSuper && objetivo.negocio_id !== miNegocio)) return responder({ error: 'Usuario no encontrado' }, 404)
    if ((objetivo as any).roles?.es_admin && !llamadorEsAdmin) return responder({ error: 'Solo un administrador puede modificar a otro administrador' }, 403)

    if (accion === 'password') {
      // La contraseña de un administrador solo la restablece el superadministrador
      // (o él mismo): así un administrador no puede tomar la cuenta de otro.
      if ((objetivo as any).roles?.es_admin && !esSuper && objetivo.id !== quien.user.id) {
        return responder({ error: 'La contraseña de un administrador solo se restablece desde la plataforma (superadministrador)' }, 403)
      }
      if (String(body.password || '').length < 6) return responder({ error: 'La contraseña debe tener al menos 6 caracteres' }, 400)
      // La propia: se confirma la actual con una conexión aparte, para no tocar la sesión en uso
      if (objetivo.id === quien.user.id) {
        if (typeof body.actual !== 'string' || !body.actual) return responder({ error: 'Escribe también tu contraseña actual' }, 400)
        const prueba = createClient(url, anon, { auth: { persistSession: false, autoRefreshToken: false } })
        const { error: eActual } = await prueba.auth.signInWithPassword({ email: quien.user.email!, password: body.actual })
        if (eActual) {
          return responder({ error: /invalid/i.test(eActual.message) ? 'Tu contraseña actual no es correcta'
            : /rate limit|too many/i.test(eActual.message) ? 'Demasiados intentos. Espera unos minutos.' : 'No se pudo comprobar tu contraseña actual' }, 400)
        }
        await prueba.auth.signOut({ scope: 'local' }).catch(() => {})
        if (body.actual === body.password) return responder({ error: 'Usa una contraseña distinta a la actual' }, 400)
      }
      const { error } = await admin.auth.admin.updateUserById(objetivo.id, { password: body.password })
      if (error) return responder({ error: error.message }, 400)
    } else if (accion === 'desactivar' || accion === 'activar') {
      if (objetivo.id === quien.user.id) return responder({ error: 'No puedes desactivarte a ti mismo' }, 400)
      const activo = accion === 'activar'
      // Primero la tabla: ahí se revisan el límite del plan y que quede un administrador activo
      const { error: eTabla } = await admin.from('usuarios').update({ activo }).eq('id', objetivo.id)
      if (eTabla) return responder({ error: eTabla.message }, 400)
      const { error } = await admin.auth.admin.updateUserById(objetivo.id, { ban_duration: activo ? 'none' : '876000h' })
      if (error) {
        await admin.from('usuarios').update({ activo: !activo }).eq('id', objetivo.id)
        return responder({ error: error.message }, 400)
      }
    } else {
      return responder({ error: 'Acción no válida' }, 400)
    }
    await admin.from('auditoria').insert({ negocio_id: objetivo.negocio_id, usuario_id: quien.user.id, accion: `usuario_${accion}`, tabla: 'usuarios', registro_id: objetivo.id })
    return responder({ ok: true })
  } catch (e) {
    return responder({ error: (e as Error).message }, 500)
  }
})
