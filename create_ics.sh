#!/bin/bash

# Build an IC tree for one of the experiments in this repo.
#
#   create_ics.sh <mode> <base_dir> <overlay_dir> <chgres_dir> [<source_dir>]
#
# Modes (the experiment directory each tree is for):
#   cycled                    cycled/  (0.08 deg ocean, marine DA on). Needs <source_dir>.
#   forecast-only             forecast-only/  (0.08 deg ocean, single forecast, no DA).
#                             Needs <source_dir>.
#   forecast-only-gfs-ocean   forecast-only-gfs-ocean/  (GFSv17 0.25 deg ocean, single
#                             forecast, no DA). Takes the ocean and ice from <base_dir>
#                             (relabeled from 21Z to 00Z), so there is no <source_dir>.

# Exit immediately if a command exits with a non-zero status
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
UTILS_DIR="${SCRIPT_DIR}/utils"

usage() {
    cat <<EOF
Usage: $0 <mode> <base_dir> <overlay_dir> <chgres_dir> [<source_dir>]

  <mode>:        cycled | forecast-only | forecast-only-gfs-ocean
  <base_dir>:    Directory providing the directory structure and analysis files
                 (e.g., cp4.03-parallel-3dvar).
  <overlay_dir>: New location. A mirror of <base_dir> is built here (directories recreated,
                 files symlinked), then the files for <mode> are overlaid on top of it.
  <chgres_dir>:  chgres_cube run directory holding gfs_ctrl.nc, out.atm.tile*.nc and
                 out.sfc.tile*.nc (the atmosphere cold-start ICs, see readme.md). Run
                 chgres_cube with utils/chgres_config/chgres_cube.mx008.nml for cycled and
                 forecast-only, and chgres_cube.mx025.nml for forecast-only-gfs-ocean.
  <source_dir>:  RTOFS directory holding the 0.08 deg ocean/ice restarts (e.g.,
                 /path/to/rtofs.20251225). Required for cycled and forecast-only; not
                 used (and not accepted) for forecast-only-gfs-ocean.
EOF
}

# 1. Validate arguments
if [ "$#" -lt 4 ]; then
    usage
    exit 1
fi

MODE="$1"
BASE_DIR="$2"
OVERLAY_DIR="$3"
CHGRES_DIR="$4"
SOURCE_DIR="${5:-}"

case "$MODE" in
    cycled|forecast-only)
        if [ "$#" -ne 5 ]; then
            echo "Error: mode '$MODE' needs a <source_dir> (the RTOFS restarts)."
            usage
            exit 1
        fi
        ;;
    forecast-only-gfs-ocean)
        if [ "$#" -ne 4 ]; then
            echo "Error: mode '$MODE' takes no <source_dir>; it uses the ocean and ice in <base_dir>."
            usage
            exit 1
        fi
        ;;
    *)
        echo "Error: unknown mode '$MODE'."
        usage
        exit 1
        ;;
esac

# 2. Verify the input directories exist
if [ ! -d "$BASE_DIR" ]; then
    echo "Error: <base_dir> '$BASE_DIR' must exist."
    exit 1
fi
if [ -n "$SOURCE_DIR" ] && [ ! -d "$SOURCE_DIR" ]; then
    echo "Error: <source_dir> '$SOURCE_DIR' must exist."
    exit 1
fi
if [ ! -f "$CHGRES_DIR/gfs_ctrl.nc" ]; then
    echo "Error: '$CHGRES_DIR' holds no gfs_ctrl.nc; run chgres_cube first."
    exit 1
fi

BASE_DIR="$(realpath "$BASE_DIR")"
CHGRES_DIR="$(realpath "$CHGRES_DIR")"
if [ -n "$SOURCE_DIR" ]; then
    SOURCE_DIR="$(realpath "$SOURCE_DIR")"
fi

# 3. Cycle layout
#
# The experiments start cold at 2026012700 with no IAU, so the model starts at the cycle
# time and the ocean and ice files are named for 00Z, not for the 21Z start of an IAU
# window. The restarts are staged from the previous cycle (18Z) of the "gdas" RUN in every
# mode: the workflow looks there even for a forecast-only "gfs" run.
#
# The atmosphere cold-start files are staged from the current cycle, under the RUN the
# experiment runs: "gdas" for the cycled first half-cycle, "gfs" for forecast-only.
CYCLE_YMD="20260127"
PREV_CYCLE_YMD="20260126"
PREV_CYCLE_HH="18"

