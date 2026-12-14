#!/bin/sh
# 单包 extras：APP 签名 / 图标注册 / **全屏 Web Clip** / launchd 保活。
#
# 硬约束：安装期绝不写 $DSH_HOME。旧版在这里 mkdir/chown -R $DSHHOME、跑
# `dsh-phone-bridge-ctl config-on`（改写 cordis.patch.yml）、写
# profiles/web/.npmrc 与 .dsh-market/state.json —— 全部已移除。
# 用户已有的对话、工作区、插件、npm 源、插件市场区域设置一律保留。
#
# +ios24.6：手机操控 MCP 的注册改到 dsh wrapper 里做 —— 每次启动 DSH 前
# 以当前用户（launchd = mobile）幂等追加一条 id 固定的 mcp-client，其它
# 插件行原样保留；安装脚本本身仍然一个字节都不碰用户数据。
#
# +ios24.1 升级修复（真机 401 黑屏根因）：
#   旧版只跑 `dsh-app-ctl enable`，其 do_bootstrap 里的 kickstart 不带 -k。
#   launchd 认为服务「已在运行」，于是升级后 3080 上仍是那个旧进程 —— 它内存里
#   是旧引擎树（processLaunchToken 随机生成），固定 token 的 Web Clip 必然
#   收到 401「dsh web authentication required; reopen the URL printed by dsh web.」。
#   同时旧 Web Clip 目录里可能还是无 token / 旧 token 的 URL，SpringBoard 有缓存。
#   本版：bootout 全部旧 label -> 清掉占端口的孤儿进程 -> 清理所有指向
#   127.0.0.1:${PORT} 的旧 DSH Web Clip -> 写全新 Web Clip -> bootstrap
#   + kickstart -k 强制换进程 -> 用固定 token 真探 303/200。
set -e
JB=/var/jb
APP="$JB/Applications/DSH.app"
ENT="$APP/entitlements.plist"
HELPER="$JB/usr/bin/dsh-app-helper"
DYLDIR="$JB/Library/MobileSubstrate/DynamicLibraries"
DYL="$DYLDIR/dsh-ios-control.dylib"
CTL="$JB/usr/bin/dsh-app-ctl"
BRCTL="$JB/usr/bin/dsh-phone-bridge-ctl"
LOGDIR="$JB/var/log/dsh-app"
D="$JB/usr/lib/dsh"
WCSRC="$D/webclip"
PORT="${DSH_WEB_PORT:-3080}"
# 单一真相源：构建期从 one-package/dsh-web-token 复制进包，与 Web Clip URL /
# launchd plist / apply_fixed_token_patch.cjs 缺省值逐字一致。
TOKEN=""
[ -f "$WCSRC/token" ] && TOKEN=$(tr -d '\r\n' < "$WCSRC/token" 2>/dev/null || true)
[ -n "$TOKEN" ] || TOKEN=dshios-fixed-token-8f3a2c
# 设备端为 SpringBoard 读取的真实路径；DSH_WEBCLIP_DIR 仅供沙箱实测隔离。
WCDIR="${DSH_WEBCLIP_DIR:-/var/mobile/Library/WebClips/133239ba-d3d0-422d-ba40-7945156fd8ea.webclip}"
WCLIB=$(dirname "$WCDIR")

# 包内系统文件权限（不涉及用户数据目录）。
# +ios24.10：DSHNativeApp 是主入口（原生实时进度 App），DSHLauncher 保留兜底。
chmod 755 "$APP/DSHNativeApp" "$APP/DSHLauncher" \
  "$JB/usr/bin/dsh-app-ctl" "$JB/usr/bin/dsh-daemon" \
  "$JB/usr/bin/dsh-app-ui" "$JB/usr/bin/dsh-phone-bridge-daemon" \
  "$JB/usr/bin/dsh-phone-bridge-ctl" "$JB/usr/bin/mcp-logreader" \
  "$JB/usr/bin/dsh-autostart" "$JB/usr/bin/dsh-autostart-agent" \
  "$D/node-safe" 2>/dev/null || true
