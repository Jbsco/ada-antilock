#!/bin/bash
# SPARK proof gate over the core, for the first board's compiler and runtime. Fails on an
# unproved check, on pragma Assume and on each part of the core that GNATprove leaves out,
# and prints its counts on a pass.
exec >&2
if ! command -v alr >/dev/null 2>&1; then
    echo "alr (Alire) not found - skipping SPARK proofs"
    [ -n "${3:-}" ] && touch "$3"
    exit 0
fi
cd core || exit 1
python3 ../tools/test-proof-scope.py || exit 1
python3 ../tools/proof-scope.py source src/*.ad[sb] || exit 1
# Regenerate crate configuration so the proof runs under the development profile,
# whatever a dependent crate's build left behind.
alr -n build --stop-after=generation >/dev/null 2>&1
echo "Running SPARK proofs..."
# PROVE_JOBS caps prover parallelism on hosts that share their memory, and its default
# uses every core. PROVE_SWITCHES adds switches after the project file's. PROVE_UNITS
# names source files to analyze, one -u each. Unset, the whole core is analyzed.
UNIT_ARGS=""
for unit in ${PROVE_UNITS:-}; do UNIT_ARGS="$UNIT_ARGS -u $unit"; done
[ -n "$UNIT_ARGS" ] && echo "Units:${PROVE_UNITS// / }" | tr ' ' '\n' | sed '1!s/^/  /'
set -o pipefail
# Crate proof/ provides GNATprove and that board's compiler, and GNATprove takes type sizes from it.
PROVE_OUT=$(cd ../proof && alr -n exec -- gnatprove -P ../core/antilock_core.gpr --target=arm-eabi --RTS=light-cortex-m4f -j"${PROVE_JOBS:-0}" ${PROVE_SWITCHES:-} $UNIT_ARGS --output=oneline 2>&1 | tee >(cat >&2); exit "${PIPESTATUS[0]}")
EXIT_CODE=$?
# A unit that fails to compile is dropped from analysis without a nonzero exit, and GNATprove
# goes on without type sizes that it could not get from its compiler. Either line fails this gate.
if [ $EXIT_CODE -eq 0 ] && printf '%s\n' "$PROVE_OUT" | grep -q -e ': error: ' -e 'partial data representation'; then
    EXIT_CODE=1
fi
if [ $EXIT_CODE -ne 0 ]; then
    echo "=========================================="
    echo "SPARK proofs: gnatprove FAILED (exit $EXIT_CODE)"
    echo "  (any summary on disk is from a previous run and is not evidence)"
    echo "=========================================="
    exit $EXIT_CODE
fi
SUMMARY=$(printf '%s\n' "$PROVE_OUT" | sed -n 's/^Summary logged in //p' | tail -1)
[ -z "$SUMMARY" ] && SUMMARY=obj/development/gnatprove/gnatprove.out
echo "=========================================="
if [ -f "$SUMMARY" ]; then
    TOTAL=$(awk '/^Total/ {print $2; exit}' "$SUMMARY")
    UNPROVED=$(awk '/^Total/ {print ($NF == "." ? 0 : $(NF - 1)); exit}' "$SUMMARY")
    if [ "$UNPROVED" != "0" ]; then
        echo "SPARK proofs: $UNPROVED of ${TOTAL:-?} checks UNPROVED"
        exit 1
    fi
    FILES=""
    for unit in ${PROVE_UNITS:-src/*.ad[sb]}; do unit=$(basename "${unit%.ad[sb]}"); FILES="$FILES $(ls src/"$unit".ad[sb])"; done
    printf '%s\n' "$PROVE_OUT" | python3 ../tools/proof-scope.py report "$SUMMARY" $FILES || exit 1
    echo "SPARK proofs: core 100% proved (${TOTAL:-?} checks)"
    ASSUMES=$(grep -h "pragma Assume" src/*.adb src/*.ads 2>/dev/null | wc -l)
    JUSTIFIED=$(grep -h "pragma Annotate (GNATprove" src/*.adb src/*.ads 2>/dev/null | wc -l)
    OFF=$(grep -l "SPARK_Mode => Off" src/*.adb 2>/dev/null | wc -l)
    echo "  ($ASSUMES pragma Assume, $JUSTIFIED justified check(s), $OFF body(ies) outside SPARK)"
else
    echo "Summary file not found: $SUMMARY"
    exit 1
fi
echo "=========================================="
[ -n "${3:-}" ] && touch "../$3"
exit 0
