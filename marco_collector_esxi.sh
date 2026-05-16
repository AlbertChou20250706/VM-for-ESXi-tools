#!/bin/sh

################################################################################
#                                                                              #
#  Project    : ESXi MaRCO Collector                                          #
#  Version    : 3.2 (Compress Edition)                                        #
#  Author     : Albert Chou (v3.1 hotfix + v3.2 compress)                     #
#  Co-Author  : Albert Zhou (v3.0 base)                                       #
#  Date       : 2026-05-08                                                    #
#  Platform   : VMware ESXi 9.0 (busybox sh — NO tr command!)                 #
#                                                                              #
#  PURPOSE:                                                                    #
#    收集 ESXi 主機完整系統信息，生成 JSON + HTML 報告                          #
#    參考 SIT_SysConfig_Info 報告風格                                          #
#                                                                              #
#  NEW IN v3.2:                                                                #
#    🆕 --compress / -c 模式 — 將 data 目錄壓縮為 tar.gz                       #
#       (--compress / -c moodo — data dir wo tar.gz ni asshuku)               #
#    🆕 --help / -h 模式 — 顯示使用說明                                         #
#    🐛 [FIX] log_info/pass/warn/error 修復 ANSI 色碼亂碼問題                  #
#       CLI 帶色碼，LOG 檔純文字 (CLI ni iro tsuki, LOG ni iro nashi)         #
#                                                                              #
#  CRITICAL FIX in v3.1:                                                       #
#    🔥 ESXi 9.0 busybox 不含 'tr' 命令 (No 'tr' in ESXi 9.0 busybox!)         #
#       v3.0 在 line 141, 239, 422 都用了 tr，導致：                            #
#         - JSON 所有欄位變空字串 (tr 失敗，value="")                          #
#         - 大量 "tr: not found" 錯誤刷屏                                      #
#         - uptime / NUMA 解析失敗                                             #
#       v3.1 全部改為 sed / awk 替代方案                                        #
#                                                                              #
################################################################################

# ============================================================================
# PART 1: 配置與常量
# ============================================================================

VERSION="3.2"
SCRIPT_NAME=$(basename "$0")

# 數據目錄與文件
# 注意: 第一個參數 ($1) 可能是 --compress (壓縮模式) 或路徑 (收集模式)
# (chuui: saisho no hikisuu ga --compress no baai ha asshuku moodo)
if [ "${1:-}" = "--compress" ] || [ "${1:-}" = "-c" ]; then
    DATA_DIR="${2:-/var/log/esxi-test/data}"
    MARCO_MODE="compress"
elif [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then
    MARCO_MODE="help"
    DATA_DIR="/var/log/esxi-test/data"
else
    DATA_DIR="${1:-/var/log/esxi-test/data}"
    MARCO_MODE="collect"
fi
TIMESTAMP=$(date +%Y%m%d_%H%M%S)
SESSION_ID="${2:-session-${TIMESTAMP}}"
[ "$MARCO_MODE" = "compress" ] && SESSION_ID="compress-${TIMESTAMP}"

JSON_FILE="${DATA_DIR}/marco-esxi-${SESSION_ID}.json"
HTML_FILE="${DATA_DIR}/marco-esxi-${SESSION_ID}.html"
LOG_FILE="${DATA_DIR}/marco-esxi-${SESSION_ID}.log"

# Albert 風格顏色定義
C_INFO="\033[1;36m"
C_PASS="\033[1;32m"
C_WARN="\033[1;33m"
C_ERROR="\033[1;31m"
C_TITLE="\033[1;35m"
C_RESET="\033[0m"

# ============================================================================
# PART 2: 日誌函數 (Albert Style)
# ============================================================================

log_info() {
    mkdir -p "$DATA_DIR" 2>/dev/null
    # CLI 色付き (iro tsuki) + LOG 色なし (iro nashi)
    printf "${C_INFO}[INFO]${C_RESET} %s\n" "$*"
    printf "[INFO] %s\n" "$*" >> "$LOG_FILE"
}

log_pass() {
    mkdir -p "$DATA_DIR" 2>/dev/null
    printf "${C_PASS}[PASS]${C_RESET} %s\n" "$*"
    printf "[PASS] %s\n" "$*" >> "$LOG_FILE"
}

log_warn() {
    mkdir -p "$DATA_DIR" 2>/dev/null
    printf "${C_WARN}[WARN]${C_RESET} %s\n" "$*"
    printf "[WARN] %s\n" "$*" >> "$LOG_FILE"
}

log_error() {
    mkdir -p "$DATA_DIR" 2>/dev/null
    printf "${C_ERROR}[ERROR]${C_RESET} %s\n" "$*"
    printf "[ERROR] %s\n" "$*" >> "$LOG_FILE"
}

log_title() {
    printf "\n${C_TITLE}===============================================================${C_RESET}\n"
    printf "${C_TITLE}  %s${C_RESET}\n" "$*"
    printf "${C_TITLE}===============================================================${C_RESET}\n"
}

# ============================================================================
# PART 3: 數據提取助手 (修復解析問題的關鍵)
# ============================================================================

# 從 esxcli 輸出中提取冒號後的值
# 用法: extract_value "Field Name" "command output"
extract_value() {
    local field="$1"
    local input="$2"
    echo "$input" | grep "$field" | head -1 | awk -F: '{
        for(i=2;i<=NF;i++) {
            printf "%s%s", $i, (i==NF?"":":")
        }
    }' | sed 's/^[[:space:]]*//' | sed 's/[[:space:]]*$//'
}

