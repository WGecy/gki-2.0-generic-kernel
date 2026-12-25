# GKI 2.0 通用内核 — 6.6.165

面向 GKI 2.0（android15-6.6、4 KiB 页）Android 设备的单片内核。

- **基线**：AOSP ACK `android15-6.6`，commit `24ed9ed6cd5a870ca1d9053c5df39830c31aa767`（2026-12 tip，Makefile 自带 `SUBLEVEL=165`）。
- **补丁**：`patches/` 共 7 个：vermagic/CRC 绕过、`LOCALVERSION` 版本串、FUSE 属性版本校验（`evict_ctr`）重适配、virtiofs 卸载 UAF 修复、Renesas IRQC 资源泄漏修复、ThinLTO/AutoFDO 整机配置与 ThinLTO static 符号名修正。原 84 个补丁中其余 77 个因新基线已吸收、上游实现已演进或不再需要（例如上游 Makefile 已自带 `6.6.165`）而移除，不再重复携带。BBRv3 则作为可回滚的第三方网络 backport 单独保存在 `third_party/networking/bbrv3/`，按本地 ACK 6.6.165 重基线，见下文说明。
- **版本串**：`6.6.165-android15-8[-后缀]-4k`。`-android15-8` 是 KMI generation，`-4k` 是页大小。
- **发布状态**：已升级到 `6.6.165` 并完成重适配、GitHub Actions 编译及实机只读验证：7 个补丁在固定 ACK tip 上全量 `git am` 通过，宿主 LZ4KD 回归通过（1231 次普通往返 + 400 次 DELTA 往返，0 失败），CI 产出的 `6.6.165-android15-8-Elysia-V2-4k` 已在 Redmi miro（`24122RKC7C`）运行，确认 BakaSU、SUSFS、ADIOS、LZ4KDS+SDDC 生效及 fusebpf v3 符号就绪。完整启动日志仍有厂商驱动警告；Unicode 绕过尚无只读用户态行为测试，长稳/QEMU 回归待专项补做。
  Root 组件可能伪装 `uname -r`；实机真实版本以 `/proc/version` 或 dmesg 的 `Linux version ...` 为准。
  **网络增强（BBRv3/IPSet/Qdisc）是后续新增移植，已做补丁重基线、集成脚本与 CI 断言；本地尚无 ARM64 完整编译/真机网络回归结果，不能把上段历史验证视为包含该新增项。**

## 内核特性

| 特性 | 集成方式 |
| --- | --- |
| BakaSU / KernelSU | 内建 `CONFIG_KSU=y`，SUSFS 开启时走 `KSU_SUSFS`，否则走 tracepoint hook；`CONFIG_KSU_FULL_NAME_FORMAT="%TAG_NAME%-%COMMIT_SHA%@%REPO_NAME%"` 让管理器显示带 `@BakaSU` 的完整驱动版本。 |
| SUSFS | 与 BakaSU Inline Hook 配合，提供路径/符号隐藏及日志等能力。 |
| fusebpf | 为 FUSE lookup revalidate 提供 BPF 挂接，并把部分 `EEXIST` 归一化为 `ENOENT`。 |
| ADIOS | 默认 IO 调度器；`--adios-lock` 可拦截运行时切回 `cpq` 等调度器。 |
| Unicode 绕过 | UTF-8 归一化不再忽略零宽字符，避免用零宽字符绕过路径隐藏。 |
| LZ4KDS + SDDC | 内建私有 `crystal_hybridswap` zram，默认 `lz4kds`；SDDC 对相似页使用 `REF / ALIAS / DELTA` 去重。 |
| BBRv3 | 第三方实验性 backport（13 个文件，新增 `tcp_bbr3.c`）；默认编入并选为 TCP 默认拥塞控制，`--no-bbrv3` 完全跳过，`--no-bbrv3-default` 仅编入不改默认。只影响本机发送端 TCP。 |
| IPSet | 内建核心、bitmap/hash/list 类型与 `NETFILTER_XT_SET` 等；需要 root 用户态工具和规则才实际过滤。默认 `IP_SET_MAX=65534`，与参考仓库一致；可用 `--ipset-max` 下调，`--no-ipset` 跳过。 |
| Qdisc / tc 扩展 | 新增内建 CAKE、connmark action、IPv4 TTL / IPv6 HopLimit 目标与匹配；FQ/FQ_CODEL/WireGuard 基线已有。只编译能力，不自动挂 qdisc；`--no-qdisc` 跳过。 |

