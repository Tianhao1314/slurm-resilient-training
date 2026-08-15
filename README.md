# slurm-resilient-training

[English](README.md) | [简体中文](README.zh-CN.md)
[![shellcheck](https://github.com/Tianhao1314/slurm-resilient-training/actions/workflows/shellcheck.yml/badge.svg)](https://github.com/Tianhao1314/slurm-resilient-training/actions/workflows/shellcheck.yml)
**Battle-tested patterns for running week-long deep-learning training on shared SLURM clusters with 24-hour walltime caps, competitive queues, and fairshare economics — with zero checkpoint loss.**

These scripts and patterns kept a fleet of concurrent training runs (point-cloud compression research, batch-size-1 workloads, 200–500+ epochs each) alive for weeks on a university GPU cluster where:

- every job is hard-killed at a **24 h walltime cap**,
- freed GPU slots are **re-auctioned instantly** to the highest-priority waiter,
- heavy usage **decays your fairshare priority**, so you cannot simply out-queue others,
- login nodes drop SSH sessions, nodes drain for maintenance, and networks hiccup.

Everything here is distilled from real incidents: double-writer corruption, resurrection loops, lost slot auctions, silent daemon stalls. Each pattern exists because something once broke without it.

```mermaid
sequenceDiagram
    participant S as Scheduler
    participant N as Segment N (24h)
    participant N1 as Segment N+1
    participant D as Durable storage
    participant G as Guard daemon
    N->>S: submit successor (afterany:self)
    N->>D: sync checkpoints every 15 min
    Note over N: wall kills segment at 24h
    S->>N1: dependency fires -> start
    N1->>D: resume from epoch_last
    par upgrade path
        G->>S: fast-partition ticket seated?
        G->>N1: yes -> cancel old lineage (single writer)
    end
```

---

## The five patterns

### 1. Relay chains — training that outlives its jobs

A training run is not a job; it is a **chain of jobs**. Each segment submits its own successor with `--dependency=afterany:$SLURM_JOB_ID` *at startup*, so when the wall kills it (or it crashes), the next segment starts from the latest durable checkpoint automatically.

```
segment N  (24h) ──afterany──▶ segment N+1 ──afterany──▶ segment N+2 ...
     │ resume from durable ckpt        │ resume                │
```

The chain self-terminates: each segment checks the current epoch against the target (`EPCAP`) before spawning a successor — a finished run "cuts its own chain" instead of looping forever.

➜ [`relay_launcher.sh`](relay_launcher.sh)

**Hard-won detail:** the batch script is *snapshotted at submission time*. If you patch the launcher, already-queued relays still carry the old genome — patch the file **and** `scontrol update` the pending relays.

### 2. Durable checkpoints — assume every segment dies

Node-local disks vanish with the job. Every K minutes, checkpoints rsync to shared storage (`epoch_last.pth` + an epoch-numbered history); every new segment resumes from `epoch_last`. LR schedules must be **epoch-indexed** (recomputed from the epoch number), never stored optimizer-side only — that is what makes mid-anneal resume across a wall boundary correct.

**Hard-won detail:** a seed checkpoint used to warm-start a new run must be stripped to `{"model": state_dict}` — carrying the parent's epoch counter makes the child think it already finished (we watched a fine-tune exit in 30 s, three times, before finding this).

### 3. Single-writer guards — one TAG, one writer, enforced by a daemon

Partition migration (pattern 4) and relay chains can both revive a run — if two jobs of the same run ever train concurrently, they interleave checkpoint writes and corrupt the lineage (we lost a day of training to this once).

The guard is a **cluster-local** watcher (survives your laptop and SSH session) with a kill-map: *"if ticket X starts running, cancel jobs Y Z."* It declares a ticket gone only after **4 consecutive empty polls** — a single flaky `squeue` must never trigger cleanup.

➜ [`guard.sh`](guard.sh)

### 4. Live partition migration — move a running job to a faster partition

To move a run from a slow to a fast partition without pausing it: keep it running, submit a second pending job on the target partition, and let the guard cancel the old lineage the moment the new job starts. Downtime: seconds. The old segment's progress is never lost — the new segment resumes from durable.

The same mechanic handles **succession**: retiring run A can will its slot to successor B by submitting B with `afterany:<A's job>` before A is cancelled — the freed slot and the eligible successor hit the scheduler in the same instant.

### 5. Queue economics — fairshare is a budget, not a suggestion

On billing-weighted clusters, priority ≈ `fairshare (dominant) + queue age + partition + QOS`. Practical consequences we measured and exploited:

| Situation | Play |
|---|---|
| Deep fairshare debt, daytime queue | **Short tickets** (4–6 h) slip through backfill gaps that 24 h tickets cannot enter — backfill ignores priority. A run that starved 17 h as a 24 h ticket seated **82 minutes** after conversion to 6 h. |
| GPU types billed equally | Schedule by *throughput per billing unit*, not prestige: a guaranteed slower GPU beats a probabilistic fast one once expected queue time exceeds the speed gap. |
| Draining nodes | A node returning from maintenance dumps several slots at once with an empty auction — keep pending tickets aging so you are standing there when it happens. |
| Modifying a queued job | `scontrol update` (partition, walltime, gres) **preserves queue age**; cancel-and-resubmit resets it. Never resubmit what you can update. |

---

## What "resilient" looked like in practice

Over one representative week: ~40 wall-boundary handovers, 4 partition migrations of live runs, 2 maintenance drains, dozens of transient SSH/network failures — **zero lost epochs, zero corrupted checkpoints,** and every incident that did occur (they did) was caught by a guard or a ledger audit within one polling cycle, not discovered days later in a broken result.

## Using this

The scripts are templates, not a framework: ~300 lines of plain bash total, no dependencies beyond `sbatch`/`squeue`/`scontrol`. Adapt the marked variables (partition names, checkpoint paths, sync cadence) to your site. The value is in the patterns and their failure-mode comments.

```bash
# launch a chained run
TAG=myrun EPCAP=200 sbatch -p gpu --gres=gpu:1 --time=24:00:00 relay_launcher.sh

# arm a guard: if migration job 12345 starts, cancel the old lineage 12300 12301
./guard.sh "12345:12300 12301"
```

## License

MIT
