#!/usr/bin/env bash
# CenterLift's REFRESH ratio stage (docs/fhe/22): snapshot words against an
# exact Python model, LIFT/LIFTZ cycle for cycle against the frozen module.
#   ./run_center_lift.sh [LOGN]     # default LOGN=8 (N=256)
# REF=<commit> picks the frozen CenterLift (default c639d045, the 2026-11-28
# freeze, before the ratio stage). Expect: "tb_center_lift: PASS".
set -euo pipefail
LOGN="${1:-8}"
REF="${REF:-c639d045}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FHE="$(dirname "$HERE")"
WORK="$FHE/build/center_lift_N$((1 << LOGN))"
mkdir -p "$WORK"
git -C "$FHE" show "$REF:./aloha/rtl/CenterLift.sv" \
  | sed 's/^module CenterLift /module CenterLiftRef /' > "$WORK/CenterLiftRef.sv"
NCASE=$(python3 "$HERE/center_lift_vectors.py" "$WORK" "$LOGN")
verilator --binary --timing --assert -j "${JOBS:-4}" -Wno-fatal \
  --top-module tb_center_lift --Mdir "$WORK/obj" \
  +define+CL_LOGN="$LOGN" +define+CL_NCASE="$NCASE" +define+CL_VEC_DIR="\"$WORK\"" \
  "$FHE/aloha/rtl/CenterLift.sv" "$WORK/CenterLiftRef.sv" "$HERE/tb_center_lift.sv" \
  > "$WORK/build.log" 2>&1 || { tail -40 "$WORK/build.log"; exit 1; }
"$WORK/obj/Vtb_center_lift"
