#!/usr/bin/env bash
# ============================================================================
#  GKI 2.0 内核集成脚本 —— BakaSU + fusebpf + SUSFS + ADIOS + Unicode 绕过 + LZ4KDS + SDDC + BBRv3/IPSet/Qdisc
# ----------------------------------------------------------------------------
#  在 "$GKI_ROOT/common" (ACK 基线 + patches/*.patch 已 git am 到位的内核树) 之上:
#    1. 集成 BakaSU (KernelSU, Built-In 内建 CONFIG_KSU=y): drivers/kernelsu 符号链接 + Makefile/Kconfig
#    2. 应用 fusebpf 内核侧补丁 (third_party/fusebpf, v3: FUSE 直通 lookup 重新校验 + EEXIST 归一化)
#    3. 应用 SUSFS (gitlab simonpunk 上游 50_add_susfs_in_gki-<android>-<kernel>.patch)
#    4. 应用 ADIOS IO 调度器 (third_party/adios) 并强制其为默认调度器 (elevator_get_default());
#       运行时切换拦截由 --adios-lock 决定: off(默认)=不拦截, cpq=只拦 cpq, all=只允许 adios
#    5. 应用 Unicode 零宽字符绕过补丁 (third_party/unicode_bypass, 去掉归一化里的 ignore 类)
#    6. 集成 LZ4KDS + SDDC zram 驱动 (third_party/lz4kds: 参考实现 COMICFLY/COMICFLY-zram-lz4kds
#       的 crystal_hybridswap, 已迁移到 6.6 ACK; 内建 drivers/block/crystal_hybridswap, 默认 lz4kds,
#       私有 zcomp 后端提供 LZ4KD 普通/delta 编解码, SDDC 做 REF/ALIAS/DELTA 跨页相似性去重)
#       并给 kernel/module/main.c 打内建模块静默替代补丁 (厂商 zram.ko/zsmalloc.ko 加载返回成功但不加载)
#    7. 移植网络增强: 应用按 ACK 6.6.165 重基线的 BBRv3 backport (third_party/networking/bbrv3)，
#       并写入 IPSet、Qdisc(CAKE/connmark/TTL/HopLimit) 配置。只编译内核能力，不创建防火墙或挂载 Qdisc
#    8. 写入 KSU / SUSFS / ADIOS / Unicode / LZ4KDS / 网络增强 的 defconfig 配置项 (fusebpf 无配置项, 无条件生效);
#       LZ4KDS 启用时关闭通用 zram, 内建 crystal_hybridswap + zsmalloc, 只编译 Image 默认算法 lz4kds 也能生效
#  同一开关组合可重跑: 会更新 KernelSU/SUSFS 源码并跳过已应用补丁。
#  改变 --no-* 开/关组合需要重新准备干净内核树: 脚本会记录首次集成配置并
#  拒绝在同一工作树上切换, 因为已内建驱动/补丁/defconfig 不能可靠自动回滚。
#
#  关于 BakaSU 内建集成 (官方文档 https://bakasu.org/guide/build):
#  把 BakaSU 的 kernel/ 放进内核树 + defconfig 里 CONFIG_KSU=y 即可。钩子方式由
#  kernel/Kconfig 的 choice 决定 (三选一, 互斥): KSU_SUSFS (SUSFS Inline Hook, 需要
#  SUSFS 内核侧补丁) / KSU_TRACEPOINT_HOOK (GKI 2.0 默认的 tracepoint syscall redirect) /
#  KSU_MANUAL_HOOK (non-GKI 的手工钩子, 要在 fs/exec.c、fs/stat.c 等手写调用, 少一个 hook
#  就编译失败)。GKI 2.0 只需要前者之一, 本脚本永不打开 KSU_MANUAL_HOOK。
#  kernel/Kbuild 要求 $(KSU_SRC)/../.git 存在 (禁止直接拷源码), 并用
#  git rev-list --count / git describe --tags 算版本号, 且检测到 .git/shallow 会执行
#  git fetch --unshallow —— 所以这里用 --filter=blob:none (blobless, 历史完整) +
#  sparse-checkout 只取 kernel/ + uapi/ 的克隆方式, 既避开浅克隆的 fetch --unshallow,
#  又只下载内核侧需要的对象 (kernel/include/uapi 是 -> ../../uapi 的相对软链接,
#  少了 uapi/ 就成断链, 编译时 uapi/supercall.h 等头文件会找不到)。
#
#  用法:
#    bash scripts/ci-integrate.sh --gki-root "$HOME/gki-kernel"
#
#  选项:
#    --gki-root DIR        GKI_ROOT (内含 common/), 默认 $GKI_ROOT 或 $HOME/gki-kernel
#    --workspace DIR       本仓库根目录 (含 third_party/), 默认脚本所在目录的上一级
#    --ksu-repo URL        KernelSU 仓库, 默认 https://github.com/WGecy/BakaSU
#    --ksu-branch BR       KernelSU 分支/标签, 默认 main
#    --susfs-repo URL      SUSFS 仓库, 默认 https://gitlab.com/simonpunk/susfs4ksu.git
#    --susfs-branch BR     SUSFS 分支, 默认 gki-android15-6.6
#    --android-version V   默认 android15 (决定 SUSFS 补丁文件名)
#    --kernel-version V    默认 6.6
#    --no-fusebpf          跳过 fusebpf 内核侧补丁 (v3, third_party/fusebpf)
#    --no-susfs            跳过 SUSFS
#    --no-nomount          兼容旧用法, 现在什么都不做 (上游 BakaSU 已移除 NoMount)
#    --no-adios            跳过 ADIOS IO 调度器
#    --no-unicode          跳过 Unicode 零宽字符绕过补丁 (third_party/unicode_bypass)
#    --no-lz4kds           跳过 LZ4KDS + SDDC zram 驱动 (third_party/lz4kds; 默认内建 crystal_hybridswap + zsmalloc, 默认算法 lz4kds)
#    --no-lz4kd            兼容旧参数名, 等同 --no-lz4kds
#    --no-bbrv3            跳过 BBRv3 补丁及 TCP_CONG_BBR3 配置 (第三方实验性 backport, 默认启用)
#    --no-bbrv3-default    仅编入 BBRv3 但不改默认拥塞控制 (默认设为 bbr3; 可与 --no-bbrv3 同用)
#    --no-ipset            跳过 IPSet 核心/类型及配套 netfilter 配置 (默认启用)
#    --ipset-max N         设置 CONFIG_IP_SET_MAX, N in 2..65534 (默认 65534, 与参考仓库一致;
#                          每个 netns 预留 N*8 字节指针表, arm64 上 65534 约 512 KiB/netns, 可用 --ipset-max 256 下调)
#    --no-qdisc            跳过 CAKE/connmark/TTL/HopLimit 等 Qdisc 扩展配置 (默认启用; FQ/FQ_CODEL/WireGuard 基线已有)
#    --adios-lock MODE     ADIOS 运行时切换拦截: off|cpq|all (默认 off)
#                          注意: 只影响"拦截", 不影响默认调度器 —— 只要没加 --no-adios,
#                          elevator_get_default() 都会被改成 adios
#                          off = 不拦截 (init/服务可自由切换)
#                          cpq = 只拒绝切到 cpq (澎湃OS4 的 init.qti 会写 cpq)
#                          all = 任何非 adios 的切换请求都拒绝
#    --allow-rej           允许存在 .rej (默认: 出现 .rej 即失败)
#    -h | --help           显示帮助
#
#  退出码: 0 成功 / 非 0 失败 (失败原因见 [FAIL] 行)
# ============================================================================
set -euo pipefail

GKI_ROOT="${GKI_ROOT:-$HOME/gki-kernel}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
WORKSPACE="$(cd -- "$SCRIPT_DIR/.." && pwd)"

KSU_REPO="https://github.com/WGecy/BakaSU"
KSU_BRANCH="main"
SUSFS_REPO="https://gitlab.com/simonpunk/susfs4ksu.git"
SUSFS_BRANCH="gki-android15-6.6"
ANDROID_VERSION="android15"
KERNEL_VERSION="6.6"
ENABLE_FUSEBPF=1
ENABLE_SUSFS=1
ENABLE_ADIOS=1
ENABLE_UNICODE=1
ENABLE_LZ4KDS=1
ENABLE_BBRV3=1
BBRV3_DEFAULT=1
ENABLE_IPSET=1
IPSET_MAX=65534
ENABLE_QDISC=1

# 补丁文件名刻意与上传的 fusebpf-fix.zip 内保持一字不差:
# 拿到新补丁时直接覆盖这两个目录即可, 不需要再改名或改动本脚本。
# (它们是裸 git diff, 没有邮件头, 只能 patch -p1, 绝不能放进 patches/ 走 git am)
FUSEBPF_PATCH="fusebpf-lookup-revalidate-v3.patch"
FUSEBPF_EEXIST_PATCH="fusebpf-no-eexist.patch"
UNICODE_PATCH="fusebpf-unicode-bypass-fix.patch"
LZ4KDS_DRIVER="crystal_hybridswap"
LZ4KDS_MODULE_PATCH="lz4kds-builtin-modules.patch"
ADIOS_LOCK="off"
ALLOW_REJ=0
BBRV3_PATCH="0001-net-tcp-backport-BBRv3-to-android15-6.6.patch"
BBRV3_PATCH_SHA256="1169d3970c4c67d12bcf26f18dc203e2d28570e38300ec3ef6ca333c9491d099"
BBRV3_BASELINE_SUBLEVEL="165"

log()  { printf '\033[1;34m[INFO]\033[0m %s\n' "$*"; }
ok()   { printf '\033[1;32m[ OK ]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[WARN]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[FAIL]\033[0m %s\n' "$*" >&2; exit 1; }

