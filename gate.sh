#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# gate.sh: Fail-closed verification gate for omega-amd (CDNA3 gfx942 + RDNA2/3/4).
# Auto-detects x86_64 vs aarch64 host. Opens no GPU or KFD device (hardware=NOT_RUN).
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
cd "$ROOT"

fail() {
    printf 'OMEGA-AMD GATE FAIL: %s\n' "$1" >&2
    exit 1
}

# 1. Host architecture detection
ARCH=$(uname -m)
RUN_A64=""
RUN_X86=""
NATIVE_TARGET=""

case "$ARCH" in
    x86_64|amd64)
        NATIVE_TARGET="x86"
        if command -v qemu-aarch64-static >/dev/null 2>&1; then
            RUN_A64="qemu-aarch64-static"
        elif command -v qemu-aarch64 >/dev/null 2>&1; then
            RUN_A64="qemu-aarch64"
        else
            fail "x86_64 host requires qemu-aarch64-static or qemu-aarch64 to execute AArch64 omc"
        fi
        ;;
    aarch64|arm64)
        NATIVE_TARGET="a64"
        RUN_A64=""
        if command -v qemu-x86_64-static >/dev/null 2>&1; then
            RUN_X86="qemu-x86_64-static"
        elif command -v qemu-x86_64 >/dev/null 2>&1; then
            RUN_X86="qemu-x86_64"
        fi
        ;;
    *)
        fail "unsupported host architecture: $ARCH"
        ;;
esac

# 2. Locate omc and verify SHA-256 against OMEGA_CORE.lock (fail-closed, exit 69 on mismatch)
[ -f "$ROOT/OMEGA_CORE.lock" ] || fail "missing OMEGA_CORE.lock"
LOCK_SHA=$(awk -F= '/^omc_sha256=/{print $2; exit}' "$ROOT/OMEGA_CORE.lock")
[ "${#LOCK_SHA}" -eq 64 ] || fail "OMEGA_CORE.lock does not contain a 64-hex omc_sha256"

if [ -z "${OMC:-}" ]; then
    if [ -x "$ROOT/../omega-mv/seed/out/omc" ]; then
        OMC="$ROOT/../omega-mv/seed/out/omc"
    elif [ -x "/home/antigravity/drakestapleton/omega-mv/seed/out/omc" ]; then
        OMC="/home/antigravity/drakestapleton/omega-mv/seed/out/omc"
    else
        fail "cannot locate seeded omc (set OMC=/path/to/seed/out/omc)"
    fi
fi
[ -x "$OMC" ] || fail "omc is not executable: $OMC"

GOT_OMC_SHA=$(sha256sum "$OMC" | awk '{print $1}')
if [ "$GOT_OMC_SHA" != "$LOCK_SHA" ]; then
    printf 'OMEGA-AMD REFUSED: omc sha256=%s != OMEGA_CORE.lock (%s)\n' "$GOT_OMC_SHA" "$LOCK_SHA" >&2
    exit 69
fi
printf 'ok lock omc sha256=%s host=%s\n' "$GOT_OMC_SHA" "$ARCH"

SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/omega-amd-gate.XXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT INT TERM

run_omc() {
    if [ -n "$RUN_A64" ]; then
        "$RUN_A64" "$OMC"
    else
        "$OMC"
    fi
}

run_a64_bin() {
    bin="$1"
    shift
    if [ -n "$RUN_A64" ]; then
        "$RUN_A64" "$bin" "$@"
    else
        "$bin" "$@"
    fi
}

run_native_bin() {
    a64_bin="$1"
    x86_bin="$2"
    shift 2
    if [ "$NATIVE_TARGET" = "x86" ]; then
        "$x86_bin" "$@"
    else
        "$a64_bin" "$@"
    fi
}

