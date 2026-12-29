# Resuming GPU training across Slurm jobs

[English](README.md) · [简体中文](README.zh-CN.md) · [![shellcheck](https://github.com/Tianhao1314/slurm-resilient-training/actions/workflows/shellcheck.yml/badge.svg)](https://github.com/Tianhao1314/slurm-resilient-training/actions/workflows/shellcheck.yml)

I used a shared cluster with a **24-hour job limit** for experiments lasting several days. These two Bash templates document how I scheduled successive training segments, copied checkpoints to shared storage and coordinated a change of partition.

| Component | Role | What to check before use |
| --- | --- | --- |
| [relay_launcher.sh](relay_launcher.sh) | Schedules a successor using `afterany` and resumes from the latest shared checkpoint | Training CLI, epoch counter, working directory and requested GPU resources |
| [guard.sh](guard.sh) | Watches selected replacement jobs and calls `scancel` on specified jobs once a replacement runs | Job IDs, writer overlap and cancellation permissions |

## How a run continues

```mermaid
flowchart LR
    A[Read shared checkpoint] --> B{Epoch target met?}
    B -->|Yes| C[Stop]
    B -->|No| D[Queue successor]
    D --> E[Train and copy checkpoints]
    E --> F[Segment ends]
    F --> G[Successor becomes eligible]
    G --> A
```

The launcher checks the stored epoch against `EPCAP` before submitting a successor. It copies `epoch_last.pth` and numbered checkpoints from local scratch every 15 minutes by default, with a final copy if the training command returns. A successor can wait in the queue before it starts.

## Adapting the templates

Start with syntax checks. These commands do not submit or cancel jobs.

```bash
bash -n relay_launcher.sh
bash -n guard.sh
```

1. Use Bash 4 or later for the guard. On the cluster, confirm that Slurm, Python and PyTorch are available in the batch environment. Inspect all site-specific paths and resource flags.
2. Give every experiment a unique `TAG`. Test with a disposable training run and a small epoch target. The trainer must accept `--resume`, `--epochs` and `--outdir` and handle a missing first checkpoint.
3. Save enough state to resume the run, including optimizer and learning-rate schedule state where applicable. Compare an interrupted run with an uninterrupted control before relying on it.
4. Follow local scheduling policies. Check the pending successor after a failure. The `afterany` dependency also fires after errors or cancellation, so repeated failures can keep a chain alive.

## Failure modes

- A hard stop can lose work since the last copy. The example uses ordinary file copies. For production, publish complete checkpoints atomically and retain a tested fallback.
- The guard polls every 30 seconds. Two jobs may overlap before it notices a replacement, and a cancellation request can fail. Use a storage lock or separate output directories if exclusive writes are required.
- The guard **cancels actual jobs**. Inspect the mapping and test with a mock scheduler before using it. It stops monitoring a job after four consecutive empty polls.

[MIT license](LICENSE)