usage() { sed -n '2,/^set -euo pipefail$/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    --gki-root)        GKI_ROOT="${2:?}"; shift 2 ;;
    --workspace)       WORKSPACE="${2:?}"; shift 2 ;;
    --ksu-repo)        KSU_REPO="${2:?}"; shift 2 ;;
    --ksu-branch)      KSU_BRANCH="${2:?}"; shift 2 ;;
    --susfs-repo)      SUSFS_REPO="${2:?}"; shift 2 ;;
    --susfs-branch)    SUSFS_BRANCH="${2:?}"; shift 2 ;;
    --android-version) ANDROID_VERSION="${2:?}"; shift 2 ;;
    --kernel-version)  KERNEL_VERSION="${2:?}"; shift 2 ;;
    --no-susfs)        ENABLE_SUSFS=0; shift ;;
    --no-nomount)      warn "--no-nomount: 已无意义 (上游 BakaSU 已移除 NoMount), 忽略"; shift ;;
    --no-fusebpf)      ENABLE_FUSEBPF=0; shift ;;
    --no-adios)        ENABLE_ADIOS=0; shift ;;
    --no-unicode)      ENABLE_UNICODE=0; shift ;;
    --no-lz4kds)       ENABLE_LZ4KDS=0; shift ;;
    --no-lz4kd)        ENABLE_LZ4KDS=0; shift ;;
    --no-bbrv3)        ENABLE_BBRV3=0; shift ;;
    --no-bbrv3-default) BBRV3_DEFAULT=0; shift ;;
    --no-ipset)        ENABLE_IPSET=0; shift ;;
    --ipset-max)       IPSET_MAX="${2:?}"; shift 2 ;;
    --ipset-max=*)     IPSET_MAX="${1#*=}"; shift ;;
    --no-qdisc)        ENABLE_QDISC=0; shift ;;
    --adios-lock)      ADIOS_LOCK="${2:?}"; shift 2 ;;
    --adios-lock=*)    ADIOS_LOCK="${1#*=}"; shift ;;
    --no-adios-lock)   ADIOS_LOCK="off"; shift ;;
    --allow-rej)       ALLOW_REJ=1; shift ;;
    -h|--help)         usage; exit 0 ;;
    *)                 die "未知参数: $1 (用 --help 查看用法)" ;;
  esac
done

[ "$ENABLE_BBRV3" = 1 ] || BBRV3_DEFAULT=0
if [ "$ENABLE_IPSET" = 1 ]; then
  [[ "$IPSET_MAX" =~ ^[0-9]+$ ]] || die "--ipset-max 必须是十进制整数: $IPSET_MAX"
  [ "$IPSET_MAX" -ge 2 ] && [ "$IPSET_MAX" -le 65534 ] \
    || die "--ipset-max 超出 Kconfig range 2..65534: $IPSET_MAX"
else
  IPSET_MAX=0
fi

COMMON="$GKI_ROOT/common"
[ -d "$COMMON" ] || die "内核树不存在: $COMMON (先克隆基线并 git am patches/*.patch)"

# 选项只在全新树上可靠生效。同一开关组合允许重跑（补丁阶段支持跳过已应用
# hunk），但把 --no-lz4kds 等切回默认并不会自动撤销已拷贝的驱动/补丁/配置，
# 所以必须显式拒绝配置漂移，而不是留下混合内核树。
INTEGRATION_STATE="v3 fusebpf=$ENABLE_FUSEBPF susfs=$ENABLE_SUSFS adios=$ENABLE_ADIOS unicode=$ENABLE_UNICODE lz4kds=$ENABLE_LZ4KDS bbrv3=$ENABLE_BBRV3 bbrv3_default=$BBRV3_DEFAULT ipset=$ENABLE_IPSET ipset_max=$IPSET_MAX qdisc=$ENABLE_QDISC"
STATE_FILE="$GKI_ROOT/.ci-integrate.state"
if [ -f "$STATE_FILE" ]; then
  PREV_STATE="$(cat "$STATE_FILE")"
  [ "$PREV_STATE" = "$INTEGRATION_STATE" ] \
    || die "该内核树已按其他开关集成 ($PREV_STATE); 切换 --no-* 选项需要全新内核树"
  log "继续集成: 开关组合与首次一致 ($INTEGRATION_STATE)"
else
  if [ -d "$COMMON/.git" ] && [ -n "$(git -C "$COMMON" status --porcelain --untracked-files=all 2>/dev/null)" ]; then
    die "内核树已有未提交/未跟踪改动且没有集成状态记录; 请先 git reset --hard && git clean -fd (保留已提交的 patches) 后重试"
  fi
  printf '%s\n' "$INTEGRATION_STATE" > "$STATE_FILE"
fi

log "GKI_ROOT   : $GKI_ROOT"
log "工作区     : $WORKSPACE"
log "KernelSU   : $KSU_REPO @ $KSU_BRANCH"
[ "$ENABLE_FUSEBPF" = 1 ] && log "fusebpf    : third_party/fusebpf (v3, 内建生效)"
[ "$ENABLE_SUSFS" = 1 ]   && log "SUSFS      : $SUSFS_REPO @ $SUSFS_BRANCH"
[ "$ENABLE_UNICODE" = 1 ] && log "Unicode    : third_party/unicode_bypass (零宽字符绕过修复)"
[ "$ENABLE_LZ4KDS" = 1 ]  && log "LZ4KDS+SDDC: third_party/lz4kds (crystal_hybridswap 私有 zram 内建, 默认 lz4kds, 模块静默替代)"
[ "$ENABLE_BBRV3" = 1 ] && log "BBRv3      : third_party/networking/bbrv3 (重基线补丁, 默认选择=$BBRV3_DEFAULT)"
[ "$ENABLE_IPSET" = 1 ] && log "IPSet      : 内核能力=$IPSET_MAX sets (用户态规则需另行配置)"
[ "$ENABLE_QDISC" = 1 ] && log "Qdisc      : CAKE/connmark/TTL/HopLimit 编入能力 (运行时需用户态挂载策略)"

# ============================================================================
#  通用小工具
# ============================================================================
ensure_line() {   # ensure_line FILE LINE
  local file="$1" line="$2"
  [ -f "$file" ] || die "文件不存在: $file"
  grep -qF -- "$line" "$file" && return 0
  printf '\n%s\n' "$line" >> "$file"
  ok "已追加到 ${file#"$COMMON"/}: $line"
}

insert_before_last_endmenu() {  # insert_before_last_endmenu FILE (stdin: 待插入内容)
  local file="$1" tmp
  tmp="$(mktemp)"
  awk -v extra="$(cat)" '
    { lines[NR] = $0 }
    END {
      last = 0
      for (i = 1; i <= NR; i++) if (lines[i] ~ /^endmenu/) last = i
      for (i = 1; i <= NR; i++) {
        if (i == last) { printf "%s\n", extra; print "" }
        print lines[i]
      }
    }
  ' "$file" > "$tmp"
  mv "$tmp" "$file"
}

enable_config() {  # enable_config DEFCONFIG CONFIG=y
  local file="$1" cfg="$2" name
  name="${cfg%%=*}"
  if grep -qx -- "$cfg" "$file"; then
    return 0
  elif grep -qE "^${name}=[ym]$" "$file" || grep -qx "# ${name} is not set" "$file"; then
    sed -i -E "s|^${name}=[ym]$|${cfg}|; s|^# ${name} is not set$|${cfg}|" "$file"
    ok "已启用(原位修改): $cfg"
  else
    printf '%s\n' "$cfg" >> "$file"
    ok "已启用(追加): $cfg"
  fi
}

set_config_value() {  # set_config_value DEFCONFIG CONFIG=VALUE (写字符串/数值项, 幂等)
  local file="$1" cfg="$2" name
  name="${cfg%%=*}"
  if grep -qx -- "$cfg" "$file"; then
    return 0
  elif grep -qE "^${name}=" "$file"; then
    sed -i -E "s|^${name}=.*|${cfg}|" "$file"
    ok "已设置(原位修改): $cfg"
  else
    printf '%s\n' "$cfg" >> "$file"
    ok "已设置(追加): $cfg"
  fi
}
disable_config() {  # disable_config DEFCONFIG CONFIG (显式关闭, 对抗 Kconfig 的 default y)
  local file="$1" name="${2%%=*}"
  if grep -qx "# ${name} is not set" "$file"; then
    return 0
  elif grep -qE "^${name}=[ym]$" "$file"; then
    sed -i -E "s|^${name}=[ym]$|# ${name} is not set|" "$file"
    ok "已关闭(原位修改): $name"
  else
    printf '# %s is not set\n' "$name" >> "$file"
    ok "已关闭(追加): $name"
  fi
}

verify_marker() {  # verify_marker FILE MARKER DESC
  grep -qF -- "$2" "$COMMON/$1" || die "校验失败: $3 —— $1 中缺少 \"$2\""
  ok "校验通过: $3"
}

