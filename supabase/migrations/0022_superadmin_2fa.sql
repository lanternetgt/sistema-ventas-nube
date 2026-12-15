-- =====================================================================
--  0022 · Verificación en dos pasos para el superadmin
--  Si el superadmin activó la verificación en dos pasos (factor TOTP
--  verificado), la base de datos solo lo reconoce como superadmin cuando su
--  sesión está verificada con el código (nivel aal2). Así, aunque alguien
--  obtenga su contraseña, sin el teléfono no puede administrar la plataforma.
--  Si no tiene factor activado, funciona igual que antes.
--
--  Si pierdes el teléfono: en Supabase → SQL Editor ejecuta
--    delete from auth.mfa_factors
--     where user_id = (select user_id from public.superadmins limit 1);
--  y vuelve a activarla desde el panel de Plataforma.
-- =====================================================================
create or replace function public.es_superadmin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.superadmins where user_id = auth.uid())
     and (coalesce(auth.jwt() ->> 'aal', 'aal1') = 'aal2'
          or not exists (select 1 from auth.mfa_factors f
                          where f.user_id = auth.uid() and f.status = 'verified'))
$$;

notify pgrst, 'reload schema';
