#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LOG_FILE="${HEALTH_LOG_FILE:-${SCRIPT_DIR}/health_log.txt}"
MAX_LOG_BYTES="${HEALTH_LOG_MAX_BYTES:-1048576}"
MAX_LOG_FILES="${HEALTH_LOG_ROTATIONS:-5}"
DISK_THRESHOLD=80
CPU_THRESHOLD=90
MEM_THRESHOLD=85
JSON_OUTPUT=false

usage() {
  cat <<'USAGE'
Usage: system_health.sh [--disk PERCENT] [--cpu PERCENT] [--mem PERCENT] [--json] [--help]

Collect CPU, memory, all mounted filesystem usage, load average, and top 5
processes by memory. Append a timestamped report to health_log.txt by default.

Options:
  --disk PERCENT  Disk usage warning threshold (default: 80)
  --cpu PERCENT   CPU usage warning threshold (default: 90)
  --mem PERCENT   Memory usage warning threshold (default: 85)
  --json          Output and log one JSON record
  --help          Show this help

Environment:
  HEALTH_LOG_FILE       Log path (default: scripts/health_log.txt)
  HEALTH_LOG_MAX_BYTES  Rotate after this size (default: 1048576)
  HEALTH_LOG_ROTATIONS  Number of rotated files to keep (default: 5)

Exit codes: 0 healthy, 1 warning, 2 critical (CPU or memory >= threshold + 10).
USAGE
}

error() { printf '[ERROR] %s\n' "$1" >&2; }
valid_percent() { [[ "$1" =~ ^([0-9]{1,2}|100)$ ]]; }

while (($# > 0)); do
  case "$1" in
    --disk|--cpu|--mem)
      if (($# < 2)); then error "Missing value for $1"; usage >&2; exit 2; fi
      option="$1"
      value="$2"
      if ! valid_percent "$value"; then error "Threshold for $option must be an integer from 0 to 100"; exit 2; fi
      case "$option" in
        --disk) DISK_THRESHOLD="$value" ;;
        --cpu) CPU_THRESHOLD="$value" ;;
        --mem) MEM_THRESHOLD="$value" ;;
      esac
      shift 2
      ;;
    --json) JSON_OUTPUT=true; shift ;;
    --help|-h) usage; exit 0 ;;
    *) error "Unknown option: $1"; usage >&2; exit 2 ;;
  esac
done

if ! [[ "$MAX_LOG_BYTES" =~ ^[1-9][0-9]*$ && "$MAX_LOG_FILES" =~ ^[0-9]+$ ]]; then
  error "HEALTH_LOG_MAX_BYTES must be positive and HEALTH_LOG_ROTATIONS non-negative"
  exit 2
fi
for command_name in awk date df dirname free mkdir mv ps rm sed sleep wc; do
  if ! command -v "$command_name" >/dev/null 2>&1; then error "Required command not found: $command_name"; exit 2; fi
done

now="$(date --iso-8601=seconds 2>/dev/null || date '+%Y-%m-%dT%H:%M:%S%z')"
load_average="$(awk '{print $1 "," $2 "," $3}' /proc/loadavg)"
memory_line="$(free -b | awk '/^Mem:/ {print $2, $3, $7}')"
read -r memory_total memory_used memory_available <<< "$memory_line"
if [[ -z "${memory_total:-}" || "$memory_total" -le 0 ]]; then error "Unable to read memory totals from free"; exit 2; fi
memory_percent="$(awk -v used="$memory_used" -v total="$memory_total" 'BEGIN {printf "%.2f", used * 100 / total}')"

cpu_start="$(awk '/^cpu / {total=0; for (i=2; i<=NF; i++) total += $i; print total, $5, $6; exit}' /proc/stat)"
sleep 1
cpu_end="$(awk '/^cpu / {total=0; for (i=2; i<=NF; i++) total += $i; print total, $5, $6; exit}' /proc/stat)"
cpu_percent="$(awk -v start="$cpu_start" -v end="$cpu_end" 'BEGIN {split(start, a); split(end, b); total=b[1]-a[1]; idle=b[2]-a[2]; iowait=b[3]-a[3]; if (total <= 0) exit 1; printf "%.2f", (total-idle-iowait)*100/total}')" || { error "Unable to calculate CPU usage"; exit 2; }

disk_rows="$(df -P | awk 'NR > 1 {gsub(/%/, "", $5); mount=$6; for (i=7; i<=NF; i++) mount=mount " " $i; printf "%s|%s|%s\n", mount, $5, $1}')"
disk_json='['
disk_text=''
max_disk=0
first_disk=true
while IFS='|' read -r mount usage source; do
  [[ -n "$mount" ]] || continue
  if ((usage > max_disk)); then max_disk="$usage"; fi
  if [[ "$first_disk" != true ]]; then disk_json+=','; fi
  first_disk=false
  escaped_mount="$(printf '%s' "$mount" | sed 's/\\/\\\\/g; s/"/\\"/g')"
  escaped_source="$(printf '%s' "$source" | sed 's/\\/\\\\/g; s/"/\\"/g')"
  disk_json+="{\"mount\":\"${escaped_mount}\",\"source\":\"${escaped_source}\",\"usage_percent\":${usage}}"
  disk_text+="  ${mount}: ${usage}% (${source})\n"
