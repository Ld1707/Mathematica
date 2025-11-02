#!/usr/bin/env bash
# weld-run  REV:r5
# Runs .wls step scripts in order with per-run dirs and optional verbose tee.
# -r <run_dir>   : create and cd into this run directory first (preserve checkpoints/)
# -s "<list>"    : space-separated script names (from ./scripts at CALL SITE)
# -ckp <file>    : optional starting checkpoint (relative to run dir unless absolute)
# -o | -l <log>  : log file name under run_dir/log (default run.log)
# -v             : verbose; stream to screen while logging
# -kill          : send SIGINT to the currently running Wolfram process recorded in .current-run
# -h             : help
#
# Notes:
# * scripts/ lives in the CALL SITE (where you invoke weld-run).
# * .current-run is written in the CALL SITE and contains the Wolfram PID.

set -euo pipefail

usage() {
  cat <<'USAGE'
weld-run  REV:r5

Usage:
  weld-run -r <run_dir> -s "step01.wls step02.wls" [-ckp checkpoints/foo.mx] [-o run.log] [-v]
  weld-run -s "step01.wls step02.wls"              [-ckp checkpoints/foo.mx] [-l run.log] [-v]
  weld-run -kill
  weld-run -h

Behavior:
  - If -r is given and does not exist, it is created, then cd into it.
  - Run dir contains: log/ (cleaned), output/ (cleaned), checkpoints/ (preserved).
  - scripts/ is read from the call site directory (next to weld-run).
  - The PID of the active Wolfram run is saved to CALL_SITE/.current-run.
  - `weld-run -kill` sends SIGINT to that PID (graceful interrupt).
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
CURRENT_FILE="$CALL_ROOT/.current-run"
SCRIPTS_DIR="$CALL_ROOT/scripts"

# -kill: interrupt current run and exit
if [[ $KILLONLY -eq 1 ]]; then
  if [[ ! -f "$CURRENT_FILE" ]]; then
    echo "No .current-run file at $CURRENT_FILE"
    exit 1
  fi
  pid="$(cat "$CURRENT_FILE" 2>/dev/null || true)"
  if [[ -z "${pid:-}" ]]; then
    echo "Empty .current-run"
    exit 1
  fi
  if kill -0 "$pid" 2>/dev/null; then
    kill -INT "$pid"
    echo "Sent SIGINT to Wolfram PID $pid"
    exit 0
  else
    echo "PID $pid not running. Removing .current-run."
    rm -f "$CURRENT_FILE"
    exit 1
  fi
fi

# Validate scripts dir and list
[[ -d "$SCRIPTS_DIR" ]] || { echo "Missing scripts folder at $SCRIPTS_DIR" >&2; exit 1; }
[[ -n "$SCRIPTS" ]] || { echo "Error: no scripts specified. Use -s \"step1.wls step2.wls\"" >&2; usage; exit 1; }

# Prepare and cd into run dir
if [[ -n "$RUN_DIR" ]]; then
  [[ "$RUN_DIR" != /* ]] && RUN_DIR="$CALL_ROOT/$RUN_DIR"
  mkdir -p "$RUN_DIR"
  cd "$RUN_DIR"
else
  RUN_DIR="$CALL_ROOT"
fi

# Standard subfolders
LOG_DIR="$RUN_DIR/log"
OUT_DIR="$RUN_DIR/output"
CKP_DIR="$RUN_DIR/checkpoints"

# Preserve checkpoints; clean log/output only
mkdir -p "$CKP_DIR"
rm -rf "$OUT_DIR" "$LOG_DIR" 2>/dev/null || true
mkdir -p "$OUT_DIR" "$LOG_DIR"

# Resolve checkpoint path under RUN_DIR if relative
if [[ -n "$CKP" && "$CKP" != /* ]]; then
  CKP="$RUN_DIR/$CKP"
fi
RUN_CKP="${CKP:-}"

LOG_PATH="$LOG_DIR/$LOGFILE"
: > "$LOG_PATH"

# Launcher (use xvfb if headless and available)
LAUNCH="wolframscript"
if [[ -z "${DISPLAY:-}" ]] && command -v xvfb-run >/dev/null 2>&1; then
  LAUNCH="xvfb-run -a wolframscript"
fi

# Header
{
  echo "Call root: $CALL_ROOT"
  echo "Scripts dir: $SCRIPTS_DIR"
  echo "Run dir: $RUN_DIR"
  echo "Log: $LOG_PATH"
  [[ -n "$RUN_CKP" ]] && echo "Initial checkpoint: $RUN_CKP"
  echo "Start: $(date -Is)"
  echo "RUNNER_PID=$$  PARENT_PID=$PPID"
} >> "$LOG_PATH"

export RUN_DIR LOG_DIR OUT_DIR CKP_DIR SCRIPTS_DIR
export RUN_CKP

# Execute scripts sequentially
for name in $SCRIPTS; do
  script_path="$SCRIPTS_DIR/$name"
  [[ -f "$script_path" ]] || { echo "Missing script: $script_path" | tee -a "$LOG_PATH"; exit 1; }

  { echo "== $(date -Is) RUN $name =="; echo "[cwd=$RUN_DIR]"; } >> "$LOG_PATH"

  # Start Wolfram in background, capture PID, record to .current-run at CALL SITE
  # Always append to run.log
  $LAUNCH -script "$script_path" >> "$LOG_PATH" 2>&1 &
  WPID=$!
  echo "$WPID" > "$CURRENT_FILE"
  echo "WOLFRAM_PID=$WPID" >> "$LOG_PATH"

  # If verbose, live stream the log while child runs
  if [[ $VERBOSE -eq 1 ]]; then
    # stream new lines only until the child exits
    tail -n 0 -f "$LOG_PATH" --pid "$WPID" &
    TAILPID=$!
    wait "$WPID"
    # tail exits when --pid ends, but ensure it is gone
    kill "$TAILPID" >/dev/null 2>&1 || true
  else
    wait "$WPID"
  fi

  # Update latest checkpoint pointer
  latest_ckp="$(ls -1t "$CKP_DIR"/*.mx 2>/dev/null | head -n1 || true)"
  if [[ -n "$latest_ckp" ]]; then
    RUN_CKP="$latest_ckp"
    export RUN_CKP
    echo "Checkpoint updated: $RUN_CKP" >> "$LOG_PATH"
  else
    echo "No checkpoint found after $name" >> "$LOG_PATH"
  fi
done

# Cleanup .current-run when finished
rm -f "$CURRENT_FILE" 2>/dev/null || true
echo "End: $(date -Is)" >> "$LOG_PATH"
[[ $VERBOSE -eq 1 ]] && echo "Log saved to: $LOG_PATH"