chmod 644 "$APP/Info.plist" "$APP/entitlements.plist" "$APP"/*.png \
  "$JB/Library/LaunchAgents/dev.airdevs.dsh.agent.plist" 2>/dev/null || true
for f in "$JB/Library/LaunchDaemons/dev.airdevs.dsh.plist" \
         "$JB/Library/LaunchDaemons/dev.airdevs.dsh.phone-bridge.plist" \
         "$JB/Library/LaunchAgents/dev.airdevs.dsh.agent.plist" \
         "$DYL" \
         "$DYLDIR/dsh-ios-control.plist" \
         "$HELPER" "$JB/usr/bin/mcp-logreader"; do
  [ -f "$f" ] && chown 0:0 "$f" 2>/dev/null || true
done
[ -f "$HELPER" ] && chmod 4755 "$HELPER" 2>/dev/null || true
LDID=""; for c in "$JB/usr/bin/ldid" "$JB/bin/ldid" /usr/bin/ldid; do [ -x "$c" ] && { LDID="$c"; break; }; done
if [ -n "$LDID" ]; then
  [ -f "$ENT" ] && "$LDID" -S"$ENT" "$APP/DSHNativeApp" 2>/dev/null || true
  [ -f "$ENT" ] && "$LDID" -S"$ENT" "$APP/DSHLauncher" 2>/dev/null || true
  [ -f "$DYL" ] && "$LDID" -S "$DYL" 2>/dev/null || true
  # +ios30：内嵌 Gecko 的每个 Mach-O 都要单独签，否则 dlopen / appex 启动被拒
  if [ -d "$APP/Frameworks" ]; then
    GFOUND=$(find "$APP/Frameworks" -type f \( -name "*.dylib" -o -name "XUL" -o -name "GeckoShell" -o -name "GeckoView" \) 2>/dev/null)
    for _g in $GFOUND; do
      [ -f "$ENT" ] && "$LDID" -S"$ENT" "$_g" 2>/dev/null || true
    done
    GX="$APP/PlugIns/Reynard Helper.appex/Reynard Helper"
    if [ -f "$GX" ]; then
      GEN="$D/gecko-appex.entitlements"; [ -f "$GEN" ] || GEN="$ENT"
      "$LDID" -S"$GEN" "$GX" 2>/dev/null || true
    fi
    if [ -f "$APP/jb_ptrace_jit" ]; then
      JEN="$D/gecko-jit.entitlements"
      [ -f "$JEN" ] && "$LDID" -S"$JEN" "$APP/jb_ptrace_jit" 2>/dev/null || true
    fi
  fi
fi
# +ios30：升级清理旧版注入 SpringBoard 的 HUD 药丸（挡视野）；进度改走原生 Live Activity。
# 只删本包自己的两个文件，不碰其他插件；respring 后旧 dylib 从 SpringBoard 卸载。
HUD_WAS=0
if [ -f "$DYLDIR/dsh-ios-hud.dylib" ] || [ -f "$DYLDIR/dsh-ios-hud.plist" ]; then HUD_WAS=1; fi
rm -f "$DYLDIR/dsh-ios-hud.dylib" "$DYLDIR/dsh-ios-hud.plist" 2>/dev/null || true

# 日志在 jbroot 系统区，绝不 mkdir/chown $DSH_HOME/logs。
mkdir -p "$LOGDIR" 2>/dev/null || true

# 手机操控 bridge：只启动服务；MCP 注册由 dsh wrapper 在启动前幂等完成。
if [ -x "$BRCTL" ]; then "$BRCTL" enable >/dev/null 2>&1 || true; fi

# +ios24.11：daemon 会把实际选中端口写到 $LOGDIR/web-port（3080 空闲时就是 3080）。
# 探活前刷新一次，兼容动态端口；状态文件尚未出现时沿用 plist 的 3080。
refresh_port() {
    [ -f "$LOGDIR/web-port" ] || return 0
    _p=$(tr -d '\r\n\t ' < "$LOGDIR/web-port" 2>/dev/null || true)
    case "$_p" in ''|*[!0-9]*) : ;; *) PORT="$_p" ;; esac
}

# 真探活：只认 303（固定 token 换 cookie）或 200（已有会话），401 一律失败。
# 用 node-safe 零 JIT 启动器，不依赖 curl/nc，也不会在 A11 上 SIGBUS。
probe_ok() {
    refresh_port
    [ -x "$D/node-safe" ] || return 1
    "$D/node-safe" -e '
      const http=require("http");
      const path="/?token="+encodeURIComponent(process.argv[2]);
      const req=http.get({host:"127.0.0.1",port:Number(process.argv[1]),path,timeout:1500},r=>{
        r.resume(); process.exit((r.statusCode===303||r.statusCode===200)?0:1);
      });
      req.on("error",()=>process.exit(1));
      req.on("timeout",()=>{req.destroy();process.exit(1)});
    ' "$PORT" "$TOKEN" >/dev/null 2>&1
}

# --- 1) 强制换掉「已经在跑」的旧 DSH 进程 --------------------------------
LC=""
for c in "$JB/usr/bin/launchctl" "$JB/bin/launchctl" /usr/bin/launchctl /bin/launchctl; do
    [ -x "$c" ] && { LC="$c"; break; }
done
if [ -n "$LC" ]; then
    for L in dev.airdevs.dsh dev.airdevs.dsh-app; do
        "$LC" bootout "system/$L" >/dev/null 2>&1 || true
        "$LC" unload -w "$JB/Library/LaunchDaemons/$L.plist" >/dev/null 2>&1 || true
        "$LC" remove "$L" >/dev/null 2>&1 || true
    done
fi
# 清掉仍占着 3080 的孤儿 DSH（别的 label、终端手工启动、旧包残留）。
# 只匹配本包 CLI 形态，绝不误杀用户其它 node 进程。
for p in $(ps -eo pid,args 2>/dev/null | grep '[d]sh.*web --no-open --port' | \
           sed -n 's/^[[:space:]]*\([0-9][0-9]*\).*/\1/p'); do
    kill "$p" 2>/dev/null || true