### zram 说明

- `third_party/lz4kds/crystal_hybridswap` 源自 [COMICFLY-zram-lz4kds](https://github.com/COMICFLY/COMICFLY-zram-lz4kds) 的 `ce913f7`，已适配 ACK 6.6 并加入本地审计加固，详见 [`third_party/lz4kds/README.md`](third_party/lz4kds/README.md)。
- 驱动仅支持内建 `bool=y`；关闭通用 `CONFIG_ZRAM`，由内建 `zram.ko/zsmalloc.ko` 替代名单避免厂商模块冲突。
- 默认算法 `lz4kds`；`lz4kd` 仍可作为纯普通后端。支持基础 zram0/zram-control/sysfs，但 `ZRAM_MULTI_COMP` 默认关闭，不提供 `recomp_algorithm`/`recompress`，不是完整 drop-in ABI。
- GKI safe mode 不注册 per-memcg hybridswap cftype，避免无回收路径；ZMS 写回需配置 `backing_dev`，默认未启用。后台 ZMS GC 默认仅在外部供电时运行，可用 `zms_gc_on_battery=1` 显式允许电池供电运行。

### 网络增强移植说明

- **BBRv3**：源自 [`WildKernels/kernel_patches`](https://github.com/WildKernels/kernel_patches) 的 `common/bbrv3/0001-net-tcp-backport-BBRv3-to-android15-6.6.patch`，上游 `main` 审查点 `b261b9ed`。本仓库内置的是按 ACK `24ed9ed6` 重基线的干净补丁，构建时不再联网克隆外部补丁；原补丁和本地补丁的 SHA-256、逐字节一致性核对记在 [`third_party/networking/README.md`](third_party/networking/README.md)。脚本校验补丁哈希和 `SUBLEVEL=165`，`git apply` 失败即终止，不再依赖模糊匹配，也不静默回退到 BBRv1。
- **默认行为与风险**：默认启用 BBRv3 并设为默认拥塞控制（等价参考仓库 `use_networking=true` 的 BBR 部分）；它是第三方实验性 backport，改到核心 TCP 代码和字段，不只是新增一个可选模块。稳妥试用可在干净内核树用 `--no-bbrv3-default` 只编入后运行时选择，或用 `--no-bbrv3` 完全跳过。仅在发送端生效：主要影响本机上传、作为服务端等 TCP；不加速远端下载，不控制热点转发。
- **IPSet**：只启用内核已有集合框架、类型和配套 netfilter 选项，不自动创建集合或防火墙规则。上限默认照搬参考仓库为 `CONFIG_IP_SET_MAX=65534`；注意 ACK 6.6 会按上限为每个 netns 用 `kvcalloc` 预留指针表，arm64 上约 512 KiB/netns，即使没有集合也占位。资源敏感时可显式 `--ipset-max 256` 等下调。
- **Qdisc**：只启用内核已有 FQ、FQ_CODEL、CAKE、connmark、TTL/HopLimit、WireGuard 能力。FQ/FQ_CODEL/WireGuard 在固定 ACK 配置中已是 `=y`；新增主要是 CAKE 等。只编译不会改变系统 qdisc，仍需 `tc`/netlink 选择与配置；CAKE 整形还需正确带宽，错误设置可能降吞吐。
- **CIFS 未移植**：本次范围为 BBRv3 / IPSet / Qdisc，`CONFIG_CIFS` 保持基线状态。

## 构建与产物

工具链为 clang/lld 19，`ARCH=arm64 LLVM=1`；CI 在构建期把特性集成到上游 `common/` 工作树，本仓库不提交内核源码树。

- `.github/workflows/build.yml`：可调用构建流程。依次校验输入、运行宿主 LZ4KD 回归、拉取基线并应用 7 个补丁、集成特性（含 BBRv3 补丁与 IPSet/Qdisc 配置）、断言 `olddefconfig` 后 `out/.config` 的 BBRv3 默认算法与网络选项、编译 `Image`、校验 `bbr3_main`/`cake_qdisc_ops`/`ip_set_net_ops`/`act_connmark_ops` 等链接符号及其它产物、打 AnyKernel3 包，并仅上传该可刷包。
- `.github/workflows/kernel-android15-6-6.yml`：手动触发入口，读取 `data/android15/6.6.json` 生成矩阵。输入 `ksu_branch`、`susfs_branch`、`adios_lock`（`off|cpq|all`）、`custom_suffix`、`build_time` 均先经白名单校验。
- Actions artifact：仅 `android15-6.6.165-2026-12-AnyKernel3.zip`，通过 `upload-artifact@v7` 的 `archive: false` 原始单文件直传，下载得到的 zip 本身就是可刷入的 AnyKernel3 包，不再额外套归档，也不再上传 `kernel-6.6.165-2026-12-android15.zip` 全套文件。`Image`、`kernel.release`、`build-info.txt` 只在构建机生成，用于校验与排障，不随 artifact 发布。
- 本地脚本：`scripts/build.sh` 封装 `Image` 编译，`pack-boot.sh <stock boot.img> <Image> <out.img>` 用于重打包；日常发布以 CI 产物为准。
- AutoFDO profile 必须用绝对路径；LTO+AutoFDO 并行峰值内存约 15 GB，OOM 时降低 `-j`。

### AnyKernel3

`third_party/AnyKernel3` 已清理上游品牌。刷入前只校验**当前运行内核**是否符合 `6.6.*-android15-*4k*` 的 KMI/页大小，**不再校验 Android 用户态版本**（`supported.versions` 留空），因此 HyperOS/Android 大版本升级后只要 GKI KMI 匹配仍可刷入。真机长稳前请保留 stock boot 备份。

## 集成脚本

BakaSU 管理器主页的版本信息直接显示内核的 `KSU_VERSION_FULL`，管理器不会自行追加项目名。BakaSU `kernel/Kconfig` 的 `KSU_FULL_NAME_FORMAT` 说明该值在管理器 Version 中显示，支持 `%TAG_NAME%`、`%COMMIT_SHA%`、`%REPO_NAME%`、`%BRANCH_NAME%`、`%KSU_VERSION%`；`kernel/Kbuild` 将 `%REPO_NAME%` 固定为 `BakaSU`。上游默认格式 `%TAG_NAME%-%COMMIT_SHA%` 只产生 `v1.0.0-7b2d0aae`；本仓库现显式设置 `%TAG_NAME%-%COMMIT_SHA%@%REPO_NAME%`，因此下次构建的管理器版本应为 `v1.0.0-7b2d0aae@BakaSU`（当前 BakaSU main 提交 `7b2d0aae`、版本码 `35351` 为例）。该设置只影响显示串，不改变驱动版本码或 UAPI；此前 LKM 若显示 `@BakaSU`，应是该 LKM 的构建采用了品牌化自定义格式；当前检查到的 BakaSU 上游默认值本身不带后缀。

`scripts/ci-integrate.sh` 按 BakaSU → fusebpf → SUSFS → ADIOS → Unicode → LZ4KDS+SDDC → 网络增强(BBRv3 补丁；IPSet/Qdisc 配置在 defconfig 阶段写入) → defconfig 执行；补丁失败即停并保留 rejects，各阶段用源码标记和最终配置/产物断言防静默降级。网络开关默认全开，可独立用 `--no-bbrv3`、`--no-bbrv3-default`、`--no-ipset`、`--no-qdisc` 控制；`--ipset-max N` 设置 2..65534 的集合上限（默认 65534，与参考仓库一致）。

脚本会记录首次开关组合到 `$GKI_ROOT/.ci-integrate.state`：同一组合可重跑，切换 `--no-*` 需要全新内核树。`--no-lz4kds`（兼容 `--no-lz4kd`）仅在干净树跳过私有驱动。旧 `third_party/lz4kd/` 与用户态切换模块已移除；历史提交 `fb7cbf2` 仅作归档，不建议作为生产回退。

## 注意

- 私有 zram 与 hybridswap 策略属实验性功能；CI 通过不等于长期稳定性。
- BBRv3 是来自第三方社区回移的实验性算法（IETF 草案状态仍为 Experimental），涉及核心 TCP 行为与部分结构字段；首次带网络增强的构建仍需观察 Actions 编译结果，刷入前备份 stock boot，KMI/模块稳定性与弱网吞吐、时延、公平性、功耗必须实机验证。IPSet/Qdisc 的编译支持不等于已配置生效。
- 通用补丁绕过 vermagic/CRC 以加载厂商模块，存在 KMI 不匹配风险；不应视为官方 GKI 认证。
- KernelSU/SUSFS 等第三方组件请遵守各自许可；内核源码主要为 GPL-2.0，见 [LICENSE](LICENSE)。
