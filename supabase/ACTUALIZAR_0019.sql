-- =====================================================================
--  ACTUALIZACIÓN: arregla "Descargar respaldo" (0019)
--  Supabase → SQL Editor → "Run". Una sola vez.
-- =====================================================================

-- =====================================================================
--  0019 · "Descargar respaldo" fallaba con
--  "cannot execute INSERT in a read-only transaction".
--  exportar_negocio() estaba marcada como STABLE y Supabase ejecuta esas
--  funciones en solo lectura, pero registra la descarga en la auditoría.
-- =====================================================================
alter function public.exportar_negocio() volatile;

notify pgrst, 'reload schema';
