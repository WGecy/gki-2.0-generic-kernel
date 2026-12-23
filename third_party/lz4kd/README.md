# LZ4KD — 内建于 GKI 6.6.158 内核的压缩算法（内建 zram + 静默模块替代，开机默认 lz4kd）

本目录把 [lava114514/lz4kd-lkm](https://github.com/lava114514/lz4kd-lkm) 的内核侧源码移植为
随内核 `Image` 一起编译的内建加密算法（`CONFIG_LZ4KD=y`）。

`main` 采用最终方案：把通用 ACK 的 `zram`/`zsmalloc` 内建、默认算法设为 `lz4kd`，并给 `kernel/module/main.c`
增加静默替代补丁，让厂商 init/modprobe 对同名 `.ko` 的加载请求返回成功但不真正加载，从而避免 first-stage init
因硬失败中断。**只刷内建内核即可开机默认 `lz4kd`，不再需要用户态脚本/模块。**

> **状态：已真机验证通过（2026-12-23，Redmi K80 Pro `miro`，HyperOS OS4.0.4.0.XOMCN / Android 17 user）。**
> 刷入 CI 构建的 `6.6.158-android15-8-Aemeath-V3-4k` 后正常开机；开机即 `[lz4kd]`，
> 16 GiB zram swap 自动建立并实际使用，`lz4kd-generic` refcnt > 0，无 zram/zsmalloc/lz4kd 外部模块加载。
> 早期曾尝试“内建 zram + primary 算法锁”但缺少静默模块替代补丁，真机卡开机第一屏，该方案已放弃、不在当前历史中；
> 下面的用户态模块/脚本保留作只内建 `lz4kd` 算法、仍使用厂商 zram 模块的旧版内核的可选切换手段。

## 上游来源与授权

- 仓库：<https://github.com/lava114514/lz4kd-lkm>
- 固定提交：`83aeccf5d750d428e2831c97fedbbb7e1e7b319b`（2026-11-06，`initial commit`）
- 上游内核源码：`kernel/src/`（`lz4kd.h`、`lz4kd_crypto.c`、`lz4kd_encode.c`、`lz4kd_encode_delta.c`、
  `lz4kd_decode.c`、`lz4kd_decode_delta.c`、`lz4kd_private.h`、`lz4kd_encode_private.h`、`Kconfig`、`Makefile`）
- 上述文件在补丁中**逐字节原样**落入内核 `crypto/lz4kd/`；本仓库不保存第二份源码副本。
- 授权提示：上游仓库顶层 `LICENSE` 为 GPL-3.0，内核源码头标注 `Copyright (c) Huawei Technologies Co., Ltd. 2022`，
  其中 `lz4kd_crypto.c` 带 `SPDX-License-Identifier: GPL-2.0-only`。再次分发前请自行核对上游授权；
  本仓库只是按上游仓库现状做技术移植，不构成法律意见。

## 内核补丁（`lz4kd-gki-6.6.patch`）

裸 `git diff`（无邮件头），由 `scripts/ci-integrate.sh` 的 `stage_lz4kd` 在 `third_party/` 阶段用
`git apply` / `patch -p1` 应用；**不要**放进 `patches/` 走 `git am`。

另有独立补丁 `lz4kd-builtin-modules.patch`（同样由 `stage_lz4kd` 应用），只改 `kernel/module/main.c`：

- 新增 `builtin_module_shadowed()`，仅在对应功能确实内建时匹配精确模块名：`CONFIG_ZRAM` → `zram`，
  `CONFIG_ZSMALLOC` → `zsmalloc`，`CONFIG_CRYPTO_LZO` → `lzo`/`lzo_rle`；
- `load_module()` 在 `early_mod_check()` 通过后、分配模块内存前检查；命中时打印
  `module %s: using built-in implementation, skipping external module` 并 `goto free_copy`（此时 `err == 0`），
  因此 `finit_module`/init/modprobe 得到成功返回，内建实现继续生效；
- 不改原有 `module_blacklist=` 参数语义（显式黑名单仍返回 `-EPERM`）；`zram=m` 时不匹配，不拦截正常模块加载；
- 思路来源：[WGecy/ReSukiSU-Ultra-Kernel](https://github.com/WGecy/ReSukiSU-Ultra-Kernel) 的
  `third_party/zram-stack/zram_patch/6.6/lz4kd.patch`（其注释说明 first-stage init 会因 `-EPERM` 中止）；本移植按
  ACK 6.6.158 重新生成并收窄为独立函数，不复用其整套 LZ4/NEON/LZ4KD 代码（我们已有验证可用的内建 `lz4kd`）。

| 内核路径 | 改动 |
| --- | --- |
| `crypto/lz4kd/*` | 新增：上游 `kernel/src/` 原样移植，编译为内建 `lz4kd.o`（`lz4kd-y` 五个目标文件） |
| `crypto/Kconfig` | 在 `Compression` 菜单内 `source "crypto/lz4kd/Kconfig"`，提供 `tristate LZ4KD` |
| `crypto/Makefile` | 末尾加入 `obj-$(CONFIG_LZ4KD) += lz4kd/` |
| `drivers/block/zram/Kconfig` | `ZRAM` 依赖增加 `LZ4KD`；choice 增加 `ZRAM_DEF_COMP_LZ4KD`；`ZRAM_DEF_COMP` 增加 `"lz4kd"` |
| `drivers/block/zram/zcomp.c` | `backends[]` 在 `CONFIG_LZ4KD` 下加入 `"lz4kd"` |

相对上游 `kernel/setup.sh` 的差异：

1. 上游只把 `obj-$(CONFIG_LZ4KD)` 追加到 `crypto/Makefile` 末尾、把 `source` 插在最后一个 `endmenu` 前
   （6.6 的最后一个 `endmenu` 在 `Userspace interface` 菜单内）；本移植把 `source` 放进正确的 `Compression` 菜单。
2. 上游是单独的 LKM；本移植把算法本身内建进 `Image`，不再加载 `lz4kd.ko`。
3. 其余算法源码、Makefile 编译选项、crypto 注册胶水（同时注册 `crypto_alg` compression 与 `scomp_alg`）均与上游一致。

`scripts/ci-integrate.sh` 默认启用 `ENABLE_LZ4KD=1`（`--no-lz4kd` 可跳过），`stage_lz4kd` 依次应用两个补丁并校验落点，
`stage_defconfig` 写入：

```text
CONFIG_CRYPTO_LZO=y        # GKI 基线已有，静默替代 lzo/lzo_rle 模块的前提
CONFIG_ZRAM=y              # 通用 ACK zram 内建
CONFIG_ZSMALLOC=y          # 内建 zram 依赖
CONFIG_LZ4KD=y             # 内建 crypto lz4kd
CONFIG_ZRAM_DEF_COMP_LZ4KD=y   # -> CONFIG_ZRAM_DEF_COMP="lz4kd"
```

并从 `modules.bzl` 删除 `drivers/block/zram/zram.ko`、`mm/zsmalloc.ko` 条目。本实现**不**修改
`drivers/block/zram/zram_drv.c`，没有 primary 算法锁；默认算法由 Kconfig 提供，之后 sysfs 写入保持内核正常语义。

为何需要 `CONFIG_ZRAM=y`：CI 只 `make Image`，不打包本树编译的 `zram.ko`；基线 `CONFIG_ZRAM=m` 时设备加载的
是厂商 `zram.ko`，它的默认算法/后端在厂商编译时固定，改本树 Kconfig 无效。内建后由本内核通用 zram 接管
`/sys/block/zram0`，厂商 `zram.ko`/`zsmalloc.ko` 的加载请求由 `lz4kd-builtin-modules.patch` 静默成功跳过，
避免厂商 init 在硬失败时中止启动。

## 真机验证结果（2026-12-23）

CI [run 51287523785](https://github.com/WGecy/gki-2.0-generic-kernel/actions/runs/51287523785) 从本方案代码成功构建，
产物版本串 `6.6.158-android15-8-Aemeath-V3-4k`。刷入 Redmi K80 Pro（`miro`，HyperOS OS4.0.4.0.XOMCN）后 ADB 实测：

```text
/proc/version : Linux version 6.6.158-android15-8-Aemeath-V3-4k ... Wed Dec 23 09:08:20 UTC 2026
/proc/modules : 没有 zram / zsmalloc / lz4kd / lzo / lzo_rle 条目

comp_algorithm: lzo lzo-rle lz4 [lz4kd] zstd      # 开机即默认 lz4kd
/sys/block/zram0/disksize: 17179869184            # 16 GiB，厂商 init 按正常流程配置成功
/proc/swaps   : /dev/block/zram0 partition 16777212 已启用并实际使用
/sys/block/zram0/mm_stat     : 已压缩页/压缩后字节数等均非零
/proc/crypto  : lz4kd / lz4kd-generic / module:kernel / refcnt:9 / type:compression
                lz4kd / lz4kd-scomp   / module:kernel / refcnt:1

dmesg:
[0.335084] lz4kd: Loaded successfully (version: 2022.03.20 (85))
[0.348923] zram: Added device: zram0
[0.452690] init: Loading module /lib/modules/zsmalloc.ko with args ''
[0.452717] module zsmalloc: using built-in implementation, skipping external module
[0.452721] init: Loaded kernel module /lib/modules/zsmalloc.ko
[0.563420] init: Loading module /lib/modules/zram.ko with args ''
[0.563502] module zram: using built-in implementation, skipping external module
[0.563509] init: Loaded kernel module /lib/modules/zram.ko
[4.570799] Adding 16777212k swap on /dev/block/zram0.  Priority:-2 ...
```

可见根因判断成立：厂商 first-stage init 请求的是 `/lib/modules` 下的 `zsmalloc.ko`/`zram.ko`，内建后返回成功并实际
使用内建实现，开机和 zram swap 建立均正常。OEM 私有 `zgroup_enable` 等节点在通用 ACK zram 上确实不存在，但本机
HyperOS 4 的厂商配置流程未因此失败（`disksize`、swap、压缩统计均正常）；若其他 ROM/机型依赖私有节点，仍应单独验证。

## 用户态切换模块（`ksu-module/`，KernelSU / Magisk）

源码在 `third_party/lz4kd/ksu-module/`：

| 文件 | 作用 |
| --- | --- |
| `module.prop` | 模块 ID `lz4kd-builtin-switch`、版本、说明 |
| `customize.sh` | 安装器提示；不挂载、不替换任何系统文件 |
| `service.sh` | 核心脚本：开机完成后把 zram0 切换到内建 lz4kd（并保留失败回滚） |
| `action.sh` | KernelSU/Magisk 模块“操作”按钮：立即重跑一次切换（幂等） |
| `uninstall.sh` | 卸载时清理 `/data/adb/lz4kd` 日志与标记 |

构建安装包（输出被 `.gitignore` 的 `dist/` 忽略，不提交二进制）：

```bash
python scripts/build-lz4kd-module.py
# 生成 dist/lz4kd-builtin-zram-switch.zip
```

`.github/workflows/lz4kd-module.yml` 只做打包（不编译内核），推送相关文件或手动触发后可在 Actions artifact
下载 `lz4kd-builtin-zram-switch`。

### 安装前提

- 设备已经刷入**可开机**且包含内建 `lz4kd` 算法的旧版 `Image`（只内建算法、zram 仍为厂商模块的版本）；
  当前 `main` 默认构建已开机即 `lz4kd` 并自动启用 zram swap，**不需要也不能依赖本模块来启用默认算法**；
- 已安装可管理模块的 KernelSU 兼容管理器（本内核的 BakaSU）或 Magisk。

### 安装与生效过程

1. 把 `dist/lz4kd-builtin-zram-switch.zip` 传到手机，在 KernelSU/Magisk 管理器里选择从本地安装模块，然后重启。
2. 模块的 `service.sh` 在 `late_start service` 阶段运行；最多等 30 秒让 `sys.boot_completed` 变成 1，
   避免在开机最吃内存的阶段动 swap。
3. 确认 `/proc/crypto` 已注册 `lz4kd`、`/dev/block/zram0` 与 `/sys/block/zram0/comp_algorithm` 存在。
4. 读取当前 primary 算法：已是 `lz4kd` 则什么也不做；未初始化（`disksize=0`）则直接 `echo lz4kd > comp_algorithm`。
5. 已作为 swap 初始化时，按上游 `module/service.sh` 的同一流程：`swapoff /dev/block/zram0` →
   `echo 1 > reset` → `echo lz4kd > comp_algorithm` → 恢复原 `disksize` → `mkswap` → `swapon`。
6. 失败保护：
   - `swapoff` 失败：直接放弃，不 reset、不改算法；
   - 选择 `lz4kd` 被拒绝，或 `mkswap`/`swapon` 失败：切回原算法、恢复原 `disksize` 并尝试重新启用 swap。

模块**不包含** `lz4kd.ko`、不替换/不内建 `zram.ko`、不修改内核命令行，因此不会影响内核启动阶段；
任何一步失败都只记日志，不阻塞开机。由于厂商 init 可能每次开机都把算法设回默认值，模块会在每次开机后自动再切一次。

### 日志、停用与卸载

```sh
# 每次开机的切换记录
cat /data/adb/lz4kd/service.log
#
# 临时停用（不改模块文件，重启后生效；也可用 root 文件管理器创建）
su -c 'mkdir -p /data/adb/lz4kd && touch /data/adb/lz4kd/disable'
# 只禁止自动切换但保留手动 action（同样重启后生效）
su -c 'mkdir -p /data/adb/lz4kd && touch /data/adb/lz4kd/no_auto_zram'
```

也可以在 KernelSU/Magisk 管理器里停用或卸载模块；卸载脚本会清理 `/data/adb/lz4kd`。停用/卸载后重启，
zram0 回到厂商 `zram.ko` 的默认算法（`lzo-rle`），本内核内建的 `lz4kd` 仍会注册但不被 zram 选用。

### 开机后确认

```sh
# 内建算法已注册：应有 name : lz4kd（driver 为 lz4kd-generic / lz4kd-scomp）
grep -A4 -w lz4kd /proc/crypto
# zram0 当前算法：模块运行完成后应显示 [lz4kd] ...（刚进桌面立即看可能尚未执行完）
cat /sys/block/zram0/comp_algorithm
# 模块日志：正常应包含 kernel=... current=lzo-rle target=lz4kd 与 OK: zram0 switched lzo-rle -> lz4kd ...
cat /data/adb/lz4kd/service.log
# swap 仍然启用，/proc/swaps 中应有 /dev/block/zram0
cat /proc/swaps
```

注意事项：

- 切换发生在开机完成后，`boot_completed=1` 后最多等 30 秒；期间仍可能显示厂商默认算法。
- 当前只处理 `zram0`；切换会短暂 `swapoff` 再重建 swap，低内存设备首次安装后请留意日志是否有失败/回滚记录。
- 本模块的逻辑已在本地用伪 sysfs/伪造 `swapoff`/`mkswap`/`swapon` 的 25 项场景测试（正常切换、已是目标算法、
  算法未注册、`swapoff` 失败、`mkswap` 失败回滚、禁用手动标记等），但尚未在目标真机上验证安装后的实际切换。

## 历史与经验

- 早期只内建 `lz4kd` 加密算法、zram 保持 `=m`：能开机，但设备加载的厂商 `zram.ko` 默认仍是 `lzo-rle`，
  需要本目录脚本/用户态模块在开机后切换；该形态的用户态模块和脚本仍保留作回退。
- 失败的中间尝试：把通用 ACK `zram`/`zsmalloc` 内建并设置默认 `lz4kd`，同时在 `zram_drv.c` 加了 primary
  算法锁，却**没有静默替代厂商同名模块的加载**。CI 编译通过，真机刷入后卡第一屏；对照 ReSukiSU 补丁注释，
  缺少静默返回成功很可能是主因，OEM `zgroup` 节点缺失/算法锁是次要嫌疑。该尝试已完全回滚。
- 最终方案（当前 `main`）：去掉算法锁，保留内建 zram/zsmalloc + 默认 `lz4kd`，新增
  `lz4kd-builtin-modules.patch` 静默替代厂商同名模块，补上了“厂商模块加载失败中断启动”这一环；CI 与真机验证通过。

## 更新上游

更新时用新的上游 `kernel/src/*` 覆盖生成补丁时的 `crypto/lz4kd/`，保留上述 Kconfig/Makefile/zcomp 集成，
重新生成 `git diff` 为 `lz4kd-gki-6.6.patch`，并同步更新本文件的固定提交号。