# 安全執行命令，失敗則返回 N/A
safe_exec() {
    local result
    result=$("$@" 2>/dev/null)
    if [ -z "$result" ]; then
        echo "N/A"
    else
        echo "$result"
    fi
}

# Bytes 轉 GB
bytes_to_gb() {
    local bytes="$1"
    if [ -z "$bytes" ] || [ "$bytes" = "N/A" ]; then
        echo "N/A"
        return
    fi
    # 整數除法 (1024^3 = 1073741824)
    echo $((bytes / 1073741824))
}

# ============================================================================
# PART 4: JSON 構建函數
# ============================================================================

json_init() {
    > "$JSON_FILE"
    echo "{" >> "$JSON_FILE"
}

json_finalize() {
    sed -i '$ s/,$//' "$JSON_FILE"
    echo "}" >> "$JSON_FILE"
}

json_section() {
    echo "  \"$1\": {" >> "$JSON_FILE"
}

json_close() {
    sed -i '$ s/,$//' "$JSON_FILE"
    echo "  }," >> "$JSON_FILE"
}

json_add() {
    # ESXi 9.0 busybox に tr ga nai = no tr in ESXi 9.0 busybox
    # awk de oki kae (replace with awk) — ORS="" → no newline, gsub() removes \r
    local key="$1"
    local value=$(echo "$2" | sed 's/\\/\\\\/g; s/"/\\"/g' | awk 'BEGIN{ORS=""}{gsub(/\r/,"");print}')
    echo "    \"${key}\": \"${value}\"," >> "$JSON_FILE"
}

# ============================================================================
# PART 5: HTML 報告 (數據存儲)
# ============================================================================

# 全局變量存儲 HTML 內容
HTML_CONTENT=""

html_section() {
    HTML_CONTENT="${HTML_CONTENT}<div class=\"section-title\">$1</div>"
}

html_subsection() {
    HTML_CONTENT="${HTML_CONTENT}<div class=\"cmd-title\">$1</div>"
}

html_pre() {
    HTML_CONTENT="${HTML_CONTENT}<pre>$1</pre>"
}

# ============================================================================
# PART 6: 初始化
# ============================================================================

init_environment() {
    log_title "初始化 ESXi MaRCO Collector v${VERSION}"
    
    log_info "創建輸出目錄: $DATA_DIR"
    mkdir -p "$DATA_DIR"
    
    log_info "初始化數據文件..."
    > "$JSON_FILE"
    > "$LOG_FILE"
    HTML_CONTENT=""
    
    log_pass "環境初始化完成"
    log_info "Session ID: $SESSION_ID"
    log_info "JSON 文件: $JSON_FILE"
    log_info "HTML 報告: $HTML_FILE"
    log_info "日誌文件: $LOG_FILE"
}

# ============================================================================
# PART 7: 模組 1 - ESXi 系統信息
# ============================================================================

