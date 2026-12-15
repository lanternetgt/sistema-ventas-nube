# Migración de los datos del sistema anterior

Ejecuta en **Supabase → SQL Editor**, uno por uno y **en orden**:

| Paso | Archivo | Qué hace |
|---|---|---|
| 0 | `../ACTUALIZAR_0015.sql` y `../ACTUALIZAR_0016.sql` | Actualizaciones necesarias (una sola vez) |
| 1 | `LIMPIAR_NEGOCIO.sql` | Borra los datos de prueba (conserva usuarios y configuración) |
| 2 | `MIGRAR_DATOS_1.sql` | Proveedores, clientes, productos, ingresos, cuentas de crédito |
| 3 | `MIGRAR_DATOS_2.sql` … `MIGRAR_DATOS_6.sql` | Ventas, detalle de ventas, pagos, gastos |
| 4 | `MIGRAR_DATOS_7.sql` | Inventario (kardex y stock), folios y resumen final |

- Cada parte termina diciendo cuál sigue ("Parte 2 de 7 lista…").
- Si una parte falla o la ejecutas dos veces, no duplica nada: vuelve a ejecutarla.
- La parte 7 revisa que todo esté completo; si falta algo, dice qué parte repetir.
- Si tienes varios negocios, cambia `AUTO` por el código del negocio en cada archivo.

⚠ Estos archivos tienen datos reales de tus clientes. No los subas a GitHub
(ya están en `.gitignore`) y bórralos cuando termines.
