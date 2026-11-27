# 下一轮准备：1.5M–2M 三臂（C++ 钉/不钉 + Rust）与 DPDK 两臂

> 2026-11-27 停机后的准备清单。机器已关；以下都在本地核对过代码与包。

## 0. 先说一个今天就该知道的事实

**今天跑出来的 C++ 臂，驱动线程本来就没钉核。**
`cpp/launch.sh` 只钉 `archive-*`、`consensus-modul`、`container`；媒体驱动的
`conductor / sender / receiver` 三个线程从未被钉。

所以今天 C++ 的 1.70M ≈ 「驱动不钉核」的读数，它正好是 11-25 第三轮留下的问题：

> C++ UDP 钉核后平台 ~1.42M（第一轮未钉核 1.7M）——**钉核是否伤 UDP 未判定**。

这一轮三臂就是判定它。

## 1. A：三臂（cpp-pinned / cpp-nopin / rust），1500K–2000K

### 要改的（都在 benchmarks 仓库，不用重编二进制）

1. `cpp/launch.sh` 增加驱动线程钉核。线程名已经由 C++ 自己在
   `src/core/agent/agent_runner.h:75-80`（`pthread_setname_np(role_name())`）设好，
   11-24 的 `pins-node0.txt` 里就是这四个名字：
   `conductor`、`sender`、`receiver`、`aeron-md-nra`（另有 `dpdk-intr`）。
   映射沿用 cell：conductor→0、sender→1、receiver→2。
2. 两个 launcher 加总开关 `DEEPMSG_PIN=0`（或 cell 属性 `pin=0`）：
   所有 `pin_tid_by_name` 与 `taskset` 全部跳过 ⇒ `cpp-nopin` 臂 = 今天的行为。
3. `selftest.sh` 里 stub 无这些线程，保持 `DEEPMSG_PIN=0` 之外的路径不被挡住。
4. 扫描脚本：`ARMS="cpp cpp-nopin rust"`、`RATES="1500K 1600K 1700K 1800K 1900K 2000K"`
   = 18 格，10+5，带丢弃格 ⇒ 约 15–20 分钟。

### 判读要点

- 若 `cpp-pinned` 掉到 ~1.4M 而 `cpp-nopin` 保持 1.7M ⇒ 11-25 的「钉核伤 UDP」成立，
  且今天的 1.70M 必须标 unpinned。
- 若两者都在 1.7M ⇒ 今天的 C++ 读数可以原样使用，钉核不是变量。
- 每档每臂一格，先看方向；有信号再 ABBA。

## 2. B：DPDK 两臂（C++ DPDK / Rust DPDK）

### 现状（已核）

- **A′ 台架完全没有 DPDK 线路**：`cpp/{launch,translate}.sh`、`rust/{launch,translate}.sh`、
  `common/contract.sh` 里 grep 不到 `dpdk`。
- **/tmp 里那个 1.54.2 C++ 包不含 DPDK**：`strings deepmsg-cluster-node | grep -c rte_eal_init`
  = 0（只有 `deepmsg.dpdk.enabled` 这个被拒绝名单里的名字）。
- Rust 侧有 feature：`crates/driver/Cargo.toml` 的 `dpdk = ["dep:deepmsg-dpdk", ...]`。
- **PR #184（MAC 在 configure 前取）已合**，我们的 main `e66c420` 已含。

### 2.1 构建

| 臂 | 怎么做 | 注意事项 |
|---|---|---|
| C++ | `cmake -B build/dpdk-release -DCMAKE_BUILD_TYPE=Release -DAXC_WITH_DPDK=ON`（仓库里**只有 Debug 的 `dpdk` preset**，要新加一个 release 版或手配） | 本机 libdpdk **23.11.4**，云端节点是 **23.11.7** ⇒ 建议在 ctrl 上编，或静态链接，避免 `.so` 错配 |
| Rust | `cargo build --release --features dpdk -p deepmsg-driver`（同 `--bins` 打全套） | 同样依赖 libdpdk；产物单独放 `bin-rust-dpdk/` |

### 2.2 节点环境（每次开机，且每次 DPDK 格之后）

1. hugepages：init 已设 `vm.nr_hugepages=2048`（2M×2048 = 4 GB）。
2. IOMMU：无 IOMMU 时 `enable_unsafe_noiommu_mode=1`，否则 vfio 绑不上、**会把网卡驱动卸掉**
   （11-25 node1 踩过，需 `remove`/`rescan` 恢复）。
3. 把 eth1 的 PCI 绑到 `vfio-pci`（或走 virtio PMD）。PCI **每台不同**：
   n1–n3 `0000:00:07.0`、n4 `0000:00:06.0`，一律 `ethtool -i eth1` 取。
4. ★ **DPDK 格跑完必须回绑 virtio 并重跑 `irq-eth1.sh 12-15`**——11-25 的 `net_up()`
   就是漏了这一步，IRQ 被打回默认，整轮 CPU 被软中断吃掉。

### 2.3 台架接线（最大的一块，目前是零）

- **Rust 属性**（`deepmsg.dpdk.*`，未知键会被**拒绝**）：
  `enabled`、`eal.args`、`port`（或 `ports`）、`ipv4.address`、`ipv4.gateway`、
  `static.neighbours`、`rx.descriptors`/`tx.descriptors`、`rx.burst`；
  pool 名固定 `deepmsg-dpdk-pool`。
- **C++ 属性**：媒体是按通道选的
  （`aeron.udp.channel.transport.bindings.media=dpdk`，`src/core/media/dpdk/media.h:165`），
  要写进每个成员通道，不是全局开关。
- cell 需要新增：成员 IP / 网关 / **客户端 .61 作静态邻居** / NIC 的 PCI / EAL 核表。

### 2.4 未知与风险

- **DPDK 成员 + 官方 Java 客户端是第一次**。11-25 的 DPDK 臂接的是自研 C probe；
  这次要验证「DPDK 栈 ↔ 内核 UDP 客户端」的 ARP/静态邻居是否正确、回程是否通。
- 客户端本身仍在内核 UDP，不受影响；DPDK 只换成员的媒体。
- 参考读数（11-25，同一批 c6）：C++ DPDK **2.0M**（unpinned）/ 1.8M（pinned），
  Rust DPDK **1.7M**。

## 3. 建议顺序

1. **先跑 A**（1.5–2M 三臂）：纯台架改动、不用重编，20 分钟出结果，
   而且它直接回答 11-25 挂着的「钉核是否伤 UDP」。
2. **DPDK 另开一轮**：重编（C++ release+DPDK、Rust feature）+ 节点绑定 + 台架接线，
   半天量级；先在单成员上冒烟，再上三成员。
