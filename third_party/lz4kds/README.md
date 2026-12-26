# LZ4KDS + SDDC 内建 zram

本目录将 [COMICFLY/COMICFLY-zram-lz4kds](https://github.com/COMICFLY/COMICFLY-zram-lz4kds)（提交 `ce913f7`）的 Linux 6.1 `crystal_hybridswap` 驱动迁移到 Android 15 GKI（当前基线 6.6.165），取代旧版 `crypto/lz4kd` 方案。

- 上游源码遵循 GPL-2.0，Huawei LZ4KD 版权/许可声明随源码保留；[`UPSTREAM-README.md`](UPSTREAM-README.md) 与 [`LICENSE`](LICENSE) 为上游原文。
- 相对上游，本目录包含 6.6 适配及下述本地审计加固，不再是上游原样副本。

## 集成方式

- `scripts/ci-integrate.sh` 把 `crystal_hybridswap/` 拷入内核 `drivers/block/crystal_hybridswap/`，并接入 Kconfig/Makefile；关闭通用 `CONFIG_ZRAM`，由私有驱动注册 zram0/zram-control/基础 sysfs。
- 仅支持内建 `CONFIG_CRYSTAL_HYBRIDSWAP=y`；默认 `lz4kds`（普通 LZ4KD + delta，支持 SDDC），`lz4kd` 为无 delta 的纯普通后端。
- `lz4kds-builtin-modules.patch` 让 `zram.ko`、`zsmalloc.ko`、`lzo`、`lzo_rle` 的外部加载请求返回成功但不加载，实际使用内建实现。
- 默认启用 `ZRAM_WRITEBACK=y`、`ZRAM_TRACK_ENTRY_ACTIME=y`、`SDDC=y`、`SDDC_LZ4KD=y`、`SDDC_ZMS_NATIVE=y`；`ZRAM_MULTI_COMP=n`，`SDDC_KUNIT_TEST=n`。WRITEBACK 是驱动强制能力，已隐藏伪可配置 prompt；TRACK_ENTRY_ACTIME 保留默认 `y`，但显式设为 `n` 现在会真正生效，不再被头文件 fallback 重新打开。

## 6.6 适配与本地加固

- **充电门控**：通用 ACK 6.6 没有厂商 `check_charging_state()`；改为查询 `power_supply_is_system_supplied()`，外接供电才允许后台 ZMS GC，无电源信息时保守关闭。root 可设 `/sys/module/zram/parameters/zms_gc_on_battery=1` 允许电池供电运行；挂起仍由 `crystal_hybridswap_system_sleeping()` 拦截。
- **SDDC 生命周期与完整性**（`sddc/crystal_sddc.c`）：转换提交后额外 pin `ref` 至索引更新完成，避免并发释放 UAF；页哈希不匹配返回 `-EIO`；delta proof 增加全页内容比较。
- **LZ4KD 解码**（`sddc/lz4kd/lz4kd_decode.c`）：小 offset（2..15）重复串使用严格非重叠的倍增分块展开，不再对重叠区间调用 `memcpy`；接近页尾时也使用该精确展开，不再因 `out_safe_end` 退化为逐字节复制。未启用且存在内核态 FPSIMD 风险的 NEON 实现及死 SIMD 参数已移除。
- **GKI memcg**（`memcg.c`）：safe mode 没有 css offline 清理 hook，故不注册依赖持久条目的 per-memcg cftype，也不创建会 `css_get()` 的条目，避免 cgroup 内存/css 泄漏。相关 `memory.app_uid`、`force_*`、memcg 版 `avail_buffers/erm_avail_buffer` 节点在该构建中不存在。
- **ZMS 加载**（`zms.c/.h`）：批量加载项需声明 `dst_capacity`；实际大小/代际在拷贝前校验，超限返回 `-EIO` 且不写目的缓冲；预取核对 cookie generation；冻结块改为有界短睡眠重试。
- **zram 生命周期**（`zram_drv.c`）：`disksize_store()` 失败或 reset 只销毁压缩实例，不清空算法配置；设备销毁时统一释放字符串；`recomp_algorithm_show()` 全程持读锁。驱动声明为 `bool`，移除不安全的模块卸载路径。
- **GC/写回/策略**：GC 续跑使用 `mod_delayed_work()` 并可重新排队执行期间的请求；native ALIAS/DELTA 的 `ZRAM_HUGE` 按逻辑 `target_size` 判断；自动写回保留部分失败错误且每次只记一次账；`dev_life`/`zram_increase` 校验数值范围。

## 限制与未验证路径

- `ZRAM_MULTI_COMP=n`：不提供通用 zram 的 `recomp_algorithm`、`recompress` 等节点，不是完整 ABI；依赖它们的用户态脚本不兼容。
- 默认启动只启用内存内 LZ4KDS+SDDC。ZMS 落盘写回需配置 `backing_dev`；hybridswap 自动策略/ERM 默认未启用，memcg 相关 ABI 在 GKI 构建中关闭。
- KUnit 测试源码随目录保留（codec 与 SDDC 状态测试），但默认不编译、不由 CI 执行；未使用的 NEON `.c/.h` 和两个无调用复制 helper 已删除，绝不反向启用有死锁风险的内核态 NEON。
- `check_charging_state()` 之外的其他修改是项目本地加固，不是上游 `ce913f7` 原状。

## 验证状态

- **加固前历史记录**：`890de12` 曾通过完整编译与 QEMU aarch64 冒烟，QEMU 观察到 `REF/ALIAS/DELTA` 读回一致；该记录不代表加固后或真机稳定性。
- **加固后 CI**：`d1fbe7e` 在 GitHub Actions [run 51333190627](https://github.com/WGecy/gki-2.0-generic-kernel/actions/runs/51333190627) 通过 clang-19 完整 Image 构建、配置/符号断言、AnyKernel3 打包；宿主回归 `ordinary_roundtrips=1231 delta_roundtrips=400 failures=0`。
- **宿主回归**：`bash scripts/test-lz4kd-host.sh` 用宿主 GCC 编译实际标量编解码源码，覆盖周期重复页、页尾小 offset 与 delta；`SANITIZE=1 bash scripts/test-lz4kd-host.sh` 可启用 ASan/UBSan（需要宿主运行库），Ubuntu CI 两种模式均执行。ordinary/delta 计数只在实际成功时增加；这些测试仍不验证内核并发/内存管理。
- **此前 6.6.158 的实机只读检查**：Redmi miro 运行加固后 `6.6.158-android15-8-Elysia-V2-4k`，`[lz4kds]`、SDDC DELTA 命中、zram swap 和模块替代日志正常；加固后的 QEMU、ZMS 写回、断电及长时间压力仍待验证。
- 现场可读：`/sys/block/zram0/comp_algorithm`、`/sys/block/zram0/mm_stat`、`/sys/block/zram0/sddc_stat`；root 查看真实版本用 `/proc/version` 或 dmesg。

## 更新上游

覆盖 `crystal_hybridswap/` 前先保存本文“本地加固”对应改动并重新应用（建议后续整理为独立 patch 队列）；同步更新固定提交号和 [`README.md`](../../README.md)，重新跑完整 CI 与目标设备验证。不要只重套旧的 `check_charging_state()` 桩。