apply_patch_file() {  # apply_patch_file FILE DESC  (返回非 0 表示有 hunk 未应用)
  local pfile="$1" desc="$2" out snap ignored
  [ -f "$pfile" ] || die "补丁不存在: $pfile"

  snap="$(mktemp)"
  find "$COMMON" -name '*.rej' 2>/dev/null | sort > "$snap"

  if git -C "$COMMON" apply --check "$pfile" 2>/dev/null; then
    git -C "$COMMON" apply "$pfile"
    rm -f "$snap"
    ok "$desc: git apply 成功"
    return 0
  fi
  if git -C "$COMMON" apply --check -R "$pfile" 2>/dev/null; then
    rm -f "$snap"
    warn "$desc: 已应用, 跳过"
    return 0
  fi

  if out="$(patch -d "$COMMON" -p1 -F3 -N --batch --no-backup-if-mismatch < "$pfile" 2>&1)"; then
    printf '%s\n' "$out"
    rm -f "$snap"
    ok "$desc: patch -p1 -F3 应用成功 (存在模糊匹配, 见上方 offset 提示)"
    return 0
  fi

  if printf '%s' "$out" | grep -q 'Reversed' && ! printf '%s' "$out" | grep -q 'FAILED'; then
    # -N 语义: 已是目标状态的 hunk 被跳过(Reversed)。只有 patch 未留下任何
    # 新 .rej 时才能认定全部 hunk 处于目标状态；不能为了“幂等”而删掉 rejects。
    ignored="$(printf '%s\n' "$out" | grep -c 'hunk ignored' || true)"
    local cur new_rej
    cur="$(mktemp)"
    find "$COMMON" -name '*.rej' 2>/dev/null | sort > "$cur"
    new_rej="$(comm -13 "$snap" "$cur" 2>/dev/null || true)"
    rm -f "$cur" "$snap"
    if [ -n "$new_rej" ]; then
      warn "$desc: 存在 Reversed 提示但产生了新的 .rej, 按失败处理并保留 rejects"
      return 1
    fi
    ok "$desc: 补丁已处于目标状态 (Reversed 跳过 ${ignored} 条 hunk 提示, 未产生 rejects)"
    return 0
  fi

  printf '%s\n' "$out"
  rm -f "$snap"
  warn "$desc: 部分 hunk 未应用 (见上方 FAILED, .rej 已保留)"
  return 1
}

# ============================================================================
#  1. BakaSU (KernelSU) 集成
# ============================================================================
stage_ksu() {
  log "=========== [1/8] 集成 BakaSU (KernelSU) ==========="
  local ksu_dir="$GKI_ROOT/KernelSU"
  local drivers="$COMMON/drivers"

  # 克隆方式: blobless + sparse-checkout 只取 kernel/ (见文件头说明)。
  # 为什么不用 --depth 1: BakaSU 的 kernel/Kbuild 一旦看到 .git/shallow 就会
  # git fetch --unshallow, 并且依赖 rev-list --count / describe --tags 算版本号,
  # 浅克隆在 CI 里既不稳也不准。
  ksu_clone() {
    rm -rf "$ksu_dir"
    git clone --filter=blob:none --no-checkout "$KSU_REPO" "$ksu_dir" \
      || die "克隆 BakaSU 失败: $KSU_REPO"
    git -C "$ksu_dir" sparse-checkout init --cone
    # kernel/include/uapi 是指向仓库根 uapi/ 的相对软链接, 只取 kernel/ 会把它拉成断链,
    # 编译时 #include "uapi/supercall.h" 直接失败 —— 所以 uapi/ 必须一起取。
    git -C "$ksu_dir" sparse-checkout set kernel uapi
    if git -C "$ksu_dir" rev-parse --verify --quiet "origin/$KSU_BRANCH" >/dev/null; then
      git -C "$ksu_dir" checkout -q -B "$KSU_BRANCH" "origin/$KSU_BRANCH"
    else
      git -C "$ksu_dir" checkout -q --detach "$KSU_BRANCH"
    fi
  }

  if [ -d "$ksu_dir/.git" ] && [ ! -f "$ksu_dir/.git/shallow" ]; then
    log "更新已有 BakaSU 副本: $ksu_dir"
    # 更新失败 (网络抖动) 时退用本地已有副本, 不要因为拉取失败整体挂掉
    if git -C "$ksu_dir" fetch --filter=blob:none origin "$KSU_BRANCH" >/dev/null 2>&1; then
      git -C "$ksu_dir" sparse-checkout set kernel uapi
      if ! git -C "$ksu_dir" checkout -q -B "$KSU_BRANCH" FETCH_HEAD 2>/dev/null; then
        git -C "$ksu_dir" checkout -q --detach FETCH_HEAD
      fi
    else
      warn "BakaSU 更新失败 (网络?), 使用本地已有副本"
    fi
  else
    # 不存在, 或者是旧脚本留下的 --depth 1 浅克隆 (会让 Kbuild 触发 fetch --unshallow)
    ksu_clone
  fi

  # 内建集成依赖 kernel/Kbuild (kbuild 优先读 Kbuild, 而非 LKM 用的 kernel/Makefile)
  [ -f "$ksu_dir/kernel/Kbuild" ] || die "KernelSU/kernel/Kbuild 不存在, 该版本不支持内建集成 (CONFIG_KSU=y)"
  [ -f "$ksu_dir/kernel/Kconfig" ] || die "BakaSU/kernel/Kconfig 不存在 (不是可内建集成的仓库?)"
  [ -f "$ksu_dir/kernel/core/init.c" ] || die "BakaSU/kernel/core/init.c 不存在 (sparse-checkout 没取到 kernel/)"
  # kernel/include/uapi -> ../../uapi 的软链接目标必须在 (否则 uapi/supercall.h 等头文件缺失)
  [ -f "$ksu_dir/uapi/supercall.h" ] \
    || die "BakaSU/uapi/supercall.h 不存在 (sparse-checkout 漏了 uapi/, kernel/include/uapi 会成断链)"
  grep -qF 'obj-$(CONFIG_KSU) += kernelsu.o' "$ksu_dir/kernel/Kbuild" \
    || die "BakaSU/kernel/Kbuild 没有 obj-$(CONFIG_KSU) += kernelsu.o, 不能内建集成"

  KSU_COMMIT="$(git -C "$ksu_dir" rev-parse --short HEAD)"
  KSU_COMMIT_FULL="$(git -C "$ksu_dir" rev-parse HEAD)"
  KSU_VERSION_NAME="$(git -C "$ksu_dir" describe --tags --always 2>/dev/null || echo "$KSU_COMMIT")"
  KSU_COUNT="$(git -C "$ksu_dir" rev-list --count HEAD)"
  log "BakaSU commit: $KSU_COMMIT ($KSU_VERSION_NAME, $KSU_COUNT commits)"

  # 符号链接 + Makefile / Kconfig
  # 注意: 残留的旧链接/目录会让 ln 把新链接建到目录里面 (幂等重跑时必现), 先清掉
  if [ -L "$drivers/kernelsu" ] || [ -e "$drivers/kernelsu" ]; then
    rm -rf -- "$drivers/kernelsu"
  fi
  ln -s "$(realpath --relative-to="$drivers" "$ksu_dir/kernel")" "$drivers/kernelsu"
  [ -e "$drivers/kernelsu/Kbuild" ] || die "drivers/kernelsu 软链接无效"
  ensure_line "$drivers/Makefile" 'obj-$(CONFIG_KSU) += kernelsu/'
  if ! grep -qF 'drivers/kernelsu/Kconfig' "$drivers/Kconfig"; then
    printf 'source "drivers/kernelsu/Kconfig"\n' | insert_before_last_endmenu "$drivers/Kconfig"
    ok "drivers/Kconfig: 已 source drivers/kernelsu/Kconfig"
  fi
  # 内建模式校验: KSU 是 tristate (内建=y), 钩子方式是 Kconfig choice (三选一)
  grep -q '^config KSU$' "$ksu_dir/kernel/Kconfig" \
    || die "BakaSU/kernel/Kconfig 缺少 config KSU"
  local h
  for h in KSU_SUSFS KSU_TRACEPOINT_HOOK KSU_MANUAL_HOOK; do
    grep -q "^config $h\$" "$ksu_dir/kernel/Kconfig" \
      || warn "BakaSU/kernel/Kconfig 没有 $h (钩子方式的选择可能与预期不同)"
  done
  # 管理器 Version 直接展示 KSU_VERSION_FULL; 该选项决定编译进内核的完整版本格式。
  grep -q '^config KSU_FULL_NAME_FORMAT$' "$ksu_dir/kernel/Kconfig" \
    || die "BakaSU/kernel/Kconfig 缺少 config KSU_FULL_NAME_FORMAT, 无法附加 @BakaSU 品牌后缀"
  ok "BakaSU 内建集成完成 (drivers/kernelsu -> $ksu_dir/kernel, CONFIG_KSU=y, $KSU_VERSION_NAME)"
}

