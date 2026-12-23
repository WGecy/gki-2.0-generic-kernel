# GKI 2.0 通用内核 — 6.6.158

面向 GKI 2.0（android15-6.6，内核 6.6）设备的通用内核。

- **基线**：AOSP ACK `android15-6.6` 分支 tip（commit `448c303366032107c46d39006c8127a5ca967a26`）
- **形态**：单片内核（monolithic）。`arch/arm64/configs/gki_defconfig` 中 81 项 `=m` 改为 `=y`；
  LZ4KDS 集成再关闭通用 `CONFIG_ZRAM` 并把 `ZSMALLOC` 改为内建 `=y`，最终仅剩 17 项 KUNIT/测试相关 `=m`（CI 日志：`剩余 =m 配置项: 17`）
- **补丁**：共 **84 个**（`patches/`）
  - **3 个通用补丁**
    1. `kernel/module/version.c` — vermagic / 符号 CRC 校验绕过（`same_magic()`、`check_version()` 恒返回 1）
    2. `arch/arm64/configs/gki_defconfig` — `CONFIG_LOCALVERSION="-android15-8-4k"`，关闭 `LOCALVERSION_AUTO`
    3. `Makefile` — `SUBLEVEL = 158`
  - **1 个单片/LTO 配置补丁**：`0083-arm64-gki_defconfig-align-monolithic-image-with-Haru.patch`
  - **1 个 LTO 符号名补丁**：`0084-lto-keep-plain-symbol-names-for-statics-internalized.patch`
    — 给被 ThinLTO 内部化改名的 9 处文件级 `static` 加 `__used`，恢复 vmlinux 中的普通符号名
  - **79 条 stable 回补**：从上游 stable `v6.6.143..v6.6.157` 中挑选的修复
    （f2fs 16 · clk/qcom 15 · fuse 13 · GIC-v3-ITS 4 · erofs 3 · arm64 3 · selinux 2 · overlayfs 2 · 其余各 1）
- **版本串**：形如 `6.6.<SUBLEVEL>-android15-8[-<可选后缀>]-4k`（`uname -r`）。`-android15-8`
  对应 KMI（`BRANCH=android15-6.6` 的 `KMI_GENERATION=8`），`-4k` 是页大小；可选后缀默认为空，
  即默认版本串为 `6.6.158-android15-8-4k`
