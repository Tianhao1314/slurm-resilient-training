#!/bin/bash
# shellcheck disable=SC2086  # unquoted expansions are intentional (kill-lists, sbatch args)
# guard.sh — single-writer guard for SLURM run lineages.
#
# Problem: relay chains and partition-migration jobs can both revive the same run.
# If two jobs of one run ever train concurrently they interleave checkpoint
# writes and silently corrupt the lineage. This daemon enforces the rule
# "one run, one writer" mechanically.
#
# Usage:
#   ./guard.sh "TICKET:VICTIM [VICTIM...]" ["TICKET2:..."] &
#   # e.g. guard an upgrade: if job 12345 (fast-partition ticket) starts
#   # running, cancel the old lineage 12300 (main) and 12301 (its relay):
#   nohup setsid ./guard.sh "12345:12300 12301" >/dev/null 2>&1 &
#
# Design notes (each encodes a past incident):
#  * Run it ON the cluster via nohup+setsid — a guard that lives in your SSH
#    session dies with your laptop's wifi.
#  * A ticket is declared "gone" only after MISS_LIMIT consecutive empty
#    squeue polls: one transient scheduler hiccup must never trigger cleanup
#    (or worse, convince you the coast is clear).
#  * Guards log every action with a timestamp; the log is the audit trail
#    you will want when reconstructing an incident.
set -u
LOG=${GUARD_LOG:-$HOME/guard.log}
MISS_LIMIT=4
POLL=30
MAX_POLLS=5760            # ~48 h; long windows — 8 h guards once expired silently

log(){ echo "$(date +%m%d_%H:%M) $*" >> "$LOG"; }

declare -A KILL MISS
PEND=""
for spec in "$@"; do
  T=${spec%%:*}
  KILL[$T]=${spec#*:}
  PEND="$PEND $T"
done
log "guard armed: $*"

for _ in $(seq 1 $MAX_POLLS); do
  LEFT=""
  for T in $PEND; do
    S=$(squeue -h -j "$T" -o "%t" 2>/dev/null)
    if [ "$S" = "R" ]; then
      scancel ${KILL[$T]}
      log "TICKET $T RUNNING -> killed: ${KILL[$T]}"
    elif [ -n "$S" ]; then
      MISS[$T]=0; LEFT="$LEFT $T"
    else
      MISS[$T]=$(( ${MISS[$T]:-0} + 1 ))
      if [ ${MISS[$T]} -lt $MISS_LIMIT ]; then
        LEFT="$LEFT $T"
      else
        log "TICKET $T gone(${MISS_LIMIT}x confirmed)"
      fi
    fi
  done
  PEND="$LEFT"
  [ -z "${PEND// /}" ] && { log "ALL_DONE"; exit 0; }
  sleep $POLL
done
log "TIMEOUT after $MAX_POLLS polls"