# ============================================================================
#  2. fusebpf 内核侧补丁 (third_party/fusebpf, v3 上游式实现)
# ============================================================================
stage_fusebpf() {
  log "=========== [2/8] 应用 fusebpf 内核侧补丁 (v3) ==========="
  # 补丁只来自本仓库 third_party/fusebpf (KSU 仓库的 kernel-patches/fusebpf 已随开关下线删除)
  local src="$WORKSPACE/third_party/fusebpf"
  local patch="$src/$FUSEBPF_PATCH"
  [ -f "$patch" ] || die "fusebpf 补丁缺失: $patch"
  log "补丁来源: $src"

  # 防止把 v1 (开关式) 的旧补丁当成 v3 打进去: 只认含 struct fuse_lookup_revalidate_io 的版本
  grep -qF 'struct fuse_lookup_revalidate_io' "$patch" 2>/dev/null \
    || die "fusebpf 补丁集过旧: $patch 不是 v3 实现 (期望含 struct fuse_lookup_revalidate_io)"

  # 注意: 这里刻意不做 "BakaSU 是否仍引用 fuse_bpf_lookup_revalidate_{enabled,set}" 的预检。
  # (v3 内核侧不再提供这两个符号, 若 KSU 侧仍引用会在链接 vmlinux 时报 undefined symbol;
  #  当前 BakaSU@main 已无引用, 该风险点按约定不在本脚本内提前拦截。)

  local name
  for name in "$FUSEBPF_PATCH" "$FUSEBPF_EEXIST_PATCH"; do
    [ -f "$src/$name" ] || die "fusebpf 补丁缺失: $src/$name"
    apply_patch_file "$src/$name" "fusebpf: $name" || die "fusebpf 补丁未完整应用: $name"
  done

  # 校验 v3 落点: backing.c 三个 stage + dir.c 挂载点 + fuse_i.h 的 io 结构
  verify_marker fs/fuse/backing.c 'fuse_lookup_revalidate_initialize' 'fusebpf v3 initialize stage'
  verify_marker fs/fuse/backing.c 'fuse_lookup_revalidate_backing' 'fusebpf v3 backing stage'
  verify_marker fs/fuse/backing.c 'fuse_lookup_revalidate_finalize' 'fusebpf v3 finalize stage'
  verify_marker fs/fuse/dir.c 'fuse_bpf_backing(parent_inode,' 'fusebpf v3 revalidate 挂载点 (dir.c)'
  verify_marker fs/fuse/fuse_i.h 'struct fuse_lookup_revalidate_io' 'fusebpf v3 io 结构'
  # EEXIST -> ENOENT 归一化 (no-eexist 补丁) 必须 4 处都在 (mknod/mkdir/link/symlink)
  local eexist
  eexist="$(grep -c 'if (err == -EEXIST)' "$COMMON/fs/fuse/backing.c" || true)"
  [ "$eexist" -ge 4 ] \
    || die "fusebpf no-eexist 补丁未生效: fs/fuse/backing.c 只有 $eexist 处 EEXIST 归一化 (期望 4)"
  ok "fusebpf v3 落点校验通过 (3 个 stage + dir.c 挂载点 + ${eexist} 处 EEXIST 归一化)"
  ok "fusebpf 集成完成 (修复无条件生效, 无运行时开关)"
}

# ============================================================================
#  3. SUSFS (gitlab simonpunk 上游)
# ============================================================================
stage_susfs() {
  log "=========== [3/8] 应用 SUSFS 补丁 ==========="
  local susfs_dir="$GKI_ROOT/susfs4ksu"
  local patch_name="50_add_susfs_in_gki-${ANDROID_VERSION}-${KERNEL_VERSION}.patch"

  if [ -d "$susfs_dir/.git" ]; then
    # 同 stage_ksu: 拉取失败时退用本地已有副本
    if git -C "$susfs_dir" fetch --depth 1 origin "$SUSFS_BRANCH" 2>&1 | tail -2; then
      git -C "$susfs_dir" checkout -q -B "$SUSFS_BRANCH" FETCH_HEAD
    else
      warn "SUSFS 更新失败 (网络?), 使用本地已有版本"
    fi
  else
    rm -rf "$susfs_dir"
    git clone --depth 1 -b "$SUSFS_BRANCH" "$SUSFS_REPO" "$susfs_dir"
  fi
  SUSFS_COMMIT="$(git -C "$susfs_dir" rev-parse --short HEAD)"
  log "SUSFS commit: $SUSFS_COMMIT ($SUSFS_BRANCH)"

  local patch="$susfs_dir/kernel_patches/$patch_name"
  [ -f "$patch" ] || die "SUSFS 补丁缺失: $patch"

  # 上游 50_add_susfs 补丁不含 susfs.c / 头文件, 需要先拷进内核树
  mkdir -p "$COMMON/fs" "$COMMON/include/linux"
  cp -f "$patch" "$COMMON/$patch_name"
  cp -f "$susfs_dir"/kernel_patches/fs/* "$COMMON/fs/"
  cp -f "$susfs_dir"/kernel_patches/include/linux/* "$COMMON/include/linux/"
  [ -f "$COMMON/fs/susfs.c" ] || die "SUSFS 源码缺失: $COMMON/fs/susfs.c"
  ok "SUSFS 源码/头文件已就位 (fs/susfs.c + include/linux/susfs*.h)"

  # 6.6 上下文修复: 补丁的 include hunk 以 <linux/dma-buf.h> 为锚点
  local base_c="$COMMON/fs/proc/base.c"
  if [ -f "$base_c" ] && ! grep -qF '#include <linux/dma-buf.h>' "$base_c"; then
    sed -i '/#include <linux\/cpufreq_times.h>/a #include <linux/dma-buf.h>' "$base_c"
    ok "fs/proc/base.c: 已补 #include <linux/dma-buf.h> (SUSFS 锚点)"
  fi

  apply_patch_file "$COMMON/$patch_name" "SUSFS 主补丁" || die "SUSFS 主补丁未完整应用: $patch_name"

  # 6.6 上下文修复 (hunk 失配时补齐 susfs_def.h): 与老项目 build.yml 等价
  if grep -qE 'SUSFS_IS_INODE_SUS_MAP|susfs_is_current_proc_umounted|SUSFS_IS_INODE_OPEN_REDIRECT' "$base_c" \
     && ! grep -qF 'susfs_def.h' "$base_c"; then
    sed -i '/#include <linux\/dma-buf.h>/a #if defined(CONFIG_KSU_SUSFS_SUS_MAP) || defined(CONFIG_KSU_SUSFS_OPEN_REDIRECT)\n#include <linux/susfs_def.h>\n#endif' "$base_c"
    ok "fs/proc/base.c: 已补 susfs_def.h"
  fi
  local mem_c="$COMMON/mm/memory.c"
  if [ -f "$mem_c" ] && grep -qF 'SUSFS_IS_INODE_SUS_MAP' "$mem_c" && ! grep -qF 'susfs_def.h' "$mem_c"; then
    if grep -qF '#include <linux/zswap.h>' "$mem_c"; then
      sed -i '/#include <linux\/zswap.h>/a #ifdef CONFIG_KSU_SUSFS_SUS_MAP\n#include <linux\/susfs_def.h>\n#endif' "$mem_c"
    else
      sed -i '/#include <linux\/sched\/sysctl.h>/a #ifdef CONFIG_KSU_SUSFS_SUS_MAP\n#include <linux\/susfs_def.h>\n#endif' "$mem_c"
    fi
    ok "mm/memory.c: 已补 susfs_def.h"
  fi

  # 关键校验: sucompat 依赖 exec/stat 两个 hook (缺失则 su 不可用)
  verify_marker fs/exec.c 'ksu_handle_execveat' 'SUSFS exec hook (sucompat)'
  verify_marker fs/stat.c 'ksu_handle_stat' 'SUSFS stat hook (sucompat)'

  # 其余 hook 缺失只告警 (上游改名/裁剪时不至于直接失败)
  local f marker
  for pair in "fs/open.c:ksu_handle_faccessat" "kernel/sys.c:ksu_handle_setresuid" \
              "kernel/reboot.c:ksu_handle_sys_reboot" "fs/read_write.c:ksu_handle_sys_read" \
              "drivers/input/input.c:ksu_handle_input_handle_event"; do
    f="${pair%%:*}"; marker="${pair##*:}"
    grep -qF -- "$marker" "$COMMON/$f" || warn "SUSFS hook 缺失(非致命): $marker ($f)"
  done
  ok "SUSFS 集成完成"
}

# ============================================================================
#  3. ADIOS IO 调度器 (third_party/adios, 迁移自老项目 features.adios)
# ============================================================================
inject_adios_default() {
  # elevator_get_default() 里 mq-deadline 是硬编码兜底; 老项目用同样的 #ifdef 注入改成 adios
  local ev="$COMMON/block/elevator.c"
  [ -f "$ev" ] || die "block/elevator.c 不存在"
  if grep -qF 'GKI-ADIOS-DEFAULT-BEGIN' "$ev"; then
    ok "block/elevator.c: ADIOS 默认调度器注入已存在 (幂等)"
    return 0
  fi
  local tmp
  tmp="$(mktemp)"
  if ! awk '
    /^static struct elevator_type \*elevator_get_default\(struct request_queue \*q\)/ { in_func = 1 }
    in_func && !done && /^[[:space:]]*return elevator_find_get\(q, "mq-deadline"\);/ {
      print "\t/* GKI-ADIOS-DEFAULT-BEGIN: 强制默认调度器为 adios */"
      print "#ifdef CONFIG_MQ_IOSCHED_DEFAULT_ADIOS"
      print "\treturn elevator_find_get(q, \"adios\");"
      print "#else"
      print $0
      print "#endif"
      print "\t/* GKI-ADIOS-DEFAULT-END */"
      done = 1
      next
    }
    in_func && /^}/ { in_func = 0 }
    { print }
    END { if (!done) exit 42 }
  ' "$ev" > "$tmp"; then
    rm -f "$tmp"
    die "block/elevator.c: 未找到 elevator_get_default() 的 mq-deadline 锚点 (内核结构变化?)"
  fi
  mv "$tmp" "$ev"
  ok "block/elevator.c: 默认调度器 → adios (CONFIG_MQ_IOSCHED_DEFAULT_ADIOS)"
}