PREV_RESTART_DIR="gdas.${PREV_CYCLE_YMD}/${PREV_CYCLE_HH}/model"
OCEAN_RESTART_DIR="${PREV_RESTART_DIR}/ocean/restart"
ICE_RESTART_DIR="${PREV_RESTART_DIR}/ice/restart"

if [ "$MODE" = "cycled" ]; then
    ATM_INPUT_OVERLAY="gdas.${CYCLE_YMD}/00/model/atmos/input"
else
    ATM_INPUT_OVERLAY="gfs.${CYCLE_YMD}/00/model/atmos/input"
fi

# 4. Helper functions

# Mirror <base_dir> into <overlay_dir>: directories are recreated, every file is symlinked.
mirror_base() {
    mkdir -p "$OVERLAY_DIR"
    # -r recurse, -s symlink instead of copy, -f overwrite. Absolute source => absolute links.
    cp -rsf "${BASE_DIR}/." "${OVERLAY_DIR}/"
    echo "Mirrored base tree: $BASE_DIR -> $OVERLAY_DIR"
}

# Overlay a file from the source onto the mirror, replacing whatever the mirror had there.
# Usage: replace_link "source_relative_path" "overlay_relative_path"
replace_link() {
    local source_file="${SOURCE_DIR}/$1"
    local overlay_file="${OVERLAY_DIR}/$2"

    mkdir -p "$(dirname "$overlay_file")"

    if [ ! -e "$source_file" ]; then
        echo "Warning: Source '$source_file' not found. Skipping."
        return
    fi

    # The -f flag forces the overwrite of the existing destination file/link
    ln -sf "$(realpath "$source_file")" "$overlay_file"
    echo "Linked: $2 -> $1"
}

# Copy (not link) a file from the source into the overlay, preserving the source original.
# Usage: copy_from_source "source_relative_path" "overlay_relative_path"
copy_from_source() {
    local source_file="${SOURCE_DIR}/$1"
    local overlay_file="${OVERLAY_DIR}/$2"

    mkdir -p "$(dirname "$overlay_file")"

    if [ ! -e "$source_file" ]; then
        echo "Warning: Source '$source_file' not found. Skipping."
        return
    fi

    # Drop any symlink the mirror left here before writing a real copy.
    rm -f "$overlay_file"
    cp "$source_file" "$overlay_file"
    echo "Copied: $2 <- $1"
}

# Link one overlay path to another overlay path (both relative to OVERLAY_DIR).
# Usage: link_within_overlay "overlay_target_relative_path" "overlay_link_relative_path"
link_within_overlay() {
    local overlay_target="${OVERLAY_DIR}/$1"
    local overlay_link="${OVERLAY_DIR}/$2"

    mkdir -p "$(dirname "$overlay_link")"
    ln -sf "$(realpath "$overlay_target")" "$overlay_link"
    echo "Linked (overlay): $2 -> $1"
}

# Link a chgres_cube output file into the overlay under the name FV3 reads on a cold start.
# Usage: link_chgres "chgres_file" "overlay_relative_path"
link_chgres() {
    local chgres_file="${CHGRES_DIR}/$1"
    local overlay_file="${OVERLAY_DIR}/$2"

    mkdir -p "$(dirname "$overlay_file")"

    if [ ! -e "$chgres_file" ]; then
        echo "Error: chgres_cube output '$chgres_file' not found."
        exit 1
    fi

    ln -sf "$chgres_file" "$overlay_file"
    echo "Linked (chgres): $2 -> $1"
}

# Remove every mediator restart the base mirror linked into the overlay, so the UFS
# driver finds no usable mediator restart and cold starts.
drop_mirrored_med_restarts() {
    local link
    while IFS= read -r -d '' link; do
        rm -f "$link"
        echo "Dropped mirrored mediator restart: ${link#"${OVERLAY_DIR}/"}"
    done < <(find "$OVERLAY_DIR" -path '*/model/med/restart/*.ufs.cpld.cpl.r.nc' -print0)
}

