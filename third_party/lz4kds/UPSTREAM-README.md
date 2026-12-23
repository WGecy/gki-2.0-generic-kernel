# 小米14Ultra ZRAM LZ4KDS + SDDC (Linux 6.1 GKI)

由 **COMICFLY** 维护的 Linux 6.1 GKI 通用 `zram.ko`（`crystal_hybridswap`）驱动源码、KernelSU / Magisk 刷机模块模板与自动化 GitHub Actions 编译发布仓库。

## 核心特性

1. **LZ4KDS + SDDC 跨页相似性去重**
   - 集成 `LZ4KD` 压缩算法与 `SDDC`（`REF / ALIAS / DELTA` 跨页去重），默认算法为 `lz4kds`。
   - 真机连续 4.8 小时重度使用实测：`9.15 GB → 2.41 GB`（有效压缩率 **26.3% / 3.80×**），SDDC 累计额外节省 **7.67 GB** 内存，零解码错误。
2. **修复 Linux 6.1 XArray `XA_ZERO_ENTRY` 致命 Bug**
   - 在 Linux 6.1 中，`__xa_cmpxchg(..., XA_ZERO_ENTRY, ..., GFP_NOWAIT)` 内部调用 `xas_result()` 会将 `XA_ZERO_ENTRY` 转为 `NULL` 返回，导致原驱动判断 `== XA_ZERO_ENTRY` 永远为 `false`，触发 `WARN_ON_ONCE`、`conversion_failures`、`decode_failures`、`zram: read failed err=-5` 甚至 `SIGBUS` 重启。
   - 本仓库已修复 `drivers/crystal_hybridswap/sddc/crystal_sddc.c` 全部 4 处安装/释放/发布点（使用 `XA_STATE` + `xas_load(&xas) == XA_ZERO_ENTRY && !xa_is_err(__xa_cmpxchg(...))`，不引入任何新内核符号，保持 100% GKI KMI 兼容）。
3. **KernelSU / Magisk & HyperOS 深度适配**
   - 内置 KernelSU 原生 `sepolicy.rule`（放行 `system_perf_init` 对 `swap_block_device` / `block_device` 的读写）。
   - `post-fs-data.sh` 自带多路径 stock `zram.ko` 探测、MD5 完整性校验与连续 3 次开机失败自动熔断保护。
   - `service.sh` 在 `boot_completed` 后自动兜底检查并保持 `[lz4kds]` 生效（`vm.page-cluster=0`、`vm.swappiness=60`）。
   - `hybridswap_autostart.sh` 针对 HyperOS `extm` 做了 UFS 护盘调优：默认日回写上限 **2 GiB/天**、`memory.zram_wm_ratio=60%`、温和内存水位（`high=17.2% / min=14.5%`）。

## 目录结构

```text
.
├── .github/workflows/build.yml   # 参数化 Clang 17 编译、校验、打包、发布 Release Action
├── drivers/crystal_hybridswap/   # 已修复 Linux 6.1 XArray Bug 的 ZRAM + LZ4KDS + SDDC 驱动源码
├── include/linux/                # crystal_hybridswap 公共头文件
├── module/                       # Magisk / KernelSU 模块模板 (id=comicfly_zram_lz4kds)
└── scripts/package_module.py     # 自动校验 vermagic/MD5 并打包 zip 与校验和的脚本
```

## 使用 GitHub Actions 自定义编译任意 6.1 内核

在仓库的 **Actions → COMICFLY ZRAM LZ4KDS Build & Release → Run workflow** 中可按需配置以下参数一键编译并发布：

| 参数 | 默认值 | 说明 |
| --- | --- | --- |
| `kernel_commit` | `14047afecd8bfcb7685edf2d88bb65bbffa31f25` | AOSP `android14-6.1` GKI 提交哈希（默认小米 HyperOS 官方 `6.1.157`） |
| `localversion` | `-android14-11-g14047afecd8b-ab16012876` | 目标内核后缀（默认匹配小米官方 `6.1.157` GKI `system_dlkm` 原厂 `vermagic`，兼容官方 `6.1.157-android14-11-g2de7246565ac-mi` 及同 KMI 第三方 6.1.157 内核） |
| `lto_mode` | `none` | 目标内核的 LTO 模式：`none` / `thin` / `full` |
| `cfi_clang` | `true` | 是否开启 `CONFIG_CFI_CLANG`（需与目标内核一致） |
| `release_tag` | `v1.0.0` | 版本号与 GitHub Release Tag |
| `publish_release` | `true` | 是否自动创建/更新 GitHub Release 并附带 `zram.ko` 与刷机 `.zip` |

推送 `v*` 标签同样会自动触发完整编译与发布流程。

## 安装方式

1. 前往 [Releases](https://github.com/COMICFLY/COMICFLY-zram-lz4kds/releases) 下载与你内核 `vermagic` 匹配的 `COMICFLY-zram-lz4kds-*.zip`。
2. 在 **KernelSU / Magisk** 中刷入并重启。
3. 重启后可通过以下命令确认生效：
   ```sh
   cat /sys/block/zram0/comp_algorithm   # 应看到 [lz4kds]
   cat /sys/block/zram0/mm_stat
   cat /sys/block/zram0/sddc_stat        # conversion_failures / decode_failures 均为 0
   ```

> 若此前刷入过旧版模块（如 `lz4kds_sddc`），请先卸载旧模块再刷入本模块 `comicfly_zram_lz4kds`，避免两个模块重复替换 `zram.ko`。

## License

本项目内核驱动代码遵循 [GPL-2.0](LICENSE) 开源协议。