collect_system_info() {
    log_title "1. SOFTWARE / OS INFO"
    
    json_section "ESXi_System"
    
    # 獲取主機名信息
    local hostname_output
    hostname_output=$(esxcli system hostname get 2>/dev/null)
    local host_name
    host_name=$(extract_value "Host Name" "$hostname_output")
    local domain_name
    domain_name=$(extract_value "Domain Name" "$hostname_output")
    local fqdn
    fqdn=$(extract_value "Fully Qualified Domain Name" "$hostname_output")
    
    log_info "  主機名: ${host_name:-N/A}"
    log_info "  FQDN: ${fqdn:-N/A}"
    
    json_add "host_name" "${host_name:-N/A}"
    json_add "domain_name" "${domain_name:-N/A}"
    json_add "fqdn" "${fqdn:-N/A}"
    
    # 獲取版本信息
    local version_output
    version_output=$(esxcli system version get 2>/dev/null)
    local product
    product=$(extract_value "Product" "$version_output")
    local version
    version=$(extract_value "Version" "$version_output")
    local build
    build=$(extract_value "Build" "$version_output")
    local update
    update=$(extract_value "Update" "$version_output")
    
    log_info "  產品: ${product:-N/A}"
    log_info "  版本: ${version:-N/A}"
    log_info "  構建: ${build:-N/A}"
    log_info "  更新: ${update:-N/A}"
    
    json_add "product" "${product:-N/A}"
    json_add "version" "${version:-N/A}"
    json_add "build" "${build:-N/A}"
    json_add "update" "${update:-N/A}"
    
    # 系統時間
    json_add "current_time" "$(date '+%Y-%m-%d %H:%M:%S')"
    
    # 運行時間 (uptime / kadou jikan)
    # tr → sed (busybox に tr ga nai)
    local uptime_us
    uptime_us=$(esxcli system stats uptime get 2>/dev/null | sed 's/ //g')
    if [ -n "$uptime_us" ] && [ "$uptime_us" -gt 0 ] 2>/dev/null; then
        local uptime_hours=$((uptime_us / 3600000000))
        local uptime_days=$((uptime_hours / 24))
        log_info "  運行時間: ${uptime_days} 天 (${uptime_hours} 小時)"
        json_add "uptime_hours" "$uptime_hours"
        json_add "uptime_days" "$uptime_days"
    else
        json_add "uptime_hours" "N/A"
        json_add "uptime_days" "N/A"
    fi
    
    json_close
    
    # HTML 內容
    html_section "1. SOFTWARE / OS INFO"
    html_subsection "ESXi 主機信息"
    html_pre "Host Name: ${host_name:-N/A}
FQDN: ${fqdn:-N/A}
Domain: ${domain_name:-N/A}
Product: ${product:-N/A}
Version: ${version:-N/A}
Build: ${build:-N/A}
Update: ${update:-N/A}
Current Time: $(date '+%Y-%m-%d %H:%M:%S')"
    
    log_pass "系統信息收集完成"
}

# ============================================================================
# PART 8: 模組 2 - 硬件信息
# ============================================================================

collect_hardware_info() {
    log_title "2. GENERAL HARDWARE SUMMARY (HW)"
    
    json_section "Hardware"
    
    # 平台信息
    local platform_output
    platform_output=$(esxcli hardware platform get 2>/dev/null)
    
    local vendor
    vendor=$(extract_value "Vendor Name" "$platform_output")
    local product_name
    product_name=$(extract_value "Product Name" "$platform_output")
    local serial
    serial=$(extract_value "Serial Number" "$platform_output")
    local uuid
    uuid=$(extract_value "UUID" "$platform_output")
    local enclosure
    enclosure=$(extract_value "Enclosure Serial Number" "$platform_output")
    local ipmi
    ipmi=$(extract_value "IPMI Supported" "$platform_output")
    
    log_info "  製造商: ${vendor:-N/A}"
    log_info "  產品名: ${product_name:-N/A}"
    log_info "  序列號: ${serial:-N/A}"
    log_info "  UUID: ${uuid:-N/A}"
    log_info "  IPMI 支持: ${ipmi:-N/A}"
    
    json_add "manufacturer" "${vendor:-N/A}"
    json_add "product_name" "${product_name:-N/A}"
    json_add "serial_number" "${serial:-N/A}"
    json_add "uuid" "${uuid:-N/A}"
    json_add "enclosure_serial" "${enclosure:-N/A}"
    json_add "ipmi_supported" "${ipmi:-N/A}"
    
    # BIOS 信息 (從 esxcli 獲取)
    local bios_version
    bios_version=$(vmware -l 2>/dev/null | head -1)
    json_add "bios_version" "${bios_version:-N/A}"
    
    json_close
    
    # HTML 內容
    html_section "2. GENERAL HARDWARE SUMMARY (HW)"
    html_subsection "System Manufacturer & Product"
    html_pre "Manufacturer: ${vendor:-N/A}
Product Name: ${product_name:-N/A}
Serial Number: ${serial:-N/A}
UUID: ${uuid:-N/A}
Enclosure Serial: ${enclosure:-N/A}
IPMI Supported: ${ipmi:-N/A}"
    
    log_pass "硬件信息收集完成"
}