# Link the chgres_cube output into the atmosphere input directory under the names FV3
# reads on a cold start. chgres_cube converted the CATM restarts valid at 00Z, so the
# state is the CATM run's; the base's warm atmosphere restarts stay in the mirror, but a
# cold start never stages them.
stage_atmosphere_cold_start() {
    link_chgres "gfs_ctrl.nc" "${ATM_INPUT_OVERLAY}/gfs_ctrl.nc"
    for tile in {1..6}; do
        link_chgres "out.atm.tile${tile}.nc" "${ATM_INPUT_OVERLAY}/gfs_data.tile${tile}.nc"
        link_chgres "out.sfc.tile${tile}.nc" "${ATM_INPUT_OVERLAY}/sfc_data.tile${tile}.nc"
    done
}

# Link the 0.08 deg MOM6 restarts from the RTOFS source into the previous cycle's ocean
# restart directory, named for the 00Z start.
stage_mom6_from_source() {
    replace_link "RESTART/20251229.000000.MOM.res.nc" "${OCEAN_RESTART_DIR}/${CYCLE_YMD}.000000.MOM.res.nc"
    # Loop dynamically through MOM files 1 to 16
    for i in {1..16}; do
        replace_link "RESTART/20251229.000000.MOM.res_${i}.nc" "${OCEAN_RESTART_DIR}/${CYCLE_YMD}.000000.MOM.res_${i}.nc"
    done
}

# Stage the 0.25 deg ocean and ice from <base_dir> under the 00Z names the workflow reads.
#
# The base is a cycled run with IAU, so its model restarts are valid at 21Z, the start of
# the IAU window, not at the 00Z cycle time:
#   ocean: gdas.<prev>/18/model/ocean/restart/<prev>.210000.MOM.res{,_1,_2,_3}.nc
#   ice:   gdas.<cycle>/00/analysis/ice/<prev>.210000.analysis.cice_model.res.nc
# The 18Z cycle's forecast kept no CICE restart, so the ice is the 00Z cycle's analysis at
# that same 21Z time (the DA increment is already applied to it). The workflow reads
# <cycle>.000000 names, so link the 21Z files under those. The model state is therefore
# 3 h older than the 00Z atmosphere; MOM6 only warns about the date (it is not fatal when
# FATAL_INCONSISTENT_RESTART_TIME is False, the default), and CICE ignores the embedded
# date on a cold start.
BASE_RESTART_TIME="${PREV_CYCLE_YMD}.210000"
BASE_ICE_ANALYSIS="gdas.${CYCLE_YMD}/00/analysis/ice/${BASE_RESTART_TIME}.analysis.cice_model.res.nc"

# Link a file that already exists in the overlay mirror (i.e. in the base) under a new name,
# or stop with a listing of the directory it should have been in.
# Usage: link_base_file "overlay_target_relative_path" "overlay_link_relative_path"
link_base_file() {
    if [ ! -e "${OVERLAY_DIR}/$1" ]; then
        echo "Error: the base holds no '$1'."
        echo "What is in $(dirname "$1"):"
        ls "${BASE_DIR}/$(dirname "$1")" 2>&1 | sed 's/^/    /'
        exit 1
    fi
    link_within_overlay "$1" "$2"
}

stage_ocean_ice_from_base() {
    link_base_file "${OCEAN_RESTART_DIR}/${BASE_RESTART_TIME}.MOM.res.nc" \
                   "${OCEAN_RESTART_DIR}/${CYCLE_YMD}.000000.MOM.res.nc"
    # The 0.25 deg workflow staging expects exactly MOM.res_1 .. MOM.res_3
    for i in 1 2 3; do
        link_base_file "${OCEAN_RESTART_DIR}/${BASE_RESTART_TIME}.MOM.res_${i}.nc" \
                       "${OCEAN_RESTART_DIR}/${CYCLE_YMD}.000000.MOM.res_${i}.nc"
    done
    link_base_file "$BASE_ICE_ANALYSIS" \
                   "${ICE_RESTART_DIR}/${CYCLE_YMD}.000000.cice_model.res.nc"
}

