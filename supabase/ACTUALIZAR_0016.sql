-- =====================================================================
--  ACTUALIZACIÓN: el navegador detecta productos/clientes borrados (0016)
--  Supabase → SQL Editor → "Run". Una sola vez.
-- =====================================================================

-- =====================================================================
-- 0016_catalogo_conteo.sql — Detectar registros borrados en el catálogo local
--
-- El navegador guarda productos y clientes y solo descarga los cambios.
-- Si se borran registros directamente en la base (por ejemplo con
-- LIMPIAR_NEGOCIO.sql), el navegador no se entera. Con este conteo el
-- navegador compara y, si no coincide, vuelve a descargar todo.
-- =====================================================================
create or replace function public.catalogo_conteo()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_neg uuid := public.mi_negocio();
begin
  if v_neg is null then raise exception 'Sesión no válida' using errcode = '42501'; end if;
  return jsonb_build_object(
    'productos', case when public.tengo_permiso('productos.ver') then (select count(*) from public.productos where negocio_id = v_neg) end,
    'clientes',  case when public.tengo_permiso('clientes.ver')  then (select count(*) from public.clientes  where negocio_id = v_neg) end);
end $$;
revoke execute on function public.catalogo_conteo() from public, anon;
grant execute on function public.catalogo_conteo() to authenticated;

notify pgrst, 'reload schema';
