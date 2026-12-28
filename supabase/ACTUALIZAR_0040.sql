-- =====================================================================
--  ACTUALIZACIÓN 0040 — Imágenes de marca seguras
--  Requiere haber ejecutado antes ACTUALIZAR_0039.sql.
--  Supabase → SQL Editor → pega todo → "Run". Se puede ejecutar más de una vez.
--   0040 · El depósito de logos y fondos deja de aceptar SVG (podría llevar
--          código); logo y fondo solo con direcciones https. Avisa si algún
--          negocio tiene todavía un logo en SVG para que lo vuelvas a subir.
-- =====================================================================

-- >>>>>>>>>>>>>>>>>>>> 0040_imagenes_seguras.sql
-- =====================================================================
-- 0040 · Imágenes de marca seguras
--  · El depósito público "marcas" (logos y fondos) ya no acepta SVG:
--    un SVG es texto y puede llevar código. La pantalla ahora convierte
--    todo logo a PNG antes de subirlo; esto lo hace cumplir el servidor.
--  · logo_url y fondo_url solo pueden ser direcciones https (nada de
--    javascript:, data: u otros esquemas).
--  · Aviso si algún negocio todavía tiene un logo o fondo en SVG.
-- =====================================================================

do $$
begin
  if exists (select 1 from information_schema.schemata where schema_name = 'storage') then
    update storage.buckets
       set allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp'],
           file_size_limit = 2097152
     where id = 'marcas';
  end if;
end $$;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'negocios_imagenes_https') then
    alter table public.negocios add constraint negocios_imagenes_https
      check ((logo_url is null or logo_url ~* '^https://[^\s"''<>]+$')
         and (fondo_url is null or fondo_url ~* '^https://[^\s"''<>]+$')) not valid;
  end if;
  begin
    alter table public.negocios validate constraint negocios_imagenes_https;
  exception when check_violation then
    raise notice 'Hay negocios con una dirección de logo o fondo que no es https: corrígela desde la plataforma (Marca).';
  end;
end $$;

do $$
declare r record;
begin
  for r in select codigo from public.negocios
           where logo_url ~* '\.svg(\?|$)' or fondo_url ~* '\.svg(\?|$)'
  loop
    raise notice 'El negocio "%" tiene un logo o fondo en SVG: vuelve a subirlo desde la plataforma (Marca) y se convertirá a PNG.', r.codigo;
  end loop;
end $$;

notify pgrst, 'reload schema';