# ============================================================================
# PART 9: 模組 3 - CPU / 處理器
# ============================================================================

collect_cpu_info() {
    log_title "3. CPU / PROCESSOR"
    
    json_section "CPU"
    
    # CPU 全局信息
    local cpu_global
    cpu_global=$(esxcli hardware cpu global get 2>/dev/null)
    
    local packages
    packages=$(extract_value "CPU Packages" "$cpu_global")
    local cores
    cores=$(extract_value "CPU Cores" "$cpu_global")
    local threads
    threads=$(extract_value "CPU Threads" "$cpu_global")
    local hyperthreading
    hyperthreading=$(extract_value "Hyperthreading Active" "$cpu_global")
    
    log_info "  CPU Packages: ${packages:-N/A}"
    log_info "  CPU Cores: ${cores:-N/A}"
    log_info "  CPU Threads: ${threads:-N/A}"
    log_info "  Hyperthreading: ${hyperthreading:-N/A}"
    
    json_add "physical_cpus" "${packages:-N/A}"
    json_add "total_cores" "${cores:-N/A}"
    json_add "total_threads" "${threads:-N/A}"
    json_add "hyperthreading" "${hyperthreading:-N/A}"
    
    # CPU 詳細信息 (Brand)
    local cpu_brand
    cpu_brand=$(esxcli hardware cpu list 2>/dev/null | grep "Brand" | head -1 | awk -F: '{print $2}' | sed 's/^[[:space:]]*//')
    log_info "  CPU 型號: ${cpu_brand:-N/A}"
    json_add "cpu_brand" "${cpu_brand:-N/A}"
    
    # CPU Family / Model
    local cpu_family
    cpu_family=$(esxcli hardware cpu list 2>/dev/null | grep "Family:" | head -1 | awk -F: '{print $2}' | sed 's/^[[:space:]]*//')
    local cpu_model_id
    cpu_model_id=$(esxcli hardware cpu list 2>/dev/null | grep "Model:" | head -1 | awk -F: '{print $2}' | sed 's/^[[:space:]]*//')
    json_add "cpu_family" "${cpu_family:-N/A}"
    json_add "cpu_model_id" "${cpu_model_id:-N/A}"
    
    # CPU 核心速度 (MHz)
    local cpu_speed
    cpu_speed=$(esxcli hardware cpu list 2>/dev/null | grep "Core Speed" | head -1 | awk -F: '{print $2}' | awk '{print $1}')
    log_info "  核心速度: ${cpu_speed:-N/A} Hz"
    json_add "cpu_speed_hz" "${cpu_speed:-N/A}"
    
    # 計算每個 CPU 的核心數
    if [ -n "$cores" ] && [ -n "$packages" ] && [ "$packages" -gt 0 ] 2>/dev/null; then
        local cores_per_socket=$((cores / packages))
        json_add "cores_per_socket" "$cores_per_socket"
    else
        json_add "cores_per_socket" "N/A"
    fi
    
    json_close
    
    # HTML 內容
    html_section "3. CPU / PROCESSOR"
    html_subsection "CPU Architecture & Core Count"
    html_pre "CPU Brand: ${cpu_brand:-N/A}
CPU Packages (Sockets): ${packages:-N/A}
Total Cores: ${cores:-N/A}
Total Threads: ${threads:-N/A}
Hyperthreading: ${hyperthreading:-N/A}
Family: ${cpu_family:-N/A}
Model: ${cpu_model_id:-N/A}
Core Speed: ${cpu_speed:-N/A} Hz"
    
    log_pass "CPU 信息收集完成"
}

# ============================================================================
# PART 10: 模組 4 - 內存信息
# ============================================================================

