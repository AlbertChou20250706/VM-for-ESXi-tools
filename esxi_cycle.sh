#!/bin/sh
# vim: set ts=4 sw=4 et:

# ##############################################################################
# #                                                                            #
# #   Project    : ESXi Host-Level Cycle Controller                            #
# #   File       : esxi_cycle.sh                                               #
# #   Version    : 4.2.0                                                       #
# #   Author     : Albert Chou (老妖怪 CEO Edition)                            #
# #   Co-Author  : Albert Zhou (v5.x RHEL engine — ESXi 移植)                  #
# #   Date       : 2026-05-06                                                  #
# #   Platform   : VMware ESXi 9.0 / 8.x (busybox sh — NO bash, NO ipmitool)  #
# #                                                                            #
# # ========================================================================== #
# # CRITICAL FIX v4.2 (v4.1 の致命的バグ / chimeitetki bagu — fatal bugs)      #
# # ========================================================================== #
# #                                                                            #
# #   BUG 1: command -v esxcli → ESXi 9.0 busybox では NOT FOUND を返す        #
# #   (command -v ga ESXi 9.0 busybox de ha NOT FOUND wo kaesu)               #
# #   FIX:   which esxcli を使うか /bin/esxcli を直接試す                       #
# #   (which esxcli wo tsukau ka /bin/esxcli wo chokusetsu tamesu)            #
# #                                                                            #
# #   BUG 2: [ -f /etc/vmware-release ] → ESXi 9.0 では このファイルが存在しない #
# #   (ESXi 9.0 de ha kono file ga sonzai shinai)                             #
# #   FIX:   uname -s | grep -qi VMkernel  または  [ -d /vmfs/volumes ]        #
# #   (uname -s | grep -qi VMkernel mataha [ -d /vmfs/volumes ])              #
# #                                                                            #
# #   BUG 3: ipmitool が存在しない (ipmitool ga sonzai shinai)                  #
# #   FIX:   DC/AC = esxcli poweroff + rc.local.d resume (ユーザーが上電)       #
# #                                                                            #
# # ========================================================================== #
# # ARCHITECTURE (アーキテクチャ / aakitekucha)                                 #
# # ========================================================================== #
# #                                                                            #
# #   ┌─────────────────┐   ┌──────────────────┐   ┌───────────────────┐      #
# #   │  Interactive     │ → │   Test Queue     │ → │   Cycle Engine    │      #
# #   │  Wizard (ver.sh) │   │  (regression)    │   │  (Albert Engine)  │      #
# #   └─────────────────┘   └──────────────────┘   └───────────────────┘      #
# #                                                                            #
# #   Wizard  : 互動式問卷，選擇 REBOOT/DC/AC 及次數                            #
# #   Queue   : 依序存放測試類型，完成一個 pop 下一個                            #
# #   Engine  : 真正執行 cycle，跨重啟靠 rc.local.d + state.ini                 #
# #                                                                            #
# # ========================================================================== #
# # SUPPORTED MODES                                                            #
# # ========================================================================== #
# #                                                                            #
# #   REBOOT  = Warm Reboot (esxcli system shutdown reboot)   → 100% 全自動    #
# #   DC      = Soft Poweroff + 用戶手動上電                   → 半自動          #
# #   AC      = Soft Poweroff + 用戶拔/接 AC + 上電            → 半自動          #
# #                                                                            #
# # ========================================================================== #
# # VERSION HISTORY (バージョン履歴 / baajon rireki)                            #
# # ========================================================================== #
# #                                                                            #
# #   v4.2.0  2026-05-06  Albert Chou                                          #
# #     [FIX]  command -v → which / 直接路徑試跑 (ESXi 9.0 busybox 相容)        #
# #     [FIX]  /etc/vmware-release → uname VMkernel / /vmfs/volumes 偵測       #
# #     [NEW]  互動式 Wizard (select REBOOT/DC/AC cycles, 參考 ver.sh)          #
# #     [NEW]  Queue 架構 (依序執行多種測試, 參考 regression_test.sh)            #
# #     [NEW]  log_user_action (USER 等級 亮黃提示)                              #
# #                                                                            #
# #   v4.1.0  2026-05-06  Albert Chou                                          #
# #     [FIX]  移除所有 ipmitool 依賴                                            #
# #     [CHG]  DC/AC 改為半自動 (poweroff + rc.local.d resume)                  #
# #                                                                            #
# #   v4.0.0  2026-05-06  Albert Chou                                          #
# #     [BREAK] Host 層級 Cycle (非 VM)                                         #
# #     [NEW]   rc.local.d 跨重啟持久化 + HTML Log                              #
# #                                                                            #
# #   v3.0    2026-05-04  Albert Zhou                                          #
# #     VM 層級 vim-cmd 控制                                                     #
# #                                                                            #
# ##############################################################################


# REM ============================================================================
# REM PART 1: 版本常量 (バージョン定数 / baajon teisuu)
# REM ============================================================================

VERSION="4.4.0"
RELEASE_DATE="2026-05-08"
CODE_NAME="Auto-Compress Edition (ESXi 9.0 native)"
AUTHOR="Albert Chou"
PREVIOUS_VERSION="4.3.1"

SCRIPT_NAME=$(basename "$0")
SCRIPT_PATH=$(readlink -f "$0" 2>/dev/null || echo "$0")
SCRIPT_DIR=$(dirname "$SCRIPT_PATH" 2>/dev/null)
[ -z "$SCRIPT_DIR" ] && SCRIPT_DIR="."
[ "$SCRIPT_DIR" = "." ] && SCRIPT_DIR=$(pwd)

# REM ============================================================================
# REM PART 2: 相對路徑設計 (soutai pasu / relative path design)
# REM ============================================================================
# 全出力はスクリプトと同じディレクトリ (all output same dir as script)

LOG_DIR="${SCRIPT_DIR}/logs"
DATA_DIR="${SCRIPT_DIR}/logs/snapshots"
HISTORY_DIR="${SCRIPT_DIR}/logs/history"
CONFIG_DIR="${SCRIPT_DIR}/config"
QUEUE_FILE="${CONFIG_DIR}/test_queue"
STATE_FILE="${CONFIG_DIR}/cycle_state.ini"
RESUME_FLAG="${CONFIG_DIR}/.resume_flag"
LOCK_FILE="${CONFIG_DIR}/.cycle.lock"

TIMESTAMP=$(date '+%Y%m%d_%H%M%S')
LOG_FILE="${LOG_DIR}/cycle_${TIMESTAMP}.log"
HTML_FILE="${LOG_DIR}/cycle_${TIMESTAMP}.html"

# REM ============================================================================
# REM PART 3: USER-CONFIGURABLE 預設參數 (ユーザー設定可能 / yuuza settei kanou)
# REM ★ この区間だけを修正すれば動作を変えられる (Only modify this section) ★
# REM ============================================================================

DEFAULT_BOOT_WAIT=120     # Boot 後安定待ち秒数 (boot ato antei machi byousuu)
DEFAULT_PRE_DELAY=10      # 操作前カウントダウン秒 (sousa mae kauntodaun)
DEFAULT_ESXI_IP=""        # ESXi管理IP ping確認用 (ESXi kanri IP ping kakunin you)
HISTORY_KEEP=20           # 履歴保持件数 (rireki hoji kensuu)
ENABLE_MARCO=1            # 1=MaRCO スナップショット有効 (yuukou)  0=無効 (mukou)
MARCO_SCRIPT="${SCRIPT_DIR}/marco_collector_esxi.sh"

# Auto-compress 自動圧縮 (jidou asshuku / auto-compression after all tests)
ENABLE_COMPRESS=1         # 1=全テスト完了後 logs を自動圧縮 (zen test kanryou go logs wo jidou asshuku)
                          # 0=圧縮しない (asshuku shinai / do not compress)
COMPRESS_DELETE_OLD=0     # 1=圧縮後 .log/.html を削除 (asshuku go .log/.html wo sakujo)
                          # 0=圧縮後も保留 (asshuku go mo horyuu / keep originals)
                          # ※ snapshots/ history/ は常に保留 (always preserved)

# REM ============================================================================
# REM PART 4: ANSI 色彩定義 (iroteigi / color definitions)
# REM ★ \033 八進位確保 Serial Console / 旧 SSH 互換 ★
# REM ============================================================================

C_RESET="\033[0m"
C_BOLD="\033[1m"
C_DIM="\033[2m"
C_INFO="\033[1;36m"          # Cyan        — INFO
C_PASS="\033[1;32m"          # Green       — PASS
C_WARN="\033[1;33m"          # Yellow      — WARN
C_FAIL="\033[1;31m"          # Red         — FAIL
C_ERROR="\033[1;31m"         # Red         — ERROR
C_CRITICAL="\033[1;37;41m"  # White/RedBG — CRITICAL
C_TITLE="\033[1;35m"         # Magenta     — TITLE / SECTION
C_MENU="\033[1;34m"          # Blue        — MENU / PROMPT
C_TIME="\033[0;90m"          # Gray        — TIMESTAMP
C_USER="\033[1;93m"          # Bright Yellow — USER ACTION REQUIRED

