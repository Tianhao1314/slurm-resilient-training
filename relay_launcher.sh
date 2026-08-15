#!/bin/bash
# shellcheck disable=SC2086  # unquoted expansions are intentional (kill-lists, sbatch args)
#SBATCH --job-name=relay-run
# relay_launcher.sh — self-chaining SLURM training segment.
#
# Each segment: (1) reserves its successor immediately, (2) resumes training
# from the durable checkpoint, (3) syncs checkpoints to shared storage on a
# timer, (4) lets the successor take over when the walltime wall arrives.
#
# Launch:   TAG=myrun EPCAP=200 sbatch -p gpu --gres=gpu:1 --time=24:00:00 relay_launcher.sh
# The chain ends by itself when EPCAP is reached (the successor sees the
# target met and exits without training or re-chaining).
set -u

### ---- site config (adapt) --------------------------------------------------
WORK=${WORK:-$HOME/work}                    # shared, job-independent storage
DURABLE=$WORK/durable/${TAG:?need TAG}      # per-run durable checkpoint dir
LOCAL=${TMPDIR:-/tmp}/$SLURM_JOB_ID         # node-local scratch (fast, dies with job)
SYNC_EVERY=900                              # durable sync cadence, seconds
EPCAP=${EPCAP:-200}                         # target epochs; chain self-terminates here
TRAIN_CMD=${TRAIN_CMD:-python train.py}     # your trainer; must support --resume + --epochs
# Per-run partition routing for successors (falls back to the submit partition).
case "$TAG" in
  # myrun-lowprio) RELAYP=cheap_gpu;;
  *) RELAYP=${SLURM_JOB_PARTITION:-gpu};;
esac
### ---------------------------------------------------------------------------

mkdir -p "$DURABLE/ck" "$LOCAL"

# --- 1. figure out where we are in the run ---------------------------------
EP=0
if [ -f "$DURABLE/epoch_last.pth" ]; then
  # Epoch must be recoverable from the checkpoint itself (or a sidecar file):
  EP=$(python - "$DURABLE/epoch_last.pth" <<'PY'
import sys, torch
ck = torch.load(sys.argv[1], map_location="cpu")
print(int(ck.get("epoch", 0)) if isinstance(ck, dict) else 0)
PY
)
fi
echo "[relay] TAG=$TAG resuming at epoch $EP / cap $EPCAP"

# A finished run cuts its own chain: no training, no successor.
if [ "$EP" -ge "$EPCAP" ]; then
  echo "[relay] TARGET REACHED (ep=$EP >= $EPCAP) — chain ends here."
  exit 0
fi

# --- 2. reserve the successor BEFORE doing anything that can crash ---------
# afterany fires on ANY termination (wall, crash, cancel): the chain survives
# every failure mode. Export the run's contract so the successor is identical.
NEXT=$(TAG=$TAG EPCAP=$EPCAP TRAIN_CMD="$TRAIN_CMD" \
  sbatch --parsable --export=TAG,EPCAP,TRAIN_CMD \
         --job-name="$SLURM_JOB_NAME" \
         --dependency=afterany:$SLURM_JOB_ID \
         -p "$RELAYP" --gres="${SLURM_JOB_GRES:-gpu:1}" \
         --time=24:00:00 "$0" 2>/dev/null) \
  && echo "[relay] successor reserved: job $NEXT on $RELAYP" \
  || echo "[relay] WARNING: successor reservation failed — chain will break at the wall!"

# --- 3. durable sync loop (background) -------------------------------------
( while true; do
    sleep "$SYNC_EVERY"
    cp -f "$LOCAL"/epoch_last.pth "$DURABLE"/epoch_last.pth 2>/dev/null
    cp -n "$LOCAL"/ck_*.pth       "$DURABLE"/ck/            2>/dev/null
  done ) & SYNC_PID=$!

# --- 4. train --------------------------------------------------------------
# The trainer must (a) resume from --resume, (b) index its LR schedule by
# epoch number — that is what makes resume-across-the-wall exact, even in the
# middle of a cosine anneal.
$TRAIN_CMD --resume "$DURABLE/epoch_last.pth" --epochs "$EPCAP" --outdir "$LOCAL"
RC=$?

# --- 5. final sync (the 15 minutes since the last timer tick matter) -------
kill $SYNC_PID 2>/dev/null
cp -f "$LOCAL"/epoch_last.pth "$DURABLE"/epoch_last.pth 2>/dev/null
cp -n "$LOCAL"/ck_*.pth       "$DURABLE"/ck/            2>/dev/null
echo "[relay] segment done rc=$RC, durable synced"
exit $RC