echo "Starting IC overlay construction for mode: $MODE"
echo "Base   (structure + restarts): $BASE_DIR"
echo "Overlay (built here)         : $OVERLAY_DIR"
echo "chgres (atm cold start)      : $CHGRES_DIR"
if [ -n "$SOURCE_DIR" ]; then
    echo "Source (0.08 deg restarts)   : $SOURCE_DIR"
fi
echo "----------------------------------------"

# --- A. Build the mirror of the base (all modes) ---
mirror_base
echo "----------------------------------------"

# --- B. Mediator (all modes) ---
# The mediator cold starts: with start: cold the workflow does not stage a mediator
# restart, and the 0.08 deg sources do not hold a usable one anyway (the DATM one lacks
# coupling fields, the CATM one is too coarse). Drop the ones the base carried so the
# 0.25 deg case cold starts its mediator too, for consistency with the 0.08 deg cases.
drop_mirrored_med_restarts
if [ -n "$SOURCE_DIR" ]; then
    # Keep the source (DATM) mediator restart identifiable under the base's name, up to a
    # .exclude suffix that stops the driver from picking it up.
    replace_link "RESTART/datm.gfs.cpl.r.2025-12-25-00000.nc" \
        "${PREV_RESTART_DIR}/med/restart/${CYCLE_YMD}.000000.ufs.cpld.cpl.r.nc.exclude"
fi
echo "----------------------------------------"

# --- C. Ocean and ice ---
case "$MODE" in
    cycled)
        # The CICE restart is copied (not linked) from the source into the overlay so that
        # an untouched original is preserved in the source. With marine DA on, the forecast
        # reads the analysis file; the restart name points at the same copy. On a cold start
        # CICE runs with runtype = 'initial' and use_restart_time = .false., so the date
        # embedded in the file is ignored.
        CICE_RESTART_SRC="RESTART/iced.2025-12-25-00000.nc"
        CICE_RESTART_ANALYSIS="gdas.${CYCLE_YMD}/00/analysis/ice/${CYCLE_YMD}.000000.analysis.cice_model.res.nc"
        copy_from_source "$CICE_RESTART_SRC" "$CICE_RESTART_ANALYSIS"
        link_within_overlay "$CICE_RESTART_ANALYSIS" "${ICE_RESTART_DIR}/${CYCLE_YMD}.000000.cice_model.res.nc"
        stage_mom6_from_source
        ;;
    forecast-only)
        # No marine DA, so there is no analysis file: the forecast reads the restart
        # itself. The copy keeps the source original untouched, as above.
        copy_from_source "RESTART/iced.2025-12-25-00000.nc" "${ICE_RESTART_DIR}/${CYCLE_YMD}.000000.cice_model.res.nc"
        stage_mom6_from_source
        ;;
    forecast-only-gfs-ocean)
        # The ocean and ice are the GFSv17 0.25 deg restarts already in the base mirror,
        # relabeled from their 21Z valid time to the 00Z names the workflow reads.
        stage_ocean_ice_from_base
        ;;
esac
echo "----------------------------------------"

# --- D. Atmosphere cold-start files (all modes) ---
stage_atmosphere_cold_start
echo "----------------------------------------"

# --- E. MOM6 increment (cycled only) ---
# Only the cycled experiment runs marine DA, so only it reads an increment. We take the
# increment to be zero and construct a zero increment file for MOM6 to read.
if [ "$MODE" = "cycled" ]; then
    echo "Generating zero MOM6 increment (into the overlay)..."
    # If the mirror linked an increment back to the base, drop the link first so the
    # generator writes a real file in the overlay instead of clobbering the base original.
    rm -f "${OVERLAY_DIR}/gdas.${PREV_CYCLE_YMD}/18/analysis/ocean/gdas.t18z.mom6_increment.i006.nc"
    rm -f "${OVERLAY_DIR}/gdas.${CYCLE_YMD}/00/analysis/ocean/gdas.t00z.mom6_increment.i006.nc"
    "${UTILS_DIR}/generate_zero_inc.py" "${OVERLAY_DIR}/gdas.${PREV_CYCLE_YMD}/18/analysis/ocean/" "18"
    "${UTILS_DIR}/generate_zero_inc.py" "${OVERLAY_DIR}/gdas.${CYCLE_YMD}/00/analysis/ocean" "00"
fi

echo "Done!"
