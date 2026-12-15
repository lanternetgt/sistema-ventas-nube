-- =====================================================================
-- 0006_marca.sql — Imagen de cada negocio (fondo, logo, color, eslogan).
-- Solo el superadmin de la plataforma la cambia, desde su panel.
-- Las imágenes se guardan en Supabase Storage, depósito público "marcas".
-- =====================================================================

alter table public.negocios
  add column if not exists fondo_url text,
  add column if not exists eslogan   text;

-- El negocio no puede cambiar su código, estado ni su imagen; el superadmin sí.
create or replace function public.tg_negocios_proteger()
returns trigger language plpgsql as $$
begin
  if current_user in ('authenticated', 'anon') and not public.es_superadmin() then
    new.id := old.id;
    new.codigo := old.codigo;
    new.activo := old.activo;
    new.logo_url := old.logo_url;
    new.fondo_url := old.fondo_url;
    new.color_primario := old.color_primario;
    new.eslogan := old.eslogan;
  end if;
  return new;
end $$;

-- Pantalla de inicio de sesión: ahora también entrega fondo y eslogan
drop function if exists public.negocio_publico(text);
create function public.negocio_publico(p_codigo text)
returns table (codigo text, nombre text, logo_url text, color_primario text, fondo_url text, eslogan text)
language sql stable security definer set search_path = public as $$
  select n.codigo, coalesce(n.nombre_comercial, n.nombre), n.logo_url, n.color_primario, n.fondo_url, n.eslogan
  from public.negocios n
  where n.codigo = lower(trim(p_codigo)) and n.activo
$$;
revoke execute on function public.negocio_publico(text) from public;
grant execute on function public.negocio_publico(text) to anon, authenticated;

-- Depósito de imágenes (solo existe en Supabase; en pruebas locales se omite)
do $$
begin
  if exists (select 1 from information_schema.schemata where schema_name = 'storage') then
    insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    values ('marcas', 'marcas', true, 2097152, array['image/jpeg','image/png','image/webp','image/svg+xml'])
    on conflict (id) do nothing;

    drop policy if exists "marcas: superadmin sube" on storage.objects;
    drop policy if exists "marcas: superadmin cambia" on storage.objects;
    drop policy if exists "marcas: superadmin borra" on storage.objects;
    create policy "marcas: superadmin sube" on storage.objects for insert to authenticated
      with check (bucket_id = 'marcas' and public.es_superadmin());
    create policy "marcas: superadmin cambia" on storage.objects for update to authenticated
      using (bucket_id = 'marcas' and public.es_superadmin());
    create policy "marcas: superadmin borra" on storage.objects for delete to authenticated
      using (bucket_id = 'marcas' and public.es_superadmin());
  end if;
end $$;