# Compile a source file twice deterministically: exit 0, empty stderr, cmp bit-identical
build_2x() {
    name="$1"
    src="$2"
    out="$SCRATCH/$name"
    b1="$SCRATCH/${name}.1"
    b2="$SCRATCH/${name}.2"
    e1="$SCRATCH/${name}.1.err"
    e2="$SCRATCH/${name}.2.err"

    run_omc < "$src" > "$b1" 2> "$e1" || fail "compile1 failed for $name: $(cat "$e1")"
    [ ! -s "$e1" ] || fail "compile1 stderr non-empty for $name: $(cat "$e1")"

    run_omc < "$src" > "$b2" 2> "$e2" || fail "compile2 failed for $name: $(cat "$e2")"
    [ ! -s "$e2" ] || fail "compile2 stderr non-empty for $name: $(cat "$e2")"

    cmp -s "$b1" "$b2" || fail "non-deterministic build for $name (build1 != build2)"
    mv "$b1" "$out"
    chmod 0755 "$out"
    rm -f "$b2" "$e1" "$e2"

    h=$(sha256sum "$out" | awk '{print $1}')
    sz=$(wc -c < "$out" | tr -d ' ')
    printf 'ok build2x %s bytes=%s sha256=%s\n' "$name" "$sz" "$h"
}

# 3. Compose sources and build BOTH AArch64 and x86-64 Linux units 2x deterministically
cp om/amd/gfx942/hsaco.om "$SCRATCH/hsaco-a64.om"
{ printf 'target x86linux\n'; cat om/amd/gfx942/hsaco.om; } > "$SCRATCH/hsaco-x86.om"

cp om/amd/targets.om "$SCRATCH/targets-a64.om"
{ printf 'target x86linux\n'; cat om/amd/targets.om; } > "$SCRATCH/targets-x86.om"

{
    printf 'om2\n'
    cat om/amd/kfd/launch/common.om \
        om/amd/kfd/launch/elf.om \
        om/amd/kfd/launch/device.om \
        om/amd/kfd/launch/dispatch.om \
        om/amd/kfd/launch/plan.om \
        om/amd/kfd/launch/main.om \
        om/amd/kfd/cli.om
} > "$SCRATCH/launch-a64.om"
{ printf 'target x86linux\n'; cat "$SCRATCH/launch-a64.om"; } > "$SCRATCH/launch-x86.om"

cp om/rdna_profiles.om "$SCRATCH/rdna-profiles-a64.om"
{ printf 'target x86linux\n'; cat om/rdna_profiles.om; } > "$SCRATCH/rdna-profiles-x86.om"

build_2x hsaco-a64 "$SCRATCH/hsaco-a64.om"
build_2x hsaco-x86 "$SCRATCH/hsaco-x86.om"
build_2x targets-a64 "$SCRATCH/targets-a64.om"
build_2x targets-x86 "$SCRATCH/targets-x86.om"
build_2x launch-a64 "$SCRATCH/launch-a64.om"
build_2x launch-x86 "$SCRATCH/launch-x86.om"
build_2x rdna-profiles-a64 "$SCRATCH/rdna-profiles-a64.om"
build_2x rdna-profiles-x86 "$SCRATCH/rdna-profiles-x86.om"

# Verify launch-a64 matches the host reference digest recorded in om/amd/card.tsv
WANT_LA64=$(awk '$1=="host" && $2=="launch-a64"{print $3}' om/amd/card.tsv)
GOT_LA64=$(sha256sum "$SCRATCH/launch-a64" | awk '{print $1}')
[ -n "$WANT_LA64" ] || fail "missing host launch-a64 row in om/amd/card.tsv"
[ "$GOT_LA64" = "$WANT_LA64" ] || fail "launch-a64 sha256=$GOT_LA64 != card.tsv ($WANT_LA64)"
printf 'ok card-ref launch-a64 sha256=%s\n' "$GOT_LA64"