- **状态**：既有 GKI 2.0 基线已在真机开机验证；LZ4KDS + SDDC 在提交 `890de12` 上通过过 CI 6.6.158 构建和 QEMU aarch64 冒烟。本地审计加固后的代码已在 GitHub Actions run [51333190627](https://github.com/WGecy/gki-2.0-generic-kernel/actions/runs/51333190627)（`d1fbe7e`）通过 clang-19 完整构建、配置/符号断言、宿主 codec 回归和 AnyKernel3 打包；**加固后的 QEMU aarch64 与真机长稳尚未重跑**（详见 [`third_party/lz4kds/README.md`](third_party/lz4kds/README.md)）
- **LZ4KDS + SDDC zram 驱动**：由 `third_party/lz4kds/` 引入 [COMICFLY/COMICFLY-zram-lz4kds](https://github.com/COMICFLY/COMICFLY-zram-lz4kds)（固定提交 `ce913f7a553169f1bf5eaa301bcb59001ee5305b`）的 `crystal_hybridswap` 实现，并从其原目标 6.1 GKI 迁移到 6.6.158。
  - **形态**：`drivers/block/crystal_hybridswap/` 是参考项目自带的私有 zram 驱动，由 `CONFIG_CRYSTAL_HYBRIDSWAP=y` 内建进 `Image` 并**关闭通用 `CONFIG_ZRAM`**（二者互斥；`CONFIG_ZSMALLOC=y` 内建）。它注册 `/dev/zram*`、zram-control 和基础 sysfs，但仅支持内建 `bool`；默认 `ZRAM_MULTI_COMP=n`，不提供通用 6.6 zram 的 `recomp_algorithm`/`recompress` 节点。依赖这些节点的用户态脚本不兼容；若需要完整重压缩 ABI，必须先修复并压测相关路径后显式启用。
  - **算法**：默认 `CONFIG_CRYSTAL_HYBRIDSWAP_ZRAM_DEF_COMP="lz4kds"`。驱动不注册全局 Crypto API，而是在私有 zcomp `backend_ops` 中提供 `lz4kds`（LZ4KD 普通编码 + delta 编码，支持 SDDC）与 `lz4kd`（纯普通编码，无 delta）；`CONFIG_CRYSTAL_HYBRIDSWAP_SDDC=y` 开启 SDDC 跨页去重（`REF / ALIAS / DELTA`），`CONFIG_CRYSTAL_HYBRIDSWAP_SDDC_LZ4KD=y` 提供 LZ4KD delta codec，`CONFIG_CRYSTAL_HYBRIDSWAP_SDDC_ZMS_NATIVE=y` 保留写回 ZMS 的原生 DELTA/ALIAS 线格式。
  - **启动兼容**：[`lz4kds-builtin-modules.patch`](third_party/lz4kds/lz4kds-builtin-modules.patch) 修改 `kernel/module/main.c` 的静默替代名单，当 `CONFIG_CRYSTAL_HYBRIDSWAP`（或 `CONFIG_ZRAM`）内建时，厂商 first-stage init 对 `zram.ko`、`zsmalloc.ko`、`lzo`/`lzo_rle` 的加载请求返回成功但不加载外部模块，避免卡第一屏；显式 `module_blacklist=` 语义不变。
  - **6.6 迁移**：参考仓库面向 `android14-6.1`，已适配 6.6 ACK：泛型 6.6 不提供厂商私有 `check_charging_state()`，改用 ACK 导出的 `power_supply_is_system_supplied()` 门控 ZMS 后台 GC：电池供电默认关闭，root 可设模块参数 `zms_gc_on_battery=1` 允许；挂起仍由 `crystal_hybridswap_system_sleeping()` 拦截；`>=6.5` 的 `blkdev_get_by_dev`/`blkdev_put`/`zram_open`、`>=6.4` 的 `struct class` const 等分支按 6.6 真实 API 编译验证。审计后还在本地修复了 SDDC 引用存活、页哈希/delta proof 完整性、LZ4KD 小 offset 重叠拷贝 UB、GKI memcg 条目永久泄漏、ZMS 容量/代际校验与忙等、GC 续跑/丢唤醒、自动写回错误掩盖/重复记账、zram 初始化失败空指针、native huge 统计和 sysfs 输入截断等问题。加固后的代码已通过上述 CI 完整构建；完整清单见 [`third_party/lz4kds/README.md`](third_party/lz4kds/README.md)。
  - **取代旧方案**：原 `third_party/lz4kd/`（`crypto/lz4kd` 仅普通 LZ4KD、无 SDDC）及 KernelSU 切换模块已移除；需要旧版可回退到 Git 历史提交 `fb7cbf2`。`--no-lz4kds`（兼容旧名 `--no-lz4kd`）只支持在干净内核树上跳过本驱动；同一内核树重跑只允许开关组合一致，脚本用 `.ci-integrate.state` 记录并拒绝切换，不会假称已回滚。旧版开机后 `swapoff → reset → swapon` 的切换模块也不适合作为生产回退机制。
  - **验证结果与边界**：提交 `890de12` 在 GitHub Actions 用 clang-19 对 6.6.158 完整构建（以下 QEMU 记录属于加固前版本）并做配置/符号校验（run [51304673292](https://github.com/WGecy/gki-2.0-generic-kernel/actions/runs/51304673292)，`Image` 45 MiB / AnyKernel3 artifact 可用）。随后用该 `Image` 在 QEMU aarch64 `virt` 真正启动（run [51311219942](https://github.com/WGecy/gki-2.0-generic-kernel/actions/runs/51311219942)）：6.6.158 内核正常初始化内建驱动，`comp_algorithm` 显示 `[lz4kds]`，64 页合成负载触发 `refs=1 / aliases=15 / deltas=32`、`saved_bytes=190736`、`conversion_failures=0`、`decode_failures=0`，ALIAS 与多个 DELTA 槽读回逐字节一致。**尚未在 GKI 2.0 真机刷入**：真实 OEM first-stage init/厂商模块加载、开机 swap 与长时间稳定性需上机确认，QEMU 数据不代表真机收益。**本地加固后**的提交 `d1fbe7e` 已在 run [51333190627](https://github.com/WGecy/gki-2.0-generic-kernel/actions/runs/51333190627) 完整构建并打包成功，宿主回归 `ordinary_roundtrips=1231 delta_roundtrips=400 failures=0`；加固后的 QEMU/真机压力测试仍待执行。详见第三方目录 README。

## 通用补丁 1：vermagic / CRC 绕过做什么

`kernel/module/version.c` 中 `same_magic()` 与 `check_version()` 恒返回 1。GKI 设备的 vendor 模块
（`/vendor_dlkm`、`/system_dlkm`）在厂商的内核二进制上编译，其 vermagic（形如
`6.6.<x>-android15-8-g<commit>-ab<salt>-4k`）与本内核不一致；`CONFIG_MODVERSIONS=y` 还会比对符号 CRC。
不改内核就无法加载它们。该补丁显式放弃这两项校验。

## 构建选项

开启：`LTO`、`LTO_CLANG`、`LTO_CLANG_THIN`、`AUTOFDO_CLANG`、`CFI_PERMISSIVE`、`IDLE_PAGE_TRACKING`、
`TRANSPARENT_HUGEPAGE_ALWAYS`、`TMPFS_POSIX_ACL`、`TMPFS_XATTR`、`RCU_NOCB_CPU_DEFAULT_ALL`、
`TASKS_TRACE_RCU_READ_MB`、`PCIEASPM_POWER_SUPERSAVE`、`WQ_POWER_EFFICIENT_DEFAULT`。

关闭：`LTO_NONE`、`TRANSPARENT_HUGEPAGE_MADVISE`、`PCIEASPM_DEFAULT`。

## 构建

工具链：系统 clang 19 + lld 19（`/usr/lib/llvm-19/bin` 与 `$GKI_ROOT/tools/lld19/usr/bin` 前置到 `PATH`）；`ARCH=arm64 LLVM=1`。

```bash
. env.sh
make O=out ARCH=arm64 LLVM=1 \
     KCFLAGS=-D__ANDROID_COMMON_KERNEL__ \
     HOSTCFLAGS="-I$GKI_ROOT/hosttools/root/usr/include" gki_defconfig
make O=out ARCH=arm64 LLVM=1 \
     KCFLAGS=-D__ANDROID_COMMON_KERNEL__ \
     HOSTCFLAGS="-I$GKI_ROOT/hosttools/root/usr/include" \
     CLANG_AUTOFDO_PROFILE=$GKI_ROOT/common/android/gki/aarch64/afdo/kernel.afdo \
     -j$(nproc) Image
```

默认版本串取 `gki_defconfig` 的 `CONFIG_LOCALVERSION="-android15-8-4k"`；需要自定义后缀时，可在
`gki_defconfig` 改 `CONFIG_LOCALVERSION`，或在上面两条 `make` 命令后追加 `LOCALVERSION=<后缀>`
（例如 `LOCALVERSION=-android15-8-custom-4k`）覆盖。

- AutoFDO profile 必须用**绝对路径**：`O=out` 下编译器 cwd 是 `out/`，相对路径会报
  `clang: error: no such file or directory`。profile 位于树内
  `common/android/gki/aarch64/afdo/kernel.afdo`（4.16MB）。
- LTO+AutoFDO 并行峰值内存约 15GB，默认 `-j$(nproc)`；仅在 OOM 时用 `JOBS=N` 降并行。

完整步骤见 `scripts/README-build.md`；`scripts/build.sh` 封装了 `Image` 编译。

## 打包

```bash
pack-boot.sh <stock boot.img> <Image> <out.img>
```

## CI 构建（GitHub Actions）

`.github/workflows/` 提供了两条工作流，**只编译内核并打成可直刷的 AnyKernel3 包**（不发布 Release、
不构建 KernelSU 管理器），产物为 `Image` + `*-AnyKernel3.zip` + `kernel.release` + `build-info.txt`：

- `build.yml`：可被调用的构建流程（`workflow_call`）。装依赖 → 拉 ACK 基线 → `git am patches/*.patch`
  → 装 clang-19 / lld-19 / llvm-19 与 AOSP build-tools → 跑 `scripts/ci-integrate.sh` 集成
  **BakaSU(KernelSU，Built-In 内建 `CONFIG_KSU=y`) + fusebpf + SUSFS + ADIOS IO 调度器 + Unicode 零宽字符绕过 + LZ4KDS + SDDC zram 驱动**
  → 生成并校验 defconfig → 编译 Image
  → 校验产物（版本串、`kernelsu_init`、SUSFS 初始化串、`Work mode: Built-in` 启动串、ADIOS 符号、LZ4KDS+SDDC 内建符号/初始化串与内建模块静默替代串）
  → 用 `third_party/AnyKernel3` 打成 `android15-6.6.158-2026-09-AnyKernel3.zip` → 上传 artifact。
- `kernel-android15-6-6.yml`：手动触发（`workflow_dispatch`）。读 `data/android15/6.6.json` 的 `entries`
  生成矩阵，逐个调用 `build.yml`。输入：`ksu_branch`、`susfs_branch`、`adios_lock`(off|cpq|all)、
  `custom_suffix`、`build_time`。`build.yml` 先校验所有输入（SHA/版本/URL/分支引用/后缀字符白名单等），再通过环境变量和带引号的 shell 展开使用；不会把 workflow 输入直接插值进命令字符串。构建前还会运行 `scripts/test-lz4kd-host.sh`：用宿主 GCC 编译未修改的标量 LZ4KD 源码，执行普通页（含 offset 2..31 重复串）与 delta 的确定性往返测试。该测试只覆盖纯 codec，不等同于内核集成/真机验证。

  BakaSU 按[官方文档](https://bakasu.org/guide/build)做**内建（Built-In）**集成：把
  `WGecy/BakaSU` 的 `kernel/` 以软链接放进内核树的 `drivers/kernelsu`，defconfig 打开
  `CONFIG_KSU=y`。钩子方式由 BakaSU 的 `kernel/Kconfig` choice 决定：SUSFS 打开时走
  `CONFIG_KSU_SUSFS`（SUSFS Inline Hook），否则走 GKI 2.0 默认的
  `CONFIG_KSU_TRACEPOINT_HOOK`（tracepoint syscall redirect）——两种都**不需要**手工改
  `fs/exec.c`、`fs/stat.c` 的内核源码；`CONFIG_KSU_MANUAL_HOOK` 会被显式关闭（那是给
  non-GKI 的，少写一个 hook 就编译失败）。上游 BakaSU 已移除 NoMount，因此产物里不再有
  `ksu_nomount_init` 符号或 `NoMount: Loaded successfully` 串。

  BakaSU 的源码是 **blobless + sparse-checkout** 克隆（`git clone --filter=blob:none` 后只
  checkout `kernel/`）：`kernel/Kbuild` 会检查 `../.git` 并用 `git rev-list --count` /
  `git describe --tags` 算版本号，且发现 `.git/shallow` 时会跑 `git fetch --unshallow`，
  所以不能用 `--depth 1` 浅克隆（CI 里容易拉不下来，版本号也会算错）。

内核树本身仍是纯 GKI：KSU/fusebpf/SUSFS/ADIOS/Unicode/LZ4KDS 全由 `scripts/ci-integrate.sh` 在 CI 构建期
集成到上游 `common/` 工作树，本仓库不提交 `common/` 源码树。`third_party/` 是构建期素材库（含 `lz4kds` 驱动源码）：

| 目录 | 内容 | 集成方式 |
| --- | --- | --- |
| `third_party/adios/` | `14-adios.patch`（IO 调度器源码 + Kconfig/Makefile） | stage 4：`patch -p1` |
| `third_party/fusebpf/` | `fusebpf-lookup-revalidate-v3.patch`、`fusebpf-no-eexist.patch`（FUSE 直通 lookup 重新校验 + EEXIST→ENOENT 归一化，v3） | stage 2：`patch -p1`，无运行时开关、无配置项 |
| `third_party/unicode_bypass/` | `fusebpf-unicode-bypass-fix.patch`（UTF-8 归一化不再忽略零宽字符） | stage 5：`patch -p1`，需 `CONFIG_UNICODE=y` |
| `third_party/lz4kds/` | `crystal_hybridswap/`（参考项目驱动源码，含 `zcomp.c`、`zram_drv.c`、`zms.c`、`sddc/crystal_sddc.c`、`sddc/lz4kd/`、`sddc/DESIGN.md` 等）、`include/linux/crystal_hybridswap.h`、`lz4kds-builtin-modules.patch`（`kernel/module/main.c` 静默替代名单，覆盖内建 Crystal zram/zsmalloc/lzo）、`README.md`（来源/授权/6.6 迁移与验证说明）、`LICENSE`、`UPSTREAM-README.md` | stage 6+7：整目录拷贝到 `drivers/block/crystal_hybridswap/` 并在 `drivers/block/Kconfig`、`Makefile` 挂接；对 `kernel/module/main.c` 应用静默替代补丁；写入 `# CONFIG_ZRAM is not set`、`CONFIG_ZSMALLOC=y`、`CONFIG_CRYSTAL_HYBRIDSWAP=y`、`..._ZRAM_WRITEBACK=y`、`..._ZRAM_TRACK_ENTRY_ACTIME=y`、`..._SDDC=y`、`..._SDDC_LZ4KD=y`、`..._SDDC_ZMS_NATIVE=y`、`CONFIG_CRYSTAL_HYBRIDSWAP_ZRAM_DEF_COMP="lz4kds"`，从 `modules.bzl` 移除 zram.ko/zsmalloc.ko 条目；只刷内核即默认 `lz4kds`（`--no-lz4kds` 可跳过） |
| `third_party/AnyKernel3/` | 打包脚本与工具（已清理 Wild Kernels 品牌；只接受 Android 15 + 运行内核 `6.6.*-android15-*4k*`，后端同时校验版本节点） | 编译完成后把 Image 打成 zip；真机长稳前视为实验性，务必保留 stock boot 备份 |

fusebpf/Unicode 补丁的文件名与发布用的 `fusebpf-fix.zip` 内**一字不差**：换新补丁时把 zip 解压后直接覆盖
`third_party/fusebpf/` 与 `third_party/unicode_bypass/` 即可，不必改名，也不必改
`scripts/ci-integrate.sh`。文件名集中在脚本顶部（`FUSEBPF_PATCH` / `FUSEBPF_EEXIST_PATCH` /
`UNICODE_PATCH` / `LZ4KDS_DRIVER` / `LZ4KDS_MODULE_PATCH`），确实要换名时只改这些行。

集成顺序固定为 BakaSU → fusebpf → SUSFS → ADIOS → Unicode → LZ4KDS+SDDC → defconfig；每个 stage 应用补丁后都会
校验落点标记（例如 fusebpf 的 `fuse_lookup_revalidate_initialize/backing/finalize`、Unicode 的
`utf8data[64080]`、LZ4KDS 的 `crystal_hybridswap/sddc/crystal_sddc.c`、`lz4kds_backend_compress_delta`、`sddc/lz4kd/lz4kd_encode_delta.o`、6.6 电源状态充电门控、`zram_destroy_comp_instances`、`zms_load_ref_checked`、GKI memcg 生命周期防护、SDDC 提交后引用存活保护与 `kernel/module/main.c` 的 `builtin_module_shadowed`）。任一补丁失败或落点缺失即构建失败；不再为“幂等”删除补丁 rejects。

## 从零复现

```bash
git clone https://android.googlesource.com/kernel/common common
cd common
git checkout 448c303366032107c46d39006c8127a5ca967a26    # 基线 tip
git am /path/to/patches/*.patch                          # 84 个补丁
```

## 说明与边界

- 仓库里的内核源码本身不含 KSU/SUSFS —— 纯 GKI，无 root；带 root 的版本由 CI 在构建期集成
- fusebpf、Unicode 绕过与 LZ4KDS+SDDC 同样是构建期集成，仓库里的 `common/` 工作树不随仓库提交
- LZ4KDS+SDDC 驱动源码来自上游 [COMICFLY/COMICFLY-zram-lz4kds](https://github.com/COMICFLY/COMICFLY-zram-lz4kds)（`ce913f7`），按参考实现迁移为 6.6 内建私有 zram；其授权与上游注意事项见 [`third_party/lz4kds/README.md`](third_party/lz4kds/README.md)。该驱动同时带入参考项目的 hybridswap 写回/ZMS/memcg 策略等代码，未启用 `CRYSTAL_HYBRIDSWAP_ZRAM_LOCK_DEF_COMP` 等可选锁；开机默认 `[lz4kds]` 与 SDDC 统计需真机最终确认
- 不含任何编译产物（无 Image / boot.img / .o / .ko）
- 部分 OEM-GKI 设备的 stock 内核带厂商私有补丁（例如某些机型的 f2fs hybrid-UFS / IOSTAT 等）。
  本内核不含这些特性；实测不影响启动（vendor 模块经通用补丁 1 正常加载）。
- 内核源码为 **GPL-2.0**，见 [LICENSE](LICENSE)
