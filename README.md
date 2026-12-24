# GKI 2.0 通用内核 — 6.6.165

面向 GKI 2.0（android15-6.6、4 KiB 页）Android 设备的单片内核。

- **基线**：AOSP ACK `android15-6.6`，commit `24ed9ed6cd5a870ca1d9053c5df39830c31aa767`（2026-12 tip，Makefile 自带 `SUBLEVEL=165`）。
- **补丁**：`patches/` 共 7 个：vermagic/CRC 绕过、`LOCALVERSION` 版本串、FUSE 属性版本校验（`evict_ctr`）重适配、virtiofs 卸载 UAF 修复、Renesas IRQC 资源泄漏修复、ThinLTO/AutoFDO 整机配置与 ThinLTO static 符号名修正。原 84 个补丁中其余 77 个因新基线已吸收、上游实现已演进或不再需要（例如上游 Makefile 已自带 `6.6.165`）而移除，不再重复携带。
- **版本串**：`6.6.165-android15-8[-后缀]-4k`。`-android15-8` 是 KMI generation，`-4k` 是页大小。
- **发布状态**：已升级到 `6.6.165` 并完成重适配、GitHub Actions 编译及实机只读验证：7 个补丁在固定 ACK tip 上全量 `git am` 通过，宿主 LZ4KD 回归通过（1231 次普通往返 + 400 次 DELTA 往返，0 失败），CI 产出的 `6.6.165-android15-8-Elysia-V2-4k` 已在 Redmi miro（`24122RKC7C`）运行，确认 BakaSU、SUSFS、ADIOS、LZ4KDS+SDDC 生效及 fusebpf v3 符号就绪。完整启动日志仍有厂商驱动警告；Unicode 绕过尚无只读用户态行为测试，长稳/QEMU 回归待专项补做。
  Root 组件可能伪装 `uname -r`；实机真实版本以 `/proc/version` 或 dmesg 的 `Linux version ...` 为准。

## 内核特性

| 特性 | 集成方式 |
| --- | --- |
| BakaSU / KernelSU | 内建 `CONFIG_KSU=y`，SUSFS 开启时走 `KSU_SUSFS`，否则走 tracepoint hook；`CONFIG_KSU_FULL_NAME_FORMAT="%TAG_NAME%-%COMMIT_SHA%@%REPO_NAME%"` 让管理器显示带 `@BakaSU` 的完整驱动版本。 |
| SUSFS | 与 BakaSU Inline Hook 配合，提供路径/符号隐藏及日志等能力。 |
| fusebpf | 为 FUSE lookup revalidate 提供 BPF 挂接，并把部分 `EEXIST` 归一化为 `ENOENT`。 |
| ADIOS | 默认 IO 调度器；`--adios-lock` 可拦截运行时切回 `cpq` 等调度器。 |
| Unicode 绕过 | UTF-8 归一化不再忽略零宽字符，避免用零宽字符绕过路径隐藏。 |
| LZ4KDS + SDDC | 内建私有 `crystal_hybridswap` zram，默认 `lz4kds`；SDDC 对相似页使用 `REF / ALIAS / DELTA` 去重。 |

### zram 说明

