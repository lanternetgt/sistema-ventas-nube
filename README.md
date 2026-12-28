# Sistema de Ventas — versión en la nube (multi-negocio)

Nueva versión del sistema de ventas, basada en el sistema actual (`../sistema-ventas`), que **no se modifica**.

- **Base de datos y seguridad:** Supabase (PostgreSQL). Plan gratuito.
- **Aplicación web:** React compilada con Vite, publicada en GitHub Pages.
- **Sin servidor Node propio:** la lógica que no puede fallar (ventas, ingresos, stock, crédito, anulaciones) vive en funciones de la base de datos y corre en una sola transacción.
- **Varios negocios en la misma base:** cada negocio solo ve sus datos (Row Level Security) y tiene sus usuarios, roles, permisos, sucursales y respaldo propios.

## Estructura

```
sistema-ventas-nube/
├── supabase/
│   ├── migrations/      ← SQL que se ejecuta en Supabase, en orden
│   │   ├── 0001_base.sql              negocios, sucursales, usuarios, roles, permisos, folios
│   │   ├── 0002_catalogos.sql         productos, precios, clientes, proveedores, cuotas, búsqueda
│   │   ├── 0003_inventario.sql        stock por sucursal, kardex, ajustes, traslados
│   │   ├── 0004_operaciones.sql       ingresos, ventas, crédito, abonos, cotizaciones, anulaciones
│   │   ├── 0005_seguridad_admin.sql   reglas RLS, alta de negocios, respaldo por negocio
│   │   ├── 0006_marca.sql             logo, fondo, color y eslogan por negocio (solo superadmin)
│   │   ├── 0007_permisos_tablas.sql   acceso a tablas para la API (proyectos nuevos de Supabase)
│   │   └── 0008_credito_consultas.sql consultas de Cuentas Crédito, Pagos Crédito y Estado de Cuenta
│   ├── INSTALAR_PARTE_1..5.sql ← instalación NUEVA completa (0001 a 0041) en 5 partes
│   ├── INSTALAR_TODO.sql  ← lo mismo en un solo archivo (para psql; el SQL Editor puede rechazarlo por tamaño)
│   ├── ACTUALIZAR_00xx.sql ← solo para una base YA instalada, una por una y en orden
│   ├── VERIFICAR_SEGURIDAD.sql ← informe de seguridad (solo lectura) para correr en el SQL Editor
│   ├── functions/usuarios/  ← Edge Function: crear usuarios y cambiar contraseñas
│   └── tests/               ← pruebas del SQL en un PostgreSQL local (no van a Supabase)
├── web/                 ← aplicación (React + Vite + Tailwind)
├── herramientas/        ← respaldo.sh y RESPALDOS.md (respaldo diario cifrado y cómo restaurar)
└── extras/              ← archivos para mover a .github/ (ver "Archivos de GitHub" abajo)
```

## Instalación (primero en local, después GitHub)

### 1. Base de datos (una sola vez)
1. Supabase → **SQL Editor** → **New query**.
2. Abre `supabase/INSTALAR_PARTE_1.sql`, copia **todo**, pégalo y presiona **Run**. Debe terminar en *Success*.
   Repite con `INSTALAR_PARTE_2.sql`, `INSTALAR_PARTE_3.sql`, `INSTALAR_PARTE_4.sql` e `INSTALAR_PARTE_5.sql`, en ese orden (cada una en una consulta nueva).
   - Ya incluyen todas las actualizaciones (0001 a 0041): **no** ejecutes los `ACTUALIZAR_00xx.sql` después.
   - Crea tablas, reglas de seguridad, funciones y el depósito de imágenes `marcas` (Storage).
   - Ejecútalo una sola vez en el proyecto vacío. Si algo falla a la mitad, no queda nada instalado a medias.
