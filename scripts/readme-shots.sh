#!/bin/bash
# Retake the README screenshots from the real window (macOS 26 glass included).
#   scripts/readme-shots.sh [name ...]     # default: every shot
# Needs a real-SDK debug build (see AGENTS.md) and the screen unlocked. Output: docs/screenshots/<name>.png
set -euo pipefail
cd "$(dirname "$0")/.."
APP=.build/debug/VibeView
TD=Sources/MolChecks/TestData
OUT=docs/screenshots
WORK=$(mktemp -d /tmp/vv-shots.XXXX)
SIZE=1440x900

# shot NAME "console commands" [file] [extra env…]  → full window, saved at 1600×1000
shot() {
    local name=$1 cmd=$2 file=${3:-}; shift 3 || shift $#
    local dir="$WORK/$name"; mkdir -p "$dir"
    env VIBEVIEW_SNAPSHOT_DIR="$dir" VIBEVIEW_SNAPSHOT_SYSTEM=1 VIBEVIEW_SNAPSHOT_DELAY=${DELAY:-9} VIBEVIEW_SHOT=1 \
        VIBEVIEW_WINDOW_SIZE=$SIZE VIBEVIEW_SNAPSHOT_CMD="$cmd" VIBEVIEW_RESTORE_DIR="$WORK/restore" \
        VIBEVIEW_RESTORE_AUTO=skip VIBEVIEW_CRASH_AUTO=print VIBEVIEW_UPDATE_AUTO=print "$@" \
        "$APP" ${file:+"$file"} >/dev/null 2>&1 &
    local pid=$!
    for _ in $(seq 1 60); do ls "$dir"/system-0-*.png >/dev/null 2>&1 && break; sleep 0.5; done
    sleep 0.5; kill $pid 2>/dev/null || true; wait $pid 2>/dev/null || true
    local src; src=$(ls "$dir"/system-0-*.png | head -1)
    sips -z 1000 1600 "$src" --out "$OUT/$name.png" >/dev/null
    echo "$name"
}

want() { [ -z "$SELECTED" ] || [[ " $SELECTED " == *" $1 "* ]]; }
SELECTED="$*"
run() { local n=$1; shift; if [ -z "$SELECTED" ] || [[ " $SELECTED " == *" $n "* ]]; then shot "$n" "$@"; fi; }

H2CO=$TD/io/orca/h2co_tddft.out
HB=$TD/io/pdb_4hhb_ab.pdb
IBU="CC(C)Cc1ccc(cc1)C(C)C(=O)O"
CAF="Cn1cnc2c1c(=O)n(C)c(=O)n2C"
SOLID=VIBEVIEW_ORBITAL_LOOK=solid

# Structures, proteins, drawings
run window-protein      ""                                   "$HB"
run protein-focus       "focus 2280"                         "$HB" VIBEVIEW_KEEP_VIEW=1
DELAY=16 run window-surface "surface ses hydrophobicity"     "$HB"
run drawing-smiles      "smiles '$IBU'; draw"                ""
run drawing-tilt        "smiles '$CAF'; draw tilt"           ""
run sketch-editor       "smiles 'CC(=O)Nc1ccc(O)cc1'; draw edit" ""
run symmetry-elements   "smiles 'c1ccccc1'; symmetry show 2 9 10; turn x -55; turn y 20" ""
run layers-rmsd         "layer add $PWD/scripts/readme-shots/ibuprofen-2.xyz $PWD/scripts/readme-shots/ibuprofen-3.xyz; layer align" scripts/readme-shots/ibuprofen-1.xyz VIBEVIEW_SHOW_LAYERS=1
run window-coordinates  "smiles '$IBU'; coords"              ""
run tool-cards          "smiles 'CC(=O)Oc1ccccc1C(=O)O'"     ""  VIBEVIEW_TOOL=move VIBEVIEW_SELECT=1,2,3,4
# Results
run window-orbitals     "orbital homo"                       "$H2CO" VIBEVIEW_RESULTS_TAB=orbitals $SOLID
run window-spin-density "density spin"                       "$TD/io/wfn/w4.fchk" VIBEVIEW_RESULTS_TAB=orbitals $SOLID
run window-esp          "density esp"                        "$H2CO" VIBEVIEW_RESULTS_TAB=orbitals
run window-wavefunction "wfn"                                "$H2CO" VIBEVIEW_RESULTS_TAB=summary
run window-vibrations-ir "vibration 2"                       "$TD/io/orca/h2co_optfreq.out" VIBEVIEW_RESULTS_TAB=vibrations
run window-uvvis        ""                                   "$H2CO" VIBEVIEW_RESULTS_TAB=uvvis
run window-excited-state "excited 1 difference"              "$H2CO" VIBEVIEW_RESULTS_TAB=uvvis
run window-nmr          "nmr H labels"                       "$TD/io/orca/ethanol_nmr_sscc.out" VIBEVIEW_RESULTS_TAB=nmr
run window-irc-profile  ""                                   "$TD/io/orca/hcn_irc.out" VIBEVIEW_RESULTS_TAB=trajectory
DELAY=12 run window-localized "orbital localised on; orbital 3; turn y 90"  "$H2CO" VIBEVIEW_RESULTS_TAB=orbitals $SOLID
DELAY=12 run window-nci "density nci 0.6; turn y -45; turn x 15"            "$TD/analysis/water_dimer_b3lyp_svp.molden" VIBEVIEW_RESULTS_TAB=orbitals
DELAY=12 run window-elf "density elf"                        "$TD/analysis/water_dimer_b3lyp_svp.molden" VIBEVIEW_RESULTS_TAB=orbitals $SOLID
run protein-glycans     "style cartoon; focus 1002"          "$TD/io/pdb_1hew_chitotriose.pdb" VIBEVIEW_KEEP_VIEW=1