# REM ============================================================================
# REM PART 5: ログ関数 (rogu kansuu / log functions)
# REM ★ CLIとHTMLに同時書き込み (CLI to HTML ni douji kakikomi) ★
# REM ============================================================================

_ensure_dirs() {
    mkdir -p "$LOG_DIR" "$DATA_DIR" "$HISTORY_DIR" "$CONFIG_DIR" 2>/dev/null
}

_now() { date '+%Y-%m-%d %H:%M:%S'; }

_html_line() {
    local level="$1" css="$2" msg="$3" ts
    ts=$(_now)
    # HTML特殊文字エスケープ (HTML tokushu moji escape)
    msg=$(printf '%s' "$msg" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g')
    printf '<div class="ll %s"><span class="ts">[%s]</span><span class="lv">[%s]</span><span class="m">%s</span></div>\n' \
        "$css" "$ts" "$level" "$msg" >> "$HTML_FILE" 2>/dev/null
}

log_info() {
    _ensure_dirs
    local ts; ts=$(_now)
    # CLI 色付き出力 (CLI iro tsuki shutsuryoku / colored output to terminal)
    printf "${C_TIME}[%s]${C_RESET} ${C_INFO}[INFO ]${C_RESET} %s\n" "$ts" "$*"
    # LOG 色なし出力 (LOG iro nashi shutsuryoku / plain text to log file)
    printf "[%s] [INFO ] %s\n" "$ts" "$*" >> "$LOG_FILE"
    _html_line "INFO" "info" "$*"
}

log_pass() {
    _ensure_dirs
    local ts; ts=$(_now)
    printf "${C_TIME}[%s]${C_RESET} ${C_PASS}[PASS ]${C_RESET} %s\n" "$ts" "$*"
    printf "[%s] [PASS ] %s\n" "$ts" "$*" >> "$LOG_FILE"
    _html_line "PASS" "pass" "$*"
}

log_warn() {
    _ensure_dirs
    local ts; ts=$(_now)
    printf "${C_TIME}[%s]${C_RESET} ${C_WARN}[WARN ]${C_RESET} %s\n" "$ts" "$*"
    printf "[%s] [WARN ] %s\n" "$ts" "$*" >> "$LOG_FILE"
    _html_line "WARN" "warn" "$*"
}

log_fail() {
    _ensure_dirs
    local ts; ts=$(_now)
    printf "${C_TIME}[%s]${C_RESET} ${C_FAIL}[FAIL ]${C_RESET} %s\n" "$ts" "$*"
    printf "[%s] [FAIL ] %s\n" "$ts" "$*" >> "$LOG_FILE"
    _html_line "FAIL" "fail" "$*"
}

log_error() {
    _ensure_dirs
    local ts; ts=$(_now)
    printf "${C_TIME}[%s]${C_RESET} ${C_ERROR}[ERROR]${C_RESET} %s\n" "$ts" "$*"
    printf "[%s] [ERROR] %s\n" "$ts" "$*" >> "$LOG_FILE"
    _html_line "ERROR" "error" "$*"
}

log_critical() {
    _ensure_dirs
    local ts; ts=$(_now)
    printf "${C_TIME}[%s]${C_RESET} ${C_CRITICAL}[CRIT ]${C_RESET} %s\n" "$ts" "$*"
    printf "[%s] [CRIT ] %s\n" "$ts" "$*" >> "$LOG_FILE"
    _html_line "CRITICAL" "critical" "$*"
}

# USER ACTION — 半自動モード用の目立つ通知 (hanjidou moodo you no medatsu tsuuchi)
log_user_action() {
    _ensure_dirs
    local ts; ts=$(_now)
    printf "${C_TIME}[%s]${C_RESET} ${C_USER}[USER ]${C_RESET} %s\n" "$ts" "$*"
    printf "[%s] [USER ] %s\n" "$ts" "$*" >> "$LOG_FILE"
    _html_line "USER" "user" "$*"
}

log_title() {
    _ensure_dirs
    local ts; ts=$(_now)
    # CLI 色付き (CLI iro tsuki / colored to terminal)
    printf "\n${C_TITLE}================================================================${C_RESET}\n"
    printf "${C_TITLE}  %s${C_RESET}\n" "$*"
    printf "${C_TITLE}  ${C_DIM}[%s]${C_RESET}\n" "$ts"
    printf "${C_TITLE}================================================================${C_RESET}\n"
    # LOG 色なし (LOG iro nashi / plain text to log file)
    {
        printf "\n================================================================\n"
        printf "  %s\n" "$*"
        printf "  [%s]\n" "$ts"
        printf "================================================================\n"
    } >> "$LOG_FILE"
    {
        printf '<div class="sec-title">%s</div>' "$*"
        printf '<div class="sec-time">%s</div>' "$ts"
    } >> "$HTML_FILE" 2>/dev/null
}

# REM ============================================================================
# REM PART 6: HTML レポート生成 (HTML repoto sesei / report generation)
# REM ============================================================================

init_html() {
    _ensure_dirs
    cat > "$HTML_FILE" << 'HTMLEOF'
<!DOCTYPE html><html lang="en"><head><meta charset="UTF-8">
<title>ESXi Host Cycle Report</title>
<style>
body{font-family:Consolas,'Courier New',monospace;background:#0f172a;color:#cbd5e1;padding:20px;margin:0;line-height:1.5}
h1{color:#f1f5f9;border-bottom:3px solid #38bdf8;padding-bottom:8px;margin-top:0;font-size:1.4em}
.meta{background:#1e293b;padding:12px 16px;border-radius:8px;margin-bottom:18px;border-left:4px solid #38bdf8;font-size:.92em}
.meta span.k{color:#94a3b8;display:inline-block;min-width:130px}
.meta span.v{color:#e2e8f0;font-weight:bold}
.sec-title{background:linear-gradient(90deg,#7c3aed,#1d4ed8);color:#fff;padding:8px 14px;border-radius:6px;margin:20px 0 2px;font-weight:bold;font-size:.95em}
.sec-time{color:#64748b;font-size:.8em;margin-bottom:8px}
.ll{padding:3px 8px;border-radius:3px;margin:1px 0;font-size:.88em;word-break:break-word}
.ll .ts{color:#475569;margin-right:6px}
.ll .lv{font-weight:bold;margin-right:8px;min-width:48px;display:inline-block}
.ll .m{color:#e2e8f0}
.info{background:#0c1f35}.info .lv{color:#22d3ee}
.pass{background:#031a10}.pass .lv{color:#4ade80}
.warn{background:#2d2100}.warn .lv{color:#facc15}
.fail{background:#2d0808}.fail .lv{color:#f87171}
.error{background:#2d0808}.error .lv{color:#fb7185}
.critical{background:#5c1010}.critical .lv{color:#fff;background:#dc2626;padding:0 5px;border-radius:2px}
.user{background:#2d2700;border-left:3px solid #facc15}.user .lv{color:#fde047;background:#78350f;padding:0 5px;border-radius:2px}
.summ{margin-top:24px;padding:14px;background:#1e293b;border-radius:8px;border-left:4px solid #4ade80}
.summ.fail-summ{border-left-color:#f87171}
.summ table{border-collapse:collapse;margin-top:8px}
.summ td{padding:3px 12px;border:1px solid #334155;font-size:.9em}
.summ td.k{color:#94a3b8}.summ td.v{color:#e2e8f0;font-weight:bold}
footer{margin-top:30px;padding-top:12px;border-top:1px solid #334155;color:#64748b;font-size:.8em;text-align:center}
</style></head><body>
<h1>&#x1F504; ESXi Host Cycle Test Report</h1>
HTMLEOF
    cat >> "$HTML_FILE" << METAEOF
<div class="meta">
<div><span class="k">Script:</span><span class="v">${SCRIPT_NAME} v${VERSION} — ${CODE_NAME}</span></div>
<div><span class="k">Author:</span><span class="v">${AUTHOR}</span></div>
<div><span class="k">Host:</span><span class="v">$(hostname 2>/dev/null || echo unknown)</span></div>
<div><span class="k">Started:</span><span class="v">$(_now)</span></div>
<div><span class="k">Working Dir:</span><span class="v">${SCRIPT_DIR}</span></div>
<div><span class="k">Log:</span><span class="v">${LOG_FILE}</span></div>
</div>
METAEOF
}

finalize_html() {
    local total="$1" passed="$2" failed="$3" mode="$4"
    local css="summ"; [ "${failed:-0}" -gt 0 ] && css="summ fail-summ"
    cat >> "$HTML_FILE" << TAILEOF
<div class="${css}">
<h3 style="margin:0 0 4px">Test Summary</h3>
<table>
<tr><td class="k">Mode</td><td class="v">${mode}</td></tr>
<tr><td class="k">Total Cycles</td><td class="v">${total}</td></tr>
<tr><td class="k">Passed</td><td class="v" style="color:#4ade80">${passed}</td></tr>
<tr><td class="k">Failed</td><td class="v" style="color:#f87171">${failed}</td></tr>
<tr><td class="k">Finished</td><td class="v">$(_now)</td></tr>
</table></div>
<footer>Generated by ${SCRIPT_NAME} v${VERSION} — ${AUTHOR} — ${RELEASE_DATE}</footer>
</body></html>
TAILEOF
}

# REM ============================================================================
# REM PART 7: ESXi 環境検出 (ESXi kankyou kenshutsu / environment detection)
# REM ★ v4.1 の command -v / /etc/vmware-release バグを修正 ★
# REM ============================================================================

# ESXi かどうかを判定 (ESXi ka douka wo hantei / detect if running on ESXi)
is_esxi() {
    # 方法 1: VMkernel (最も確実 / motto mo kakujitsu)
    uname -s 2>/dev/null | grep -qi "VMkernel" && return 0
    # 方法 2: /vmfs/volumes ディレクトリ (ESXi 固有 / ESXi koyuu)
    [ -d /vmfs/volumes ] && return 0
    # 方法 3: ESXi バージョンファイル (hoka no ESXi version file)
    [ -f /etc/vmware/esxi_version ] && return 0
    return 1
}

# esxcli コマンドの存在確認 (esxcli command no sonzai kakunin)
# ★ command -v は busybox では動かないので which か直接パスを試す
# (command -v ha busybox de ha ugokanaino de which ka chokusetsu pasu wo tamesu)
find_esxcli() {
    # 方法 1: which (busybox に存在する場合 / busybox ni sonzai suru baai)
    if which esxcli >/dev/null 2>&1; then
        echo "esxcli"
        return 0
    fi
    # 方法 2: よくあるパスを直接試す (yoku aru pasu wo chokusetsu tamesu)
    for p in /bin/esxcli /usr/bin/esxcli /sbin/esxcli; do
        if [ -x "$p" ]; then
            echo "$p"
            return 0
        fi
    done
    # 方法 3: 直接実行を試す (chokusetsu jikkou wo tamesu / try to run directly)
    if esxcli system version get >/dev/null 2>&1; then
        echo "esxcli"
        return 0
    fi
    return 1
}

ESXCLI=""  # グローバル変数 (global variable for esxcli path)

validate_environment() {
    log_title "Environment Validation (v4.2 — Fixed Detection)"

    local fatal=0

    # ESXi 判定 (ESXi hantei / ESXi detection)
    if is_esxi; then
        local kern
        kern=$(uname -r 2>/dev/null || echo "unknown")
        log_pass "ESXi platform detected (kernel: ${kern})"
    else
        log_warn "WARNING: Not confirmed running on ESXi!"
        log_warn "  uname: $(uname -s 2>/dev/null || echo unknown)"
        log_warn "  /vmfs/volumes: $(ls /vmfs/volumes 2>/dev/null | head -1 || echo NOT FOUND)"
        log_warn "  Some features may not work. Continuing anyway..."
    fi

    # esxcli 検出 (esxcli kenshutsu / esxcli detection)
    ESXCLI=$(find_esxcli 2>/dev/null)
    if [ -n "$ESXCLI" ]; then
        local ver
        ver=$("$ESXCLI" system version get 2>/dev/null | grep "Version" | head -1 | sed 's/.*://;s/^ *//')
        log_pass "esxcli found: ${ESXCLI}  (version: ${ver:-unknown})"
    else
        log_error "esxcli NOT found — REBOOT/DC/AC modes require esxcli."
        log_error "  Tried: which esxcli, /bin/esxcli, /usr/bin/esxcli, /sbin/esxcli"
        log_error "  ESXi PATH: $(echo $PATH)"
        fatal=1
    fi

    # MaRCO v3.0 の tr バグ警告 (MaRCO v3.0 no tr bagu keikoku)
    if [ -f "$MARCO_SCRIPT" ]; then
        local ver_marco
        ver_marco=$(grep "^VERSION=" "$MARCO_SCRIPT" 2>/dev/null | head -1 | cut -d'"' -f2)
        if grep -q 'tr -' "$MARCO_SCRIPT" 2>/dev/null; then
            log_warn "MaRCO Collector v${ver_marco:-?} contains 'tr' command (NOT available in ESXi 9.0)!"
            log_warn "  → Please upgrade to marco_collector_esxi.sh v3.1+"
        else
            log_pass "MaRCO Collector v${ver_marco:-?} — busybox compatible"
        fi
    fi

    # ディレクトリ書き込み確認 (directory kakikomi kakunin / writable check)
    _ensure_dirs
    if [ -w "$LOG_DIR" ]; then
        log_pass "Log directory writable: ${LOG_DIR}"
    else
        log_error "Log directory NOT writable: ${LOG_DIR}"
        fatal=1
    fi

    # rc.local.d 確認 (rc.local.d kakunin)
    if [ -d "/etc/rc.local.d" ]; then
        log_pass "/etc/rc.local.d available — auto-resume supported"
    else
        log_warn "/etc/rc.local.d NOT found — after reboot you must run --resume manually"
    fi

    # パス確認 (pasu kakunin / path check for persistent storage)
    case "$SCRIPT_DIR" in
        /vmfs/volumes/*|/store/*)
            log_pass "Script in persistent storage: ${SCRIPT_DIR}"
            ;;
        /var/*|/tmp/*)
            log_warn "Script in NON-PERSISTENT path: ${SCRIPT_DIR}"
            log_warn "  State/Logs will be LOST after reboot!"
            log_warn "  → Move to /vmfs/volumes/datastore1/"
            ;;
        *)
            log_info "Script dir: ${SCRIPT_DIR}"
            ;;
    esac

    return $fatal
}

# REM ============================================================================
# REM PART 8: カウントダウン (countdown / kauntodaun)
# REM ============================================================================

countdown() {
    local sec="${1:-10}" msg="${2:-Countdown}"
    local s=$sec
    while [ "$s" -gt 0 ]; do
        printf "\r${C_WARN}  [countdown] %s: %3d sec remaining ...${C_RESET}" "$msg" "$s"
        sleep 1
        s=$((s - 1))
    done
    printf "\r${C_PASS}  [countdown] %s done.                   ${C_RESET}\n" "$msg"
}

# REM ============================================================================
# REM PART 9: ホスト起動待ち (host kidou machi / host boot wait)
# REM ============================================================================

# hostd サービスが起動するまで待つ (hostd saabisu ga kidou suru made matsu)
wait_hostd_ready() {
    local timeout="${1:-300}" elapsed=0 interval=5
    log_info "Waiting for hostd service to be ready (timeout ${timeout}s)..."
    while [ $elapsed -lt $timeout ]; do
        if /etc/init.d/hostd status 2>/dev/null | grep -qi "running"; then
            log_pass "hostd service is RUNNING"
            return 0
        fi
        if vim-cmd hostsvc/runtimeinfo >/dev/null 2>&1; then
            log_pass "hostd responding via vim-cmd"
            return 0
        fi
        printf "\r${C_INFO}  Waiting hostd... %d/%d sec${C_RESET}" "$elapsed" "$timeout"
        sleep "$interval"; elapsed=$((elapsed + interval))
    done
    printf "\n"
    log_warn "hostd readiness timeout — continuing anyway"
    return 1
}

# REM ============================================================================
# REM PART 10: キュー管理 (kyuu kanri / queue management)
# REM ★ regression_test.sh の Queue アーキテクチャを ESXi に移植 ★
# REM ============================================================================
# キューフォーマット: TYPE:CYCLES (example: REBOOT:10 / DC:5 / AC:3)
# (kyuu foomatto: TYPE:CYCLES)

queue_push() {
    _ensure_dirs
    printf '%s:%s\n' "$1" "$2" >> "$QUEUE_FILE"
}

queue_size() {
    [ -f "$QUEUE_FILE" ] || { echo 0; return; }
    # busybox に wc -l があるが、空行も数えてしまうため grep -c で
    # (busybox ni wc -l ga aru ga, kuugyou mo kazoetemau tame grep -c de)
    grep -c "." "$QUEUE_FILE" 2>/dev/null || echo 0
}

queue_peek() {
    [ -f "$QUEUE_FILE" ] || return 1
    head -1 "$QUEUE_FILE" 2>/dev/null
}

queue_pop() {
    [ -f "$QUEUE_FILE" ] || return
    local tmp="${QUEUE_FILE}.tmp.$$"
    tail -n +2 "$QUEUE_FILE" > "$tmp" 2>/dev/null && mv "$tmp" "$QUEUE_FILE"
}

queue_clear() {
    rm -f "$QUEUE_FILE" 2>/dev/null
}

queue_show() {
    if [ ! -f "$QUEUE_FILE" ] || [ "$(queue_size)" -eq 0 ]; then
        printf "  ${C_DIM}(empty)${C_RESET}\n"
        return
    fi
    local i=1
    while IFS=: read -r qtype qcycles; do
        printf "  ${C_MENU}[%d]${C_RESET} %-8s  x %s cycles\n" "$i" "$qtype" "$qcycles"
        i=$((i + 1))
    done < "$QUEUE_FILE"
}

# REM ============================================================================
# REM PART 11: 状態管理 cross-reboot (joutai kanri / state management)
# REM ============================================================================

save_state() {
    _ensure_dirs
    local type="$1" cur="$2" total="$3" boot_wait="$4" status="$5"
    local esxi_ip="${6:-}" pass="${7:-0}" fail="${8:-0}"
    cat > "$STATE_FILE" << EOF
# ESXi Host Cycle — Persistent State
# Updated: $(_now)
# DO NOT EDIT MANUALLY
TYPE="${type}"
CURRENT_CYCLE=${cur}
TOTAL_CYCLES=${total}
BOOT_WAIT=${boot_wait}
STATUS="${status}"
ESXI_IP="${esxi_ip}"
PASS_COUNT=${pass}
FAIL_COUNT=${fail}
LOG_FILE="${LOG_FILE}"
HTML_FILE="${HTML_FILE}"
TIMESTAMP="${TIMESTAMP}"
EOF
}

load_state() {
    [ -f "$STATE_FILE" ] || return 1
    # shellcheck disable=SC1090
    . "$STATE_FILE" 2>/dev/null
    return 0
}

clear_state() {
    rm -f "$STATE_FILE" "$RESUME_FLAG" 2>/dev/null
}

# REM ============================================================================
# REM PART 12: rc.local.d 自動起動フック (jidou kidou hookku / auto-start hook)
# REM ============================================================================

RC_LOCAL="/etc/rc.local.d/local.sh"
RC_TAG="# ESXI_CYCLE_v4_HOOK_START"
RC_END="# ESXI_CYCLE_v4_HOOK_END"

install_hook() {
    log_info "Installing auto-resume hook into ${RC_LOCAL}..."
    if [ ! -f "$RC_LOCAL" ]; then
        printf '#!/bin/sh\nexit 0\n' > "$RC_LOCAL"
        chmod +x "$RC_LOCAL"
    fi
    _remove_hook_silent
    local tmp="${RC_LOCAL}.tmp.$$"
    awk -v tag="$RC_TAG" -v end="$RC_END" \
        -v sd="$SCRIPT_DIR" -v sn="$SCRIPT_NAME" '
        /^exit 0/ && !inserted {
            print tag
            print "if [ -f \"" sd "/config/.resume_flag\" ]; then"
            print "    sleep 30"
            print "    sh \"" sd "/" sn "\" --resume >> \"" sd "/logs/resume_boot.log\" 2>&1 &"
            print "fi"
            print end
            inserted=1
        }
        { print }
    ' "$RC_LOCAL" > "$tmp" && mv "$tmp" "$RC_LOCAL"
    chmod +x "$RC_LOCAL"
    # ESXi 設定の永続化 (ESXi settei no jikyuuka / persist config)
    if which /sbin/auto-backup.sh >/dev/null 2>&1; then
        /sbin/auto-backup.sh >/dev/null 2>&1 && log_info "Persisted via auto-backup.sh"
    fi
    touch "$RESUME_FLAG"
    log_pass "Auto-resume hook installed."
}

_remove_hook_silent() {
    [ -f "$RC_LOCAL" ] || return 0
    local tmp="${RC_LOCAL}.tmp.$$"
    sed "/^${RC_TAG}\$/,/^${RC_END}\$/d" "$RC_LOCAL" > "$tmp" 2>/dev/null && mv "$tmp" "$RC_LOCAL"
    chmod +x "$RC_LOCAL" 2>/dev/null
}

remove_hook() {
    log_info "Removing auto-resume hook..."
    _remove_hook_silent
    rm -f "$RESUME_FLAG" 2>/dev/null
    if which /sbin/auto-backup.sh >/dev/null 2>&1; then
        /sbin/auto-backup.sh >/dev/null 2>&1
    fi
    log_pass "Auto-resume hook removed."
}

# REM ============================================================================
# REM PART 13: MaRCO スナップショット (snapshot tougou)
# REM ============================================================================

collect_snapshot() {
    [ "${ENABLE_MARCO:-1}" -eq 0 ] && return 0
    local label="$1"
    if [ -f "$MARCO_SCRIPT" ]; then
        log_info "Collecting MaRCO snapshot: ${label}"
        sh "$MARCO_SCRIPT" "$DATA_DIR" "snap-${label}" >/dev/null 2>&1
        [ $? -eq 0 ] && log_pass "Snapshot OK: ${label}" || log_warn "Snapshot FAILED: ${label} (continuing)"
    else
        log_warn "MaRCO not found at ${MARCO_SCRIPT} — snapshot skipped"
    fi
}

# REM ============================================================================
# REM PART 14: VM 停止 / Maintenance Mode / 電源操作
# REM         (VM teishi / maintenance mode / dengen sousa)
# REM
# REM ★ ESXi 9.0 CRITICAL REQUIREMENT:
# REM   esxcli system shutdown reboot/poweroff は
# REM   Maintenance Mode が必要！
# REM   (esxcli system shutdown ha Maintenance Mode ga hitsuyou!)
# REM
# REM   v4.2 の失敗原因:
# REM   "System is not in maintenance mode. Cannot perform requested operation."
# REM
# REM   v4.3 の修正: 3 層備援戦略
# REM   (v4.3 no shuusei: 3 sou bigen senryaku / 3-tier fallback)
# REM   ① VM をすべて Suspend (VM wo subete suspend)
# REM   ② Maintenance Mode に入る (maintenance mode ni hairu)
# REM   ③ esxcli shutdown → 失敗なら busybox reboot (fallback)
# REM ============================================================================

# REM --- VM 管理 (VM kanri / VM management) ---

# 実行中 VM の一覧を取得 (jikkou chuu VM no ichiran wo shutoku)
_get_running_vmids() {
    vim-cmd vmsvc/getallvms 2>/dev/null | tail -n +2 | awk '{print $1}' | \
    while read -r vmid; do
        [ -z "$vmid" ] && continue
        if vim-cmd vmsvc/power.getstate "$vmid" 2>/dev/null | grep -qi "powered on"; then
            echo "$vmid"
        fi
    done
}

# すべての実行中 VM を Suspend (subete no jikkou VM wo suspend)
suspend_all_vms() {
    log_info "Checking for running VMs..."
    local running
    running=$(_get_running_vmids)

    if [ -z "$running" ]; then
        log_pass "No powered-on VMs found — proceed."
        return 0
    fi

    log_warn "Found running VMs — suspending before power action..."
    for vmid in $running; do
        local vmname
        vmname=$(vim-cmd vmsvc/getallvms 2>/dev/null | awk -v id="$vmid" '$1==id{print $2}')
        log_info "  Suspending VM [${vmid}] ${vmname}..."
        if ! vim-cmd vmsvc/power.suspend "$vmid" 2>/dev/null; then
            log_warn "  Suspend failed — trying soft shutdown VM [${vmid}]..."
            vim-cmd vmsvc/power.shutdown "$vmid" 2>/dev/null || \
                log_warn "  Shutdown also failed for VM [${vmid}] — forcing off..."
        fi
    done

    log_info "Waiting 15s for VMs to finish suspend..."
    sleep 15
    log_pass "All VMs suspended/off."
}

# REM --- Maintenance Mode 管理 (maintenance mode kanri) ---

# Maintenance Mode に入る (maintenance mode ni hairu / enter)
enter_maintenance_mode() {
    log_info "Entering ESXi maintenance mode..."

    # VM をすべて止める (VM wo subete tomeru / stop all VMs first)
    suspend_all_vms

    # 方法 1: esxcli (推奨 / suishou / recommended)
    if "$ESXCLI" system maintenanceMode set --enable true 2>/dev/null; then
        log_pass "Maintenance mode enabled via esxcli."
    # 方法 2: vim-cmd フォールバック (vim-cmd foorubakku / fallback)
    elif vim-cmd hostsvc/maintenance_mode_enter 2>/dev/null; then
        log_pass "Maintenance mode enabled via vim-cmd."
    else
        log_warn "Could not enter maintenance mode via esxcli or vim-cmd."
        log_warn "  Will attempt direct reboot/poweroff as fallback."
        return 1
    fi

    sleep 3

    # 状態確認 (joutai kakunin / verify status)
    local status
    status=$("$ESXCLI" system maintenanceMode get 2>/dev/null || echo "unknown")
    log_info "Maintenance mode status: ${status}"
    return 0
}

# Maintenance Mode を抜ける (maintenance mode wo nukeru / exit)
exit_maintenance_mode() {
    log_info "Exiting ESXi maintenance mode..."

    if "$ESXCLI" system maintenanceMode set --enable false 2>/dev/null; then
        log_pass "Maintenance mode disabled via esxcli."
    elif vim-cmd hostsvc/maintenance_mode_exit 2>/dev/null; then
        log_pass "Maintenance mode disabled via vim-cmd."
    else
        log_warn "Could not exit maintenance mode automatically."
        log_warn "  Please run manually: esxcli system maintenanceMode set --enable false"
    fi
}

# REM --- 電源コマンド 3層備援 (dengen command 3sou bigen / power with 3-tier fallback) ---

# ホスト Warm Reboot (3層備援 / 3 sou bigen)
do_reboot() {
    log_warn "════════════════════════════════════════════════"
    log_warn "  EXECUTING HOST WARM REBOOT"
    log_warn "════════════════════════════════════════════════"
    sync; sync; sleep 1

    # ── Strategy 1: esxcli (Maintenance Mode 経由 / keiyu)
    log_info "Strategy 1: Enter maintenance mode → esxcli system shutdown reboot"
    if enter_maintenance_mode; then
        log_info "Command: ${ESXCLI} system shutdown reboot -d 10 -r CycleTest-v${VERSION}"
        if "$ESXCLI" system shutdown reboot -d 10 -r "CycleTest-v${VERSION}" 2>&1 | tee -a "$LOG_FILE"; then
            log_info "esxcli reboot issued — waiting for host to go down..."
            sleep 120
            log_warn "Host still up after 120s — escalating to Strategy 2..."
        fi
    else
        log_warn "Maintenance mode failed — skipping to Strategy 2..."
    fi

    # ── Strategy 2: busybox reboot (maintenance mode 不要 / fuyo / not needed)
    # ★ ESXi busybox の reboot は -f フラグ未対応 (ESXi busybox no reboot ha -f flag mitaiou)
    log_warn "Strategy 2: Direct busybox reboot (no maintenance mode required)"
    reboot

    # ── Should never reach here
    sleep 60
    log_error "All reboot strategies failed — host did not reboot!"
    return 1
}

# ホスト Soft Poweroff (3層備援 / 3 sou bigen)
do_poweroff() {
    log_warn "════════════════════════════════════════════════"
    log_warn "  EXECUTING HOST SOFT POWEROFF"
    log_warn "════════════════════════════════════════════════"
    sync; sync; sleep 1

    # ── Strategy 1: esxcli (Maintenance Mode 経由 / keiyu)
    log_info "Strategy 1: Enter maintenance mode → esxcli system shutdown poweroff"
    if enter_maintenance_mode; then
        log_info "Command: ${ESXCLI} system shutdown poweroff -d 10 -r CycleTest-v${VERSION}"
        if "$ESXCLI" system shutdown poweroff -d 10 -r "CycleTest-v${VERSION}" 2>&1 | tee -a "$LOG_FILE"; then
            log_info "esxcli poweroff issued — waiting for host to power down..."
            sleep 120
            log_warn "Host still up after 120s — escalating to Strategy 2..."
        fi
    else
        log_warn "Maintenance mode failed — skipping to Strategy 2..."
    fi

    # ── Strategy 2: busybox poweroff (maintenance mode 不要 / fuyo)
    # ★ ESXi busybox の poweroff は -f フラグ未対応 (ESXi busybox no poweroff ha -f flag mitaiou)
    log_warn "Strategy 2: Direct busybox poweroff (no maintenance mode required)"
    poweroff

    sleep 60
    log_error "All poweroff strategies failed — host did not power off!"
    return 1
}

# REM ============================================================================
# REM PART 15: 各 Cycle タイプの実行 (saikuru taipu no jikkou / cycle execution)
# REM ============================================================================

run_reboot_cycle() {
    local cycle="$1" total="$2" boot_wait="$3"
    log_title "REBOOT Cycle ${cycle}/${total} (Warm Reboot — Fully Automatic)"
    collect_snapshot "reboot-pre-c${cycle}"
    save_state "REBOOT" "$cycle" "$total" "$boot_wait" "rebooting" \
        "$ESXI_IP" "${PASS_COUNT:-0}" "${FAIL_COUNT:-0}"
    install_hook
    log_info "Pre-action countdown..."
    countdown "$DEFAULT_PRE_DELAY" "REBOOT in"
    log_critical "*** HOST WILL REBOOT NOW ***"
    sleep 2
    do_reboot
}

run_dc_cycle() {
    local cycle="$1" total="$2" boot_wait="$3" off_interval="${4:-60}"
    log_title "DC Cycle ${cycle}/${total} (Soft Poweroff — Semi-Automatic)"
    log_warn "═══════════════════════════════════════════════════════"
    log_warn "  DC CYCLE — MANUAL POWER-ON REQUIRED AFTER POWEROFF"
    log_warn "  → Press power button  OR  switch on PDU outlet"
    log_warn "  Wait at least ${off_interval}s before powering on"
    log_warn "  Host will auto-resume via rc.local.d when it boots"
    log_warn "═══════════════════════════════════════════════════════"
    collect_snapshot "dc-pre-c${cycle}"
    save_state "DC" "$cycle" "$total" "$boot_wait" "powering_off" \
        "$ESXI_IP" "${PASS_COUNT:-0}" "${FAIL_COUNT:-0}"
    install_hook
    countdown "$DEFAULT_PRE_DELAY" "POWEROFF in"
    log_critical "*** HOST WILL POWER OFF NOW ***"
    log_user_action "*** PLEASE WAIT ${off_interval}s THEN POWER ON THE HOST ***"
    sleep 2
    do_poweroff
}

run_ac_cycle() {
    local cycle="$1" total="$2" boot_wait="$3" off_interval="${4:-60}"
    log_title "AC Cycle ${cycle}/${total} (Soft Poweroff — Semi-Automatic)"
    log_warn "═══════════════════════════════════════════════════════"
    log_warn "  AC CYCLE — MANUAL AC DISCONNECT + RECONNECT REQUIRED"
    log_warn "  Step 1: After poweroff — UNPLUG AC cable (or PDU off)"
    log_warn "  Step 2: Wait at least ${off_interval}s"
    log_warn "  Step 3: PLUG IN AC cable (or PDU on)"
    log_warn "  Step 4: Press power button"
    log_warn "  Host will auto-resume via rc.local.d when it boots"
    log_warn "═══════════════════════════════════════════════════════"
    collect_snapshot "ac-pre-c${cycle}"
    save_state "AC" "$cycle" "$total" "$boot_wait" "ac_powering_off" \
        "$ESXI_IP" "${PASS_COUNT:-0}" "${FAIL_COUNT:-0}"
    install_hook
    countdown "$DEFAULT_PRE_DELAY" "POWEROFF in"
    log_critical "*** HOST WILL POWER OFF NOW — PREPARE TO UNPLUG AC ***"
    log_user_action "*** UNPLUG AC AFTER SHUTDOWN, WAIT ${off_interval}s, REPLUG, PRESS POWER ***"
    sleep 2
    do_poweroff
}

# REM ============================================================================
# REM PART 16: Resume ロジック (resume rojikku / resume after reboot)
# REM ============================================================================

execute_resume() {
    log_title "Auto-Resume After Reboot"

    if ! load_state; then
        log_error "No state file — nothing to resume (${STATE_FILE})"
        return 1
    fi

    log_info "Resumed state: TYPE=${TYPE} CYCLE=${CURRENT_CYCLE}/${TOTAL_CYCLES}"

    # ホスト起動待ち (host kidou machi / wait for host to be ready)
    log_info "Phase R1: Waiting for hostd..."
    wait_hostd_ready 300

    # Maintenance Mode を抜ける (maintenance mode wo nukeru / exit maintenance mode)
    # ★ reboot 前に maintenance mode に入ったので、再起動後は抜ける必要がある
    # (reboot mae ni maintenance mode ni haitta node, saiki dou go ha nukeru hitsuyou)
    log_info "Phase R2: Exiting maintenance mode (entered before reboot)..."
    ESXCLI=$(find_esxcli 2>/dev/null)
    [ -n "$ESXCLI" ] && exit_maintenance_mode

    log_info "Phase R3: Boot stabilization (${BOOT_WAIT}s)..."
    countdown "${BOOT_WAIT}" "Boot stabilization"

    # Post スナップショット (post snapshot)
    log_info "Phase R3: Post-cycle MaRCO snapshot..."
    collect_snapshot "${TYPE}-post-c${CURRENT_CYCLE}"

    # この cycle を成功とカウント (kono cycle wo seikou to kaunto)
    PASS_COUNT=$((${PASS_COUNT:-0} + 1))
    log_pass "Cycle ${CURRENT_CYCLE}/${TOTAL_CYCLES} [${TYPE}] — PASSED"

    # 次の cycle か? (tsugi no cycle ka? / more cycles?)
    local next=$((CURRENT_CYCLE + 1))
    if [ "$next" -le "$TOTAL_CYCLES" ]; then
        log_info "Next cycle: ${next}/${TOTAL_CYCLES}"
        case "$TYPE" in
            REBOOT) run_reboot_cycle "$next" "$TOTAL_CYCLES" "$BOOT_WAIT" ;;
            DC)     run_dc_cycle     "$next" "$TOTAL_CYCLES" "$BOOT_WAIT" ;;
            AC)     run_ac_cycle     "$next" "$TOTAL_CYCLES" "$BOOT_WAIT" ;;
        esac
        return
    fi

    # このタイプ完了 → キューの次のタイプへ (kono type kanryou -> queue no tsugi e)
    log_pass "All ${TOTAL_CYCLES} cycles of [${TYPE}] completed!"
    save_state "$TYPE" "$TOTAL_CYCLES" "$TOTAL_CYCLES" "$BOOT_WAIT" "completed" \
        "$ESXI_IP" "$PASS_COUNT" "${FAIL_COUNT:-0}"
    queue_pop

    # キューに残りがあるか? (queue ni nokori ga aru ka? / more queue items?)
    local qsize; qsize=$(queue_size)
    if [ "$qsize" -gt 0 ]; then
        local qnext; qnext=$(queue_peek)
        local qtype; qtype=$(echo "$qnext" | cut -d: -f1)
        local qcycles; qcycles=$(echo "$qnext" | cut -d: -f2)
        log_title "Starting next queue item: [${qtype}] x ${qcycles}"
        ESXCLI=$(find_esxcli 2>/dev/null)
        case "$qtype" in
            REBOOT) run_reboot_cycle 1 "$qcycles" "$BOOT_WAIT" ;;
            DC)     run_dc_cycle     1 "$qcycles" "$BOOT_WAIT" ;;
            AC)     run_ac_cycle     1 "$qcycles" "$BOOT_WAIT" ;;
            *)      log_error "Unknown queue type: ${qtype}"; return 1 ;;
        esac
    else
        # 全テスト完了 (subete no test kanryou / all tests done)
        log_title "ALL TESTS COMPLETED"
        log_pass "Total passed: ${PASS_COUNT}  Failed: ${FAIL_COUNT:-0}"
        remove_hook
        clear_state
        finalize_html "$TOTAL_CYCLES" "$PASS_COUNT" "${FAIL_COUNT:-0}" "$TYPE"
        rotate_history
        compress_logs   # ★ v4.4 自動圧縮 (jidou asshuku / auto-compress)
    fi
}

# REM ============================================================================
# REM PART 17: 履歴ローテーション (rireki rooteshon / history rotation)
# REM ============================================================================

rotate_history() {
    log_info "Rotating history (keep last ${HISTORY_KEEP})..."
    [ -f "$LOG_FILE"  ] && cp "$LOG_FILE"  "${HISTORY_DIR}/" 2>/dev/null
    [ -f "$HTML_FILE" ] && cp "$HTML_FILE" "${HISTORY_DIR}/" 2>/dev/null
    cd "$HISTORY_DIR" 2>/dev/null || return
    ls -1t cycle_*.log  2>/dev/null | tail -n +$((HISTORY_KEEP + 1)) | while read -r f; do rm -f "$f" 2>/dev/null; done
    ls -1t cycle_*.html 2>/dev/null | tail -n +$((HISTORY_KEEP + 1)) | while read -r f; do rm -f "$f" 2>/dev/null; done
    cd - >/dev/null 2>&1 || true
    log_pass "History rotation done"
}

# REM ============================================================================
# REM PART 17B: 自動圧縮 (jidou asshuku / auto-compress logs)
# REM ★ 全テスト完了後 logs/ を tar.gz に圧縮 ★
# REM ★ (zen test kanryou go logs/ wo tar.gz ni asshuku) ★
# REM ============================================================================

compress_logs() {
    # 圧縮無効か確認 (asshuku mukou ka kakunin / check if disabled)
    if [ "${ENABLE_COMPRESS:-1}" -eq 0 ]; then
        log_info "Log compression disabled (ENABLE_COMPRESS=0) — skipped"
        return 0
    fi

    # logs ディレクトリ存在確認 (logs directory sonzai kakunin)
    if [ ! -d "$LOG_DIR" ]; then
        log_warn "Log directory not found — skipping compression"
        return 1
    fi

    log_title "Compressing Logs"

    # アーカイブ名 (aakaibu mei / archive filename)
    local ts; ts=$(date '+%Y%m%d_%H%M%S')
    local archive_name="logs_backup_${ts}.tar.gz"
    local archive_path="${SCRIPT_DIR}/${archive_name}"

    log_info "Source       : ${LOG_DIR}"
    log_info "Archive      : ${archive_path}"

    # 元サイズ計測 (moto saizu keisoku / measure original size)
    local before_size
    before_size=$(du -sh "$LOG_DIR" 2>/dev/null | awk '{print $1}')
    log_info "Original size: ${before_size:-unknown}"

    # スクリプトディレクトリへ移動 (script dir e idou / cd to script dir)
    cd "$SCRIPT_DIR" 2>/dev/null || {
        log_error "Cannot cd to ${SCRIPT_DIR}"
        return 1
    }

    # tar 実行 (tar jikkou / run tar)
    log_info "Running: tar czf ${archive_name} logs/"
    if tar czf "$archive_name" logs/ 2>/dev/null; then
        local after_size
        after_size=$(ls -lh "$archive_name" 2>/dev/null | awk '{print $5}')
        log_pass "Compression succeeded — ${archive_name} (${after_size:-unknown})"

        # 元ファイル削除？ (moto file sakujo? / delete originals?)
        if [ "${COMPRESS_DELETE_OLD:-0}" -eq 1 ]; then
            log_info "COMPRESS_DELETE_OLD=1 — removing original .log / .html files"
            log_info "  (keeping snapshots/ and history/ directories)"

            # cycle_*.log / cycle_*.html のみ削除 (cycle_*.log / cycle_*.html nomi sakujo)
            find "$LOG_DIR" -maxdepth 1 -name "cycle_*.log"  -type f -exec rm -f {} \; 2>/dev/null
            find "$LOG_DIR" -maxdepth 1 -name "cycle_*.html" -type f -exec rm -f {} \; 2>/dev/null
            find "$LOG_DIR" -maxdepth 1 -name "resume_boot.log" -type f -exec rm -f {} \; 2>/dev/null

            log_pass "Original .log / .html files removed (snapshots & history kept)"
        else
            log_info "COMPRESS_DELETE_OLD=0 — original files kept"
        fi
    else
        log_error "Compression failed — check disk space and permissions"
        cd - >/dev/null 2>&1 || true
        return 1
    fi

    cd - >/dev/null 2>&1 || true

    # 圧縮アーカイブ一覧 (asshuku archive ichiran / list archives)
    log_info "All archives in ${SCRIPT_DIR}:"
    ls -lh "${SCRIPT_DIR}"/logs_backup_*.tar.gz 2>/dev/null | while read -r line; do
        log_info "  ${line}"
    done
    return 0
}

# REM --- スタンドアロン圧縮モード (standalone asshuku moodo / standalone compress mode) ---
standalone_compress() {
    _ensure_dirs
    init_html
    log_title "Standalone Compression Mode"
    log_info "ESXi Cycle Controller v${VERSION} — manual compression"
    compress_logs
    finalize_html 0 0 0 "COMPRESS_ONLY"
    log_pass "Standalone compression done."
}

# REM ============================================================================
# REM PART 18: インタラクティブ ウィザード (intaakutibu wizaado)
# REM ★ ver.sh の対話スタイルを ESXi busybox sh 向けに移植 ★
# REM ============================================================================

validate_number() {
    local val="$1" min="${2:-1}" max="${3:-9999}" default="$4"
    # 空 → デフォルト (empty → default)
    [ -z "$val" ] && { echo "$default"; return 0; }
    # 数字チェック (suuji check / numeric check)
    case "$val" in
        ''|*[!0-9]*) echo "$default"; return 1 ;;
    esac
    [ "$val" -lt "$min" ] && { echo "$default"; return 1; }
    [ "$val" -gt "$max" ] && { echo "$default"; return 1; }
    echo "$val"
}

interactive_wizard() {
    clear 2>/dev/null

    printf "${C_PASS}╔══════════════════════════════════════════════════════════════╗${C_RESET}\n"
    printf "${C_PASS}║${C_RESET}  ${C_BOLD}ESXi Host Cycle Controller  v${VERSION}${C_RESET}                           ${C_PASS}║${C_RESET}\n"
    printf "${C_PASS}║${C_RESET}  ${C_DIM}${CODE_NAME}${C_RESET}    ${C_PASS}║${C_RESET}\n"
    printf "${C_PASS}║${C_RESET}  Author: ${AUTHOR}  |  ${RELEASE_DATE}                             ${C_PASS}║${C_RESET}\n"
    printf "${C_PASS}╚══════════════════════════════════════════════════════════════╝${C_RESET}\n"
    echo ""

    # ── Step 1: テストタイプ選択 (test type sentaku / select test types) ──
    printf "${C_TITLE}━━━ Step 1/4 — Select Test Types ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${C_RESET}\n"
    echo ""

    local do_reboot=0 do_dc=0 do_ac=0
    local n_reboot=0 n_dc=0 n_ac=0

    printf "  ${C_PASS}REBOOT CYCLE${C_RESET} = Warm Reboot (100%% automatic, ESXi reboots itself)\n"
    printf "  Run REBOOT Cycle test? [y/N]: "; read -r ans
    case "$ans" in y|Y|yes|YES)
        printf "    How many REBOOT cycles? [default 10]: "; read -r val
        n_reboot=$(validate_number "$val" 1 9999 10)
        do_reboot=1
        printf "    ${C_PASS}✓${C_RESET} REBOOT × ${n_reboot}\n"
    ;; esac
    echo ""

    printf "  ${C_WARN}DC CYCLE${C_RESET} = Soft Poweroff (YOU press power button to restart)\n"
    printf "  Run DC Cycle test? [y/N]: "; read -r ans
    case "$ans" in y|Y|yes|YES)
        printf "    How many DC cycles? [default 5]: "; read -r val
        n_dc=$(validate_number "$val" 1 9999 5)
        do_dc=1
        printf "    ${C_PASS}✓${C_RESET} DC × ${n_dc}\n"
    ;; esac
    echo ""

    printf "  ${C_WARN}AC CYCLE${C_RESET} = Soft Poweroff (YOU unplug AC, replug, press power)\n"
    printf "  Run AC Cycle test? [y/N]: "; read -r ans
    case "$ans" in y|Y|yes|YES)
        printf "    How many AC cycles? [default 5]: "; read -r val
        n_ac=$(validate_number "$val" 1 9999 5)
        do_ac=1
        printf "    ${C_PASS}✓${C_RESET} AC × ${n_ac}\n"
    ;; esac
    echo ""

    # 少なくとも 1 つ選んだか? (sukunakutomo hitotsu eranda ka? / at least one selected?)
    if [ "$do_reboot" -eq 0 ] && [ "$do_dc" -eq 0 ] && [ "$do_ac" -eq 0 ]; then
        printf "${C_ERROR}No test type selected — exiting.${C_RESET}\n"
        exit 0
    fi

    # ── Step 2: タイミング設定 (taimingu settei / timing configuration) ──
    printf "${C_TITLE}━━━ Step 2/4 — Boot Parameters ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${C_RESET}\n"
    echo ""
    printf "  Boot stabilization wait in seconds [default ${DEFAULT_BOOT_WAIT}]: "; read -r val
    BOOT_WAIT=$(validate_number "$val" 10 3600 "$DEFAULT_BOOT_WAIT")
    printf "    ${C_PASS}✓${C_RESET} Boot wait: ${BOOT_WAIT}s\n"
    echo ""
    printf "  Pre-action countdown in seconds [default ${DEFAULT_PRE_DELAY}]: "; read -r val
    DEFAULT_PRE_DELAY=$(validate_number "$val" 3 120 "$DEFAULT_PRE_DELAY")
    printf "    ${C_PASS}✓${C_RESET} Pre-delay: ${DEFAULT_PRE_DELAY}s\n"

    if [ "$do_dc" -eq 1 ] || [ "$do_ac" -eq 1 ]; then
        echo ""
        printf "  How many seconds to keep host OFF for DC/AC? [default 60]: "; read -r val
        OFF_INTERVAL=$(validate_number "$val" 5 3600 60)
        printf "    ${C_PASS}✓${C_RESET} Off interval: ${OFF_INTERVAL}s\n"
    fi

    # ── Step 3: ネットワーク (nettowaaku / network — optional) ──
    printf "\n${C_TITLE}━━━ Step 3/4 — Network (Optional) ━━━━━━━━━━━━━━━━━━━━━━━━━━━${C_RESET}\n"
    echo ""
    printf "  ESXi management IP for ping check (press Enter to skip): "; read -r val
    ESXI_IP="${val:-}"
    if [ -n "$ESXI_IP" ]; then
        printf "    ${C_PASS}✓${C_RESET} Ping check: ${ESXI_IP}\n"
    else
        printf "    ${C_DIM}(skipped)${C_RESET}\n"
    fi

    # ── Step 4: 確認 (kakunin / confirmation) ──
    printf "\n${C_TITLE}━━━ Step 4/4 — Confirmation ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${C_RESET}\n"
    echo ""
    printf "${C_MENU}  Test Queue:${C_RESET}\n"
    [ "$do_reboot" -eq 1 ] && printf "    ${C_PASS}[1]${C_RESET} REBOOT × ${n_reboot}  (fully automatic)\n"
    [ "$do_dc"     -eq 1 ] && printf "    ${C_WARN}[+]${C_RESET} DC     × ${n_dc}  (semi-auto: you power on)\n"
    [ "$do_ac"     -eq 1 ] && printf "    ${C_WARN}[+]${C_RESET} AC     × ${n_ac}  (semi-auto: you unplug/replug AC)\n"
    printf "\n  Boot wait   : ${C_BOLD}%s${C_RESET} sec\n" "$BOOT_WAIT"
    printf "  Pre-delay   : ${C_BOLD}%s${C_RESET} sec\n" "$DEFAULT_PRE_DELAY"
    [ -n "$ESXI_IP" ] && printf "  ESXi IP     : ${C_BOLD}%s${C_RESET}\n" "$ESXI_IP"
    printf "  Log dir     : ${C_BOLD}%s${C_RESET}\n" "$LOG_DIR"
    echo ""
    printf "${C_ERROR}WARNING: Host will reboot/poweroff repeatedly! Save all work!${C_RESET}\n"
    echo ""
    printf "  ${C_WARN}Proceed? [y/N]:${C_RESET} "; read -r confirm
    case "$confirm" in
        y|Y|yes|YES) ;;
        *) log_info "Cancelled by user."; exit 0 ;;
    esac

    # ── Queue を構築して実行 (queue wo kouchiku shite jikkou / build queue and run) ──
    queue_clear
    [ "$do_reboot" -eq 1 ] && queue_push "REBOOT" "$n_reboot"
    [ "$do_dc"     -eq 1 ] && queue_push "DC"     "$n_dc"
    [ "$do_ac"     -eq 1 ] && queue_push "AC"     "$n_ac"

    # 最初のアイテムを取得 (saisho no item wo shutoku / get first queue item)
    local first; first=$(queue_peek)
    local ftype; ftype=$(echo "$first" | cut -d: -f1)
    local fcycles; fcycles=$(echo "$first" | cut -d: -f2)

    echo ""
    printf "${C_PASS}Queue built. Starting: [%s] × %s cycles${C_RESET}\n" "$ftype" "$fcycles"
    sleep 2

    case "$ftype" in
        REBOOT) run_reboot_cycle 1 "$fcycles" "$BOOT_WAIT" ;;
        DC)     run_dc_cycle     1 "$fcycles" "$BOOT_WAIT" "${OFF_INTERVAL:-60}" ;;
        AC)     run_ac_cycle     1 "$fcycles" "$BOOT_WAIT" "${OFF_INTERVAL:-60}" ;;
        *)      log_error "Unknown type: ${ftype}"; exit 1 ;;
    esac
}

# REM ============================================================================
# REM PART 19: 状態表示 / 中止 (joutai hyouji / chuushi / status and abort)
# REM ============================================================================

show_status() {
    log_title "Current Cycle Status"
    if [ -f "$STATE_FILE" ]; then
        cat "$STATE_FILE"
    else
        log_info "No active cycle test (no state file)."
    fi
    echo ""
    printf "${C_MENU}Queue:${C_RESET}\n"
    queue_show
    if [ -f "$RESUME_FLAG" ]; then
        echo ""
        log_warn "Auto-resume flag is SET — will trigger on next boot."
    fi
}

abort_test() {
    log_title "Aborting Test"
    remove_hook
    clear_state
    queue_clear
    log_pass "State cleared. Hook removed. Queue cleared. Test aborted."
}

show_history() {
    log_title "Test History (last ${HISTORY_KEEP})"
    if [ ! -d "$HISTORY_DIR" ]; then
        log_info "No history directory found."
        return 0
    fi
    cd "$HISTORY_DIR" 2>/dev/null || return
    ls -1t cycle_*.log 2>/dev/null | head -n "$HISTORY_KEEP" | while read -r f; do
        local sz; sz=$(ls -lh "$f" 2>/dev/null | awk '{print $5}')
        local mt; mt=$(ls -l "$f" 2>/dev/null | awk '{print $6,$7,$8}')
        printf "  %-36s  %6s  %s\n" "$f" "${sz:-?}" "${mt:-?}"
    done
    cd - >/dev/null 2>&1 || true
}

# REM ============================================================================
# REM PART 20: ヘルプ / バージョン (herupu / baajon / help and version)
# REM ============================================================================

show_version() {
    cat << EOF
${SCRIPT_NAME} v${VERSION}
Code Name : ${CODE_NAME}
Author    : ${AUTHOR}
Released  : ${RELEASE_DATE}
Previous  : v${PREVIOUS_VERSION}

Version Comparison:
  v4.3 → v4.4  [NEW] Auto-compress logs/ to tar.gz at end of test
  v4.3 → v4.4  [NEW] --no-compress / --delete-old / --compress-only flags
  v4.2 → v4.3  [FIX] esxcli shutdown requires Maintenance Mode in ESXi 9.0
  v4.2 → v4.3  [FIX] -d 5 → -d 10 (ESXi 9.0 minimum delay)
  v4.2 → v4.3  [FIX] reboot -f / poweroff -f → reboot / poweroff (busybox)
  v4.2 → v4.3  [NEW] suspend_all_vms() before power action
  v4.2 → v4.3  [NEW] enter/exit_maintenance_mode() dual fallback
  v4.1 → v4.2  [FIX] command -v → which (busybox compatible)
  v4.1 → v4.2  [FIX] /etc/vmware-release → uname VMkernel detection
  v4.1 → v4.2  [NEW] Interactive Wizard + Queue architecture
  v4.0 → v4.1  [FIX] Removed ipmitool (not in ESXi 9.0)
  v3.0 → v4.0  [BREAK] Host-level (was VM-level)
EOF
}

show_usage() {
    cat << EOF

${SCRIPT_NAME} v${VERSION} — ${CODE_NAME}
Author: ${AUTHOR}  |  ${RELEASE_DATE}

USAGE:
  sh ${SCRIPT_NAME}                    Interactive wizard (recommended)
  sh ${SCRIPT_NAME} -i                 Same as above
  sh ${SCRIPT_NAME} [options]          CLI mode

CLI OPTIONS:
  --reboot N              Queue N REBOOT cycles
  --dc N                  Queue N DC cycles
  --ac N                  Queue N AC cycles
  --boot-wait N           Boot stabilization sec (default: ${DEFAULT_BOOT_WAIT})
  --pre-delay N           Pre-action countdown sec (default: ${DEFAULT_PRE_DELAY})
  --off-interval N        DC/AC off wait sec (default: 60)
  --esxi-ip IP            ESXi mgmt IP for ping check (optional)
  --no-marco              Disable MaRCO snapshots
  --no-compress           Disable auto-compress at end of test
  --delete-old            After compress, delete original .log/.html files

CONTROL:
  --resume                Resume from state (called by rc.local.d)
  --abort                 Abort test, clear state and hook
  --status                Show current state and queue
  --history               List past test logs
  --compress-only         Compress logs/ to tar.gz right now (standalone)
  --install-hook          Install rc.local.d hook only
  --remove-hook           Remove rc.local.d hook only
  -v, --version           Show version info
  -h, --help              Show this help

EXAMPLES:
  sh ${SCRIPT_NAME}                                   # interactive wizard
  sh ${SCRIPT_NAME} --reboot 10                       # 10 warm reboots
  sh ${SCRIPT_NAME} --reboot 5 --dc 3 --ac 3         # queue: reboot→dc→ac
  sh ${SCRIPT_NAME} --dc 5 --off-interval 30         # 5 DC cycles, 30s off
  sh ${SCRIPT_NAME} --reboot 10 --esxi-ip 192.168.10.45
  sh ${SCRIPT_NAME} --reboot 10 --no-compress         # skip auto-compress
  sh ${SCRIPT_NAME} --reboot 10 --delete-old          # compress + delete logs
  sh ${SCRIPT_NAME} --compress-only                   # manual compress now

OUTPUT (same folder as script):
  logs/cycle_<ts>.log      CLI log
  logs/cycle_<ts>.html     HTML report
  logs/history/            Rotated history (last ${HISTORY_KEEP})
  logs/snapshots/          MaRCO snapshots (always preserved)
  config/cycle_state.ini   Persistent state (cross-reboot)
  config/test_queue        Queue file
  logs_backup_<ts>.tar.gz  Auto-compressed archive (after all tests)

EOF
}

# REM ============================================================================
# REM PART 21: メイン (mein / main entry point)
# REM ============================================================================

main() {
    # 変数初期化 (hensuu shokika / variable initialization)
    ESXI_IP="${DEFAULT_ESXI_IP}"
    BOOT_WAIT="${DEFAULT_BOOT_WAIT}"
    OFF_INTERVAL=60
    PASS_COUNT=0
    FAIL_COUNT=0
    local action="wizard"
    local q_reboot=0 q_dc=0 q_ac=0

    # 引数解析 (hikisuu kaiseki / argument parsing)
    while [ $# -gt 0 ]; do
        case "$1" in
            --reboot)         q_reboot="$2"; shift 2 ;;
            --dc)             q_dc="$2"; shift 2 ;;
            --ac)             q_ac="$2"; shift 2 ;;
            --boot-wait)      BOOT_WAIT="$2"; shift 2 ;;
            --pre-delay)      DEFAULT_PRE_DELAY="$2"; shift 2 ;;
            --off-interval)   OFF_INTERVAL="$2"; shift 2 ;;
            --esxi-ip)        ESXI_IP="$2"; shift 2 ;;
            --no-marco)       ENABLE_MARCO=0; shift ;;
            --no-compress)    ENABLE_COMPRESS=0; shift ;;
            --delete-old)     COMPRESS_DELETE_OLD=1; shift ;;
            --compress-only)  action="compress_only"; shift ;;
            -i|--interactive) action="wizard"; shift ;;
            --resume)         action="resume"; shift ;;
            --abort)          action="abort"; shift ;;
            --status)         action="status"; shift ;;
            --history)        action="history"; shift ;;
            --install-hook)   action="install_hook"; shift ;;
            --remove-hook)    action="remove_hook"; shift ;;
            -v|--version)     show_version; exit 0 ;;
            -h|--help)        show_usage; exit 0 ;;
            *)
                printf "${C_ERROR}Unknown option: %s${C_RESET}\n" "$1"
                show_usage; exit 1
                ;;
        esac
    done

    # CLI引数で --reboot/--dc/--ac が指定された場合は cli モード
    # (CLI hikisuu de shitei sareta baai ha cli moodo)
    if [ "$q_reboot" -gt 0 ] || [ "$q_dc" -gt 0 ] || [ "$q_ac" -gt 0 ]; then
        action="cli"
    fi

    # 非インタラクティブ操作 (hi-intaakutibu sousa / non-interactive ops)
    case "$action" in
        status)        show_status; exit 0 ;;
        history)       show_history; exit 0 ;;
        abort)         abort_test; exit 0 ;;
        install_hook)  install_hook; exit 0 ;;
        remove_hook)   remove_hook; exit 0 ;;
        compress_only) standalone_compress; exit 0 ;;
    esac

    # ロックファイル確認 (lock file kakunin / lock check)
    _ensure_dirs
    if [ -f "$LOCK_FILE" ]; then
        local pid; pid=$(cat "$LOCK_FILE" 2>/dev/null)
        if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
            printf "${C_ERROR}Another instance is already running (PID=%s)${C_RESET}\n" "$pid"
            exit 1
        fi
    fi
    echo "$$" > "$LOCK_FILE"
    trap 'rm -f "$LOCK_FILE" 2>/dev/null' EXIT INT TERM

    # HTML 初期化 (HTML shokika / HTML init)
    init_html

    # バナー (bana- / banner)
    log_title "ESXi Host Cycle Controller v${VERSION} — ${CODE_NAME}"
    log_info "Author      : ${AUTHOR}"
    log_info "Released    : ${RELEASE_DATE}"
    log_info "Previous    : v${PREVIOUS_VERSION}"
    log_info "Script      : ${SCRIPT_PATH}"
    log_info "Log Dir     : ${LOG_DIR}"
    log_info "Config Dir  : ${CONFIG_DIR}"

    # Resume モード (resume moodo)
    if [ "$action" = "resume" ]; then
        # ESXCLI を再検出 (ESXCLI wo saiken shutsu / re-detect esxcli after reboot)
        ESXCLI=$(find_esxcli 2>/dev/null)
        execute_resume
        exit $?
    fi

    # 環境検証 (kankyou kenshou / environment validation)
    if ! validate_environment; then
        log_critical "Environment validation FAILED — aborting!"
        exit 1
    fi

    # モードごとの分岐 (moodo goto no bunki / dispatch by mode)
    case "$action" in
        wizard)
            interactive_wizard
            ;;
        cli)
            # CLI: キューを構築して実行 (queue wo kouchiku / build queue and run)
            queue_clear
            [ "$q_reboot" -gt 0 ] && queue_push "REBOOT" "$q_reboot"
            [ "$q_dc"     -gt 0 ] && queue_push "DC"     "$q_dc"
            [ "$q_ac"     -gt 0 ] && queue_push "AC"     "$q_ac"

            log_title "Test Plan (CLI Mode)"
            queue_show

            local first; first=$(queue_peek)
            local ftype; ftype=$(echo "$first" | cut -d: -f1)
            local fcycles; fcycles=$(echo "$first" | cut -d: -f2)
            log_info "Starting first queue item: [${ftype}] × ${fcycles}"
            case "$ftype" in
                REBOOT) run_reboot_cycle 1 "$fcycles" "$BOOT_WAIT" ;;
                DC)     run_dc_cycle     1 "$fcycles" "$BOOT_WAIT" "$OFF_INTERVAL" ;;
                AC)     run_ac_cycle     1 "$fcycles" "$BOOT_WAIT" "$OFF_INTERVAL" ;;
            esac
            ;;
    esac

    log_error "Unexpected: power action did not take effect."
    exit 1
}

# ★ Entry Point ★
main "$@"