3. **Authentication → Sign In / Providers → Email**:
   - Desactiva **"Allow new users to sign up"**.
   - Desactiva **"Confirm email"**.
   - Activa **"Require current password when changing password"**: si alguien copiara el pase de una sesión, no podría cambiar la contraseña.

### 2. Tu usuario de plataforma (superadmin)
1. **Authentication → Users → Add user → Create new user**: tu correo real, una contraseña segura y **Auto Confirm User** marcado.
2. En **SQL Editor** ejecuta (con tu correo):
```sql
insert into public.superadmins (user_id, nombre)
select id, 'Tu nombre' from auth.users where email = 'TU-CORREO@ejemplo.com';
```

### 3. Función `usuarios` (crea los usuarios de cada negocio)
**Edge Functions → Deploy a new function → Via Editor**:
1. Nómbrala `usuarios` y pega el contenido de `supabase/functions/usuarios/index.ts`.
2. Despliégala.
3. En la configuración de la función, **desactiva "Verify JWT with legacy secret"** (o "Enforce JWT verification"). Con las llaves nuevas (`sb_publishable_…`) esa verificación no aplica; la función verifica la sesión por su cuenta.

Con la CLI es: `npx supabase functions deploy usuarios --no-verify-jwt`.

**Al actualizar la función** (por ejemplo con la 0036): en **Edge Functions → usuarios → Code**, reemplaza todo por el contenido nuevo de `supabase/functions/usuarios/index.ts` y pulsa **Deploy**. La llave `CLAVE_SERVICIO` y la configuración de JWT se conservan.

Si al crear un usuario aparece **"La función no tiene una llave secreta válida"**:
1. En **Project Settings → API Keys**, copia una *Secret key* (`sb_secret_…`).
2. En **Edge Functions → Secrets**, agrega `CLAVE_SERVICIO` con ese valor.

Nunca pongas esa llave en `web/.env` ni la subas a GitHub.

### 4. Probar en tu computadora
Requiere Node.js 20.19 o más reciente (recomendado 22). Revisa con `node -v`.
```bash
cd web
npm install
npm run dev        # abre http://localhost:5173
```
Antes, copia `web/.env.example` como `web/.env` (ya trae la URL y la llave de tu proyecto): `copy .env.example .env`

1. Entra a `http://localhost:5173/#/plataforma` con tu correo de superadmin.
2. Crea el negocio, por ejemplo con código `ferreteria-bethesda` y su usuario administrador.
3. Con **🎨 Logo y fondo**, sube el logo y el fondo. Los actuales están en `sistema-ventas\frontend\images\logo.png` y `fondo.jpg`.
4. Abre `http://localhost:5173/?n=ferreteria-bethesda` y entra con el usuario administrador.

### 5. Publicar en GitHub Pages (cuando todo funcione en local)
1. Mueve `extras/publicar.yml` a `.github/workflows/publicar.yml`.
2. Sube la carpeta a un repositorio (rama `main`).
3. En el repositorio:
   - **Settings → Secrets and variables → Actions**: agrega `VITE_SUPABASE_URL` y `VITE_SUPABASE_ANON_KEY` (los mismos valores de `web/.env`).
   - **Settings → Pages → Source**: elige *GitHub Actions*.
4. En Supabase → **Authentication → URL Configuration**, agrega la dirección de GitHub Pages en *Site URL*.
5. Comparte con cada negocio su enlace `https://TU-USUARIO.github.io/TU-REPO/?n=codigo`. Ahí eligen **📲 Instalar ícono en este equipo** y desde entonces solo escriben usuario y contraseña.

## Cómo funciona lo importante

