# Rust 臂准备 —— 2026-11-27 下午（1.54.2 到位后）

> 目标：在云窗口之前，把 Rust 三成员臂的准备做到「本地能端到端」，
> 并把挡住它的问题定因、修掉。本文只记准备过程与判据，不是读数。

## 0. 一句话状态

- Rust **1.54.2** 已按 `deepmsg` main `e66c420` 重建（`COMPAT_VERSION_TEXT = "1.54.2"`），
  产品修复提交为 `e0eed5a`（PR #188）。
- 本地单机 **四进程启动 + 官方 Java `LoadTestRig` 端到端已通**：
  250,000/250,000，`rc=0`，Cluster Errors=0，commit-pos 在推进。
- **云端三成员冒烟已过**（13:31–13:33，25K:32，10+5）：p50 **189.4** / p99 **230.0** µs，
  250,000 样本，三台 Errors=0，node-0 leader。单格、非对照，**不是读数**（§5）。
- 过程中修掉 **三个** 缺陷（两个台架侧、一个产品侧）+ 两个打包脚本互吞的问题。

## 1. 缺陷一：暂存的 harness 包是旧的（台架侧）

`/tmp/c6-p0-pkgs/bench-1.54.2.tar.gz` 打于 11:00（`bench_commit 2057089`），
而 `bfc87cc`（start/stop 必须指同一 cell 目录）是 **11:08:30** 才提交的。
解包核对：包里的 `cluster_cell_dir` 仍无条件前缀，修复不在包里。
昨天 11:09 那格 C++ 能跑，是当场 scp 脚本进去的。

**处置**：重跑 `stage-local.sh`，`bench_commit` 现在 = `bfc87cc`。
`rust-smoke.sh` 与 `stage-rust.sh` 都加了拒绝旧包的检查（查
`[[ "${output_dir}" == /* ]]` 与 `version=1.54.2 `）。

## 2. 缺陷二：Rust launcher 把 properties 文件当位置参数（台架侧）

`rust/launch.sh` 起驱动时传的是 `${CELL_DIR}/driver.properties`，而
`deepmsg-driver` 只认参考 `aeronmd` 的 `-Dname=value`
（`crates/driver/src/config.rs`，`from_args`），位置参数直接退出：
`deepmsg-driver: expected -Dname=value, got .../driver.properties`。

`selftest` 没抓到，因为它的 stub 驱动**按文件解析**——正好把错误契约固化了。

**处置**：
- `rust/launch.sh` 新增 `driver_args()`，把 `driver.properties` 逐行转成 `-Dk=v`；
  文件仍然写，作为该 cell 发给驱动的记录（C++ 驱动读文件，Rust 不读）。
- `selftest.sh` 的 stub 改成解析 `-D`，并且**遇到位置参数直接 exit 2**，
  把这个契约钉住。

## 3. 缺陷三：CM 连 archive 用的是远端默认流 10（产品侧）

签名：`deepmsg-cluster-node: cluster: connect timeout`；客户端
`ingressPublication=null`，成员**从不绑 ingress 端口**（20000 没有 socket）。
这与 2026-11-24「Rust 集群 smoke 未通（ingressPublication=null）」是同一形状。

定因：参考的 `ConsensusModule.Context.conclude`（`ConsensusModule.java:2114-2117`）
用 `AeronArchive.Configuration` 的**本地**控制通道与流
（`aeron.archive.local.control.channel` 默认 `aeron:ipc?term-length=64k`，
`aeron.archive.local.control.stream.id` 默认 10）。C6 的 cell 里 archive 按参考台架
监听 **110**。Rust 的 `ConsensusModuleConfig` 直接 `ArchiveContext::new()`
（请求流默认 10）并且**从不读这两个属性**，于是和 archive 差 100，永远等不到应答。

**处置**：
- 产品（`deepmsg`，分支 `fix/the-archive-answers-on-its-local-stream`）：
  `crates/cluster/consensus/src/config.rs` 读这两个属性，缺省值取参考的；
  新增两条用例（显式 110 + 默认值）。
- 台架（`benchmarks-deepmsg`）：`rust/translate.sh` 的 **node** 段补发
  `aeron.archive.local.control.channel` 与 `.stream.id` —— C++ 的 `node` 段一直有，
  Rust 的漏了。`selftest.sh` 加断言。

★ 注意：C++ 臂当年没暴露这条，不是因为它对，是因为 **cpp 的 node 段把整块
archive 属性都发给了 CM**；rust 的 node 段只发 `aeron.cluster.*`。

## 4. 没发现的问题（记录一下，免得下次又怀疑）

