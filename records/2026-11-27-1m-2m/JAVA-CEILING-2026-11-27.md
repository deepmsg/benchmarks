# Java 臂为什么只到 ~1.43M/s（2026-11-27 扫描的事后分析）

> 数据来自 `results-2026-11-27-sweep3.tgz`（33 格）与各格下载的节点日志、
> `counters.txt`（cpp/rust）、`aeron-stat.txt`、GC 日志。机器已关，以下全部是
> **已下载证据的复算**，没有新跑。

## 1. 配置：正常，就是参考台架自己的形状

从 1400K-ref 的 `cluster-node-0.log` 读出的实际启动参数：

- JVM：`-Xms4G -Xmx4G -XX:+AlwaysPreTouch -XX:+UseParallelGC`
- `-Daeron.cluster.idle.strategy=noop`（busy spin）
- 整进程 `numactl --physcpubind=0-11`；线程逐个钉核：
  driver conductor/sender/receiver **0/1/2**、archive recorder/replayer/conductor
  **3/4/5**、CM **6**、service **7**
- 媒体驱动是**另一个 JVM**（`MediaDriver`），archive 在**节点 JVM 内**
- `fsync=0`、`mtu=1408`、`term=64m`

对照 cpp 格的 `cell.properties`：同一套核位（driver 0/1/2、archive 3/4/5、CM 6、
container 7、`non_isolated=0-11`）。**两臂的核布局完全一致**，差别只在进程形态：
Java = 驱动 JVM + 节点 JVM（CM+service+archive）；cpp/rust = 四进程。

⇒ 没有发现「配错」的地方。它就是参考台架给 Java 臂的配置。

## 2. 上限：~1.40–1.44M/s，而且拐点是硬的

| rate | p50 | 客户端 back-pressure | 记账样本 |
|---|---|---|---|
| 1300K | 322 µs | **0** | 13M/13M |
| 1400K | **93 ms** | **0** | 14M/14M |
| 1500K | 487 ms | **1,930** | 14.26M/15M |
| 1700K | 1.10 ms（=1.1 s） | 2,247 | 14.02M/17M |
| 2000K | 1.61 s | 2,425 | 14.43M/20M |

三档 1500K/1700K/2000K 都停在 **1.40–1.44M**——不是“随速率变慢”，是一条平台。

**1400K 那格是关键证据**：p50 93 ms 却一条不丢、零反压。这是**利用率≈100% 时的排队**：
多出来的 90 ms 被队列吸收，吞吐没掉。到 1500K 队列装不下，反压出现、样本短缺。
所以「低」不是故障，是**饱和点**：Java 的饱和点 ~1.4M，cpp ~1.7M，rust ~1.95M。

## 3. 已排除（都有数）

| 嫌疑 | 证据 |
|---|---|
| GC | 每格 8–10 个 safepoint，`At safepoint` 最长 **1.4 µs**（`Total` 最长 152 µs） |
| 媒体驱动 | leader 侧 `back-pressure=0`、`NAK=0`、`retransmit=0`；max cycle 8–11 ms，**与健康的 1000K 那格相同**（13 次超阈值） |
| 网络 | n1↔n4 实测 **10.3 Gbps**；全批 0 丢包、0 loss gap |
| 磁盘 | `/data` `dd` direct **945 MB/s**；空间 274 G |
| 核布局/钉核 | 见 §1：与 cpp 臂逐位相同 |
| 客户端 | 每臂同一个 jar、同一份 pin（0/1/2 驱动、3 rig） |

## 4. 剩下的候选（按可能性排）与各自的判定实验

### a. 单个热线程打满（CM 或 service）
1.4M msg/s 下，CM 线程（核 6）与 service 线程（核 7）各要处理 1.4M 条/秒，
即每条 ~700 ns 的预算。Java 的实现比 cpp/rust 重，先到顶很正常。
**判定**：跑一格 1400K，同时在 leader 上 `top -H`/`pidstat -t`、或用
perf-map-agent 采线程级 CPU。若核 6 或 7 接近 100% ⇒ 就是这条。

### b. 提交/复制路径（leader 等 2/3 提交，service 才看得到）
均匀的管线延迟正是它的签名。但 leader 的驱动侧 `back-pressure=0`，
说明发送没被顶住。
**判定**：单成员 Java 集群（无复制）跑 1400K/1700K。上限若跳到 ~1.7M+ ⇒ 复制是限速环节。

### c. 节点 JVM 内的 archive 争用
archive 三个线程在 3/4/5，与 CM/service 不同核，但同 JVM、同堆、同 safepoint 域。
**判定**：把 archive 拆成独立进程（或临时关掉录制）再跑同一档，看拐点是否移动。

## 5. 结论（可以对外说的）

- Java 臂的配置是参考台架的原样，没有配置错误。
- 在这批机器、这个 cell 形状下，Java 集群的**饱和点 ~1.4M msg/s**，
  cpp ~1.7M，rust ~1.95M；Java 在 1.2M 起就比另两臂慢 40–50 µs（318/322 vs 264–279），
  1.4M 处进入排队区。
- 「为什么低」目前只能说到**饱和 + 至少一个环节的每消息成本更高**；
  具体是线程打满还是提交路径，要靠 §4 的 a/b/c 三个实验，**目前不能定因**。
- ★ 不要把这句读成「Java 实现差」：Java 臂按参考台架的形态跑
  （archive 与 CM/service 同 JVM），cpp/rust 是四进程；这轮比的是
  **台架形态**，不是三种实现的最优形态。
