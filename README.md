# ESXi Host Cycle Controller

> **Script:** `esxi_cycle.sh`  
> **Version:** 4.2.0 — Interactive-Queue Edition (ESXi 9.0 native)  
> **Author:** Albert Chou (老妖怪 CEO Edition)  
> **Date:** 2026-05-06  
> **Platform:** VMware ESXi 9.0 / 8.x (busybox sh)

---

## ❓ 最常見第一個問題：Step 3/4 Network 填哪個 IP？

```
你的環境：
  BMC IP  : 192.168.10.41   ← IPMI / BMC 管理介面
  ESXi IP : 192.168.10.45   ← ESXi Host 管理網路
```

**答案：填 ESXi 管理 IP `192.168.10.45`**

| IP | 用途 | 本腳本使用？ |
|---|---|---|
| `192.168.10.41` | BMC/IPMI 電源控制 | ❌ 不需要（ESXi 9.0 無 ipmitool）|
| `192.168.10.45` | ESXi Host 管理介面 | ✅ **填這個** |

原因：腳本在主機重開機後，ping `192.168.10.45` 確認 ESXi 網路已就緒，才繼續下一個 cycle。

---

## 📋 目錄

1. [專案說明](#1-專案說明)
2. [版本歷史與 Bug 修正記錄](#2-版本歷史與-bug-修正記錄)
3. [支援的測試模式](#3-支援的測試模式)
4. [目錄結構（完全相對路徑）](#4-目錄結構完全相對路徑)
5. [快速開始](#5-快速開始)
6. [互動式 Wizard 完整流程](#6-互動式-wizard-完整流程)
7. [CLI 直接執行](#7-cli-直接執行)
8. [全部旗標說明](#8-全部旗標說明)
9. [使用者可修改的參數](#9-使用者可修改的參數)
10. [色彩風格說明](#10-色彩風格說明)
11. [自動 Resume 機制](#11-自動-resume-機制)
12. [Queue 架構說明](#12-queue-架構說明)
13. [Log 輸出格式](#13-log-輸出格式)
14. [MaRCO 快照整合](#14-marco-快照整合)
15. [維運指令](#15-維運指令)
16. [技術規格與相依性](#16-技術規格與相依性)
17. [常見問題 FAQ](#17-常見問題-faq)
18. [使用流程總覽](#18-使用流程總覽)

---

## 1. 專案說明

`esxi_cycle.sh` 是專為 **VMware ESXi 9.0 實體主機**設計的循環測試控制腳本，對 **ESXi Host 本身**（非 VM 虛擬機）執行 Reboot / DC / AC 電源 Cycle 穩定性測試。

### 設計理念

參考三個原始 RHEL 腳本的架構，重新移植到 ESXi busybox 環境：

| 參考來源 | 採用的設計 | ESXi 適配方式 |
|---|---|---|
| `ver.sh` | 互動式問卷 Wizard | busybox `read` 相容，無 bash 特性 |
| `regression_test.sh` | Queue 多類型順序執行 | 純文字 queue 檔案（POSIX sh） |
| `Albert_Ultimate_Cycle_Test.sh` | Cycle Engine + State 跨重啟 | `rc.local.d` 替代 `~/.config/autostart` |

### 與舊版的核心差異

| 項目 | v3.x（舊） | v4.x（新） |
|---|---|---|
| 控制對象 | **VM 虛擬機** | **ESXi Host 本身** |
| 電源命令 | `vim-cmd vmsvc/power.*` | `esxcli system shutdown` |
| 自動復原 | 無 | `rc.local.d` hook + `cycle_state.ini` |
| IPMI 依賴 | 無 | **完全不依賴 ipmitool** |
| Shell | bash | `/bin/sh` busybox ash |

---

## 2. 版本歷史與 Bug 修正記錄

### v4.2.0 — 2026-05-06 (Albert Chou)

這個版本修正了 v4.1 在 ESXi 9.0 **完全無法執行**的兩個致命 Bug：

#### Bug 1：esxcli 偵測失敗（造成 `ERROR: esxcli NOT found`）

```sh
# v4.1（壞掉）— ESXi 9.0 busybox 的 command 行為不同
if command -v esxcli >/dev/null 2>&1; then ...

# v4.2（修好）— 三層備援偵測
find_esxcli() {
    which esxcli >/dev/null 2>&1 && echo "esxcli" && return 0
    for p in /bin/esxcli /usr/bin/esxcli /sbin/esxcli; do
        [ -x "$p" ] && echo "$p" && return 0
    done
    esxcli system version get >/dev/null 2>&1 && echo "esxcli" && return 0
    return 1
}
```

#### Bug 2：ESXi 平台偵測失敗（造成 `WARN: Not running on ESXi`）

```sh
# v4.1（壞掉）— ESXi 9.0 已移除此檔案
if [ -f /etc/vmware-release ]; then ...

# v4.2（修好）— 三層備援偵測
is_esxi() {
    uname -s 2>/dev/null | grep -qi "VMkernel" && return 0
    [ -d /vmfs/volumes ] && return 0
    [ -f /etc/vmware/esxi_version ] && return 0
    return 1
}
```

**新增功能：**

- 互動式 Wizard（參考 ver.sh 風格，問卷式選擇測試類型與次數）
- Queue 架構（參考 regression_test.sh，支援 REBOOT → DC → AC 依序執行）
- `log_user_action` 亮黃色提示（半自動模式提醒用戶手動操作）

### v4.1.0 — 2026-05-06 (Albert Chou)

- **[FIX]** 移除所有 `ipmitool` 依賴（ESXi 9.0 busybox 無此命令）
- **[CHG]** DC/AC Cycle 改為「軟關機 + rc.local.d auto-resume」半自動流程
- **[NEW]** `hostd` 服務就緒偵測（`wait_hostd_ready`）

### v4.0.0 — 2026-05-06 (Albert Chou)

- **[BREAKING]** 從 VM 層級改為 ESXi Host 層級
- **[NEW]** 跨重啟狀態持久化 + rc.local.d 鉤子
- **[NEW]** HTML Log 即時生成（含色彩標籤）
- **[NEW]** 完全相對路徑設計

### v3.0 — 2026-05-04 (Albert Zhou)

- VM 層級 vim-cmd 控制（DC/Reboot/Shutdown）

---

## 3. 支援的測試模式

### REBOOT\_CYCLE — 暖重開機 ✅ 全自動

```
esxi_cycle.sh
  └→ esxcli system shutdown reboot
     └→ Host 重啟
        └→ rc.local.d 觸發 --resume（sleep 30 後）
           └→ 等待 hostd 就緒
              └→ 下一個 cycle → 重複直到完成
```

完全自動，不需要人工介入。適合長時間 warm reboot 穩定性壓測。

### DC\_CYCLE — 軟關機 ⚠️ 半自動

```
esxi_cycle.sh
  └→ esxcli system shutdown poweroff
     └→ Host 關機（你看到 [USER] 提示）
        └→ [YOU] 按電源紐（或 PDU on）
           └→ Host 開機
              └→ rc.local.d 觸發 --resume
                 └→ 等待 hostd 就緒 → 下一個 cycle
```

每次關機後，你需要手動按電源紐讓主機開機。測試 DC 冷開機穩定性。

### AC\_CYCLE — AC 斷電重接 ⚠️ 半自動

```
esxi_cycle.sh
  └→ esxcli system shutdown poweroff
     └→ Host 關機（你看到 [USER] 提示）
        └→ [YOU] 拔 AC 電源線（或 PDU off）
           └→ [YOU] 等待 N 秒
              └→ [YOU] 接回 AC 電源線（或 PDU on）
                 └→ [YOU] 按電源紐
                    └→ Host 開機
                       └→ rc.local.d 觸發 --resume
                          └→ 等待 hostd 就緒 → 下一個 cycle
```

每次需要手動斷 AC 再接回並上電。測試完整 AC power cycle 穩定性。

### 為什麼 DC/AC 是半自動？

ESXi 9.0 busybox **沒有 `ipmitool`**，無法從主機內部發 IPMI 指令遠端上電。

```
✅ 從主機內部可以做：esxcli system shutdown reboot / poweroff
❌ 從主機內部無法做：遠端上電（需要外部 BMC/IPMI 工具）
```

如果你有獨立 Linux 管理機，可從那台用 `ipmitool -H 192.168.10.41 chassis power on` 控制上電，ESXi 的 rc.local.d hook 會在開機後自動觸發 `--resume` 繼續測試。

---

## 4. 目錄結構（完全相對路徑）

腳本放在哪裡，所有輸出就在哪裡，不依賴任何固定絕對路徑。

```
/vmfs/volumes/datastore1/cycle_test/   ← 建議位置（持久化路徑）
│
├── esxi_cycle.sh                      ← 主控腳本（本檔）
├── marco_collector_esxi.sh            ← MaRCO 快照收集器（v3.1+）
│
├── config/                            ← 設定與狀態目錄
│   ├── cycle_state.ini                ← 跨重啟持久狀態（勿刪）
│   ├── test_queue                     ← 測試佇列（REBOOT:10 / DC:5）
│   ├── .resume_flag                   ← resume 觸發旗標
│   └── .cycle.lock                    ← 防止重複執行鎖
│
└── logs/                              ← 所有日誌輸出
    ├── cycle_20260506_165837.log      ← CLI 純文字 log
    ├── cycle_20260506_165837.html     ← HTML 彩色報告
    ├── resume_boot.log                ← rc.local.d 觸發的 resume log
    │
    ├── snapshots/                     ← MaRCO 快照（每個 cycle 前後）
    │   ├── snap-reboot-pre-c1-*.json
    │   ├── snap-reboot-post-c1-*.json
    │   └── ...
    │
    └── history/                       ← 歷史紀錄（自動保留最近 20 份）
        ├── cycle_20260505_*.log
        └── cycle_20260505_*.html
```

> **⚠️ 重要警告：腳本必須放在 `/vmfs/volumes/datastore1/` 下。**  
> 放在 `/var/` 或 `/tmp/` 等路徑，ESXi 重開機後這些目錄會被重置，`logs/` 和 `config/` 就消失了。

---

## 5. 快速開始

### 部署步驟

```sh
# 1. 在 ESXi 建立目錄
mkdir -p /vmfs/volumes/datastore1/cycle_test

# 2. 上傳腳本（用 SCP 或 MobaXterm 拖曳）
# esxi_cycle.sh
# marco_collector_esxi.sh

# 3. 進入目錄
cd /vmfs/volumes/datastore1/cycle_test

# 4. 確認可以執行
sh esxi_cycle.sh --version
```

### 第一次使用（推薦互動式）

```sh
sh esxi_cycle.sh
```

或明確指定互動模式：

```sh
sh esxi_cycle.sh -i
```

### 確認狀態

```sh
sh esxi_cycle.sh --status
```

### 緊急中止

```sh
sh esxi_cycle.sh --abort
```

---

## 6. 互動式 Wizard 完整流程

啟動畫面：

```
╔══════════════════════════════════════════════════════════════╗
║  ESXi Host Cycle Controller  v4.2.0                          ║
║  Interactive-Queue Edition (ESXi 9.0 native)                 ║
║  Author: Albert Chou  |  2026-05-06                          ║
╚══════════════════════════════════════════════════════════════╝
```

### Step 1/4 — Select Test Types

三種測試類型可任意組合（都選、只選一個、或全不選後退出）。

```
━━━ Step 1/4 — Select Test Types ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

  REBOOT CYCLE = Warm Reboot (100% automatic, ESXi reboots itself)
  Run REBOOT Cycle test? [y/N]: y
    How many REBOOT cycles? [default 10]: 10
    ✓ REBOOT × 10

  DC CYCLE = Soft Poweroff (YOU press power button to restart)
  Run DC Cycle test? [y/N]: y
    How many DC cycles? [default 5]: 5
    ✓ DC × 5

  AC CYCLE = Soft Poweroff (YOU unplug AC, replug, press power)
  Run AC Cycle test? [y/N]: n
```

### Step 2/4 — Boot Parameters

```
━━━ Step 2/4 — Boot Parameters ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

  Boot stabilization wait in seconds [default 120]: 120
    ✓ Boot wait: 120s

  Pre-action countdown in seconds [default 10]: 10
    ✓ Pre-delay: 10s

  How many seconds to keep host OFF for DC/AC? [default 60]: 60
    ✓ Off interval: 60s
```

| 參數 | 說明 | 建議值 |
|---|---|---|
| Boot wait | 開機後額外等待服務就緒的秒數 | 90 ~ 180 秒 |
| Pre-delay | 電源動作前倒計時（給你取消的機會） | 10 ~ 30 秒 |
| Off interval | DC/AC 關機後建議等待秒數（提示用） | 30 ~ 120 秒 |

### Step 3/4 — Network (Optional)

```
━━━ Step 3/4 — Network (Optional) ━━━━━━━━━━━━━━━━━━━━━━━━━━━

  ESXi management IP for ping check (press Enter to skip): 192.168.10.45
    ✓ Ping check: 192.168.10.45
```

**填 ESXi 管理 IP `192.168.10.45`，不是 BMC IP `192.168.10.41`。**

留空按 Enter 跳過 → 不做 ping 確認（仍可正常運作）。

### Step 4/4 — Confirmation

```
━━━ Step 4/4 — Confirmation ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

  Test Queue:
    [1] REBOOT × 10  (fully automatic)
    [+] DC     × 5   (semi-auto: you power on)

  Boot wait   : 120 sec
  Pre-delay   : 10 sec
  ESXi IP     : 192.168.10.45
  Log dir     : /vmfs/volumes/.../cycle_test/logs

WARNING: Host will reboot/poweroff repeatedly! Save all work!

  Proceed? [y/N]: y
```

確認後立即開始執行，REBOOT 10 次全部完成後自動接著 DC 5 次。

---

## 7. CLI 直接執行

不需要 Wizard，直接帶參數：

```sh
# 10 次 warm reboot（全自動）
sh esxi_cycle.sh --reboot 10

# 5 次 DC cycle（半自動，你需要按電源紐）
sh esxi_cycle.sh --dc 5

# 3 次 AC cycle，60 秒 off（半自動，你需要拔/插 AC）
sh esxi_cycle.sh --ac 3 --off-interval 60

# 組合：先 10 次 REBOOT，再 5 次 DC，再 3 次 AC
sh esxi_cycle.sh --reboot 10 --dc 5 --ac 3

# 加上 ESXi IP ping 確認
sh esxi_cycle.sh --reboot 10 --esxi-ip 192.168.10.45

# 縮短 boot wait（較快的機器）
sh esxi_cycle.sh --reboot 5 --boot-wait 60

# 不採集 MaRCO 快照（加速執行）
sh esxi_cycle.sh --reboot 10 --no-marco
```

---

## 8. 全部旗標說明

### 測試類型

| 旗標 | 說明 | 範例 |
|---|---|---|
| `--reboot N` | 排入 N 次 REBOOT cycle | `--reboot 10` |
| `--dc N` | 排入 N 次 DC cycle | `--dc 5` |
| `--ac N` | 排入 N 次 AC cycle | `--ac 3` |

### 時間參數

| 旗標 | 說明 | 預設值 |
|---|---|---|
| `--boot-wait N` | 開機後穩定等待秒數 | `120` |
| `--pre-delay N` | 電源動作前倒計時秒數 | `10` |
| `--off-interval N` | DC/AC 關機後等待提示秒數 | `60` |

### 網路

| 旗標 | 說明 | 範例 |
|---|---|---|
| `--esxi-ip IP` | ESXi 管理 IP，resume 後 ping 確認 | `--esxi-ip 192.168.10.45` |

### 功能開關

| 旗標 | 說明 |
|---|---|
| `--no-marco` | 停用 MaRCO 快照（加速執行）|
| `-i`, `--interactive` | 強制互動式 Wizard |

### 控制指令

| 旗標 | 說明 |
|---|---|
| `--resume` | 從上次狀態繼續（由 rc.local.d 自動呼叫）|
| `--abort` | 中止測試、清除所有狀態、移除 hook |
| `--status` | 顯示目前狀態與佇列內容 |
| `--history` | 列出歷史 log 檔案 |
| `--install-hook` | 只安裝 rc.local.d 開機 hook |
| `--remove-hook` | 只移除 rc.local.d 開機 hook |
| `-v`, `--version` | 顯示版本比對資訊 |
| `-h`, `--help` | 顯示完整使用說明 |

---

## 9. 使用者可修改的參數

直接修改腳本 **PART 3** 區塊的 `DEFAULT_*` 變數，其他地方不要動：

```sh
# ============================================================================
# PART 3: USER-CONFIGURABLE 預設參數
# ★ 只需修改此區塊即可改變預設行為 ★
# ============================================================================

DEFAULT_BOOT_WAIT=120    # 開機後穩定等待秒數（建議 90~180）
DEFAULT_PRE_DELAY=10     # 電源動作前倒計時秒數（給你取消的機會）
DEFAULT_ESXI_IP=""       # ESXi 管理 IP，填入後每次自動 ping 確認
                         # 你的環境：DEFAULT_ESXI_IP="192.168.10.45"

HISTORY_KEEP=20          # 保留最近幾份歷史 log（超過自動刪舊的）
ENABLE_MARCO=1           # 1=啟用 MaRCO 快照  0=停用（停用後更快）
```

修改後直接儲存，下次執行自動套用。

---

## 10. 色彩風格說明

全部使用 `\033` 八進位 ANSI 轉義，**Serial Console / 舊版 SSH 客戶端也能正確顯示**。

| 等級 | 色彩 | 符號 | 用途 |
|---|---|---|---|
| `INFO` | 青色 Cyan | `[INFO ]` | 一般執行資訊 |
| `PASS` | 綠色 Green | `[PASS ]` | 成功 / 通過 |
| `WARN` | 黃色 Yellow | `[WARN ]` | 警告（不影響執行）|
| `FAIL` | 紅色 Red | `[FAIL ]` | 失敗（記錄後繼續）|
| `ERROR` | 紅色 Red | `[ERROR]` | 錯誤 |
| `CRIT` | 白字紅底 | `[CRIT ]` | 嚴重（即將重啟/關機）|
| `USER` | 亮黃色 | `[USER ]` | **需要你手動操作！**（DC/AC 半自動）|

---

## 11. 自動 Resume 機制

### 工作原理

```
Step 1  執行 cycle 電源動作前
        └→ 寫入 config/cycle_state.ini（TYPE / CURRENT / TOTAL...）
           └→ 安裝 /etc/rc.local.d/local.sh hook
              └→ touch config/.resume_flag

Step 2  執行 esxcli system shutdown reboot / poweroff
        └→ Host 電源動作（腳本在此終止）

Step 3  Host 重開機後
        └→ /etc/rc.local.d/local.sh 執行
           └→ 檢查 .resume_flag 存在？
              └→ 是 → sleep 30 → sh esxi_cycle.sh --resume &

Step 4  --resume 流程
        └→ 讀取 cycle_state.ini
           └→ wait_hostd_ready()（等 hostd 服務起來）
              └→ countdown boot_wait（穩定等待）
                 └→ 採集 post-snapshot（MaRCO）
                    └→ PASS_COUNT++
                       └→ 進入下一個 cycle（或完成）
```

### rc.local.d 鉤子內容

腳本自動安裝以下內容到 `/etc/rc.local.d/local.sh`（所有測試完成後自動移除）：

```sh
# ESXI_CYCLE_v4_HOOK_START
if [ -f "/vmfs/volumes/.../config/.resume_flag" ]; then
    sleep 30
    sh "/vmfs/volumes/.../esxi_cycle.sh" --resume \
        >> "/vmfs/volumes/.../logs/resume_boot.log" 2>&1 &
fi
# ESXI_CYCLE_v4_HOOK_END
```

### 確認 hook 已安裝

```sh
grep "ESXI_CYCLE" /etc/rc.local.d/local.sh
```

---

## 12. Queue 架構說明

選擇多種測試類型後，會按順序自動依次執行。

### config/test_queue 內容範例

```
REBOOT:10
DC:5
AC:3
```

### 執行流程

```
1. REBOOT:10  → 10 次 REBOOT 全部完成
               → pop → 自動接著下一個
2. DC:5       → 5 次 DC 全部完成
               → pop → 自動接著下一個
3. AC:3       → 3 次 AC 全部完成
               → pop → queue 空了 → 全部測試完成
               → 移除 rc.local.d hook
               → 產生最終 HTML 報告
```

一次設定，腳本自動跑完所有類型的測試。

---

## 13. Log 輸出格式

每次執行產生兩個檔案，放在腳本同一資料夾的 `logs/` 下：

### CLI Log（`.log`）

```
[2026-05-06 16:58:37] [INFO ] ESXi Host Cycle Controller v4.2.0
[2026-05-06 16:58:37] [PASS ] ESXi platform detected (kernel: 9.0.0)
[2026-05-06 16:58:38] [PASS ] esxcli found: /bin/esxcli (version: 9.0.0)
[2026-05-06 16:58:38] [PASS ] Log directory writable: .../logs
[2026-05-06 16:58:40] [INFO ] Pre-action countdown...
[2026-05-06 16:58:50] [CRIT ] *** HOST WILL REBOOT NOW ***
[2026-05-06 17:01:23] [PASS ] Cycle 1/10 [REBOOT] — PASSED
```

### HTML 報告（`.html`）

用瀏覽器開啟，包含：

- 頂部 metadata（Script 版本 / 作者 / 主機名 / 時間 / 路徑）
- 每行 log 依等級顯示對應色彩（INFO 青 / PASS 綠 / WARN 黃 / FAIL 紅 / CRIT 紅底）
- 底部 Test Summary 統計表（Total / Passed / Failed）

---

## 14. MaRCO 快照整合

如果 `marco_collector_esxi.sh` **v3.1+** 在同一資料夾，每個 cycle 前後自動採集快照：

```
logs/snapshots/
├── snap-reboot-pre-c1-*.json    ← Cycle 1 執行前系統狀態
├── snap-reboot-pre-c1-*.html
├── snap-reboot-post-c1-*.json   ← Cycle 1 完成後系統狀態
├── snap-reboot-post-c1-*.html
├── snap-reboot-pre-c2-*.json    ← Cycle 2 執行前
...
```

快照包含：ESXi 版本 / CPU / Memory / Network / Storage / VM 清單等。

> **⚠️ 注意：必須使用 `marco_collector_esxi.sh` v3.1+**
>
> v3.0 有 `tr` 命令依賴問題（ESXi 9.0 busybox 無此命令），會造成 JSON 全空。  
> 症狀：CLI/HTML 內容正常，但 JSON 所有欄位為 `""`，同時出現大量 `tr: not found` 錯誤。

---

## 15. 維運指令

### 查看目前狀態

```sh
sh esxi_cycle.sh --status
```

輸出範例：

```
# ESXi Host Cycle — Persistent State
TYPE="REBOOT"
CURRENT_CYCLE=3
TOTAL_CYCLES=10
STATUS="rebooting"
ESXI_IP="192.168.10.45"
PASS_COUNT=2
FAIL_COUNT=0

Queue:
  [1] REBOOT    x 10 cycles
```

### 查看歷史 Log 清單

```sh
sh esxi_cycle.sh --history
```

### 緊急中止測試

```sh
sh esxi_cycle.sh --abort
```

執行後會：移除 rc.local.d hook、刪除 cycle\_state.ini、清空 test\_queue、刪除 .resume\_flag。

### 手動觸發 Resume（除錯用）

```sh
sh esxi_cycle.sh --resume
```

### 只安裝 / 移除 rc.local.d Hook

```sh
sh esxi_cycle.sh --install-hook    # 安裝
sh esxi_cycle.sh --remove-hook     # 移除
```

---

## 16. 技術規格與相依性

### 技術規格

| 項目 | 規格 |
|---|---|
| Shell | `/bin/sh`（busybox ash，POSIX 相容）|
| ESXi 版本 | 9.0 / 8.x |
| 必要命令 | `esxcli`, `which`, `awk`, `sed`, `grep`, `ping`, `date`, `mkdir`, `vim-cmd` |
| 不依賴 | `ipmitool`, `tr`, `bash`, `python`, `rtcwake` |
| 色彩機制 | `\033` ANSI 八進位（Serial Console 相容）|
| 狀態持久化 | `config/cycle_state.ini` + `/etc/rc.local.d/local.sh` hook |
| Log 格式 | CLI `.log` + HTML `.html`（與腳本同資料夾）|
| 歷史保留 | 可設定，預設最近 20 份 |

### ESXi 路徑持久化說明

| 路徑 | 重開機後存在？ | 說明 |
|---|---|---|
| `/vmfs/volumes/datastore1/` | ✅ 永久保留 | **建議放腳本的路徑** |
| `/var/` | ❌ 消失 | ESXi 重開機後重置 |
| `/tmp/` | ❌ 消失 | 暫存，勿使用 |

---

## 17. 常見問題 FAQ

### Q1：執行出現 `ERROR: esxcli NOT found`

原因：v4.1 已知 Bug，`command -v esxcli` 在 ESXi 9.0 busybox 回傳 NOT FOUND。

解法：升級到 v4.2（已改用 `which esxcli` 三層備援偵測）。

手動確認：
```sh
which esxcli
ls -la /bin/esxcli
```

### Q2：執行出現 `WARN: Not running on ESXi`

原因：v4.1 已知 Bug，`/etc/vmware-release` 在 ESXi 9.0 不存在。

解法：升級到 v4.2（已改用 `uname -s | grep VMkernel` 偵測）。

### Q3：JSON 所有欄位都是 `""`，但 HTML/LOG 正常

原因：`marco_collector_esxi.sh` v3.0 使用 `tr -d '\n\r'`，ESXi 9.0 busybox 無此命令。

解法：升級到 `marco_collector_esxi.sh` v3.1+（已提供，改用 `awk`/`sed`）。

### Q4：REBOOT 後沒有自動繼續下一個 cycle

可能原因：
1. 腳本放在 `/var/` 或 `/tmp/` 非持久化路徑 → 移到 `/vmfs/volumes/datastore1/`
2. rc.local.d hook 沒安裝 → `sh esxi_cycle.sh --install-hook`

確認 hook：
```sh
grep "ESXI_CYCLE" /etc/rc.local.d/local.sh
```

### Q5：如何安全停止正在執行的測試？

```sh
sh esxi_cycle.sh --abort
```

### Q6：Step 3/4 Network 填 BMC IP 還是 ESXi IP？

填 ESXi 管理 IP **`192.168.10.45`**，不是 BMC IP `192.168.10.41`。

---

## 18. 使用流程總覽

```
Step 1  部署腳本到持久化路徑
        cp esxi_cycle.sh marco_collector_esxi.sh \
           /vmfs/volumes/datastore1/cycle_test/

Step 2  進入目錄，啟動互動式 Wizard
        cd /vmfs/volumes/datastore1/cycle_test
        sh esxi_cycle.sh

Step 3  Wizard 設定
        → 選擇 REBOOT/DC/AC 及次數
        → 設定 boot wait / pre-delay
        → Network: 填入 192.168.10.45（ESXi 管理 IP）
        → 確認執行

Step 4  測試期間
        REBOOT cycle  → 全自動，無需介入
        DC/AC cycle   → 每次關機後看 [USER] 提示，手動上電

Step 5  監看狀態（另一個 SSH 視窗）
        sh esxi_cycle.sh --status

Step 6  測試完成後查看報告
        ls logs/
        → 用瀏覽器開啟 logs/cycle_*.html
```

---

*Generated: 2026-05-06 | Albert Chou 老妖怪 CEO Edition | ESXi Host Cycle Controller v4.2.0*
