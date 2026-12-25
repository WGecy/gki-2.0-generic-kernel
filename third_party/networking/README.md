# 网络增强移植（BBRv3 / IPSet / Qdisc）

本目录只保存**本地重基线后的 BBRv3 内核补丁**；IPSet 与 Qdisc 是 Linux ACK 已有子系统，由 `scripts/ci-integrate.sh` 写入 defconfig，不需要携带源码。未移植 CIFS。

## BBRv3 补丁来源与本地改动

- 上游：[`WildKernels/kernel_patches`](https://github.com/WildKernels/kernel_patches)，文件 `common/bbrv3/0001-net-tcp-backport-BBRv3-to-android15-6.6.patch`。
- 审查时上游 `main`：`b261b9ed5404280df2fe545f0d7dc07d5852290e`（2026-12-23）。参考仓库运行构建时才克隆上游，本仓库改为固定内置，不再联网追 `main`。
- 上游原始补丁 SHA-256：`b1d39b1469a7cfb4ce800cba6e21526b99985791e981d57c49c5db1b003008b6`（112037 字节，含邮件头）。
- 本目录 [`0001-net-tcp-backport-BBRv3-to-android15-6.6.patch`](0001-net-tcp-backport-BBRv3-to-android15-6.6.patch) 是本地重基线版本：以 ACK `android15-6.6` 提交 `24ed9ed6cd5a870ca1d9053c5df39830c31aa767`（Makefile 6.6.165）的原始 12 个目标文件为基线，应用上游补丁后以 `git diff --full-index` 重新生成。
- 本地补丁 SHA-256：`1169d3970c4c67d12bcf26f18dc203e2d28570e38300ec3ef6ca333c9491d099`（111789 字节，3065 行，纯 `git diff`，无邮件头）。
- 重基线只更新上下文/行号：上游补丁用 GNU patch 应用后的 13 个目标文件与本地补丁干净 `git apply` 的结果逐字节一致。算法代码未做本地改写。
- 补丁头作者 `fatalcoder524`（2026-06-22），标题 *net: tcp: backport BBRv3 to android15-6.6 with Android KABI compliance*；新增 `net/ipv4/tcp_bbr3.c` 2359 行，共 13 个文件 +2670/-14。`tcp_bbr3.c` 声明 `Dual BSD/GPL`，上游 Google BBRv3 代码为 GPLv2/BSD 双许可；其余沿用 Linux 内核 GPL-2.0。不是 AOSP/Google 官方 GKI 补丁。

## 集成行为

`scripts/ci-integrate.sh` 默认启用，均可用参数独立关闭：

- `--no-bbrv3`：不应用补丁、不写 BBRv3 配置；默认启用时会校验补丁 SHA-256、固定 ACK 6.6.165 基线，并用 `git apply` 干净应用，失败即终止，不静默回退 BBRv1。`--no-bbrv3-default` 只编入算法而保留基线默认拥塞控制；默认与参考仓库一致，写入 `CONFIG_TCP_CONG_BBR3=y`、`CONFIG_DEFAULT_BBR3=y`、`CONFIG_DEFAULT_TCP_CONG="bbr3"`。
- `--no-ipset`：不启用 IPSet；默认写入核心、bitmap/hash/list 各类型、`NETFILTER_XT_SET` 以及参考仓库同组的 NAT/LOG/RECENT/REJECT 配套配置。上限默认照搬参考仓库，为 **65534**；`--ipset-max N` 可在 2..65534 范围覆盖，资源敏感时可下调。ACK 6.6 的 `ip_set_net_init()` 在每个 netns 按 `N * sizeof(struct ip_set *)` 调用 `kvcalloc`；arm64 上 65534 约 512 KiB/netns，即使没有任何集合也会预留该指针表。
- `--no-qdisc`：不写入 Qdisc 扩展；默认启用并写入 `NET_SCH_CAKE=y`、`NET_ACT_CONNMARK=y`、`IP_NF_TARGET_TTL=y`、`IP6_NF_TARGET_HL=y`、`IP6_NF_MATCH_HL=y`；FQ、FQ_CODEL、WireGuard 在固定 ACK `gki_defconfig` 本来已是 `=y`，脚本显式固化以防漂移。

IPSet、Qdisc 只增加**内核能力**：不会自动创建 ipset 集合、防火墙规则或挂载 CAKE；内核也不控制 Android 系统选择哪个 qdisc、是否安装 `ipset`/`tc`。

## 运行时核对与限制

- BBRv3 仅控制本机作为发送端的 TCP，不影响远端服务器发起的下载拥塞控制，也不控制转发流量。可查 `/proc/sys/net/ipv4/tcp_available_congestion_control`、`/proc/sys/net/ipv4/tcp_congestion_control`；有 root 时可用 `sysctl -w net.ipv4.tcp_congestion_control=bbr3` 临时选择（仅影响新连接）。
- 第三方 backport 属实验性：上游 Google 定位为研究/广泛测试用途，IETF BBR 草案仍为 Experimental。修改涉及核心 TCP 输入/输出、速率采样、ECN/TLP 恢复和 ABI 字段，不只是新算法文件。必须经 CI 完整编译、产物符号校验与真机弱网/并发/耗电回归后才能当作稳定默认。
- IPSet 需内核编入 + 用户态 `ipset(8)`/兼容 netlink 工具 + iptables/nftables 规则，普通非 root 应用通常无法直接使用。
- Qdisc 需 `tc`/netlink 实际挂到目标网卡出口；CAKE 默认不限速，整形需正确带宽/方向。FQ/FQ_CODEL 等文件已内置不等于正在使用。
- 当前仓库本地环境没有 Linux ARM64 编译链；最终是否可编译由 `.github/workflows/build.yml` 的 CI 构建证明。未进行实机网络性能验证。

## 升级基线时

补丁和应用脚本均绑定 `SUBLEVEL=165`。升级 ACK 后若上下文/API 变化：先从新基线重新应用/审查上游 BBRv3，解决所有冲突和编译问题，重新生成干净 `git diff`，更新本 README、脚本里的 `BBRV3_PATCH_SHA256`、`BBRV3_BASELINE_SUBLEVEL` 以及 CI 配置断言；不要退回带 fuzz 静默应用。