| Tema | Cómo queda |
|---|---|
| **Stock** | Tabla `stock` por sucursal más un **kardex** (`movimientos`). Solo cambia mediante las funciones de venta, ingreso, anulación, devolución, ajuste y traslado. Cada cambio bloquea la fila para que dos cajas no vendan la misma existencia. `verificar_stock()` compara el stock con el kardex. |
| **Anular en lugar de borrar** | Anular una venta devuelve el stock y descuenta el crédito. No se puede anular si tiene abonos (hay que anularlos primero). Anular un ingreso se bloquea si esa mercadería ya se vendió. El folio y el motivo quedan registrados. |
| **Devolución parcial** | `devolver_items()` regresa unidades de algunas líneas, ajusta el stock y el saldo de crédito. |
| **Precios** | Un precio público por producto, con historial de cambios. Al registrar un ingreso se puede actualizar el precio viendo el costo y el margen. Hay precio mínimo opcional y cambio masivo por porcentaje o por margen, con redondeo. |
| **Cuotas** | Planes configurables (por ejemplo, 3 cuotas +5 %, 6 cuotas +8 %). El recargo se aplica al vender o cotizar y aparece en el recibo. |
| **Autorización de gerente** | Cambiar un precio, vender bajo el mínimo o anular, cuando el usuario no tiene el permiso, pide usuario y contraseña de quien autoriza. La contraseña se verifica **en el servidor**. El pase sirve una sola vez, dura 5 minutos y bloquea tras 5 intentos fallidos. |
| **Autocompletado** | El catálogo se guarda en el navegador y solo se descarga lo que cambió, así la búsqueda es instantánea y casi no gasta la cuota de Supabase. Encuentra palabras en cualquier orden, sin importar tildes ni plurales, y por código de barras. Los clientes se buscan por nombre, NIT o teléfono, con aviso de duplicados. |
| **Recibos** | Mismos formatos del sistema actual: normal (media carta) y térmica de 80 mm, ahora también para cotizaciones. Encabezado y notas al pie configurables por negocio. |
| **Respaldo por negocio** | *Configuración → Descargar respaldo* exporta **solo** los datos de ese negocio. |
| **Aspecto** | Igual al sistema anterior: fondo del negocio difuminado, encabezado blanco con logo, menú con colores por módulo, Panel de Control con tarjetas y las mismas pantallas de Ventas e Ingresos. El fondo, el logo, el color y el eslogan de cada negocio los cambia el superadmin. |
| **FEL** | Campos reservados (`fel_habilitado`, `fel_config`). Solo el superadmin los activa por negocio. Por ahora se trabaja con recibos. |
| **Corte de caja** | *Caja*: efectivo esperado (fondo + ventas y abonos en efectivo − gastos en efectivo − devoluciones) contra el contado, con contador de billetes y monedas, diferencia, retiro y comprobante. El servidor recalcula el esperado al guardar. Permiso `caja.corte`. |
| **Sin internet** | Instalable como aplicación (abre sin conexión). Las ventas **al contado** se guardan en el equipo y se envían solas al volver la red. Cada venta lleva un identificador único: aunque se reenvíe, nunca se duplica. Las que el servidor rechace (p. ej. sin stock) quedan para revisar. |
| **Sesión** | Se cierra tras un tiempo sin uso (por defecto 30 min, configurable; 0 = nunca). El superadmin puede activar verificación en dos pasos (código de una app). Al salir, cambiar la contraseña o desactivar la cuenta, la sesión deja de servir en ese momento, aunque alguien hubiera copiado su pase. Para cambiar la propia contraseña se pide la actual. La página no abre dentro de otra página. |
| **Permisos** | La base decide, no la pantalla. Quien gestiona usuarios sin ser administrador no puede volver administrador ningún rol, cambiar el suyo, repartir permisos que no tiene ni modificar a un administrador. El usuario de entrada de los demás solo lo ve quien gestiona usuarios, y los costos solo quien tiene *Ver costos y márgenes*. |
| **Respaldo** | El superadmin habilita la descarga por negocio (máx. 3 por hora). Además, GitHub hace cada noche un respaldo completo **cifrado** (ver `herramientas/RESPALDOS.md`). |
| **Tablas** | Clic en el encabezado para ordenar; botón **Excel** para descargar lo que se ve; en el celular se muestran como tarjetas. El historial de ventas carga de 100 en 100 y busca en el servidor. |
| **Atajos en Ventas** | F2 producto · F3 cliente · F4 completar · F8 vaciar carrito. |