# 4. Build all 19 card.tsv gfx942 HSACO objects (including vadd.hsaco), match MI300X receipt SHA-256,
#    and validate each through targets load AMDGPU_HSACO FILE gfx942
OBJ_COUNT=0
while read -r kind name want; do
    case "$kind" in
        ""|\#*) continue ;;
        obj)
            isa="om/amd/gfx942/${name}.isa"
            [ -f "$isa" ] || fail "missing ISA table: $isa"
            hs="$SCRATCH/${name}.hsaco"
            run_native_bin "$SCRATCH/hsaco-a64" "$SCRATCH/hsaco-x86" "$isa" > "$hs" \
                || fail "hsaco failed on $isa"
            got=$(sha256sum "$hs" | awk '{print $1}')
            [ "$got" = "$want" ] || fail "HSACO digest mismatch for $name: got=$got want=$want"
            ld_out=$(run_native_bin "$SCRATCH/targets-a64" "$SCRATCH/targets-x86" load AMDGPU_HSACO "$hs" gfx942) \
                || fail "targets load refused $name.hsaco"
            case "$ld_out" in
                "LOAD ACCEPT AMDGPU_HSACO "*) ;;
                *) fail "unexpected targets output for $name.hsaco: $ld_out" ;;
            esac
            OBJ_COUNT=$((OBJ_COUNT + 1))
            ;;
    esac
done < om/amd/card.tsv
[ "$OBJ_COUNT" -eq 19 ] || fail "expected 19 card.tsv HSACO objects, verified $OBJ_COUNT"
printf 'ok card-objects count=%d all_sha256_matched=1 all_targets_accepted=1\n' "$OBJ_COUNT"

# Cross-arch parity check on vadd.hsaco (AArch64 hsaco vs x86-64 hsaco)
if [ "$NATIVE_TARGET" = "x86" ]; then
    run_a64_bin "$SCRATCH/hsaco-a64" om/amd/gfx942/vadd.isa > "$SCRATCH/vadd-a64.hsaco"
    cmp -s "$SCRATCH/vadd.hsaco" "$SCRATCH/vadd-a64.hsaco" \
        || fail "vadd.hsaco differs between x86-64 and AArch64 hsaco binaries"
    printf 'ok parity vadd.hsaco x86_vs_a64=bit_identical\n'
fi

# Verify direct-KFD launcher parses vadd.hsaco cleanly (no KFD device opened in inspect mode)
INSP_OUT=$(run_native_bin "$SCRATCH/launch-a64" "$SCRATCH/launch-x86" inspect "$SCRATCH/vadd.hsaco" vadd) \
    || fail "kfd launcher inspect failed on vadd.hsaco"
case "$INSP_OUT" in
    "OMEGA elf=accepted "*) ;;
    *) fail "unexpected kfd launcher inspect output: $INSP_OUT" ;;
esac
printf 'ok kfd-inspect %s\n' "$INSP_OUT"

# 5. Negative control: corrupt 1 byte of vadd.hsaco (ELF e_flags mach byte at offset 48: 0x4c -> 0x4d)
#    and verify targets load AMDGPU_HSACO refuses it fail-closed!
CORRUPT="$SCRATCH/vadd-corrupt1b.hsaco"
{
    dd if="$SCRATCH/vadd.hsaco" bs=1 count=48 2>/dev/null
    printf '\115'
    dd if="$SCRATCH/vadd.hsaco" bs=1 skip=49 2>/dev/null
} > "$CORRUPT"
[ "$(wc -c < "$CORRUPT")" -eq "$(wc -c < "$SCRATCH/vadd.hsaco")" ] || fail "corrupted fixture size mismatch"
if cmp -s "$SCRATCH/vadd.hsaco" "$CORRUPT"; then
    fail "negative control fixture failed to flip 1 byte"
fi

set +e
NEG_OUT=$(run_native_bin "$SCRATCH/targets-a64" "$SCRATCH/targets-x86" load AMDGPU_HSACO "$CORRUPT" gfx942 2>&1)
NEG_RC=$?
set -e
[ "$NEG_RC" -ne 0 ] || fail "negative control ESCAPED: 1-byte corrupted vadd.hsaco was accepted!"
case "$NEG_OUT" in
    "LOAD REFUSE AMDGPU_HSACO "*) ;;
    *) fail "unexpected negative control output: $NEG_OUT" ;;