inject_adios_lock() {  # inject_adios_lock MODE(off|cpq|all)
  # 运行时切换拦截: 厂商 init/服务会写 /sys/block/<userdata>/queue/scheduler。
  # 实证 (澎湃OS4 / Android 17, 机型 sun): /vendor/etc/init/hw/init.qti.kernel.rc 里
  #   on boot && property:persist.sys.stability.smartfocusio.v1=on
  #       write /sys/block/${dev.mnt.rootdisk.data}/queue/scheduler cpq
  # persist 属性 → 每次开机都把 userdata 从 adios 切成 cpq。这里在内核侧拒绝该请求。
  local mode="$1"
  local ev="$COMMON/block/elevator.c"
  [ -f "$ev" ] || die "block/elevator.c 不存在"

  # 先校验参数: 非法值不允许改动内核树 (否则会先剥离再报错, 留下半成品)
  local cond=""
  case "$mode" in
    off) : ;;
    cpq) cond='!strcmp(elevator_name, "cpq")' ;;
    all) cond='strcmp(elevator_name, "adios")' ;;
    *)   die "未知 --adios-lock 模式: $mode (可选 off|cpq|all)" ;;
  esac

  # 剥掉上一次注入的块 (支持换模式, 以及 --adios-lock=off 时彻底移除)
  local tmp
  tmp="$(mktemp)"
  awk '
    /GKI-ADIOS-LOCK-BEGIN/ { skip = 1; next }
    /GKI-ADIOS-LOCK-END/   { skip = 0; next }
    skip { next }
    { print }
  ' "$ev" > "$tmp"
  mv "$tmp" "$ev"

  if [ "$mode" = "off" ]; then
    ok "block/elevator.c: ADIOS 锁定未启用 (--adios-lock=off, 允许运行时切换)"
    return 0
  fi

  tmp="$(mktemp)"
  if ! awk -v cond="$cond" '
    /^static int elevator_change\(struct request_queue \*q, const char \*elevator_name\)/ { in_fn = 1 }
    in_fn && /if \(!blk_queue_registered\(q\)\)/ { pending = 1 }
    pending && /^[[:space:]]*return -ENOENT;/ {
      print
      print "\t/* GKI-ADIOS-LOCK-BEGIN: keep ADIOS on userdata (vendor init may write cpq on boot) */"
      print ""
      print "#ifdef CONFIG_MQ_IOSCHED_DEFAULT_ADIOS"
      print "\tif (" cond ") {"
      print "\t\tpr_info_once(\"elevator: blocked scheduler switch to %s (ADIOS locked)\\n\", elevator_name);"
      print "\t\treturn 0;"
      print "\t}"
      print "#endif"
      print "\t/* GKI-ADIOS-LOCK-END */"
      done = 1; pending = 0; in_fn = 0; next
    }
    { print }
    END { if (!done) exit 42 }
  ' "$ev" > "$tmp"; then
    rm -f "$tmp"
    die "block/elevator.c: 未找到 elevator_change() 的 blk_queue_registered 锚点 (内核结构变化?)"
  fi
  mv "$tmp" "$ev"
  ok "block/elevator.c: ADIOS 锁定已注入 (模式=$mode)"
}

stage_adios() {
  log "=========== [4/8] 应用 ADIOS IO 调度器 ==========="
  local src="$WORKSPACE/third_party/adios"
  local patch="$src/14-adios.patch"
  [ -f "$patch" ] || die "ADIOS 补丁缺失: $patch"

  apply_patch_file "$patch" "ADIOS 补丁 (block/adios.c + Kconfig + Makefile)" || die "ADIOS 补丁未完整应用"

  verify_marker block/adios.c 'adios' 'ADIOS 调度器源码'
  verify_marker block/Kconfig.iosched 'config MQ_IOSCHED_ADIOS' 'ADIOS Kconfig'
  verify_marker block/Kconfig.iosched 'config MQ_IOSCHED_DEFAULT_ADIOS' 'ADIOS 默认调度器 Kconfig'
  verify_marker block/Makefile 'adios.o' 'ADIOS 编译目标'

  # 默认调度器: 只要编了 ADIOS 就强制为 adios (与 --adios-lock 无关)
  inject_adios_default
  verify_marker block/elevator.c 'GKI-ADIOS-DEFAULT-END' 'ADIOS 默认调度器注入'

  # 运行时拦截只由 --adios-lock 决定; off 时 strip 掉上一次可能残留的拦截块
  inject_adios_lock "$ADIOS_LOCK"
  if [ "$ADIOS_LOCK" = "off" ]; then
    ok "ADIOS 集成完成 (默认调度器=adios; 未拦截切换; 模式=off)"
  else
    verify_marker block/elevator.c 'GKI-ADIOS-LOCK-END' 'ADIOS 运行时切换拦截 (锁定)'
    ok "ADIOS 集成完成 (默认调度器=adios + 锁定模式=$ADIOS_LOCK)"
  fi
}

# ============================================================================
#  5. Unicode 零宽字符绕过 (third_party/unicode_bypass)
# ============================================================================
stage_unicode_bypass() {
  log "=========== [5/8] 应用 Unicode 零宽字符绕过补丁 ==========="
  local src="$WORKSPACE/third_party/unicode_bypass"
  local patch="$src/$UNICODE_PATCH"
  [ -f "$patch" ] || die "Unicode 绕过补丁缺失: $patch"

  # 该补丁只改 UTF-8 归一化数据 (mkutf8data.c / utf8data.c_shipped): 去掉零宽字符 ignore 类,
  # 使文件名归一化不再忽略零宽字符 -> 无法用零宽字符绕过 (SUSFS 隐藏/检测更可靠)
  apply_patch_file "$patch" "Unicode 零宽字符绕过补丁" || die "Unicode 零宽字符绕过补丁未完整应用"

  # 校验: mkutf8data.c 的 ignore_init 被移除, shipped 数据表按补丁缩小 (64256 -> 64080)
  if grep -qF 'ignore_init' "$COMMON/fs/unicode/mkutf8data.c"; then
    die "校验失败: fs/unicode/mkutf8data.c 仍含 ignore_init (Unicode 绕过补丁未应用)"
  fi
  grep -qF 'utf8data[64080]' "$COMMON/fs/unicode/utf8data.c_shipped" \
    || die "校验失败: fs/unicode/utf8data.c_shipped 数据表未按补丁变化 (期望 utf8data[64080])"
  ok "Unicode 绕过集成完成 (归一化不再忽略零宽字符)"
}

