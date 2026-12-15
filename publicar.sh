#!/usr/bin/env bash
# Publica los cambios en GitHub (y GitHub Pages se actualiza solo).
# Uso, desde la carpeta del proyecto:
#   ./publicar.sh "Descripción del cambio"
set -e
cd "$(dirname "$0")"

mensaje="${1:-Actualización $(date '+%d/%m/%Y %H:%M')}"

git add .
if git diff --cached --quiet; then
  echo "No hay cambios nuevos para guardar."
else
  git commit -m "$mensaje"
fi

# Trae lo que haya en GitHub (por si se editó algo allá) y sube lo tuyo encima
git pull --rebase origin main
git push

echo
echo "Listo. En 1 o 2 minutos se actualiza https://lanternetgt.github.io/sistema-ventas-nube/"