## Archivos de GitHub (carpeta `extras/`)

Muévelos a mano, porque la carpeta `.github` no se puede escribir desde aquí:

| Archivo en `extras/` | Va en | Para qué |
|---|---|---|
| `publicar.yml` | `.github/workflows/publicar.yml` (reemplaza el actual) | Corre las pruebas de la base antes de publicar; si fallan, no publica |
| `respaldo-diario.yml` | `.github/workflows/respaldo-diario.yml` | Respaldo cifrado cada noche (necesita 2 secretos, ver `herramientas/RESPALDOS.md`) |
| `dependabot.yml` | `.github/dependabot.yml` | Avisa cuando hay actualizaciones de seguridad de las librerías |

## Pruebas

`supabase/tests/` simula Supabase en un PostgreSQL local y prueba:
- Ventas, cuotas, crédito y límite de crédito.
- Abonos, anulaciones, devoluciones y traslados.
- Cotización convertida en venta.
- Autorización de gerente.
- Aislamiento entre negocios.
- Que un vendedor no pueda escribir directo en ventas o stock.
- Stock = kardex.
- Respaldo controlado por el superadmin y verificación en dos pasos.
- Corte de caja y ventas sin conexión que no se duplican.

`supabase/tests/02_seguridad.sql` (se corre después de `01_pruebas.sql`) ataca el sistema y comprueba que resista:
- Sin sesión: no se lee ninguna tabla ni se llama ninguna función (solo el nombre y logo del negocio).
- Entre negocios: un negocio no ve, cambia, borra ni crea datos de otro, ni con identificadores ajenos en ninguna función.
- Escalada: un vendedor no puede darse permisos ni hacerse administrador; el administrador no puede alterar auditoría, ventas, stock, saldos, kardex ni folios.
- Datos manipulados: cantidades y montos negativos, en cero, "NaN", infinitos o enormes.
- Inyección SQL en las búsquedas.
- Contraseñas de encargado: bloqueo tras 5 intentos; pases de un solo uso, solo para quien los pidió y para esa acción.

GitHub corre las dos antes de cada publicación (`publicar.yml`). Para revisar tu Supabase real,
ejecuta `supabase/VERIFICAR_SEGURIDAD.sql` en el SQL Editor (solo lee, no cambia nada).

```bash
createdb pos
psql -d pos -f supabase/tests/00_simular_supabase.sql
for f in supabase/migrations/*.sql; do psql -d pos -v ON_ERROR_STOP=1 -f $f; done
psql -d pos -f supabase/tests/01_pruebas.sql
psql -d pos -f supabase/tests/02_seguridad.sql
```

## Estado

**Fase 1 (lista):**
- Crédito: Cuentas Crédito, Pagos Crédito (FIFO o específico, recibo de pago normal/térmica) y Estado de Cuenta imprimible.
- Base de datos completa con seguridad.
- Inicio de sesión por enlace del negocio.
- Ventas, cotizaciones, ingresos, inventario (kardex, ajustes, traslados) y productos (precios, cambio masivo).
- Configuración, usuarios y roles.
- Panel de plataforma.

**Siguientes fases:**
1. Pantallas de crédito y abonos, envíos (con fotos en Supabase Storage), gastos y reportes. Las tablas de crédito ya existen; las de envíos y gastos se agregan en su fase.
2. Script de migración de los datos del MySQL actual al primer negocio, conservando folios, con el kardex reconstruido desde el historial y validación de totales.
3. ~~Respaldo programado~~ (listo: respaldo diario cifrado con GitHub Actions).
4. Factura electrónica FEL (pendiente de contratar un certificador).
