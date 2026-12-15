#!/usr/bin/env bash
# Respaldo completo y cifrado de la base de datos de Supabase.
# Lo usa la tarea programada .github/workflows/respaldo-diario.yml, pero también sirve a mano:
#   SUPABASE_DB_URL='postgresql://...' RESPALDO_CLAVE='...' ./herramientas/respaldo.sh
# Genera: respaldo-AAAA-MM-DD_HHMM.tar.gpg  (cifrado AES-256 con RESPALDO_CLAVE)
set -euo pipefail
: "${SUPABASE_DB_URL:?Falta SUPABASE_DB_URL}"
: "${RESPALDO_CLAVE:?Falta RESPALDO_CLAVE}"

marca=$(TZ=America/Guatemala date '+%Y-%m-%d_%H%M')
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# 1) Todo el sistema: estructura y datos de todos los negocios (esquema public)
pg_dump "$SUPABASE_DB_URL" --schema=public --no-owner --no-privileges --format=custom --file="$tmp/sistema.dump"

# 2) Cuentas de usuario (correo interno y contraseña cifrada) para poder volver a entrar tras una restauración
pg_dump "$SUPABASE_DB_URL" --data-only --no-owner --no-privileges --format=custom \
  --table=auth.users --table=auth.identities --file="$tmp/usuarios.dump"

# 3) Resumen legible para revisar que el respaldo tiene datos
psql "$SUPABASE_DB_URL" -X -A -t -c "
  select 'generado: ' || now();
  select n.codigo || ': ' ||
         (select count(*) from public.ventas v where v.negocio_id = n.id) || ' ventas, ' ||
         (select count(*) from public.productos p where p.negocio_id = n.id) || ' productos, ' ||
         (select count(*) from public.clientes c where c.negocio_id = n.id) || ' clientes'
    from public.negocios n order by n.codigo;" > "$tmp/LEEME.txt"

tar -C "$tmp" -cf "$tmp/respaldo.tar" sistema.dump usuarios.dump LEEME.txt
gpg --batch --yes --quiet --pinentry-mode loopback --passphrase "$RESPALDO_CLAVE" \
    --symmetric --cipher-algo AES256 --output "respaldo-$marca.tar.gpg" "$tmp/respaldo.tar"

echo "Respaldo listo: respaldo-$marca.tar.gpg ($(du -h "respaldo-$marca.tar.gpg" | cut -f1))"
cat "$tmp/LEEME.txt"