# ============================================================================
#  6. LZ4KDS + SDDC zram 驱动 (third_party/lz4kds)
# ============================================================================
stage_lz4kds() {
  log "=========== [6/8] 集成 LZ4KDS + SDDC zram 驱动 ==========="
  local src="$WORKSPACE/third_party/lz4kds"
  local driver="$src/$LZ4KDS_DRIVER"
  local modpatch="$src/$LZ4KDS_MODULE_PATCH"
  [ -d "$driver" ] || die "LZ4KDS 驱动源码缺失: $driver"
  [ -f "$src/include/linux/crystal_hybridswap.h" ] || die "LZ4KDS 公共头文件缺失: $src/include/linux/crystal_hybridswap.h"
  [ -f "$modpatch" ] || die "LZ4KDS 内建模块替代补丁缺失: $modpatch"

  # 驱动源码来自 COMICFLY/COMICFLY-zram-lz4kds (原始面向 6.1 GKI, 已按 6.6 ACK 迁移, 详见
  # third_party/lz4kds/README.md)。它是自带完整 zram 数据面的私有驱动, 不是邮件补丁也不是
  # crypto/lz4kd 算法模块, 因此这里整目录落位 + Kconfig/Makefile 挂接:
  #   - drivers/block/crystal_hybridswap/: zcomp/zram_drv/zsmalloc 调用/ZMS/SDDC/LZ4KD 编解码
  #     (与通用 CONFIG_ZRAM 提供同一套 zram0/control 及基础 sysfs, 但 multi-comp 默认关闭,
  #      不含 recomp_algorithm/recompress 节点; 二者互斥, 必须关闭 CONFIG_ZRAM)
  #   - include/linux/crystal_hybridswap.h: 供内核其他部分调用压力通知接口
  #   - drivers/block/Kconfig + Makefile: 引入 CONFIG_CRYSTAL_HYBRIDSWAP
  # 驱动不注册全局 Crypto API 的 lz4kd/lz4kds, 而是通过 zcomp backend_ops 私有注册:
  #   lz4kds = LZ4KD 普通编码 + delta 编码 (支持 SDDC); lz4kd = 纯 LZ4KD 普通后端 (无 delta)。
  # 默认算法由下面 defconfig 的 CRYSTAL_HYBRIDSWAP_ZRAM_DEF_COMP="lz4kds" 固化。
  rm -rf "$COMMON/drivers/block/crystal_hybridswap"
  cp -a "$driver" "$COMMON/drivers/block/crystal_hybridswap"
  mkdir -p "$COMMON/include/linux"
  cp -f "$src/include/linux/crystal_hybridswap.h" "$COMMON/include/linux/crystal_hybridswap.h"
  ensure_line "$COMMON/drivers/block/Kconfig" 'source "drivers/block/crystal_hybridswap/Kconfig"'
  ensure_line "$COMMON/drivers/block/Makefile" 'obj-$(CONFIG_CRYSTAL_HYBRIDSWAP) += crystal_hybridswap/'

  # 第二个补丁: kernel/module/main.c 的内建模块静默替代名单。
  # 除通用 CONFIG_ZRAM 外, CONFIG_CRYSTAL_HYBRIDSWAP 内建时也同样顶替厂商 zram.ko。
  # 厂商 first-stage init 仍会请求 /lib/modules 下的 zsmalloc.ko/zram.ko/lzo*.ko;
  # 命中内建名单时 load_module() 记录日志后以 err==0 返回成功但不加载外部模块,
  # 避免 init 因 -EEXIST/-EPERM 中止导致第一屏卡开机。显式 module_blacklist= 语义不变。
  apply_patch_file "$modpatch" "LZ4KDS 内建模块静默替代补丁 (kernel/module/main.c)" || die "LZ4KDS 内建模块静默替代补丁未完整应用"

  # 驱动落点与 SDDC/LZ4KD 能力标记 (缺任一即失败, 不静默降级为普通算法)
  verify_marker drivers/block/crystal_hybridswap/Kconfig 'config CRYSTAL_HYBRIDSWAP_SDDC_LZ4KD' 'LZ4KDS LZ4KD delta codec Kconfig'
  verify_marker drivers/block/crystal_hybridswap/Kconfig 'config CRYSTAL_HYBRIDSWAP_SDDC_ZMS_NATIVE' 'SDDC native ZMS writeback Kconfig'
  verify_marker drivers/block/crystal_hybridswap/Makefile 'sddc/lz4kd/lz4kd_encode_delta.o' 'LZ4KD delta encoder 编译目标'
  verify_marker drivers/block/crystal_hybridswap/Makefile 'sddc/crystal_sddc.o' 'SDDC 管理模块编译目标'
  verify_marker drivers/block/crystal_hybridswap/zcomp.c 'lz4kds_backend_compress_delta' 'zcomp 私有 lz4kds delta backend'
  verify_marker drivers/block/crystal_hybridswap/zcomp.c '"lz4kds"' 'zcomp 注册 lz4kds 算法名'
  verify_marker drivers/block/crystal_hybridswap/sddc/crystal_sddc.c 'crystal_sddc_create' 'SDDC 管理器实现'
  verify_marker drivers/block/crystal_hybridswap/sddc/crystal_sddc.c 'CRYSTAL_SDDC_DELTA' 'SDDC DELTA 表示'
  verify_marker drivers/block/crystal_hybridswap/sddc/lz4kd/lz4kd_encode_delta.c 'crystal_lz4kd_encode_delta' 'LZ4KD delta 编码器'
  verify_marker drivers/block/crystal_hybridswap/sddc/lz4kd/lz4kd_decode.c 'crystal_lz4kd_decode_delta' 'LZ4KD delta 解码器'
  verify_marker drivers/block/crystal_hybridswap/zram_drv.c 'CONFIG_CRYSTAL_HYBRIDSWAP_ZRAM_DEF_COMP' 'zram 默认算法来源'
  verify_marker drivers/block/crystal_hybridswap/zram_drv.c 'static inline bool check_charging_state(void)' '6.6 充电状态门控'
  verify_marker drivers/block/crystal_hybridswap/zram_drv.c 'power_supply_is_system_supplied' '6.6 电源状态查询门控'
  verify_marker drivers/block/crystal_hybridswap/zram_drv.c 'zram_destroy_comp_instances' '压缩实例与配置分离清理'
  verify_marker drivers/block/crystal_hybridswap/memcg.c 'per-memcg hybridswap ABI disabled' 'GKI memcg 生命周期防护'
  verify_marker drivers/block/crystal_hybridswap/zms.c 'zms_load_ref_checked' 'ZMS 有界且校验代际的加载路径'
  verify_marker drivers/block/crystal_hybridswap/sddc/crystal_sddc.c 'Keep @ref alive until the post-commit index update finishes' 'SDDC 提交后引用存活保护'
  verify_marker kernel/module/main.c 'static bool builtin_module_shadowed(const char *module_name)' '内建模块静默替代函数'
  verify_marker kernel/module/main.c 'if (builtin_module_shadowed(info->name))' 'load_module 内建模块分支'
  verify_marker kernel/module/main.c 'module %s: using built-in implementation, skipping external module' '内建模块替代日志'
  verify_marker kernel/module/main.c 'IS_BUILTIN(CONFIG_ZRAM) || IS_BUILTIN(CONFIG_CRYSTAL_HYBRIDSWAP)' '静默替代名单覆盖内建 Crystal zram'
  verify_marker kernel/module/main.c '"zram",' '静默替代名单含 zram'
  verify_marker kernel/module/main.c '"zsmalloc",' '静默替代名单含 zsmalloc'
  ok "LZ4KDS + SDDC 集成完成 (内建 crystal_hybridswap + zsmalloc, 默认 lz4kds, 同名厂商模块静默跳过)"
}
# ============================================================================
#  7. BBRv3 + IPSet + Qdisc 网络增强
# ============================================================================
# BBRv3 内核代码来自 third_party/networking/bbrv3 的固定补丁，不在构建时联网追上游。
# 补丁已按本地 ACK 6.6.165 基线 (24ed9ed6) 重基线，git apply --check 应无 fuzz 通过；
# 若以后升级 ACK 月更/LTS 后失败，应重新审查并重基补丁，绝不能静默回退或忽略 hunk。
stage_networking() {
  log "=========== [7/8] 移植 BBRv3 / IPSet / Qdisc ==========="

  if [ "$ENABLE_BBRV3" = 1 ]; then
    local src="$WORKSPACE/third_party/networking/bbrv3"
    local patch="$src/$BBRV3_PATCH"
    local actual_sha

    [ -f "$patch" ] || die "BBRv3 补丁缺失: $patch"
    [ "$ANDROID_VERSION" = 'android15' ] && [ "$KERNEL_VERSION" = '6.6' ] \
      || die "BBRv3 固定补丁只适用于 android15-6.6，当前为 $ANDROID_VERSION-$KERNEL_VERSION"
    grep -qx "SUBLEVEL = $BBRV3_BASELINE_SUBLEVEL" "$COMMON/Makefile" \
      || die "BBRv3 补丁按 ACK 6.6.$BBRV3_BASELINE_SUBLEVEL 重基线，当前源码 SUBLEVEL 不匹配；请重基补丁并更新脚本常量"
    actual_sha="$(sha256sum "$patch" | awk '{print $1}')"
    [ "$actual_sha" = "$BBRV3_PATCH_SHA256" ] \
      || die "BBRv3 补丁校验和不符: 期望 $BBRV3_PATCH_SHA256 实际 $actual_sha"
    log "BBRv3 补丁: $src/$BBRV3_PATCH (SHA-256 已校验)"

    # 本地补丁是干净的 git diff，apply_patch_file 会优先 git apply；不再依赖上游补丁的 fuzz。
    apply_patch_file "$patch" "BBRv3 backport (ACK 6.6.$BBRV3_BASELINE_SUBLEVEL 重基线)" \
      || die "BBRv3 补丁未完整应用；请检查基线并重基补丁，不能静默回退到 BBRv1"

    verify_marker net/ipv4/tcp_bbr3.c '#define BBR_VERSION' 'BBRv3 版本定义'
    verify_marker net/ipv4/tcp_bbr3.c 'static void bbr3_main(struct sock *sk, const struct rate_sample *rs)' 'BBRv3 主控制循环'
    verify_marker net/ipv4/tcp_bbr3.c 'tcp_register_congestion_control(&tcp_bbr_cong_ops)' 'BBRv3 拥塞控制注册'
    verify_marker net/ipv4/tcp_bbr3.c 'MODULE_LICENSE("Dual BSD/GPL")' 'BBRv3 许可证'
    verify_marker net/ipv4/Kconfig 'config TCP_CONG_BBR3' 'TCP_CONG_BBR3 Kconfig'
    verify_marker net/ipv4/Kconfig 'default "bbr3" if DEFAULT_BBR3' 'BBRv3 默认拥塞控制 Kconfig'
    verify_marker net/ipv4/Makefile 'obj-$(CONFIG_TCP_CONG_BBR3) += tcp_bbr3.o' 'tcp_bbr3.o 编译目标'
    verify_marker include/net/tcp.h 'TCP_CONG_WANTS_CE_EVENTS' 'BBRv3 TCP 速率采样/ECN ABI 扩展'
    verify_marker net/ipv4/tcp_input.c 'tcp_process_tlp_ack(sk, ack, flag, &rs);' 'BBRv3 TLP 恢复采样挂接'
    local tlp_calls
    tlp_calls="$(grep -c 'tcp_process_tlp_ack(sk, ack, flag, &rs);' "$COMMON/net/ipv4/tcp_input.c" || true)"
    [ "$tlp_calls" -ge 2 ] || die "BBRv3 TLP 挂接不完整: 只找到 $tlp_calls 处四参数调用 (期望 2)"
    ok "BBRv3 集成完成 (ACK 6.6.$BBRV3_BASELINE_SUBLEVEL 干净应用；仍属第三方实验性 backport)"
  else
    log "BBRv3  : 已按 --no-bbrv3 跳过"
  fi

  if [ "$ENABLE_IPSET" = 1 ]; then
    log "IPSet  : 由 defconfig 阶段编入内核类型，上限 $IPSET_MAX"
  else
    log "IPSet  : 已按 --no-ipset 跳过"
  fi
  if [ "$ENABLE_QDISC" = 1 ]; then
    log "Qdisc  : 由 defconfig 阶段编入 CAKE/connmark/TTL/HopLimit 支持"
  else
    log "Qdisc  : 已按 --no-qdisc 跳过"
  fi
}