done
# 等端口真正释放（仍有人应答就再等一轮，最多 3s）。
i=0; while [ "$i" -lt 10 ]; do
    probe_ok || break
    i=$((i+1)); sleep 0.3 2>/dev/null || true
done

# --- 2) +ios24.11：彻底移除 Web Clip 书签，桌面只留原生 App -----------------
# 旧版装过 Web Clip（无 token / 旧随机 token / 各种 Title），SpringBoard 还会缓存。
# 现在主入口就是随 deb 安装的原生 App（和官方桌面端一样），不再需要任何书签兜底。
# 这里清理所有指向本机 DSH loopback（127.0.0.1:任意端口 + 本包 token）的旧 Web Clip，
# 用户其它 Web Clip 一律不碰。按 token 前缀匹配，兼容动态端口与历史 3080。
if [ -d "$WCLIB" ]; then
    for d in "$WCLIB"/*.webclip; do
        [ -d "$d" ] || continue
        [ -f "$d/Info.plist" ] || continue
        if grep -q '127\.0\.0\.1:.*token=' "$d/Info.plist" 2>/dev/null || \
           grep -q 'dshios-fixed-token' "$d/Info.plist" 2>/dev/null; then
            rm -rf "$d" 2>/dev/null || true
        fi
    done
fi
# 明确不再写 WCDIR；若它还存在（本次或上次遗留），一并清掉。
rm -rf "$WCDIR" 2>/dev/null || true

# --- 3) 重新加载并强制 kickstart -k ---------------------------------------
if [ -n "$LC" ]; then
    PL="$JB/Library/LaunchDaemons/dev.airdevs.dsh.plist"
    "$LC" bootstrap system "$PL" >/dev/null 2>&1 || true
    "$LC" load -w "$PL" >/dev/null 2>&1 || true
    "$LC" kickstart -k "system/dev.airdevs.dsh" >/dev/null 2>&1 || true
fi
[ -x "$CTL" ] && "$CTL" ensure >/dev/null 2>&1 || true

# 3b) 自启兜底：系统域 bootstrap 之外，再拉起用户会话 agent。
# 部分 rootless 环境开机不扫描 /var/jb/Library/LaunchDaemons，旧版表现就是
# 「必须终端敲 dsh」。agent 在 SpringBoard 启动时探测 3080，未就绪才 exec
# dsh-daemon；已就绪直接退出，不会和系统域抢端口。
if [ -x "$JB/usr/bin/dsh-autostart" ]; then
    "$JB/usr/bin/dsh-autostart" repair >/dev/null 2>&1 || true
fi

# --- 4) 自检：等最多 ~15s，确认新引擎树用固定 token 放行 -------------------
READY=0
i=0; while [ "$i" -lt 30 ]; do
    if probe_ok; then READY=1; break; fi
    i=$((i+1)); sleep 0.5 2>/dev/null || true
done
if [ "$READY" -eq 1 ]; then
    echo "dsh: Web UI 已用固定 token 放行（303/Cookie 或 200），端口 $PORT。"
else
    echo "dsh: [warn] Web UI 尚未就绪；看日志 $LOGDIR/dsh-daemon.err.log 或跑 dsh-doctor。" >&2
    [ -x "$CTL" ] && "$CTL" restart >/dev/null 2>&1 || true
fi

# +ios24.10：native DSH.app 反转为主入口（原生实时进度），显式注册它的图标，
# 再让 SpringBoard 读取 Web Clip（兜底入口）。dsh-app-ctl register 会按 CFBundle
# +ios30：注册 Gecko 引擎扩展 + Live Activity Widget 扩展（appex 通过 XPC 拉起，不注册会白屏/不出岛）
for _APPEX in "$APP/PlugIns/Reynard Helper.appex" "$APP/PlugIns/DSHWidgetExtension.appex"; do
    [ -d "$_APPEX" ] || continue
    if command -v pluginkit >/dev/null 2>&1; then
        pluginkit -a "$_APPEX" 2>/dev/null || true
    elif [ -x "$JB/usr/bin/pluginkit" ]; then
        "$JB/usr/bin/pluginkit" -a "$_APPEX" 2>/dev/null || true
    fi
done
chown -R 501:501 "$APP" 2>/dev/null || true

# 找到 DSHNativeApp 并 uicache -p，这里直接调用它更稳；失败则退回手动 uicache -p。
[ -x "$CTL" ] && "$CTL" register >/dev/null 2>&1 || true
for U in "$JB/usr/bin/uicache" "$JB/bin/uicache" /usr/bin/uicache; do
    if [ -x "$U" ]; then
        "$U" -p "$APP" >/dev/null 2>&1 || true
        "$U" -a >/dev/null 2>&1 || true
        break
    fi
done


echo "DeepSeek Harness 单包：DSH 0.3.0-rc.2 + 原生 App（内嵌 Gecko Web UI）已就绪。"
echo "  +ios24.11：桌面只有随 deb 安装的原生 App —— 打开即全屏加载 DSH 官方 Web UI，"
echo "  观感与官方桌面端一致（无浏览器控件）；原生层若起不来会自动退回系统浏览器，绝不白屏。"
echo "  网页工作台 / 工作区 / 会话 / 插件全部保留；端口动态分配（3080 冲突自动递增），"
echo "  不占端口时不改变任何行为；从 App 或终端启动 dsh 都走同一引擎。"
echo "  灵动岛进度：由 App 原生 Live Activity 显示（不再注入 SpringBoard，不再挡视野）；"
echo "  旧版 HUD 插件已自动移除，respring 一次生效。"
echo "  不再安装任何 Web Clip 书签，旧的书签入口升级时已自动清除。"
echo "  若桌面仍是旧图标，请 respring 一次（SpringBoard 会缓存图标）。"
# 从带 HUD 的旧版升级：已加载进 SpringBoard 的 HUD dylib 只有重启才卸载，自动 respring 一次
if [ "$HUD_WAS" = "1" ]; then
    echo "  检测到旧 HUD，正在重启 SpringBoard 以卸载药丸..."
    killall -9 SpringBoard 2>/dev/null || "$JB/usr/bin/killall" -9 SpringBoard 2>/dev/null || true
fi
exit 0