esac
printf 'ok control-neg hsaco-1byte-corrupt refused exit=%d\n' "$NEG_RC"

# Negative control: valid gfx942 HSACO loaded as wrong target (gfx1100) must be refused
set +e
WRONG_TGT_OUT=$(run_native_bin "$SCRATCH/targets-a64" "$SCRATCH/targets-x86" load AMDGPU_HSACO "$SCRATCH/vadd.hsaco" gfx1100 2>&1)
WRONG_TGT_RC=$?
set -e
[ "$WRONG_TGT_RC" -ne 0 ] || fail "negative control ESCAPED: gfx942 HSACO accepted as gfx1100!"
printf 'ok control-neg hsaco-wrong-target refused exit=%d\n' "$WRONG_TGT_RC"

# 6. Run rdna_profiles natively (positive + negative contract refusal controls)
run_native_bin "$SCRATCH/rdna-profiles-a64" "$SCRATCH/rdna-profiles-x86" list > "$SCRATCH/rdna-list.out" \
    || fail "rdna_profiles list failed"
cat "$SCRATCH/rdna-list.out"

run_native_bin "$SCRATCH/rdna-profiles-a64" "$SCRATCH/rdna-profiles-x86" selftest > "$SCRATCH/rdna-self-native.out" \
    || fail "rdna_profiles selftest failed"
cat "$SCRATCH/rdna-self-native.out"

if [ "$NATIVE_TARGET" = "x86" ]; then
    run_a64_bin "$SCRATCH/rdna-profiles-a64" selftest > "$SCRATCH/rdna-self-a64.out" \
        || fail "rdna_profiles a64 selftest failed"
    cmp -s "$SCRATCH/rdna-self-native.out" "$SCRATCH/rdna-self-a64.out" \
        || fail "rdna_profiles selftest stdout differs between native x86-64 and AArch64"
    printf 'ok parity rdna_profiles x86_vs_a64=bit_identical\n'
fi

# Direct CLI positive control: Steam Deck RDNA2 gfx1033 within 15 W / 64 KiB LDS / 256 VGPR
POS_OUT=$(run_native_bin "$SCRATCH/rdna-profiles-a64" "$SCRATCH/rdna-profiles-x86" check gfx1033 32 64 16384 128 15000) \
    || fail "rdna_profiles CLI positive check failed"
case "$POS_OUT" in
    "CONTRACT ACCEPT profile=gfx1033 "*) ;;
    *) fail "unexpected rdna_profiles positive output: $POS_OUT" ;;
esac
printf 'ok rdna-cli-pos %s\n' "$POS_OUT"

# Direct CLI negative contract refusal controls (must all refuse fail-closed with exact code)
check_rdna_refuse() {
    label="$1"
    want_rc="$2"
    shift 2
    set +e
    out=$(run_native_bin "$SCRATCH/rdna-profiles-a64" "$SCRATCH/rdna-profiles-x86" check "$@" 2>&1)
    rc=$?
    set -e
    [ "$rc" -eq "$want_rc" ] || fail "rdna negative control $label expected exit $want_rc, got $rc ($out)"
    case "$out" in
        "CONTRACT REFUSE "*) ;;
        *) fail "rdna negative control $label missing CONTRACT REFUSE: $out" ;;
    esac
    printf 'ok rdna-cli-neg %s exit=%d\n' "$label" "$rc"
}

check_rdna_refuse "lds-over-65536" 12 gfx1033 32 64 65537 128 15000
check_rdna_refuse "vgpr-over-256" 13 gfx1100 32 257 16384 256 355000
check_rdna_refuse "steamdeck-over-15w" 15 gfx1033 32 64 16384 128 15001
check_rdna_refuse "ally-over-28w" 15 gfx1103 32 64 16384 128 28001
check_rdna_refuse "cdna3-wave32" 11 gfx942 32 64 16384 128 750000

printf 'OMEGA-AMD GATE PASS units=8 card_objects=%d controls=7 host=%s hardware=NOT_RUN\n' "$OBJ_COUNT" "$ARCH"
