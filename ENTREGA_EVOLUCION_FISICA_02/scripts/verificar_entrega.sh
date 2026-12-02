#!/usr/bin/env bash
# Verificación local de la entrega. No compila ni ejecuta XCTest.
set -euo pipefail

cd "$(dirname "$0")/.."
zipfile="EVOLUCION_FISICA_02.zip"

test -f "$zipfile"
test -f "FULL_DIFF.patch"
test -f "GIT_STATUS"
test -f "diff_check"
test -f "INFORME.md"

echo "== Comprobando CRC e integridad del ZIP =="
unzip -t "$zipfile"

echo "== Comprobando rutas clave dentro del ZIP =="
list="$(unzip -Z1 "$zipfile")"
for expected in \
  "App.swift" \
  "Info.plist" \
  "project.yml" \
  "Views/AnalyticsView.swift" \
  "Models/PhysicalProgressEntry.swift" \
  "Models/PhysicalProgressPhoto.swift" \
  "Services/PhysicalProgressService.swift" \
  "Services/PhysicalProgressPhotoStorageService.swift" \
  "ViewModels/PhysicalProgressPresentation.swift" \
  "ViewModels/PhysicalProgressViewModel.swift" \
  "ViewModels/PhysicalProgressEntryEditorViewModel.swift" \
  "Views/Progress/PhysicalProgressView.swift" \
  "Views/Progress/PhysicalProgressCalendarView.swift" \
  "Views/Progress/PhysicalProgressGalleryView.swift" \
  "Views/Progress/PhysicalProgressPhotoComponents.swift" \
  "Views/Progress/PhysicalProgressEntrySheet.swift" \
  "Views/Progress/PhysicalProgressEntryDetailView.swift" \
  "Views/Progress/PhysicalProgressEntryEditorView.swift" \
  "AppGymTests/PhysicalProgressPersistenceTests.swift" \
  "AppGymTests/PhysicalProgressPhotoStorageTests.swift" \
  "AppGymTests/PhysicalProgressUITests.swift" \
  "INFORME.md" \
  "FULL_DIFF.patch" \
  "GIT_STATUS" \
  "diff_check"
do
  if ! printf '%s\n' "$list" | grep -Fqx "$expected"; then
    echo "Falta en el ZIP: $expected" >&2
    exit 1
  fi
done

echo "== Recuento de archivos =="
printf 'Entradas en el ZIP: '
printf '%s\n' "$list" | wc -l
printf 'Archivos de test en el ZIP: '
printf '%s\n' "$list" | grep -c '^AppGymTests/.*\.swift$' || true

echo "OK: CRC correcto y rutas clave presentes."