- **ingress endpoint**：C++ 需要 `0983132` 在 translate 里补成员 endpoint；
  Rust **不需要**——`agent/mod.rs:5199` 的 `connect_ingress` 自己会补，
  本地用不带 `endpoint` 的 ingress 已验证客户端能连上。
- **response stream**：Rust 用 `20 + cluster_id*100 + 100`（cluster 0 = 120），
  与 Java 在 C6 cell 上的公式一致（archive 按请求的流回应）。

## 5. 云端冒烟（2026-11-27 13:31–13:33，三成员，25K:32，10+5）

`rust-smoke.sh` 一次跑完：连通性 → init → 部署 → preflight + handshake → 一格 →
收集，**elapsed 1m，FAILED=0**。部署的二进制与本地修好的构建逐字节一致
（`deepmsg-cluster-node` `e90de6d2…`、`deepmsg-driver` `acfe7dd9…`）。

| 项 | 值 |
|---|---|
| p50 / p99 / max | **189.4 / 230.0 / 750.1 µs** |
| 样本 | 250,000（25K × 10），`rc=0`，无 WARNING/.FAIL |
| 三台 | `Cluster Errors = 0`；node-0 role=2（leader），node-1/2 role=0；election count 1；leadership term 0 |
| commit-pos | 36,000,352，三台一致 |
| 客户端 | counters 全 0（NAK/retransmit/loss gap fills/invalid/errors） |

★ **这不是读数**：单格、单 run、没有配对对照；而且与 C++ 臂昨天的 25K
（287/358 µs）**跨会话**——跨会话比比值会骗人（见 bench-paired-reference-control）。
它只说明 Rust 三成员臂在云上能起、能选主、能服务官方客户端。

★ 已知日志签名（不要追）：三台的 `module.log` 在**停机窗口**会打
`local archive is not connected` / `subscription to archive is not connected`
（`stop_pids` 逆序先杀 container、CM，archive/driver 随后退出），
archive/driver 日志本身是 `stopped by signal 15` 的干净退出。

结果包：`results-2026-11-27-rust.tgz`（本地已解到 `results-rust-2026-11-27/`）。

### 5b. 三档（同一批，13:36–13:38，10+5）

| rate | p50 µs | p99 µs | max µs | 样本 | 三台 |
|---|---|---|---|---|---|
| 25K | 207.0 | 255.1 | 737.3 | 250,000 | errors 0，node-0 leader |
| 101K | 229.1 | 275.2 | 430.6 | 1,010,000 | errors 0，commit 145,440,416 三台一致 |
| 301K | 275.5 | 328.2 | 494.3 | 3,010,000 | errors 0，commit 433,440,672 三台一致 |

三格全部 `rc=0`、无 WARNING/.FAIL、样本数正好 `rate × 10`；
commit-pos = 样本 × 144 B（`145,440,416 = 1.01M × 144`）。

★ 同一会话里 25K 跑了两次：**189.4**（13:32，单格跑的）与 **207.0**（13:36，三档之首），
差 9%。这就是「单格不是读数」的现成例子——三档里的 25K 是批内第一格。

## 6. 文件

| 文件 | 用途 |
|---|---|
| `stage-rust.sh` | 本地打 `rust-bin-1.54.2.tar.gz`（拒绝非 1.54.2 的驱动） |
| `c6-rust.env` | 三成员 Rust 臂；`SERVER_IMPL=rust`、`embedded`；二进制在 `/opt/deepmsg-test/bin-rust` |
| `rust-smoke.sh` | ctrl 上一键：连通性 → init → 部署（含旧包检查）→ preflight/handshake → 一格 → 收集 |
| `/tmp/test-local-rust-client.sh` | 本地单机端到端（Rust 成员 + 官方 Java 客户端） |

★ Rust 与 C++ 都有 `deepmsg-cluster-node` / `deepmsg-clustered-service-container`
两个同名产物 ⇒ Rust 必须装进 **`/opt/deepmsg-test/bin-rust`**，不能进 `bin`。

## 7. 待办（云窗口里做）

1. 上传三个包：`bench-1.54.2.tar.gz`（新）、`bin-1.54.2.tar.gz`、`rust-bin-1.54.2.tar.gz`。
2. `rust-smoke.sh` 默认 25K:32、10+5，一格；通了再考虑 `RATES="25K 101K 301K"`。
3. **parity 仍未拍板**：Java 臂每格 `sync; drop_caches; fstrim --all`，C++/Rust 没有。
   在拍板之前，任何 rust-vs-java 的比值都不是读数。
4. P4c 四进程 C++ 健康检查仍未实现（与本臂无关）。