done <<< "$disk_rows"
disk_json+=']'

process_json='['
process_text=''
process_first=true
while IFS='|' read -r pid process percent; do
  [[ -n "$pid" ]] || continue
  escaped_process="$(printf '%s' "$process" | sed 's/\\/\\\\/g; s/"/\\"/g')"
  if [[ "$process_first" != true ]]; then process_json+=','; fi
  process_first=false
  process_json+="{\"pid\":${pid},\"command\":\"${escaped_process}\",\"memory_percent\":${percent}}"
  process_text+="  PID ${pid}: ${percent}% ${process}\n"
done < <(ps -eo pid=,comm=,%mem= --sort=-%mem | awk 'NR <= 5 {printf "%s|%s|%s\n", $1, $2, $3}')
process_json+=']'

cpu_numeric="$(awk -v value="$cpu_percent" 'BEGIN {print int(value + 0.999)}')"
mem_numeric="$(awk -v value="$memory_percent" 'BEGIN {print int(value + 0.999)}')"
status="healthy"
exit_code=0
warnings='[]'
warning_text=''
add_warning() {
  local metric="$1" actual="$2" threshold="$3" actual_integer
  if [[ "$warnings" == '[]' ]]; then warnings=''; else warnings+=','; fi
  warnings+="{\"metric\":\"${metric}\",\"actual_percent\":${actual},\"threshold_percent\":${threshold}}"
  warning_text+="[WARNING] ${metric} usage ${actual}% exceeds threshold ${threshold}%\n"
  actual_integer="$(awk -v value="$actual" 'BEGIN {print int(value + 0.999)}')"
  if [[ "$metric" == "cpu" || "$metric" == "memory" ]] && ((actual_integer >= threshold + 10)); then
    status="critical"
    exit_code=2
  elif ((exit_code < 1)); then
    status="warning"
    exit_code=1
  fi
}
if ((cpu_numeric > CPU_THRESHOLD)); then add_warning cpu "$cpu_percent" "$CPU_THRESHOLD"; fi
if ((mem_numeric > MEM_THRESHOLD)); then add_warning memory "$memory_percent" "$MEM_THRESHOLD"; fi
if ((max_disk > DISK_THRESHOLD)); then add_warning disk "$max_disk" "$DISK_THRESHOLD"; fi
if [[ "$warnings" != '[]' ]]; then warnings="[${warnings}]"; fi

if [[ "$JSON_OUTPUT" == true ]]; then
  report="{\"timestamp\":\"${now}\",\"status\":\"${status}\",\"cpu_percent\":${cpu_percent},\"memory\":{\"used_bytes\":${memory_used},\"available_bytes\":${memory_available},\"total_bytes\":${memory_total},\"usage_percent\":${memory_percent}},\"disk\":${disk_json},\"max_disk_usage_percent\":${max_disk},\"load_average\":[${load_average}],\"top_processes_by_memory\":${process_json},\"warnings\":${warnings}}"
else
  printf -v report 'Timestamp: %s\nStatus: %s\nCPU usage: %s%% (threshold %s%%)\nMemory usage: %s%% (threshold %s%%)\nDisk usage (mounted filesystems):\n%bLoad average (1, 5, 15 min): %s\nTop 5 processes by memory:\n%b' \
    "$now" "$status" "$cpu_percent" "$CPU_THRESHOLD" "$memory_percent" "$MEM_THRESHOLD" "$disk_text" "$load_average" "$process_text"
  if [[ "$warnings" == '[]' ]]; then report+="Warnings: none\n"; else report+="Warnings:\n${warning_text}"; fi
fi

rotate_log() {
  [[ -f "$LOG_FILE" ]] || return 0
  local current_size
  current_size="$(wc -c < "$LOG_FILE")"
  if ((current_size < MAX_LOG_BYTES)); then return 0; fi
  if ((MAX_LOG_FILES == 0)); then : > "$LOG_FILE"; return 0; fi
  rm -f -- "${LOG_FILE}.${MAX_LOG_FILES}"
  for ((index=MAX_LOG_FILES-1; index >= 1; index--)); do
    if [[ -f "${LOG_FILE}.${index}" ]]; then mv -- "${LOG_FILE}.${index}" "${LOG_FILE}.$((index + 1))"; fi
  done
  mv -- "$LOG_FILE" "${LOG_FILE}.1"
}

mkdir -p -- "$(dirname -- "$LOG_FILE")"
rotate_log
printf '%s\n' "$report" >> "$LOG_FILE"
if [[ "$JSON_OUTPUT" != true ]]; then printf '%b' "$warning_text"; fi
printf '%s\n' "$report"
exit "$exit_code"