collect_memory_info() {
    log_title "4. DIMM / MEMORY"
    
    json_section "Memory"
    
    # 物理內存
    local mem_output
    mem_output=$(esxcli hardware memory get 2>/dev/null)
    
    local physical_mem
    physical_mem=$(echo "$mem_output" | grep "Physical Memory" | awk '{print $3}')
    local reliable_mem
    reliable_mem=$(echo "$mem_output" | grep "Reliable Memory" | awk '{print $3}')
    local numa_count
    # tr → sed (busybox compatible)
    numa_count=$(echo "$mem_output" | grep "NUMA Node Count" | awk -F: '{print $2}' | sed 's/ //g')
    
    if [ -n "$physical_mem" ]; then
        local mem_gb=$(bytes_to_gb "$physical_mem")
        local mem_tb=$((mem_gb / 1024))
        log_info "  物理內存: ${physical_mem} Bytes (${mem_gb} GB / ${mem_tb} TB)"
        json_add "physical_memory_bytes" "$physical_mem"
        json_add "physical_memory_gb" "$mem_gb"
        json_add "physical_memory_tb" "$mem_tb"
    else
        json_add "physical_memory_bytes" "N/A"
        json_add "physical_memory_gb" "N/A"
        json_add "physical_memory_tb" "N/A"
    fi
    
    json_add "reliable_memory" "${reliable_mem:-N/A}"
    json_add "numa_node_count" "${numa_count:-N/A}"
    
    # 系統 Free Memory (運行時)
    local free_output
    free_output=$(vsish -e get /memory/comprehensive 2>/dev/null | head -10)
    json_add "memory_details" "Available via vsish"
    
    json_close
    
    # HTML 內容
    html_section "4. DIMM / MEMORY"
    html_subsection "Total Memory Overview"
    html_pre "Physical Memory: ${physical_mem:-N/A} Bytes
Memory in GB: $(bytes_to_gb "$physical_mem") GB
Memory in TB: $(($(bytes_to_gb "$physical_mem") / 1024)) TB
Reliable Memory: ${reliable_mem:-N/A}
NUMA Node Count: ${numa_count:-N/A}"
    
    log_pass "內存信息收集完成"
}

# ============================================================================
# PART 11: 模組 5 - 網絡信息
# ============================================================================

collect_network_info() {
    log_title "5. NETWORK CONFIGURATION"
    
    json_section "Network"
    
    # 管理網絡 (vmk0)
    local mgmt_ip
    mgmt_ip=$(esxcli network ip interface ipv4 get 2>/dev/null | grep "vmk0" | awk '{print $2}')
    local mgmt_mask
    mgmt_mask=$(esxcli network ip interface ipv4 get 2>/dev/null | grep "vmk0" | awk '{print $3}')
    
    log_info "  管理 IP: ${mgmt_ip:-N/A}"
    log_info "  子網掩碼: ${mgmt_mask:-N/A}"
    json_add "management_ip" "${mgmt_ip:-N/A}"
    json_add "management_netmask" "${mgmt_mask:-N/A}"
    
    # 網關
    local gateway
    gateway=$(esxcli network ip route ipv4 list 2>/dev/null | grep "default" | head -1 | awk '{print $3}')
    json_add "default_gateway" "${gateway:-N/A}"
    
    # DNS
    local dns
    dns=$(esxcli network ip dns server list 2>/dev/null | grep "DNSServers:" | awk -F: '{print $2}' | sed 's/^[[:space:]]*//')
    json_add "dns_servers" "${dns:-N/A}"
    
    # 物理網卡計數
    local nic_count
    nic_count=$(esxcli network nic list 2>/dev/null | tail -n +3 | wc -l)
    log_info "  物理網卡數: ${nic_count}"
    json_add "physical_nic_count" "${nic_count}"
    
    # vSwitch 計數
    local vswitch_count
    vswitch_count=$(esxcli network vswitch standard list 2>/dev/null | grep -c "^[a-zA-Z]")
    json_add "vswitch_count" "${vswitch_count:-0}"
    
    # 收集所有網卡詳情
    local nic_list
    nic_list=$(esxcli network nic list 2>/dev/null)
    
    json_close
    
    # HTML 內容
    html_section "5. NETWORK CONFIGURATION"
    html_subsection "Management Network"
    html_pre "Management IP: ${mgmt_ip:-N/A}
Netmask: ${mgmt_mask:-N/A}
Default Gateway: ${gateway:-N/A}
DNS Servers: ${dns:-N/A}"
    
    html_subsection "Physical NIC List"
    html_pre "${nic_list:-N/A}"
    
    log_pass "網絡信息收集完成"
}

# ============================================================================
# PART 12: 模組 6 - 存儲信息
# ============================================================================

collect_storage_info() {
    log_title "6. STORAGE & DATASTORES"
    
    json_section "Storage"
    
    # Datastore 列表
    local fs_output
    fs_output=$(esxcli storage filesystem list 2>/dev/null)
    
    local ds_count
    ds_count=$(echo "$fs_output" | grep -c "VMFS")
    log_info "  Datastore 數量: ${ds_count}"
    json_add "datastore_count" "${ds_count:-0}"
    
    # 磁盤設備計數
    local disk_count
    disk_count=$(esxcli storage core device list 2>/dev/null | grep -c "Display Name:")
    log_info "  磁盤設備數: ${disk_count}"
    json_add "disk_device_count" "${disk_count:-0}"
    
    # 存儲適配器
    local adapter_count
    adapter_count=$(esxcli storage core adapter list 2>/dev/null | tail -n +3 | wc -l)
    json_add "storage_adapter_count" "${adapter_count:-0}"
    
    json_close
    
    # HTML 內容
    html_section "6. STORAGE & DATASTORES"
    html_subsection "Datastore List"
    html_pre "${fs_output:-N/A}"
    
    log_pass "存儲信息收集完成"
}