- `third_party/lz4kds/crystal_hybridswap` 源自 [COMICFLY-zram-lz4kds](https://github.com/COMICFLY/COMICFLY-zram-lz4kds) 的 `ce913f7`，已适配 ACK 6.6 并加入本地审计加固，详见 [`third_party/lz4kds/README.md`](third_party/lz4kds/README.md)。
- 驱动仅支持内建 `bool=y`；关闭通用 `CONFIG_ZRAM`，由内建 `zram.ko/zsmalloc.ko` 替代名单避免厂商模块冲突。
- 默认算法 `lz4kds`；`lz4kd` 仍可作为纯普通后端。支持基础 zram0/zram-control/sysfs，但 `ZRAM_MULTI_COMP` 默认关闭，不提供 `recomp_algorithm`/`recompress`，不是完整 drop-in ABI。
- GKI safe mode 不注册 per-memcg hybridswap cftype，避免无回收路径；ZMS 写回需配置 `backing_dev`，默认未启用。后台 ZMS GC 默认仅在外部供电时运行，可用 `zms_gc_on_battery=1` 显式允许电池供电运行。

## 构建与产物

工具链为 clang/lld 19，`ARCH=arm64 LLVM=1`；CI 在构建期把特性集成到上游 `common/` 工作树，本仓库不提交内核源码树。

- `.github/workflows/build.yml`：可调用构建流程。依次校验输入、运行宿主 LZ4KD 回归、拉取基线并应用 7 个补丁、集成特性、校验 defconfig、编译 `Image`、校验符号/字符串、打 AnyKernel3 包，并仅上传该可刷包。
- `.github/workflows/kernel-android15-6-6.yml`：手动触发入口，读取 `data/android15/6.6.json` 生成矩阵。输入 `ksu_branch`、`susfs_branch`、`adios_lock`（`off|cpq|all`）、`custom_suffix`、`build_time` 均先经白名单校验。
- Actions artifact：仅 `android15-6.6.165-2026-12-AnyKernel3.zip`，通过 `upload-artifact@v7` 的 `archive: false` 原始单文件直传，下载得到的 zip 本身就是可刷入的 AnyKernel3 包，不再额外套归档，也不再上传 `kernel-6.6.165-2026-12-android15.zip` 全套文件。`Image`、`kernel.release`、`build-info.txt` 只在构建机生成，用于校验与排障，不随 artifact 发布。
- 本地脚本：`scripts/build.sh` 封装 `Image` 编译，`pack-boot.sh <stock boot.img> <Image> <out.img>` 用于重打包；日常发布以 CI 产物为准。
- AutoFDO profile 必须用绝对路径；LTO+AutoFDO 并行峰值内存约 15 GB，OOM 时降低 `-j`。

### AnyKernel3

`third_party/AnyKernel3` 已清理上游品牌。刷入前只校验**当前运行内核**是否符合 `6.6.*-android15-*4k*` 的 KMI/页大小，**不再校验 Android 用户态版本**（`supported.versions` 留空），因此 HyperOS/Android 大版本升级后只要 GKI KMI 匹配仍可刷入。真机长稳前请保留 stock boot 备份。

## 集成脚本

BakaSU 管理器主页的版本信息直接显示内核的 `KSU_VERSION_FULL`，管理器不会自行追加项目名。BakaSU `kernel/Kconfig` 的 `KSU_FULL_NAME_FORMAT` 说明该值在管理器 Version 中显示，支持 `%TAG_NAME%`、`%COMMIT_SHA%`、`%REPO_NAME%`、`%BRANCH_NAME%`、`%KSU_VERSION%`；`kernel/Kbuild` 将 `%REPO_NAME%` 固定为 `BakaSU`。上游默认格式 `%TAG_NAME%-%COMMIT_SHA%` 只产生 `v1.0.0-7b2d0aae`；本仓库现显式设置 `%TAG_NAME%-%COMMIT_SHA%@%REPO_NAME%`，因此下次构建的管理器版本应为 `v1.0.0-7b2d0aae@BakaSU`（当前 BakaSU main 提交 `7b2d0aae`、版本码 `35351` 为例）。该设置只影响显示串，不改变驱动版本码或 UAPI；此前 LKM 若显示 `@BakaSU`，应是该 LKM 的构建采用了品牌化自定义格式；当前检查到的 BakaSU 上游默认值本身不带后缀。

`scripts/ci-integrate.sh` 按 BakaSU → fusebpf → SUSFS → ADIOS → Unicode → LZ4KDS+SDDC → defconfig 执行；补丁失败即停并保留 rejects，各阶段用源码标记和最终配置/产物断言防静默降级。

脚本会记录首次开关组合到 `$GKI_ROOT/.ci-integrate.state`：同一组合可重跑，切换 `--no-*` 需要全新内核树。`--no-lz4kds`（兼容 `--no-lz4kd`）仅在干净树跳过私有驱动。旧 `third_party/lz4kd/` 与用户态切换模块已移除；历史提交 `fb7cbf2` 仅作归档，不建议作为生产回退。

## 注意

- 私有 zram 与 hybridswap 策略属实验性功能；CI 通过不等于长期稳定性。
- 通用补丁绕过 vermagic/CRC 以加载厂商模块，存在 KMI 不匹配风险；不应视为官方 GKI 认证。
- KernelSU/SUSFS 等第三方组件请遵守各自许可；内核源码主要为 GPL-2.0，见 [LICENSE](LICENSE)。