# ============================================================================
#  8. defconfig 配置项
# ============================================================================
stage_defconfig() {
  log "=========== [8/8] 写入 defconfig (KSU / SUSFS / ADIOS / Unicode / LZ4KDS / BBRv3 / IPSet / Qdisc) ==========="
  local defconfig="$COMMON/arch/arm64/configs/gki_defconfig"
  [ -f "$defconfig" ] || die "defconfig 不存在: $defconfig"

  # KernelSU: 内建 (y)。钩子方式由 BakaSU kernel/Kconfig 的 "KernelSU Hooking Method"
  # choice 决定 (三选一, 互斥): default KSU_TRACEPOINT_HOOK = GKI 2.0 上游 tracepoint
  # syscall redirect, 不需要任何手工 hook 源码补丁 —— 这正是本工作流要的 GKI 形态。
  # 这里只显式关掉 KSU_MANUAL_HOOK: 它依赖 KSU != m, 且要求按 manual-integrate 文档手工改
  # fs/exec.c、fs/stat.c 等 (少一个 hook 直接编译失败), 一旦被别处打开就会让构建莫名失败。
  # 其余两个成员不写进 defconfig —— choice 的 default 是 KSU_TRACEPOINT_HOOK, 打开 SUSFS 时
  # 由下面的 CONFIG_KSU_SUSFS=y 顶替它; 手写 choice 成员反而会留下互相矛盾的残留行。
  disable_config "$defconfig" 'CONFIG_KSU_MANUAL_HOOK'
  enable_config "$defconfig" 'CONFIG_KSU=y'
  # BakaSU 管理器的主页版本信息直接显示内核传来的 KSU_VERSION_FULL，不会自动附加项目名。
  # 上游 Kconfig 默认 "%TAG_NAME%-%COMMIT_SHA%" 只能得到 v1.0.0-7b2d0aae;
  # kernel/Kbuild 将 %REPO_NAME% 固定展开为 BakaSU，显式拼接后管理器显示为
  # v1.0.0-7b2d0aae@BakaSU，恢复带 @BakaSU 品牌后缀的完整显示。
  set_config_value "$defconfig" 'CONFIG_KSU_FULL_NAME_FORMAT="%TAG_NAME%-%COMMIT_SHA%@%REPO_NAME%"'
  # BakaSU 的 kernel/Kbuild 在 CONFIG_KALLSYMS_ALL!=y 时会启用 tools/static_export_check.mk,
  # 要求 security/selinux/selinuxfs.c 等处的 static 符号已被导出 —— GKI 默认就带
  # CONFIG_KALLSYMS_ALL=y, 这里显式确保一次, 避免落到那条需要额外导出符号的分支上。
  enable_config "$defconfig" 'CONFIG_KALLSYMS_ALL=y'

  # 注意: 不写 CONFIG_KSU_NETISOLATE —— BakaSU (WGecy/BakaSU) 的 kernel/ 里没有
  # netisolate 子模块 (那是 BakaSU-Ultra 独有的), Kconfig 里也没有该符号; 写进去只会被
  # make gki_defconfig 静默丢弃, 反而让人误以为联网隔离已编进内核。
  #
  # 注意: 不写 CONFIG_NOMOUNT —— 该特性在 BakaSU 上游已被移除 (kernel/ 下没有 nomount/),
  # 所以构建产物里既不会有 ksu_nomount_init 符号, 也不会有 "NoMount: Loaded successfully" 串。
  # 关掉 KSU_MANUAL_HOOK 后, 钩子方式二选一: SUSFS 关时走 tracepoint, SUSFS 开时走 SUSFS 内联钩子
  # (CONFIG_KSU_SUSFS 也在同一个 choice 里, 与 KSU_TRACEPOINT_HOOK 互斥, 见下面的分支)。

  if [ "$ENABLE_SUSFS" = 1 ]; then
    # SUSFS 内核侧补丁已在 stage 3 打上, 钩子方式选 BakaSU 的 "SUSFS Inline Hook"
    # (与 KSU_TRACEPOINT_HOOK 互斥: 同一个 choice, 且它依赖 THREAD_INFO_IN_TASK && 64BIT;
    #  选中 SUSFS 后 tracepoint 自然落选, 不需要也不应该去写它的 not-set 行)
    local c
    for c in CONFIG_KSU_SUSFS=y \
             CONFIG_KSU_SUSFS_SUS_PATH=y \
             CONFIG_KSU_SUSFS_SUS_MOUNT=y \
             CONFIG_KSU_SUSFS_SUS_KSTAT=y \
             CONFIG_KSU_SUSFS_SPOOF_UNAME=y \
             CONFIG_KSU_SUSFS_ENABLE_LOG=y \
             CONFIG_KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS=y \
             CONFIG_KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG=y \
             CONFIG_KSU_SUSFS_OPEN_REDIRECT=y \
             CONFIG_KSU_SUSFS_SUS_MAP=y; do
      enable_config "$defconfig" "$c"
    done
  fi

  # ADIOS IO 调度器: 两项都 =y —— 不论 --adios-lock 取值, 内核默认调度器都是 adios
  # (后者 depends on MQ_IOSCHED_ADIOS=y, 必须同时打开); 拦截与否只由 -LOCK- 注入决定
  if [ "$ENABLE_ADIOS" = 1 ]; then
    enable_config "$defconfig" 'CONFIG_MQ_IOSCHED_ADIOS=y'
    enable_config "$defconfig" 'CONFIG_MQ_IOSCHED_DEFAULT_ADIOS=y'
  else
    disable_config "$defconfig" 'CONFIG_MQ_IOSCHED_DEFAULT_ADIOS'
    disable_config "$defconfig" 'CONFIG_MQ_IOSCHED_ADIOS'
  fi

  # Unicode 零宽字符绕过: 补丁让归一化不再忽略零宽字符, 前提是 CONFIG_UNICODE 编进内核
  # (GKI 基线 gki_defconfig 本来就有 CONFIG_UNICODE=y, 这里保险起见再确保一次;
  #  --no-unicode 时不动它 —— 绕过"修复"缺席不等于要关掉默认开启的 UNICODE)
  if [ "$ENABLE_UNICODE" = 1 ]; then
    enable_config "$defconfig" 'CONFIG_UNICODE=y'
  fi

  # LZ4KDS + SDDC zram 驱动 (crystal_hybridswap 6.6 迁移版):
  #   * 驱动自带完整 zram 数据面并注册 zram-control/class/zram0, 与通用 CONFIG_ZRAM 互斥 -> 关闭通用 ZRAM。
  #   * CONFIG_CRYSTAL_HYBRIDSWAP=y 把私有 zram + SDDC 管理器 + LZ4KD 编解码内建进 vmlinux; CI 只编
  #     Image, 内建后默认算法与 SDDC 才随内核到达设备, 不再依赖任何外部 zram.ko。
  #   * CONFIG_ZSMALLOC=y: 驱动复用内核 zsmalloc 存放压缩流/DELTA 对象 (Kconfig select, 这里显式固化)。
  #   * SDDC=y 开启 REF/ALIAS/DELTA 跨页相似性去重; SDDC_LZ4KD=y 提供普通+delta 的 LZ4KD 私有后端;
  #     SDDC_ZMS_NATIVE=y 让写回 ZMS 时原生保留 DELTA/ALIAS 线格式 (参考实现默认开启)。
  #   * CRYSTAL_HYBRIDSWAP_ZRAM_DEF_COMP="lz4kds" -> 开机默认 [lz4kds]; 不加 primary 算法锁,
  #     保留 sysfs comp_algorithm/recomp_algorithm 的内核正常语义。
  #   * 同名厂商 zram.ko/zsmalloc.ko/lzo*.ko 的加载请求由 module/main.c 补丁静默成功跳过。
  if [ "$ENABLE_LZ4KDS" = 1 ]; then
    disable_config "$defconfig" 'CONFIG_ZRAM'
    enable_config "$defconfig" 'CONFIG_CRYPTO_LZO=y'
    enable_config "$defconfig" 'CONFIG_ZSMALLOC=y'
    enable_config "$defconfig" 'CONFIG_CRYSTAL_HYBRIDSWAP=y'
    enable_config "$defconfig" 'CONFIG_CRYSTAL_HYBRIDSWAP_ZRAM_WRITEBACK=y'
    enable_config "$defconfig" 'CONFIG_CRYSTAL_HYBRIDSWAP_ZRAM_TRACK_ENTRY_ACTIME=y'
    enable_config "$defconfig" 'CONFIG_CRYSTAL_HYBRIDSWAP_SDDC=y'
    enable_config "$defconfig" 'CONFIG_CRYSTAL_HYBRIDSWAP_SDDC_LZ4KD=y'
    enable_config "$defconfig" 'CONFIG_CRYSTAL_HYBRIDSWAP_SDDC_ZMS_NATIVE=y'
    set_config_value "$defconfig" 'CONFIG_CRYSTAL_HYBRIDSWAP_ZRAM_DEF_COMP="lz4kds"'

    # modules.bzl 是 GKI 供设备侧构建/打包模块的清单; zram 与 zsmalloc 已内建, 对应模块条目同步移除。
    local bzl="$COMMON/modules.bzl"
    if [ -f "$bzl" ] && grep -qE '"drivers/block/zram/zram\.ko"|"mm/zsmalloc\.ko"' "$bzl"; then
      sed -i '/"drivers\/block\/zram\/zram\.ko",/d; /"mm\/zsmalloc\.ko",/d' "$bzl"
      if grep -qE '"drivers/block/zram/zram\.ko"|"mm/zsmalloc\.ko"' "$bzl"; then
        die "modules.bzl: zram.ko / zsmalloc.ko 条目未清理干净 (已改内建)"
      fi
      ok "modules.bzl: 已移除 zram.ko / zsmalloc.ko 条目 (zram/zsmalloc 已改内建)"
    fi
  fi

  # ---- BBRv3: 仅启用补丁新增的算法；默认选择 bbr3 是参考仓库行为，可用 --no-bbrv3-default 保留基线默认 ----
  if [ "$ENABLE_BBRV3" = 1 ]; then
    enable_config "$defconfig" 'CONFIG_TCP_CONG_BBR=y'
    enable_config "$defconfig" 'CONFIG_TCP_CONG_BBR3=y'
    if [ "$BBRV3_DEFAULT" = 1 ]; then
      enable_config "$defconfig" 'CONFIG_DEFAULT_BBR3=y'
      set_config_value "$defconfig" 'CONFIG_DEFAULT_TCP_CONG="bbr3"'
    fi
  fi

  # ---- IPSet: 内核集合框架 + bitmap/hash/list 类型 + iptables set 匹配；不会自动创建任何规则 ----
  # ACK 6.6 的 ip_set_net_init() 按此上限为每个 netns kvcalloc 指针表；默认 65534 与参考仓库一致，
  # arm64 上每个 netns 约预留 512 KiB 指针表；可用 --ipset-max 下调（例如 256）。
  if [ "$ENABLE_IPSET" = 1 ]; then
    local ipset_cfg
    for ipset_cfg in IP_SET IP_SET_BITMAP_IP IP_SET_BITMAP_IPMAC IP_SET_BITMAP_PORT \
      IP_SET_HASH_IP IP_SET_HASH_IPMARK IP_SET_HASH_IPPORT IP_SET_HASH_IPPORTIP \
      IP_SET_HASH_IPPORTNET IP_SET_HASH_IPMAC IP_SET_HASH_MAC \
      IP_SET_HASH_NETPORTNET IP_SET_HASH_NET IP_SET_HASH_NETNET \
      IP_SET_HASH_NETPORT IP_SET_HASH_NETIFACE IP_SET_LIST_SET \
      NETFILTER_XT_MATCH_ADDRTYPE NETFILTER_XT_SET NETFILTER_XT_TARGET_LOG \
      NETFILTER_XT_MATCH_RECENT IP6_NF_NAT IP6_NF_TARGET_MASQUERADE \
      IP_NF_TARGET_REJECT IP6_NF_TARGET_REJECT; do
      enable_config "$defconfig" "CONFIG_${ipset_cfg}=y"
    done
    set_config_value "$defconfig" "CONFIG_IP_SET_MAX=$IPSET_MAX"
  fi

  # ---- Qdisc / 流量控制：只增加编译能力，FQ/FQ_CODEL/WireGuard 基线已是 y；仍需系统用 tc/netlink 挂载才生效 ----
  if [ "$ENABLE_QDISC" = 1 ]; then
    local qdisc_cfg
    for qdisc_cfg in NET_SCH_FQ NET_SCH_FQ_CODEL NET_SCH_CAKE NET_ACT_CONNMARK \
      IP_NF_TARGET_TTL IP6_NF_TARGET_HL IP6_NF_MATCH_HL WIREGUARD; do
      enable_config "$defconfig" "CONFIG_${qdisc_cfg}=y"
    done
  fi

  # 构建信息 (供工作流生成 release notes)
  {
    echo "KSU_REPO=$KSU_REPO"
    echo "KSU_BRANCH=$KSU_BRANCH"
    echo "KSU_COMMIT=${KSU_COMMIT:-unknown}"
    echo "SUSFS_REPO=$SUSFS_REPO"
    echo "SUSFS_BRANCH=$SUSFS_BRANCH"
    echo "SUSFS_COMMIT=${SUSFS_COMMIT:-disabled}"
    # BakaSU 内建集成状态 (Built-In)。版本号算法与 BakaSU kernel/Kbuild 一致:
    # KSU_VERSION = 30000 + <git rev-list --count HEAD> + 700
    # 上游 BakaSU 已移除 NoMount, 因此不再记录任何 NOMOUNT_* 信息。
    echo "KSU_INTEGRATION=builtin"
    echo "KSU_COMMIT_FULL=${KSU_COMMIT_FULL:-unknown}"
    echo "KSU_VERSION_NAME=${KSU_VERSION_NAME:-unknown}"
    echo "KSU_DRIVER_VERSION=$((30000 + ${KSU_COUNT:-0} + 700))"
    echo "KSU_FULL_VERSION_FORMAT=%TAG_NAME%-%COMMIT_SHA%@%REPO_NAME%"
    echo "FUSEBPF=$([ "$ENABLE_FUSEBPF" = 1 ] && echo enabled || echo disabled)"
    echo "UNICODE_BYPASS=$([ "$ENABLE_UNICODE" = 1 ] && echo enabled || echo disabled)"
    echo "ADIOS=$([ "$ENABLE_ADIOS" = 1 ] && echo enabled || echo disabled)"
    echo "ADIOS_LOCK=$([ "$ENABLE_ADIOS" = 1 ] && echo "$ADIOS_LOCK" || echo n/a)"
    echo "ADIOS_DEFAULT=$([ "$ENABLE_ADIOS" = 1 ] && echo enabled || echo disabled)"
    echo "LZ4KDS=$([ "$ENABLE_LZ4KDS" = 1 ] && echo enabled || echo disabled)"
    echo "LZ4KDS_DRIVER=$([ "$ENABLE_LZ4KDS" = 1 ] && echo crystal_hybridswap || echo generic-zram)"
    echo "LZ4KDS_ZRAM_DEFAULT=$([ "$ENABLE_LZ4KDS" = 1 ] && echo lz4kds || echo baseline)"
    echo "LZ4KDS_ZRAM_BUILTIN=$([ "$ENABLE_LZ4KDS" = 1 ] && echo y || echo baseline-module)"
    echo "LZ4KDS_SDDC=$([ "$ENABLE_LZ4KDS" = 1 ] && echo y || echo disabled)"
    echo "LZ4KDS_MODULE_SHADOW=$([ "$ENABLE_LZ4KDS" = 1 ] && echo zram,zsmalloc,lzo,lzo_rle || echo disabled)"
    echo "BBRV3=$([ "$ENABLE_BBRV3" = 1 ] && echo enabled || echo disabled)"
    echo "BBRV3_DEFAULT=$([ "$BBRV3_DEFAULT" = 1 ] && echo bbr3 || echo baseline)"
    echo "BBRV3_PATCH_SHA256=${BBRV3_PATCH_SHA256}"
    echo "IPSET=$([ "$ENABLE_IPSET" = 1 ] && echo enabled || echo disabled)"
    echo "IPSET_MAX=$([ "$ENABLE_IPSET" = 1 ] && echo "$IPSET_MAX" || echo n/a)"
    echo "QDISC_EXTENSIONS=$([ "$ENABLE_QDISC" = 1 ] && echo enabled || echo disabled)"
  } > "$GKI_ROOT/ci-build-info.env"
  ok "构建信息已写入: $GKI_ROOT/ci-build-info.env"
}