# ============================================================================
# PART 13: 模組 7 - 虛擬機信息
# ============================================================================

collect_vm_info() {
    log_title "7. VIRTUAL MACHINES"
    
    json_section "Virtual_Machines"
    
    # 獲取所有虛擬機
    local vm_list
    vm_list=$(vim-cmd vmsvc/getallvms 2>/dev/null)
    
    if [ -z "$vm_list" ]; then
        log_warn "  沒有找到虛擬機"
        json_add "total_vms" "0"
        json_close
        html_section "7. VIRTUAL MACHINES"
        html_pre "No virtual machines found"
        return
    fi
    
    # 計數 (排除標題行)
    local vm_count
    vm_count=$(echo "$vm_list" | tail -n +2 | wc -l)
    log_info "  虛擬機總數: ${vm_count}"
    json_add "total_vms" "${vm_count}"
    
    # 列出每個虛擬機
    local vm_summary=""
    local idx=0
    echo "$vm_list" | tail -n +2 | while read -r line; do
        local vmid
        vmid=$(echo "$line" | awk '{print $1}')
        local vmname
        vmname=$(echo "$line" | awk '{print $2}')
        local vm_state
        vm_state=$(vim-cmd vmsvc/power.getstate "$vmid" 2>/dev/null | tail -1)
        
        log_info "  VM[$vmid]: $vmname - $vm_state"
        json_add "vm_${vmid}_name" "$vmname"
        json_add "vm_${vmid}_state" "$vm_state"
    done
    
    json_close
    
    # HTML 內容
    html_section "7. VIRTUAL MACHINES"
    html_subsection "Registered Virtual Machines"
    html_pre "${vm_list:-N/A}"
    
    log_pass "虛擬機信息收集完成"
}

# ============================================================================
# PART 14: 模組 8 - 軟件信息
# ============================================================================

collect_software_info() {
    log_title "8. SOFTWARE & PROFILE"
    
    json_section "Software"
    
    # 配置文件
    local profile_output
    profile_output=$(esxcli software profile get 2>/dev/null)
    local profile_name
    profile_name=$(echo "$profile_output" | grep "^   Name:" | awk -F: '{print $2}' | sed 's/^[[:space:]]*//')
    local profile_vendor
    profile_vendor=$(echo "$profile_output" | grep "^   Vendor:" | awk -F: '{print $2}' | sed 's/^[[:space:]]*//')
    local profile_creation
    profile_creation=$(echo "$profile_output" | grep "Creation Time:" | awk -F: '{print $2, $3}' | sed 's/^[[:space:]]*//')
    
    log_info "  配置文件: ${profile_name:-N/A}"
    log_info "  供應商: ${profile_vendor:-N/A}"
    
    json_add "profile_name" "${profile_name:-N/A}"
    json_add "profile_vendor" "${profile_vendor:-N/A}"
    json_add "profile_creation" "${profile_creation:-N/A}"
    
    # VIB 計數
    local vib_count
    vib_count=$(esxcli software vib list 2>/dev/null | tail -n +3 | wc -l)
    log_info "  已安裝 VIB 數: ${vib_count}"
    json_add "vib_count" "${vib_count:-0}"
    
    json_close
    
    # HTML 內容
    html_section "8. SOFTWARE & PROFILE"
    html_subsection "Image Profile"
    html_pre "Profile Name: ${profile_name:-N/A}
Vendor: ${profile_vendor:-N/A}
Creation Time: ${profile_creation:-N/A}
Installed VIBs: ${vib_count:-0}"
    
    log_pass "軟件信息收集完成"
}

# ============================================================================
# PART 15: HTML 報告生成 (SIT Style)
# ============================================================================

