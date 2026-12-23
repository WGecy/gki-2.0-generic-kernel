# LZ4KDS + SDDC — 内建于 GKI 6.6.158 的 crystal_hybridswap zram 驱动

本目录把 [COMICFLY/COMICFLY-zram-lz4kds](https://github.com/COMICFLY/COMICFLY-zram-lz4kds) 的
`drivers/crystal_hybridswap/`（原目标 Linux 6.1 GKI）迁移到本项目的 Android 15 GKI 6.6.158，
取代旧版 `crypto/lz4kd` + 通用 ACK zram 的 LZ4KD-only 方案。新方案开机默认压缩算法为 **`lz4kds`**，
同时启用 **SDDC** 跨页相似性去重（`REF / ALIAS / DELTA`）。

> **验证状态（重要）**：驱动已在 GitHub Actions 上针对 ACK 6.6.158 + 本项目 84 个补丁 + 完整集成脚本用 clang-19 完整编译并产出可刷 `Image`（run [51304673292](https://github.com/WGecy/gki-2.0-generic-kernel/actions/runs/51304673292)）；
> 并用该 `Image` 在 QEMU aarch64 `virt` 上真正启动，验证了内建初始化、默认 `[lz4kds]`、SDDC `REF/ALIAS/DELTA` 转换与 ALIAS/DELTA 精确读回（run [51311219942](https://github.com/WGecy/gki-2.0-generic-kernel/actions/runs/51311219942)）。
> **尚未刷入 GKI 2.0 真机**：真实 OEM first-stage init/厂商模块加载、开机 zram swap 建立、长时间压力下的稳定性需在目标设备上最终确认。
> 原参考项目 README 所述的真机数据（6.1、9.15 GB → 2.41 GB 等）属于上游 6.1 LKM 版本，不是本 6.6 内建移植的实测结论；QEMU 的合成负载也不是真机收益数据。

## 上游来源与授权

- 仓库：<https://github.com/COMICFLY/COMICFLY-zram-lz4kds>
- 固定提交：`ce913f7a553169f1bf5eaa301bcb59001ee5305b`（`main`，2026-12-23 拉取）
- 本目录 `crystal_hybridswap/` 为该提交 `drivers/crystal_hybridswap/` 的完整源码副本（保留 `sddc/DESIGN.md` 与 KUnit 测试源码），
  `include/linux/crystal_hybridswap.h` 为 `include/linux/` 同名文件，`LICENSE` 与 `UPSTREAM-README.md` 原样保留。
- 相对上游的唯一源码改动见下节“6.6 迁移改动”；`sddc/` 下 SDDC 与 LZ4KD 编解码源码逐字节未改。
- 授权：上游驱动源码遵循 GPL-2.0（`LICENSE` / 各文件 SPDX / `MODULE_LICENSE("GPL")`）。上游 README 提及的
  Huawei LZ4KD 版权与许可声明随源码保留，再次分发前请自行核对。

## 参考实现的形态（为什么不是 crypto 算法）

参考项目不是只提供一块 `crypto_alg`，而是一整个替换通用 zram 的私有驱动 `zram.o`（源码目录名 `crystal_hybridswap`）：

| 文件 | 作用 |
| --- | --- |
| `zcomp.c` / `zcomp.h` | 私有压缩前端；`backends[]` 暴露 `lz4kd` 与 `lz4kds`，用 `backend_ops` 扩展普通/delta 压缩与借出式解码；其他算法仍走内核 Crypto API |
| `sddc/crystal_sddc.c` / `.h` | SDDC 管理器：候选发现、哈希索引、不可变引用 `REF`、精确别名 `ALIAS`、`DELTA` 线格式提交/解码、ZMS 原生写回、`sddc_stat` 统计；包含上游已修复的 6.1 XArray `XA_ZERO_ENTRY` 处理 |
| `sddc/crystal_sddc_codec.c` / `.h` | 私有 LZ4KD codec 封装：4 KiB 普通编码、8 KiB ref+current delta window 的 delta 编解码 |
| `sddc/lz4kd/*` | LZ4KD 普通/ delta 编解码器（`lz4kd_encode.c`、`lz4kd_encode_delta.c`、`lz4kd_decode.c` 等） |
| `zram_drv.c` / `zram_drv.h` | 私有 zram 数据面：兼容上游 zram0/zram-control/sysfs（`comp_algorithm`、`recomp_algorithm`、`mm_stat`、`mem_limit` 等）并接入 SDDC 的读写/释放/重压缩/写回路径，新增 `sddc_stat` 等节点 |
| `zms.c` / `zms.h` | Crystal ZMS：存放在 RAM 中的元数据 + 写回后端设备时的紧凑打包（ZRAM 写回数据面） |
| `core.c` / `memcg.c` / `param.c` / `pressure.c` / `stats.c` / `zram_bridge.c` | 参考项目的 hybridswap 框架：memcg 策略、压力通知、自动/手动写回、统计与参数；内建后同样被编译，未使用的用户态接口保持参考实现默认值 |

算法要点（与 `sddc/DESIGN.md` 一致）：

- 默认 `lz4kds`：普通存储走 LZ4KD 4 KiB 压缩；SDDC 观察到可受益对象时，普通流可按 24 字节 SDDC 头 + LZ4KD delta 负载存为 `DELTA`。
- `REF` 保存一份不可变普通流（以槽位句柄转移所有权，不复制物理对象）；`ALIAS` 与引用完全相同的槽指向该 `REF`（零负载）；`DELTA` 存相对 `REF` 的增量。
- `lz4kd`（无 s 后缀）在参考实现中是纯 LZ4KD 普通后端，delta ops 为 NULL，不参与 SDDC 去重；只有 `lz4kds` 支持 SDDC。
- SDDC `DELTA` 目标必须严格落到更小的 zsmalloc size class 才提交；所有转换都是机会式的，失败只回退普通压缩，不使 zram store 失败。
- 该驱动**不注册** `lz4kd`/`lz4kds` 到全局 Crypto API，`/proc/crypto` 不会出现它们；通过 `/sys/block/zram0/comp_algorithm` 可见 `[lz4kds]`。
- 旧的 `crypto/lz4kd`（compression/scomp `lz4kd`）、`CONFIG_LZ4KD`、`crypto/lz4kd/lz4kd_crypto.c` 与通用 `drivers/block/zram` 在本方案中均不再使用。

## 6.6 迁移改动

### 1. 源码适配：`zram_drv.c` 的 `check_charging_state()`

参考源码在 `zram_drv.c` 开头只有 `#if LINUX_VERSION_CODE < KERNEL_VERSION(6, 5, 0)` 时才定义 `static inline bool check_charging_state(void) { return true; }`，
较新分支假定内核/厂商提供该符号。实际在 AOSP ACK 6.6（含本基线 6.6.158）中，`check_charging_state` 在头文件与实现中都不存在；
在 6.6 上编译会得到：

```text
drivers/block/crystal_hybridswap/zram_drv.c:1353:7: error: call to undeclared function 'check_charging_state'
```

迁移后去掉版本上限判断，泛型 6.6 始终使用恒 `true` 的兼容桩（见 `zram_drv.c` 中 `6.6 migration` 注释）；
ZMS GC 的挂起保护仍由紧邻的 `crystal_hybridswap_system_sleeping()` 负责，不改变 SDDC/LZ4KD 行为。这是唯一需要修改驱动源码的编译/链接阻断点。

### 2. 6.6 API 分支核对（无需改动，已编译验证）

参考代码本身就带有部分 6.4/6.5+ 条件分支，但原项目 CI 只构建 6.1，这些分支未在其上游验证。本次在 6.6.158 上实测编译到的路径：

- `zram_drv.c`：`LINUX_VERSION_CODE >= 6.5` 的 `blkdev_get_by_dev(dev, BLK_OPEN_READ | BLK_OPEN_WRITE, zram, NULL)`、`blkdev_put(bdev, zram)`、
  `zram_open(struct gendisk *, blk_mode_t)`、`filp_open_block()`、`.submit_bio`（不再提供 `.rw_page`）；
- `zms.c`：`percpu_counter_init_many()/destroy_many()` 在 `>=6.5` 使用内核原生实现；
- `zram_drv.c` / `crystal_hybridswap_internal.h`：`>=6.4` 的 `struct class` const 限定与 `zs_lookup_class_index()` 原生路径。

模块方式（`CONFIG_CRYSTAL_HYBRIDSWAP=m`，对象文件与代码生成目标和内建相同）先逐文件编译并链接为 `zram.ko`，零编译错误；
随后最终内建配置（`=y`，`CONFIG_ZRAM` 关闭）完整编译 `vmlinux`/`Image`，`Image` 在 QEMU `virt` 上启动并实际跑通 LZ4KDS + SDDC。
上述路径均在 6.6.158 目标树（ACK 6.6 + 本项目稳定补丁）上由 clang-19 编译；`check_charging_state` 的错误只在 6.6 出现，修复后内建完整链接无未定义符号。

### 3. 集成形态：由外挂 6.1 LKM 改为 6.6 内建私有 zram

参考项目以 `zram.ko` 模块替换厂商模块；本项目只发布内建 `Image`（AnyKernel3 只打包 Image），因此：

1. `scripts/ci-integrate.sh` 的 `stage_lz4kds` 把 `crystal_hybridswap/` 整目录放到内核 `drivers/block/crystal_hybridswap/`，
   头文件放到 `include/linux/crystal_hybridswap.h`，并在 `drivers/block/Kconfig`、`drivers/block/Makefile` 挂接（幂等）。
2. `stage_defconfig` 关闭通用 `CONFIG_ZRAM`（Kconfig 要求 `depends on ZRAM=n`，二者都注册 zram 设备/控制节点），
   打开 `CONFIG_CRYSTAL_HYBRIDSWAP=y`、`CONFIG_ZSMALLOC=y` 及 SDDC 选项，默认算法字符串设为 `lz4kds`。
3. 由于通用 `CONFIG_ZRAM` 被关闭，原 `third_party/lz4kd` 的静默替代补丁已按新形态迁移为 `lz4kds-builtin-modules.patch`：
   `builtin_module_shadowed()` 中 `zram` 条目条件改为 `IS_BUILTIN(CONFIG_ZRAM) || IS_BUILTIN(CONFIG_CRYSTAL_HYBRIDSWAP)`；
   `zsmalloc.ko`/`lzo`/`lzo_rle` 仍按各自内建配置匹配。这样厂商 first-stage init 请求 `zram.ko` 时返回成功（`err==0`）但不加载外部模块，
   实际使用内建的 Crystal zram，避免外部厂商 `zram.ko` 与内建驱动冲突或 init 中止卡第一屏。
4. 不启用 `CRYSTAL_HYBRIDSWAP_ZRAM_LOCK_DEF_COMP`（与参考 Kconfig 默认一致），默认算法由内建 `default_compressor` 决定，后续 sysfs 写入保留内核正常语义；
   不启用 `CRYSTAL_HYBRIDSWAP_ZRAM_PIN_SIZE` 等实验选项。
5. 原 `third_party/lz4kd`、`scripts/build-lz4kd-module.py`、`.github/workflows/lz4kd-module.yml` 已删除：它们用于“只内建算法、仍用厂商 zram 模块”的旧形态，
   不适用于替换为 Crystal 私有 zram 的结构，也不需要用户态切换模块。

### 4. 保留未改的参考算法行为

- SDDC 对 `XA_ZERO_ENTRY` 的处理（参考仓库已修复的 4 处安装/释放/发布点）原样保留；
- 6.1 的 XArray 语义在 6.6 仍需同样防御，本迁移未改 `sddc/crystal_sddc.c`；
- 写回 ZMS 的原生 `DELTA`/`ALIAS` 支持由 `CONFIG_CRYSTAL_HYBRIDSWAP_SDDC_ZMS_NATIVE=y` 启用（参考默认），即使不配置 `backing_dev` 也只影响未使用的写回路径；
- LZ4KD NEON 源码按上游 `Makefile` 未启用内核态 NEON（对齐原版模块，避免 FPSIMD 冲突），仅编译标量编码/解码与 delta 路径；
- KUnit 测试源码 `sddc/crystal_sddc_codec_test.c` 随目录保留，参考 Kconfig 默认 `CRYSTAL_HYBRIDSWAP_SDDC_KUNIT_TEST=n`，本集成未启用、未执行。

## 最终 defconfig 配置（LZ4KDS 启用时）

```text
# CONFIG_ZRAM is not set
CONFIG_CRYPTO_LZO=y
CONFIG_ZSMALLOC=y
CONFIG_ARM64_4K_PAGES=y                      # GKI 基线，SDDC_LZ4KD 8 KiB window 前提
CONFIG_CRYSTAL_HYBRIDSWAP=y
CONFIG_CRYSTAL_HYBRIDSWAP_ZRAM_WRITEBACK=y
CONFIG_CRYSTAL_HYBRIDSWAP_ZRAM_TRACK_ENTRY_ACTIME=y
CONFIG_CRYSTAL_HYBRIDSWAP_SDDC=y
CONFIG_CRYSTAL_HYBRIDSWAP_SDDC_LZ4KD=y
CONFIG_CRYSTAL_HYBRIDSWAP_SDDC_ZMS_NATIVE=y
CONFIG_CRYSTAL_HYBRIDSWAP_ZRAM_DEF_COMP="lz4kds"
```

其余 `CRYSTAL_HYBRIDSWAP_*` 取参考 Kconfig 默认值（如 `ERM_AVAIL_BUFFER_DEFAULT_ON=y`、`LEGACY_EMPTY_APIS=n`、`LEGACY_SWAPD_MEMCGS_PARAM=n`、`ZRAM_MULTI_COMP=n`、`ZRAM_MEMORY_TRACKING=n`）。
`modules.bzl` 中 `drivers/block/zram/zram.ko` 与 `mm/zsmalloc.ko` 条目由脚本移除（二者均不再作为模块产出）。

## 集成与校验流程

```bash
# 仓库根目录，已准备 GKI_ROOT/common（ACK 基线 + patches/*.patch）
bash scripts/ci-integrate.sh --gki-root "$GKI_ROOT"
# 等价地，日常只需：
#   --no-lz4kds 跳过本驱动（兼容旧参数名 --no-lz4kd）
```

`stage_lz4kds` 会校验：驱动目录/头文件/补丁存在，拷贝后 Kconfig/Makefile 挂接，且以下标记存在，缺任一直接失败：

- `crystal_hybridswap/Kconfig` 的 `CRYSTAL_HYBRIDSWAP_SDDC_LZ4KD` / `SDDC_ZMS_NATIVE`；
- `Makefile` 的 `sddc/lz4kd/lz4kd_encode_delta.o`、`sddc/crystal_sddc.o`；
- `zcomp.c` 的 `lz4kds_backend_compress_delta`、`"lz4kds"`；
- `sddc/crystal_sddc.c` 的 `crystal_sddc_create`、`CRYSTAL_SDDC_DELTA`；LZ4KD delta 编解码函数；
- `zram_drv.c` 的 `CONFIG_CRYSTAL_HYBRIDSWAP_ZRAM_DEF_COMP` 与 6.6 `check_charging_state` 兼容桩；
- `kernel/module/main.c` 的 `builtin_module_shadowed`、加载分支、日志串及覆盖 `CONFIG_CRYSTAL_HYBRIDSWAP` 的 `zram` 条件。

`.github/workflows/build.yml` 在生成 `.config` 后额外断言全部 `CONFIG_CRYSTAL_HYBRIDSWAP*`、`# CONFIG_ZRAM is not set`、`CONFIG_ZSMALLOC` 非 `=m`、
`CONFIG_ARM64_4K_PAGES=y`、默认算法串恰为 `lz4kds`；构建 `Image` 后断言 `vmlinux` 含：

- `crystal_hybridswap_signal_pressure`（驱动导出入口）；`crystal_sddc_create`（SDDC）；`crystal_lz4kd_encode_delta` / `crystal_lz4kd_decode_delta`（LZ4KD delta）；
- `zram data plane compatibility framework initialized` 初始化日志串；
- `module %s: using built-in implementation, skipping external module` 静默替代日志串。

### 已完成的构建验证

| 阶段 | 结果 |
| --- | --- |
| 模块方式编译（`CONFIG_CRYSTAL_HYBRIDSWAP=m`，ACK 基线 448c303，clang-19，arm64） | 14 个对象 + `zram.o`/`zram.ko` 链接，`BUILD_OK`，无编译错误/警告；该步未生成 `Module.symvers`，modpost 未定义符号警告属外挂模块缺基线 symvers，最终以内建完整链接为准 |
| 内建完整构建（`=y`，ACK 6.6.158 + 84 patches + BakaSU/fusebpf/SUSFS/ADIOS/Unicode/LZ4KDS+SDDC，clang-19/LTO+AutoFDO） | **成功**：run [51304673292](https://github.com/WGecy/gki-2.0-generic-kernel/actions/runs/51304673292)，`kernel.release = 6.6.158-android15-8-4k`，`Image` 45 MiB，AnyKernel3 artifact 约 47.9 MB；`剩余 =m 配置项: 17`；defconfig 与产物符号/字符串断言全部通过 |
| QEMU aarch64 `virt`（TCG，2 vCPU/2 GiB）启动上面构建的**同一 `Image`**，Alpine 3.25.1 initramfs | **成功**：run [51311219942](https://github.com/WGecy/gki-2.0-generic-kernel/actions/runs/51311219942)，`QEMU_SMOKE_PASS`。`uname` 为 `6.6.158-android15-8-4k #1 SMP PREEMPT ... aarch64`；dmesg 有 `zram: Added device: zram0` 与 `crystal_hybridswap: zram data plane compatibility framework initialized`；`comp_algorithm` 为 `lzo lzo-rle lz4 lz4kd [lz4kds] deflate zstd` |


QEMU 冒烟的具体负载与结果（合成微基准，仅证明 6.6 数据通路正确，不代表真机压缩率）：

1. 对 `/sys/block/zram0/disksize` 写 `134217728`（128 MiB），`mm_stat` 正常输出；
2. 生成 64 个 4 KiB 随机内容页写入裸 `/dev/zram0`：slot 0 为基准随机页；slot 1..15 为基准页的逐字节相同副本；
   slot 16..47 为基准页各自随机改写 8 字节的近似页；slot 48..63 为独立随机页；
3. SDDC 异步观察完成：`enabled: 1`、`queued: 64`、`observed: 64`、`pending: 0`、`indexed: 17`、`refs: 1`、`ref_bytes: 4096`、
   `aliases: 15`、`alias_hits: 15`、`deltas: 32`、`delta_hits: 32`、`delta_bytes: 1776`、`delta_matches: 32`、`delta_proof_failures: 0`、
   `saved_bytes: 190736`、`saved_bytes_total: 190736`、`conversion_failures: 0`、`decode_failures: 0`、`flatten_failures: 0`、`limit_rejects: 0`；
4. 从块设备读回并 `cmp`：slot 7 的 ALIAS 与基准页逐字节一致（`ALIAS_READBACK_OK`）；slot 16、20、31、47 的 DELTA 各自与写入的改写页逐字节一致（`DELTA_READBACK_OK`）；
5. 读后统计保持 `refs=1 aliases=15 deltas=32` 且 `conversion_failures=0 decode_failures=0`，脚本输出 `QEMU_SMOKE_RESULT fail=0` / `QEMU_SMOKE_PASS` 并正常 `reboot: Power down`。

该测试同时证明普通 LZ4KD 编码、SDDC 引用提升、精确别名提交（不保留目标载荷）、LZ4KD delta 编码/解码与槽位读路径在 6.6 内建驱动上协同工作。
QEMU 测试的 initramfs/驱动脚本是临时 CI 验证设施，不随仓库交付；真机仍按下一节检查。
## 上机后确认（待真机执行）

```sh
# 版本与模块：不应再有厂商 zram.ko/zsmalloc.ko 生效；dmesg 应出现
#   crystal_hybridswap 初始化日志 / module zram: using built-in implementation, skipping external module
uname -r
grep -E 'zram|zsmalloc|lz4kds' /proc/modules || true
dmesg | grep -Ei 'crystal|hybridswap|built-in implementation|zram' | tail -40

# 默认算法应为 [lz4kds]（不是 lz4kd、不是 lzo-rle/lz4）
cat /sys/block/zram0/comp_algorithm
cat /sys/block/zram0/mm_stat
cat /proc/swaps

# SDDC 统计：conversion_failures / decode_failures 应保持 0（或极少且不增长），
# refs/aliases/deltas/saved_bytes_total 在持续使用后应体现去重收益
cat /sys/block/zram0/sddc_stat
```

若 `[lz4kds]` 未生效或 `decode_failures` 增长，请保留完整 `dmesg`、`sddc_stat`、`mm_stat` 与复现负载；不要仅依据上游 6.1 数据宣称已在本移植上验证。

## 更新上游源码

1. 用新的上游 `drivers/crystal_hybridswap/` 覆盖本目录 `crystal_hybridswap/`，同步 `include/linux/crystal_hybridswap.h`、`LICENSE`、`UPSTREAM-README.md`，更新本文件固定提交号；
2. 重新应用 `zram_drv.c` 的 `check_charging_state()` 6.6 兼容桩（确认新上游是否已自行兼容 6.6）；
3. 若上游改动了 XArray / zcomp backend_ops / sysfs 名称，运行 `.github/workflows/build.yml` 的完整构建并按输出更新 `scripts/ci-integrate.sh` 的校验标记；
4. `lz4kds-builtin-modules.patch` 只在 `kernel/module/main.c` 上下文随 ACK 稳定补丁变化时需要重生成。
