-- =====================================================================
--  0021 · Cierre de sesión por inactividad
--  Minutos sin uso antes de cerrar la sesión (0 = nunca). Lo configura el
--  administrador del negocio en Configuración. Por defecto 30 minutos.
-- =====================================================================
alter table public.negocios
  add column if not exists inactividad_min integer not null default 30;

do $$ begin
  alter table public.negocios add constraint negocios_inactividad_rango check (inactividad_min between 0 and 480);
exception when duplicate_object then null;
end $$;

notify pgrst, 'reload schema';
