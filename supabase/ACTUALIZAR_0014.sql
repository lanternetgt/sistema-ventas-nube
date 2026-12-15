-- =====================================================================
--  ACTUALIZACIÓN: Fotos de entrega (migración 0014)
--  Límite de 1 MB por foto (se comprimen antes de subirlas) y limpieza de
--  fotos huérfanas. Supabase → SQL Editor → pega todo y "Run". Una sola vez.
-- =====================================================================

-- =====================================================================
-- 0014_fotos_entrega.sql — Fotos de comprobante de entrega
--
--  * Las fotos se comprimen en el navegador antes de subirlas (≈100–250 KB),
--    así que el depósito "entregas" ahora acepta como máximo 1 MB por foto.
--  * Si la entrega no se pudo guardar, el sistema borra la foto que acababa
--    de subir (para no dejar archivos huérfanos ocupando espacio).
-- =====================================================================
do $$
begin
  if exists (select 1 from information_schema.schemata where schema_name = 'storage') then
    insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    values ('entregas', 'entregas', false, 1048576, array['image/jpeg','image/webp'])
    on conflict (id) do update set public = false, file_size_limit = 1048576,
                                   allowed_mime_types = array['image/jpeg','image/webp'];

    drop policy if exists "entregas: ver" on storage.objects;
    drop policy if exists "entregas: subir" on storage.objects;
    drop policy if exists "entregas: borrar huerfana" on storage.objects;
    create policy "entregas: ver" on storage.objects for select to authenticated
      using (bucket_id = 'entregas' and (storage.foldername(name))[1] = public.mi_negocio()::text
             and public.tengo_permiso('envios.ver'));
    create policy "entregas: subir" on storage.objects for insert to authenticated
      with check (bucket_id = 'entregas' and (storage.foldername(name))[1] = public.mi_negocio()::text
                  and public.tengo_permiso('envios.entregar'));
    -- solo puede borrar quien la subió, y solo si ningún envío la usa
    create policy "entregas: borrar huerfana" on storage.objects for delete to authenticated
      using (bucket_id = 'entregas' and (storage.foldername(name))[1] = public.mi_negocio()::text
             and owner_id = auth.uid()::text
             and not exists (select 1 from public.envios e where e.foto_path = storage.objects.name));
  end if;
end $$;

notify pgrst, 'reload schema';