# Crops and other windows: shot_window NAME INDEX WIDTH "cmd" [file] [env…] — window INDEX (0 = document, 1 = the
# extra window a hook opens), scaled to WIDTH pixels.
shot_window() {
    local name=$1 idx=$2 width=$3 cmd=$4 file=${5:-}; shift 5 || shift $#
    local dir="$WORK/$name"; mkdir -p "$dir"
    env VIBEVIEW_SNAPSHOT_DIR="$dir" VIBEVIEW_SNAPSHOT_SYSTEM=1 VIBEVIEW_SNAPSHOT_DELAY=${DELAY:-9} VIBEVIEW_SHOT=1 \
        VIBEVIEW_WINDOW_SIZE=$SIZE VIBEVIEW_SNAPSHOT_CMD="$cmd" VIBEVIEW_RESTORE_DIR="$WORK/restore" \
        VIBEVIEW_RESTORE_AUTO=skip VIBEVIEW_CRASH_AUTO=print VIBEVIEW_UPDATE_AUTO=print "$@" \
        "$APP" ${file:+"$file"} >/dev/null 2>&1 &
    local pid=$!
    for _ in $(seq 1 60); do ls "$dir"/system-$idx-*.png >/dev/null 2>&1 && break; sleep 0.5; done
    sleep 0.5; kill $pid 2>/dev/null || true; wait $pid 2>/dev/null || true
    sips --resampleWidth "$width" "$(ls "$dir"/system-$idx-*.png | head -1)" --out "$OUT/$name.png" >/dev/null
    echo "$name"
}
runw() { local n=$1; shift; if want "$n"; then shot_window "$n" "$@"; fi; }

# VIBEVIEW_SHOT= (empty) turns the document-window hook off, so the extra window stays in front.
runw settings-agents 1 1000 "" "" VIBEVIEW_SHOT= VIBEVIEW_OPEN_SETTINGS=1 VIBEVIEW_SETTINGS_SECTION=agents
runw settings-auto-optimise 1 1000 "" "" VIBEVIEW_SHOT= VIBEVIEW_OPEN_SETTINGS=1 VIBEVIEW_SETTINGS_SECTION=autoOptimize
runw display-look    1 500  "smiles 'CC(=O)Oc1ccccc1C(=O)O'" "" VIBEVIEW_SHOT= VIBEVIEW_DISPLAY_DEMO=1 VIBEVIEW_LOOK_ALL=1
if want my-fragments; then
    run my-fragments "smiles 'CC(C)(C)OC(=O)Nc1ccccc1'" "" VIBEVIEW_FRAGMENTS_DIR="$WORK/fragments" VIBEVIEW_FRAGMENT_SEED=1 VIBEVIEW_TOOL=build
fi
run modify-dihedral "smiles 'C/C=C\\C'" "" VIBEVIEW_MODIFY_DEMO=dihedral

# MD: a made-up hemoglobin trajectory (VIBEVIEW_WRITE_MD_SAMPLE) played in the MD tab
if want window-md; then
    mkdir -p "$WORK/md"
    VIBEVIEW_WRITE_MD_SAMPLE="$WORK/md" swift run vibeview-check io.md.local >/dev/null 2>&1 || true
    run window-md "traj load $WORK/md/hb_demo.xtc" "$WORK/md/hb_demo.pdb" VIBEVIEW_RESULTS_TAB=md
fi

# Graphite interface (set for this run only, then put back)
if want graphite; then
    old=$(defaults read VibeView vibeview.interfaceStyle 2>/dev/null || echo "")
    defaults write VibeView vibeview.interfaceStyle graphite
    run graphite "smiles '$CAF'; draw" ""
    if [ -n "$old" ]; then defaults write VibeView vibeview.interfaceStyle "$old"; else defaults delete VibeView vibeview.interfaceStyle; fi
fi
echo "done: $WORK"
