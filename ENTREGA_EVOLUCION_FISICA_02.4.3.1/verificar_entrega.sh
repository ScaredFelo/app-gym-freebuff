#!/usr/bin/env bash
# Verificación reproducible de la entrega EVOLUCION_FISICA 02.4.3.1
# Uso: bash verificar_entrega.sh
# No modifica el repositorio: solo lectura y comprobaciones.

set -uo pipefail

cd "$(dirname "$0")" || exit 1
ENTREGA_DIR="$(pwd)"
REPO_ROOT="$(cd .. && pwd)"
ZIP_NAME="EVOLUCION_FISICA_02.4.3.1.zip"
BASE_COMMIT="a964a60"
FAILURES=0

ok()   { printf '  OK  %s\n' "$1"; }
fail() { printf 'FALLO %s\n' "$1"; FAILURES=$((FAILURES + 1)); }
info() { printf '\n== %s ==\n' "$1"; }

info "1. Archivos de la entrega"
for f in INFORME.md FULL_DIFF.patch GIT_STATUS.txt DIFF_CHECK.txt verificar_entrega.sh SHA256SUMS.txt "$ZIP_NAME"; do
    if [ -s "$f" ]; then ok "$f presente"; else fail "$f ausente o vacío"; fi
done

info "2. Hashes SHA-256"
if command -v sha256sum >/dev/null 2>&1; then
    if sha256sum -c SHA256SUMS.txt >/dev/null 2>&1; then ok "sha256sum -c SHA256SUMS.txt"; else fail "algún hash no coincide"; sha256sum -c SHA256SUMS.txt; fi
elif command -v shasum >/dev/null 2>&1; then
    if shasum -a 256 -c SHA256SUMS.txt >/dev/null 2>&1; then ok "shasum -a 256 -c SHA256SUMS.txt"; else fail "algún hash no coincide"; fi
else
    fail "no hay sha256sum ni shasum disponibles"
fi

info "3. Integridad del ZIP (CRC)"
if command -v unzip >/dev/null 2>&1; then
    if unzip -t "$ZIP_NAME" >/dev/null 2>&1; then ok "unzip -t $ZIP_NAME"; else fail "CRC del ZIP"; fi
elif command -v powershell.exe >/dev/null 2>&1; then
    TMP_DIR="$(mktemp -d)"
    if powershell.exe -NoProfile -Command "Expand-Archive -LiteralPath '$(cygpath -w "$ENTREGA_DIR/$ZIP_NAME" 2>/dev/null || echo "$ENTREGA_DIR/$ZIP_NAME")' -DestinationPath '$(cygpath -w "$TMP_DIR" 2>/dev/null || echo "$TMP_DIR")' -Force" >/dev/null 2>&1; then
        ok "Expand-Archive (CRC correcto)"
        for f in INFORME.md FULL_DIFF.patch GIT_STATUS.txt DIFF_CHECK.txt verificar_entrega.sh; do
            if cmp -s "$f" "$TMP_DIR/$f"; then ok "ZIP contiene $f idéntico"; else fail "ZIP: $f distinto o ausente"; fi
        done
    else
        fail "no se pudo expandir el ZIP"
    fi
    rm -rf "$TMP_DIR"
else
    fail "no hay unzip ni powershell.exe para comprobar el ZIP"
fi

info "4. Ámbito de referenceCount en Services/BackupManager.swift"
BACKUP="$REPO_ROOT/Services/BackupManager.swift"
if [ -f "$BACKUP" ]; then
    TOTAL=$(grep -c 'referenceCount' "$BACKUP")
    DECLS=$(grep -c '^        let referenceCount: Int = snapshot\.reduce' "$BACKUP")
    GUARDS=$(grep -c 'guard referenceCount <= 50_000 else' "$BACKUP")
    USES=$(grep -c 'if referenceCount > 0' "$BACKUP")
    NESTED=$(grep -c '^            let referenceCount' "$BACKUP" || true)
    [ "$TOTAL" = "6" ] && ok "6 apariciones (2 declaraciones + 4 usos)" || fail "apariciones inesperadas: $TOTAL"
    [ "$DECLS" = "2" ] && ok "2 declaraciones en el ámbito de función (8 espacios)" || fail "declaraciones en ámbito de función: $DECLS"
    [ "$NESTED" = "0" ] && ok "ninguna declaración anidada en un bloque if" || fail "declaración anidada detectada: $NESTED"
    [ "$GUARDS" = "2" ] && ok "2 validaciones del límite de 50.000" || fail "validaciones del límite: $GUARDS"
    [ "$USES" = "2" ] && ok "2 usos posteriores de referenceCount" || fail "usos posteriores: $USES"
else
    fail "no se encuentra Services/BackupManager.swift en $REPO_ROOT"
fi

info "5. Git: diff limpio y parche aplicable sobre $BASE_COMMIT"
cd "$REPO_ROOT" || exit 1
git rev-parse --verify "$BASE_COMMIT" >/dev/null 2>&1 && ok "existe $BASE_COMMIT" || fail "no existe $BASE_COMMIT"
if git diff --check >/dev/null 2>&1; then ok "git diff --check sin avisos"; else fail "git diff --check con avisos"; fi
if git diff --check "$BASE_COMMIT" >/dev/null 2>&1; then ok "git diff --check $BASE_COMMIT sin avisos"; else fail "git diff --check $BASE_COMMIT con avisos"; fi
if git apply --check --reverse "$ENTREGA_DIR/FULL_DIFF.patch" >/dev/null 2>&1; then
    ok "FULL_DIFF.patch corresponde al árbol actual (aplicable en directo sobre $BASE_COMMIT)"
else
    fail "FULL_DIFF.patch no aplica en reversa sobre el árbol actual"
fi

info "6. Gate de CI intacto"
WORKFLOW="$REPO_ROOT/.github/workflows/build.yml"
if [ -f "$WORKFLOW" ] && grep -q 'EXPECTED_TESTS: "834"\|EXPECTED_TESTS: 834\|EXPECTED_TESTS = 834\|EXPECTED_TESTS=834' "$WORKFLOW"; then
    ok "EXPECTED_TESTS=834 sin cambios"
else
    fail "no se confirma EXPECTED_TESTS=834 en el workflow"
fi
if git diff "$BASE_COMMIT" -- .github | grep -q .; then fail "hay cambios en .github desde $BASE_COMMIT"; else ok ".github sin cambios desde $BASE_COMMIT"; fi

printf '\n== Resultado ==\n'
if [ "$FAILURES" -eq 0 ]; then
    echo "Entrega verificada: todas las comprobaciones han pasado."
    echo "Nota: esto no constituye una compilación ni una ejecución de XCTest."
    exit 0
else
    echo "Entrega con $FAILURES comprobación(es) fallida(s)."
    exit 1
fi