generate_html_report() {
    log_title "生成 HTML 報告 (SIT Style)"
    
    local current_time
    current_time=$(date '+%Y-%m-%d %H:%M:%S')
    local host_name
    host_name=$(hostname 2>/dev/null || echo "ESXi-Host")
    
    cat > "$HTML_FILE" << HTMLEOF
<!DOCTYPE html>
<html>
<head>
<meta charset="UTF-8">
<title>ESXi System Inventory Report - MaRCO Collector v${VERSION}</title>
<style>
    body { font-family: 'Segoe UI', Arial, sans-serif; background: #0f172a; color: #cbd5e1; margin: 0; padding: 20px; }
    .container { max-width: 1200px; margin: 0 auto; background: #1e293b; border-radius: 8px; box-shadow: 0 4px 6px rgba(0,0,0,0.3); overflow: hidden; }
    .header { background: #3b82f6; padding: 20px; color: white; border-bottom: 4px solid #2563eb; }
    .header h1 { margin: 0; font-size: 1.8em; }
    .header p { margin: 5px 0 0 0; opacity: 0.9; font-size: 0.9em; }
    .content { padding: 20px; }
    .section-title { font-size: 1.3em; color: #38bdf8; border-bottom: 1px solid #475569; padding-bottom: 5px; margin-top: 25px; margin-bottom: 15px; font-weight: bold; }
    .cmd-title { font-size: 1.05em; color: #fcd34d; margin-bottom: 5px; margin-top: 15px; }
    pre { background: #0f172a; padding: 15px; border-radius: 5px; border-left: 4px solid #3b82f6; overflow-x: auto; color: #e2e8f0; font-family: Consolas, monospace; line-height: 1.4; margin-top: 0; white-space: pre-wrap; }
    .footer { text-align: center; padding: 15px; background: #0f172a; color: #64748b; font-size: 0.9em; border-top: 1px solid #334155; }
    .badge { display: inline-block; padding: 3px 8px; border-radius: 3px; font-size: 0.85em; margin-right: 5px; }
    .badge-info { background: #0891b2; color: white; }
    .badge-success { background: #16a34a; color: white; }
</style>
</head>
<body>
<div class="container">
    <div class="header">
        <h1>ESXi System Inventory & MaRCO Report</h1>
        <p>Execution Time: ${current_time} | Host: ${host_name}</p>
        <p>
            <span class="badge badge-info">Albert Style v${VERSION}</span>
            <span class="badge badge-success">Session: ${SESSION_ID}</span>
        </p>
    </div>
    <div class="content">
HTMLEOF
    
    # 寫入 HTML 內容
    echo "$HTML_CONTENT" >> "$HTML_FILE"
    
    cat >> "$HTML_FILE" << 'HTMLEOF'
    </div>
    <div class="footer">Generated by ESXi MaRCO Collector v3.0 - Albert Style Module</div>
</div>
</body>
</html>
HTMLEOF
    
    log_pass "HTML 報告已生成: $HTML_FILE"
}

# ============================================================================
# PART 15B: Compress Mode (v3.2 NEW)
# ============================================================================

show_marco_help() {
    cat << EOF

ESXi MaRCO Collector v${VERSION}
Author: Albert Chou

USAGE:
  sh $SCRIPT_NAME                              Collect data (default dir)
  sh $SCRIPT_NAME <data_dir>                   Collect data to <data_dir>
  sh $SCRIPT_NAME <data_dir> <session_label>   Collect with custom label
  sh $SCRIPT_NAME --compress <data_dir>        Compress all data in <data_dir>
  sh $SCRIPT_NAME -c <data_dir>                Same as --compress
  sh $SCRIPT_NAME --help                       Show this help
  sh $SCRIPT_NAME -h                           Same as --help

EXAMPLES:
  sh $SCRIPT_NAME
  sh $SCRIPT_NAME /var/log/esxi-test/data pre-cycle
  sh $SCRIPT_NAME --compress /var/log/esxi-test/data
  sh $SCRIPT_NAME -c ./logs/snapshots

OUTPUT FILES (collect mode):
  marco-esxi-<session>.json    JSON data
  marco-esxi-<session>.html    HTML report
  marco-esxi-<session>.log     Plain text log

OUTPUT FILE (compress mode):
  marco-archive-<timestamp>.tar.gz   in parent of <data_dir>

EOF
}

compress_data() {
    log_title "MaRCO Compress Mode"

    # ディレクトリ確認 (directory kakunin / dir check)
    if [ ! -d "$DATA_DIR" ]; then
        log_error "Data directory not found: $DATA_DIR"
        return 1
    fi

    # 親ディレクトリと basename 取得 (oya dir to basename shutoku)
    local parent base
    parent=$(dirname "$DATA_DIR")
    base=$(basename "$DATA_DIR")
    local archive_name="marco-archive-${TIMESTAMP}.tar.gz"
    local archive_path="${parent}/${archive_name}"

    log_info "Source       : $DATA_DIR"
    log_info "Archive      : $archive_path"

    # 元サイズ (moto saizu / original size)
    local before_size
    before_size=$(du -sh "$DATA_DIR" 2>/dev/null | awk '{print $1}')
    log_info "Original size: ${before_size:-unknown}"

    # ファイル数 (file kazu / file count)
    local file_count
    file_count=$(find "$DATA_DIR" -type f 2>/dev/null | wc -l | awk '{print $1}')
    log_info "File count   : ${file_count:-0} files"

    # 親ディレクトリへ移動して相対パス圧縮 (oya dir e idou shite soutai pasu asshuku)
    cd "$parent" 2>/dev/null || {
        log_error "Cannot cd to parent directory: $parent"
        return 1
    }

    log_info "Running: tar czf ${archive_name} ${base}/"
    if tar czf "$archive_name" "$base/" 2>/dev/null; then
        local after_size
        after_size=$(ls -lh "$archive_name" 2>/dev/null | awk '{print $5}')
        log_pass "Compression succeeded — ${archive_name} (${after_size:-unknown})"
    else
        log_error "Compression failed — check disk space and permissions"
        cd - >/dev/null 2>&1 || true
        return 1
    fi
    cd - >/dev/null 2>&1 || true

    # アーカイブ一覧 (archive ichiran / list archives)
    log_info "All MaRCO archives:"
    ls -lh "${parent}"/marco-archive-*.tar.gz 2>/dev/null | while read -r line; do
        log_info "  ${line}"
    done

    log_pass "Compress mode done."
    return 0
}

# ============================================================================
# PART 16: 主程序
# ============================================================================

main() {
    # モード分派 (moodo bunpa / mode dispatch)
    case "$MARCO_MODE" in
        help)
            show_marco_help
            exit 0
            ;;
        compress)
            mkdir -p "$DATA_DIR" 2>/dev/null
            compress_data
            exit $?
            ;;
    esac

    # 顯示啟動橫幅 (collect mode)
    printf "${C_PASS}╔════════════════════════════════════════════════════════════╗${C_RESET}\n"
    printf "${C_PASS}║${C_RESET}                                                            ${C_PASS}║${C_RESET}\n"
    printf "${C_PASS}║${C_RESET}    ESXi MaRCO Collector v${VERSION} (Albert Style)              ${C_PASS}║${C_RESET}\n"
    printf "${C_PASS}║${C_RESET}    完整 ESXi 主機系統信息收集工具                            ${C_PASS}║${C_RESET}\n"
    printf "${C_PASS}║${C_RESET}                                                            ${C_PASS}║${C_RESET}\n"
    printf "${C_PASS}╚════════════════════════════════════════════════════════════╝${C_RESET}\n"
    echo ""
    
    # 初始化
    init_environment
    
    # 開始 JSON
    json_init
    json_section "Metadata"
    json_add "session_id" "$SESSION_ID"
    json_add "collection_time" "$(date '+%Y-%m-%d %H:%M:%S')"
    json_add "platform" "VMware ESXi 9.0"
    json_add "collector_version" "$VERSION"
    json_add "data_dir" "$DATA_DIR"
    json_close
    
    # 收集所有信息
    collect_system_info
    collect_hardware_info
    collect_cpu_info
    collect_memory_info
    collect_network_info
    collect_storage_info
    collect_vm_info
    collect_software_info
    
    # 完成 JSON
    json_finalize
    
    # 生成 HTML 報告
    generate_html_report
    
    # 顯示完成信息
    echo ""
    printf "${C_PASS}╔════════════════════════════════════════════════════════════╗${C_RESET}\n"
    printf "${C_PASS}║${C_RESET}                                                            ${C_PASS}║${C_RESET}\n"
    printf "${C_PASS}║${C_RESET}    ✅ 數據收集完成!                                         ${C_PASS}║${C_RESET}\n"
    printf "${C_PASS}║${C_RESET}                                                            ${C_PASS}║${C_RESET}\n"
    printf "${C_PASS}╚════════════════════════════════════════════════════════════╝${C_RESET}\n"
    echo ""
    log_info "輸出文件位置:"
    log_pass "  📄 JSON: $JSON_FILE"
    log_pass "  🌐 HTML: $HTML_FILE"
    log_pass "  📋 LOG:  $LOG_FILE"
    echo ""
}

# ============================================================================
# 執行
# ============================================================================

main "$@"
