#!/usr/bin/env bash
# weld-run  REV:r8
# Run a list of .wls step scripts in order, with per-run directories and live logging.
#
# Changes in r8:
# - Always performs a pre-run hard kill of ALL Wolfram-related processes using the exact sequence requested.
# - `-kill` option runs only that hard kill sequence and exits.
# - Removed reliance on .current-run PID file.

set -euo pipefail

usage() {
  cat <<'USAGE'
weld-run  REV:r8

Usage:
  weld-run -r <run_dir> -s "step01.wls step02.wls" [-ckp checkpoints/foo.mx] [-o run.log] [-v]
  weld-run -s "step01.wls step02.wls"              [-ckp checkpoints/foo.mx] [-l run.log] [-v]
  weld-run -kill
  weld-run -h

Options:
  -r <run_dir>   Run directory. If missing it is created, then cd into it.
                 If omitted, the current launch directory is used.
  -s "<list>"    Space separated .wls script names located in ./scripts at the call site.
  -ckp <file>    Optional starting checkpoint .mx. Relative paths resolved under the run dir.
                 This script clears run_dir/checkpoints/* at start of run.
  -o | -l <log>  Log file name under run_dir/log. Default run.log.
  -v             Verbose. Stream output to screen while writing the log.
  -kill          Force kill all Wolfram-related processes (see below) and exit.
  -h             Help.

Behavior:
  - scripts/ is read from the call site directory (where you invoke weld-run).
  - At start of every run, contents of output/, log/, and checkpoints/ are deleted under the run dir.
  - Before launching any Wolfram step, a hard kill is issued with:
      ps -auxww | grep -i "wolfram" | awk '{print $2}' | xargs kill -9
  - After each step, the newest .mx in checkpoints/ becomes the next RUN_CKP.

USAGE
}

# Defaults
RUN_DIR=""
SCRIPTS=""
CKP=""
LOGFILE="run.log"
VERBOSE=0
KILLONLY=0

# No args => help
[[ $# -eq 0 ]] && { usage; exit 0; }

# Parse args
while [[ $# -gt 0 ]]; do
  case "$1" in
    -r) RUN_DIR="${2:-}"; shift 2 ;;
    -s) SCRIPTS="${2:-}"; shift 2 ;;
    -ckp) CKP="${2:-}"; shift 2 ;;
    -o|-l) LOGFILE="${2:-}"; shift 2 ;;
    -v) VERBOSE=1; shift ;;
    -kill) KILLONLY=1; shift ;;
    -h) usage; exit 0 ;;
    *) usage; exit 1 ;;
  esac
done

CALL_ROOT="$(pwd)"
SCRIPTS_DIR="$CALL_ROOT/scripts"

# -kill: run the exact hard-kill sequence and exit
if [[ $KILLONLY -eq 1 ]]; then
  # shellcheck disable=SC2009
  ps -auxww | grep -i "wolfram" | awk '{print $2}' | xargs kill -9 2>/dev/null || true
  exit 0
fi

# Validate required pieces
[[ -d "$SCRIPTS_DIR" ]] || { echo "Error: missing scripts folder at $SCRIPTS_DIR" >&2; exit 1; }
[[ -n "$SCRIPTS" ]] || { echo "Error: no scripts specified. Use -s \"step1.wls step2.wls\"" >&2; usage; exit 1; }

# Prepare and cd into run dir
if [[ -n "$RUN_DIR" ]]; then
  [[ "$RUN_DIR" != /* ]] && RUN_DIR="$CALL_ROOT/$RUN_DIR"
  mkdir -p "$RUN_DIR"
  cd "$RUN_DIR"
else
  RUN_DIR="$CALL_ROOT"
fi

# Subfolders under run dir
LOG_DIR="$RUN_DIR/log"
OUT_DIR="$RUN_DIR/output"
CKP_DIR="$RUN_DIR/checkpoints"
mkdir -p "$LOG_DIR" "$OUT_DIR" "$CKP_DIR"

# Clear contents of log, output, checkpoints at start of run (keep dirs)
for d in "$LOG_DIR" "$OUT_DIR" "$CKP_DIR"; do
  if [[ -d "$d" ]]; then
    find "$d" -mindepth 1 -exec rm -rf {} + 2>/dev/null || true
  else
    mkdir -p "$d"
  fi
done
mkdir -p "$OUT_DIR/plots"

# Resolve checkpoint path
if [[ -n "$CKP" && "$CKP" != /* ]]; then
  CKP="$RUN_DIR/$CKP"
fi
RUN_CKP="${CKP:-}"

LOG_PATH="$LOG_DIR/$LOGFILE"
: > "$LOG_PATH"

# Pick launcher
LAUNCH="wolframscript"
if [[ -z "${DISPLAY:-}" ]] && command -v xvfb-run >/dev/null 2>&1; then
  LAUNCH="xvfb-run -a wolframscript"
fi

# Write header
{
  echo "Call root: $CALL_ROOT"
  echo "Scripts dir: $SCRIPTS_DIR"
  echo "Run dir: $RUN_DIR"
  echo "Log: $LOG_PATH"
  [[ -n "$RUN_CKP" ]] && echo "Initial checkpoint: $RUN_CKP"
  echo "Start: $(date -Is)"
  echo "Cleanup: cleared contents of log/, output/, checkpoints/"
  echo "Pre-run: issuing hard kill to all Wolfram-related processes"
} >> "$LOG_PATH"

# Always perform the requested hard kill BEFORE starting
# shellcheck disable=SC2009
ps -auxww | grep -i "wolfram" | awk '{print $2}' | xargs kill -9 2>/dev/null || true

export RUN_DIR LOG_DIR OUT_DIR CKP_DIR SCRIPTS_DIR
export RUN_CKP

# Helper: run with optional tee
run_cmd() {
  if [[ $VERBOSE -eq 1 ]]; then
    eval "$*" 2>&1 | tee -a "$LOG_PATH"
    return ${PIPESTATUS[0]}
  else
    eval "$*" >> "$LOG_PATH" 2>&1
  fi
}

# Execute scripts in order
for name in $SCRIPTS; do
  script_path="$SCRIPTS_DIR/$name"
  if [[ ! -f "$script_path" ]]; then
    echo "Missing script: $script_path" | tee -a "$LOG_PATH"
    exit 1
  fi

  { echo "== $(date -Is) RUN $name =="; echo "[cwd=$RUN_DIR]"; } >> "$LOG_PATH"

  # Run step (use -script for .wls files)
  run_cmd "$LAUNCH -script \"$script_path\""

  # After each step, set RUN_CKP to newest checkpoint if any
  latest_ckp="$(ls -1t "$CKP_DIR"/*.mx 2>/dev/null | head -n1 || true)"
  if [[ -n "$latest_ckp" ]]; then
    RUN_CKP="$latest_ckp"
    export RUN_CKP
    echo "Checkpoint updated: $RUN_CKP" >> "$LOG_PATH"
  else
    echo "No checkpoint found after $name" >> "$LOG_PATH"
  fi
done

echo "End: $(date -Is)" >> "$LOG_PATH"
[[ $VERBOSE -eq 1 ]] && echo "Log saved to: $LOG_PATH"