# ============================================================================
#  执行
# ============================================================================
KSU_COMMIT=""
KSU_COMMIT_FULL=""
KSU_VERSION_NAME=""
KSU_COUNT=0
SUSFS_COMMIT=""

stage_ksu
[ "$ENABLE_FUSEBPF" = 1 ] && stage_fusebpf
[ "$ENABLE_SUSFS" = 1 ]   && stage_susfs
[ "$ENABLE_ADIOS" = 1 ]   && stage_adios
[ "$ENABLE_UNICODE" = 1 ] && stage_unicode_bypass
[ "$ENABLE_LZ4KDS" = 1 ]  && stage_lz4kds
stage_networking
stage_defconfig

REJ_LIST="$(find "$COMMON" -name '*.rej' | sort || true)"
if [ -n "$REJ_LIST" ]; then
  warn "存在未应用成功的补丁片段 (.rej):"
  # 用 here-string 读取 (管道会把 while 放进子 shell, die 后无法中断主流程)
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    printf '  --- %s ---\n' "$f"
    sed -n '1,20p' "$f" | sed 's/^/    /'
  done <<< "$REJ_LIST"
  [ "$ALLOW_REJ" = 1 ] || die "补丁未完整应用 (如确认无碍可用 --allow-rej 跳过)"
  warn "--allow-rej: 继续"
fi

log "================ 集成摘要 ================"
log "KernelSU : $KSU_REPO @ $KSU_BRANCH ($KSU_COMMIT)"
[ "$ENABLE_SUSFS" = 1 ]   && log "SUSFS    : $SUSFS_REPO @ $SUSFS_BRANCH ($SUSFS_COMMIT)"
[ "$ENABLE_FUSEBPF" = 1 ] && log "fusebpf  : third_party/fusebpf (v3, 无运行时开关)"
log "KSU 形态 : Built-In (CONFIG_KSU=y), 钩子方式由 BakaSU Kconfig choice 决定"
[ "$ENABLE_ADIOS" = 1 ]   && log "ADIOS    : third_party/adios (默认调度器=adios, 锁定=$ADIOS_LOCK)"
[ "$ENABLE_UNICODE" = 1 ] && log "Unicode  : third_party/unicode_bypass (零宽字符绕过修复)"
[ "$ENABLE_LZ4KDS" = 1 ]  && log "LZ4KDS   : third_party/lz4kds (crystal_hybridswap 私有 zram 内建, 默认 lz4kds + SDDC, 厂商同名模块静默跳过)"
[ "$ENABLE_BBRV3" = 1 ] && log "BBRv3    : third_party/networking/bbrv3 (ACK 6.6.$BBRV3_BASELINE_SUBLEVEL 重基线补丁, 默认选择=$([ "$BBRV3_DEFAULT" = 1 ] && echo bbr3 || echo baseline))"
[ "$ENABLE_IPSET" = 1 ] && log "IPSet    : 内核集合类型已编入 (max_sets=$IPSET_MAX)"
[ "$ENABLE_QDISC" = 1 ] && log "Qdisc    : CAKE/connmark/TTL/HopLimit 内核支持已编入 (策略由用户态挂载)"
log "内核树改动: $(git -C "$COMMON" status --porcelain | wc -l) 个文件"
log "========================================="
ok "BakaSU (Built-In 内建) + fusebpf + SUSFS + ADIOS + Unicode + LZ4KDS + SDDC + BBRv3/IPSet/Qdisc 集成完成"
