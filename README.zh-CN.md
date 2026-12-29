# 在 Slurm 作业之间恢复 GPU 训练

[English](README.md) · [简体中文](README.zh-CN.md) · [![shellcheck](https://github.com/Tianhao1314/slurm-resilient-training/actions/workflows/shellcheck.yml/badge.svg)](https://github.com/Tianhao1314/slurm-resilient-training/actions/workflows/shellcheck.yml)

共享集群上的单个作业限时 24 小时，而一次训练可能持续多天。我把分段训练、检查点备份和切换分区时的作业协调整理成两个 Bash 模板。

| 脚本 | 功能 | 使用前检查 |
| --- | --- | --- |
| [relay_launcher.sh](relay_launcher.sh) | 使用 `afterany` 依赖提交后继作业，从共享检查点恢复 | 训练接口、轮次、目录和 GPU 资源 |
| [guard.sh](guard.sh) | 发现替代作业开始运行后，用 `scancel` 取消指定旧作业 | 作业编号、并发写入与取消权限 |

## 分段训练流程

启动脚本先比较已完成轮次与目标 `EPCAP`。达到目标就退出，否则先提交后继作业，再启动训练。默认每 15 分钟从节点临时目录复制最新检查点和带轮次编号的文件。训练正常返回后还会执行最后一次复制。后继作业仍需排队。

## 本地检查

以下命令只检查语法，不提交或取消任何作业。

```bash
bash -n relay_launcher.sh
bash -n guard.sh
```

1. 守护脚本需要 Bash 4 或以上版本。按集群配置确认 Slurm、Python、PyTorch、目录和 GPU 参数。
2. 每次实验分配独立的 `TAG`。先用少量轮次测试。训练程序需要支持 `--resume`、`--epochs`、`--outdir`，并能处理首次启动没有检查点的情况。
3. 检查优化器、学习率和轮次等状态能否恢复，用连续训练作对照。
4. 遵守集群调度规则。作业异常退出或被取消也可能触发后继作业，须及时检查失败原因和队列。

## 使用边界

- 硬中断可能丢失上次复制后的进度。脚本使用普通文件复制，正式使用时应考虑原子写入和可回退的备份。
- 守护脚本每 30 秒轮询一次，在替代作业启动后可能出现短暂的重叠写入。需要严格互斥时请另设文件锁或使用独立输出目录。
- 守护脚本会**实际取消作业**。先用模拟调度器测试编号映射。连续四次查询为空时，脚本停止监控该作业。

[MIT 许可](LICENSE)
