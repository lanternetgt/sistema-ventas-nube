-- =====================================================================
--  ACTUALIZACIÓN 0037 — Límite de sucursales por plan
--  Requiere haber ejecutado antes ACTUALIZAR_0036.sql.
--  Supabase → SQL Editor → pega todo → "Run". Se puede ejecutar más de una vez.
--   0037 · Cada plan puede limitar también las sucursales activas
--          (vacío = sin límite de sucursales).
-- =====================================================================

-- >>>>>>>>>>>>>>>>>>>> 0037_planes_sucursales.sql
-- =====================================================================
-- 0037 · Límite de sucursales activas por plan
--  · planes.max_sucursales (vacío = sin límite de sucursales).
--  · Se revisa en la base al crear o reactivar una sucursal.
--  · Desactivar una sucursal libera su lugar; nada se desactiva solo si
--    se baja el límite.
--  · mi_plan() y sa_conteo_usuarios() incluyen las sucursales.
-- =====================================================================

alter table public.planes add column if not exists max_sucursales int;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'planes_max_sucursales_rango') then
    alter table public.planes add constraint planes_max_sucursales_rango
      check (max_sucursales is null or max_sucursales between 1 and 1000);
  end if;
end $$;

create or replace function public.tg_sucursales_limite()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_max int; v_plan text; v_activas int;
begin
  if new.activo and (tg_op = 'INSERT' or not old.activo) then
    select p.max_sucursales, p.nombre into v_max, v_plan
    from public.negocios n join public.planes p on p.id = n.plan_id
    where n.id = new.negocio_id
    for update of n;                       -- evita que dos altas simultáneas pasen el límite
    if v_max is not null then
      select count(*) into v_activas from public.sucursales
      where negocio_id = new.negocio_id and activo and id <> new.id;
      if v_activas >= v_max then
        raise exception 'El plan % permite % sucursales activas y ya hay %. Desactiva una o pide un plan mayor.', v_plan, v_max, v_activas
          using errcode = 'P0001';
      end if;
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.tg_sucursales_limite() from public, anon, authenticated;
drop trigger if exists sucursales_limite on public.sucursales;
create trigger sucursales_limite before insert or update of activo on public.sucursales
  for each row execute function public.tg_sucursales_limite();

create or replace function public.mi_plan()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'plan', p.nombre,
    'max_usuarios', p.max_usuarios,
    'activos', (select count(*) from public.usuarios u where u.negocio_id = n.id and u.activo),
    'max_sucursales', p.max_sucursales,
    'sucursales_activas', (select count(*) from public.sucursales x where x.negocio_id = n.id and x.activo))
  from public.negocios n left join public.planes p on p.id = n.plan_id
  where n.id = public.mi_negocio()
$$;
revoke execute on function public.mi_plan() from public, anon;
grant execute on function public.mi_plan() to authenticated;

drop function if exists public.sa_conteo_usuarios();
create function public.sa_conteo_usuarios()
returns table (negocio_id uuid, activos bigint, total bigint, sucursales_activas bigint)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.es_superadmin() then
    raise exception 'Solo el superadministrador' using errcode = '42501';
  end if;
  return query
  select n.id,
         (select count(*) from public.usuarios u where u.negocio_id = n.id and u.activo),
         (select count(*) from public.usuarios u where u.negocio_id = n.id),
         (select count(*) from public.sucursales x where x.negocio_id = n.id and x.activo)
  from public.negocios n;
end $$;
revoke execute on function public.sa_conteo_usuarios() from public, anon;
grant execute on function public.sa_conteo_usuarios() to authenticated;

notify pgrst, 'reload schema';
