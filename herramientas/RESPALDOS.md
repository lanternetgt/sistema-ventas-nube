# Respaldos automáticos

Cada noche, a la 1:17 a. m. (hora de Guatemala), GitHub hace una copia completa de la base de datos de Supabase.
La guarda **cifrada** durante 30 días. Además, esa conexión diaria evita que Supabase pause el proyecto gratuito por inactividad.

## Activarlo (una sola vez)

1. **Mueve el archivo de la tarea programada:** de `extras\respaldo-diario.yml` a `.github\workflows\respaldo-diario.yml`.
2. **Copia la cadena de conexión de Supabase:**
   - Entra a Supabase → tu proyecto → botón **Connect** (arriba) → pestaña **Connection string** → elige **Session pooler**.
   - Copia la cadena. Se ve así:
     `postgresql://postgres.hmuofljwjurffogsbdtb:[YOUR-PASSWORD]@aws-0-us-east-1.pooler.supabase.com:5432/postgres`
   - Cambia `[YOUR-PASSWORD]` por la contraseña de la base de datos. Si no la recuerdas, puedes crear una nueva en Supabase → Project Settings → Database → **Reset database password**.
3. **Crea los dos secretos en GitHub** (tu repositorio → Settings → Secrets and variables → Actions → New repository secret):
   - `SUPABASE_DB_URL` → la cadena del paso 2.
   - `RESPALDO_CLAVE` → una frase larga que solo tú conozcas, por ejemplo `mi-ferreteria-respaldo-2026-coral-azul`.
     ⚠️ **Guárdala en un lugar seguro.** Sin esa frase, nadie puede abrir los respaldos, ni siquiera tú.
4. **Sube el cambio:** `./publicar.sh "Respaldo diario"`.
5. **Pruébalo:** en GitHub → **Actions** → **Respaldo diario** → **Run workflow**. En 1 o 2 minutos debe terminar en verde ✅.

## Descargar un respaldo

GitHub → **Actions** → **Respaldo diario** → abre la ejecución del día que quieras → al final, en **Artifacts**, descarga `respaldo-N`.
Viene comprimido en un `.zip`; adentro está `respaldo-AAAA-MM-DD_HHMM.tar.gpg`.

Aunque el repositorio sea público, el respaldo va cifrado con AES-256: sin tu `RESPALDO_CLAVE` es ilegible.

## Abrir un respaldo

En la terminal (Git Bash o UCRT64), dentro de la carpeta donde lo descargaste:

```bash
gpg -d respaldo-AAAA-MM-DD_HHMM.tar.gpg > respaldo.tar     # pide tu RESPALDO_CLAVE
tar -xf respaldo.tar
cat LEEME.txt                                               # resumen: ventas, productos y clientes por negocio
```

Adentro vienen:
- `sistema.dump`: todos los negocios, con su estructura y sus datos.
- `usuarios.dump`: las cuentas para iniciar sesión.

## Restaurar (solo en una emergencia)

Lo más seguro es restaurar en un **proyecto nuevo de Supabase** y, cuando confirmes que todo está bien, apuntar `web/.env` y los secretos de GitHub a ese proyecto.

```bash
# 1) Cuentas de usuario
pg_restore --data-only --no-owner -d "CADENA_DEL_PROYECTO_NUEVO" usuarios.dump
# 2) Sistema completo (borra y vuelve a crear el esquema public con todos los datos)
psql "CADENA_DEL_PROYECTO_NUEVO" -c "drop schema public cascade; create schema public;"
pg_restore --no-owner -d "CADENA_DEL_PROYECTO_NUEVO" sistema.dump
psql "CADENA_DEL_PROYECTO_NUEVO" -c "notify pgrst, 'reload schema';"
```

Las fotos de entregas y los logos están en Supabase Storage y no van en este respaldo. Lo que sí se guarda son los datos del sistema.

Si alguna vez necesitas restaurar, pide ayuda antes de ejecutar estos comandos sobre el proyecto que usas a diario.
