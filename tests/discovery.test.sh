#!/usr/bin/env bash
# Exercises GPU discovery against fixture sysfs trees, so the vendor matrix is
# verified rather than assumed on machines that only have one kind of card.
set -uo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
script="$root/discover-sensors.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Keep fixtures independent of the host's NVIDIA tools and hardware. Each
# NVIDIA scenario supplies discovery output or a simulated driver failure.
mkdir -p "$work/bin"
cat >"$work/bin/nvidia-smi" <<'EOF'
#!/bin/bash
[[ "$*" == "--query-gpu=uuid,memory.total --format=csv,noheader,nounits" ]] || exit 2
[[ -z "${MOCK_NVIDIA_DELAY:-}" ]] || sleep "$MOCK_NVIDIA_DELAY"
printf '%s\n' "${MOCK_NVIDIA_CARDS:-}"
exit "${MOCK_NVIDIA_EXIT:-0}"
EOF
chmod +x "$work/bin/nvidia-smi"
export PATH="$work/bin:$PATH"
export MOCK_NVIDIA_CARDS="" MOCK_NVIDIA_EXIT=0
unset MOCK_NVIDIA_DELAY

failures=0

card() { # <tree> <card> [busy] [vram_total] [temp] [gtt_total]
  local dir="$work/$1/$2/device"
  mkdir -p "$dir"
  [[ -n "${3:-}" ]] && printf '%s\n' "$3" >"$dir/gpu_busy_percent"
  if [[ -n "${4:-}" ]]; then
    printf '%s\n' "$4" >"$dir/mem_info_vram_total"
    printf '%s\n' "1000" >"$dir/mem_info_vram_used"
  fi
  if [[ -n "${5:-}" ]]; then
    mkdir -p "$dir/hwmon/hwmon0"
    printf '%s\n' "$5" >"$dir/hwmon/hwmon0/temp1_input"
  fi
  if [[ -n "${6:-}" ]]; then
    printf '%s\n' "$6" >"$dir/mem_info_gtt_total"
    printf '%s\n' "1000" >"$dir/mem_info_gtt_used"
  fi
  return 0
}

check() { # <name> <tree> <key> <expected-substring-or-EMPTY>
  local out actual
  out="$(OMARCHY_SYSMON_DRM_ROOT="$work/$2" bash "$script" | grep "^$3	" || true)"
  actual="${out#*	}"
  if [[ "$4" == "EMPTY" ]]; then
    if [[ -z "$actual" ]]; then echo "  ok   $1: $3 absent"; else
      echo "  FAIL $1: $3 expected absent, got '$actual'"; failures=$((failures+1)); fi
  elif [[ "$actual" == *"$4"* ]]; then
    echo "  ok   $1: $3 -> $actual"
  else
    echo "  FAIL $1: $3 expected '*$4*', got '$actual'"; failures=$((failures+1)); fi
}

# CPU package sensors and Apple Silicon platform sensors live under hwmon, so
# those fixtures override the hwmon root the same way the DRM fixtures do.
hwmon_tree() { # <tree> <hwmon-dir> <driver-name>
  mkdir -p "$work/$1/$2"
  printf '%s\n' "$3" >"$work/$1/$2/name"
}

probe_hw() { # <tree>
  OMARCHY_SYSMON_HWMON_ROOT="$work/$1" OMARCHY_SYSMON_DRM_ROOT="$work/no-cards" bash "$script"
}

# Exact-line and key-absent checks compare in pure bash rather than piping
# into grep -q: with pipefail, grep -q's early exit SIGPIPEs the probe and a
# successful match would report as a failure.
expect_line() { # <name> <tree> <exact-line>
  local out line found=0
  out="$(probe_hw "$2")"
  while IFS= read -r line; do
    if [[ "$line" == "$3" ]]; then found=1; break; fi
  done <<<"$out"
  if (( found )); then echo "  ok   $1"; else
    echo "  FAIL $1: expected line '$3'"; failures=$((failures+1)); fi
}

expect_key_absent() { # <name> <tree> <key>
  local out line found=0
  out="$(probe_hw "$2")"
  while IFS= read -r line; do
    if [[ "$line" == "$3"$'\t'* ]]; then found=1; break; fi
  done <<<"$out"
  if (( found )); then
    echo "  FAIL $1: $3 unexpectedly emitted"; failures=$((failures+1)); else
    echo "  ok   $1: $3 absent"; fi
}

echo "AMD hybrid (discrete + integrated) - picks the card with more VRAM"
card amd card0 "100" "536870912"   "35000" "17179869184"
card amd card1 "6"   "17095983104" "28000" "17179869184"
check "amd" amd gpu_busy  "card1"
check "amd" amd gpu_temp  "card1"
check "amd" amd gpu_vram_total "card1"
check "amd" amd gpu_gtt_used  "card1/device/mem_info_gtt_used"
check "amd" amd gpu_gtt_total "card1/device/mem_info_gtt_total"

echo "Intel Arc (no busy counter anywhere) - still reports temperature"
card intel card0 "" "" "40000"
card intel card1 "" "" "52000"
check "intel" intel gpu_busy EMPTY
check "intel" intel gpu_temp "card"
check "intel" intel gpu_vram_total EMPTY
check "intel" intel gpu_gtt_total EMPTY

echo "Intel xe (package temp is temp2_input, there is no temp1) - still found"
mkdir -p "$work/xe/card0/device/hwmon/hwmon0"
printf '48000\n' >"$work/xe/card0/device/hwmon/hwmon0/temp2_input"
check "xe" xe gpu_busy EMPTY
check "xe" xe gpu_temp "temp2_input"

echo "Card with both temp1 and temp2 - temp1 wins (amdgpu edge sensor over the rest)"
mkdir -p "$work/temp-precedence/card0/device/hwmon/hwmon0"
printf '30000\n' >"$work/temp-precedence/card0/device/hwmon/hwmon0/temp1_input"
printf '55000\n' >"$work/temp-precedence/card0/device/hwmon/hwmon0/temp2_input"
check "temp-precedence" temp-precedence gpu_temp "temp1_input"

echo "NVIDIA with unavailable driver - reports nothing at all"
card nvidia card0 "" "" ""
check "nvidia" nvidia gpu_busy EMPTY
check "nvidia" nvidia gpu_temp EMPTY
check "nvidia" nvidia gpu_nvidia_uuid EMPTY

echo "NVIDIA proprietary - UUID selected, sysfs paths remain absent"
export MOCK_NVIDIA_CARDS="GPU-aabb-1234, 8192"
check "nvidia" nvidia gpu_nvidia_uuid GPU-aabb-1234
check "nvidia" nvidia gpu_nvidia_vram_total 8589934592
check "nvidia" nvidia gpu_busy EMPTY
check "nvidia" nvidia gpu_temp EMPTY
check "nvidia" nvidia gpu_vram_total EMPTY

echo "Multiple NVIDIA cards - largest VRAM wins, regardless of enumeration"
export MOCK_NVIDIA_CARDS=$'GPU-aabb-1234, 8192\nGPU-ccdd-5678, 24576'
check "nvidia multi" nvidia gpu_nvidia_uuid GPU-ccdd-5678
check "nvidia multi" nvidia gpu_nvidia_vram_total 25769803776

echo "NVIDIA discrete adapter outranks integrated AMD and Intel"
export MOCK_NVIDIA_CARDS="GPU-aabb-1234, 8192"
card hybrid card0 "4" "536870912" "35000" "17179869184"
check "nvidia hybrid" hybrid gpu_nvidia_uuid GPU-aabb-1234
check "nvidia hybrid" hybrid gpu_busy EMPTY
check "nvidia hybrid" hybrid gpu_gtt_used EMPTY
check "nvidia hybrid" hybrid gpu_gtt_total EMPTY
check "nvidia intel" intel gpu_nvidia_uuid GPU-aabb-1234
check "nvidia intel" intel gpu_temp EMPTY

echo "AMD with more VRAM wins over NVIDIA, preserving sysfs sampling"
check "amd nvidia" amd gpu_nvidia_uuid EMPTY
check "amd nvidia" amd gpu_nvidia_vram_total EMPTY
check "amd nvidia" amd gpu_busy card1

echo "Unsupported NVIDIA VRAM still permits selection over temperature-only cards"
export MOCK_NVIDIA_CARDS="GPU-aabb-1234, [N/A]"
check "nvidia no vram" intel gpu_nvidia_uuid GPU-aabb-1234
check "nvidia no vram" intel gpu_nvidia_vram_total -1

echo "Malformed discovery output is ignored"
export MOCK_NVIDIA_CARDS="Not a GPU, 99999"
check "nvidia malformed" nvidia gpu_nvidia_uuid EMPTY

echo "Failed NVIDIA query discards partial stdout and preserves AMD fallback"
export MOCK_NVIDIA_CARDS="GPU-aabb-1234, 24576" MOCK_NVIDIA_EXIT=9
check "nvidia failed" nvidia gpu_nvidia_uuid EMPTY
check "amd fallback" amd gpu_busy card1
echo "Hung NVIDIA discovery times out and retains the sysfs fallback"
export MOCK_NVIDIA_DELAY=10
check "amd timeout fallback" amd gpu_busy card1
unset MOCK_NVIDIA_DELAY
export MOCK_NVIDIA_CARDS="" MOCK_NVIDIA_EXIT=0

echo "nvidia-smi not installed - sysfs discovery still works"
mkdir -p "$work/no-nvidia-bin"
ln -s "$(command -v bash)" "$work/no-nvidia-bin/bash"
ln -s "$(command -v grep)" "$work/no-nvidia-bin/grep"
PATH="$work/no-nvidia-bin" check "no nvidia tool" amd gpu_busy card1
PATH="$work/no-nvidia-bin" check "no nvidia tool" nvidia gpu_nvidia_uuid EMPTY

echo "nouveau alongside AMD - utilisation outranks a temperature-only card"
card mixed card0 ""    ""            "60000"
card mixed card1 "12"  "8589934592"  "45000"
check "mixed" mixed gpu_busy "card1"
check "mixed" mixed gpu_temp "card1"

echo "AMD with less VRAM than a temperature-only card - utilisation still wins"
card rank card0 ""   "34359738368" "60000"
card rank card1 "3"  "8589934592"  "45000"
check "rank" rank gpu_busy "card1"

echo "GTT follows the chosen card - a losing card's GTT is not carried over"
card gtt-reset card0 "40" "536870912"   "41000" "17179869184"
card gtt-reset card1 "5"  "17095983104" "39000"
check "gtt-reset" gtt-reset gpu_vram_total "card1"
check "gtt-reset" gtt-reset gpu_gtt_used  EMPTY
check "gtt-reset" gtt-reset gpu_gtt_total EMPTY

echo "GTT without VRAM counters - each memory reading is probed on its own"
card gtt-only card0 "5" "" "41000" "17179869184"
check "gtt-only" gtt-only gpu_vram_total EMPTY
check "gtt-only" gtt-only gpu_gtt_used  "card0/device/mem_info_gtt_used"
check "gtt-only" gtt-only gpu_gtt_total "card0/device/mem_info_gtt_total"

echo "coretemp - Package id 0 label wins over bare temp inputs"
hwmon_tree coretemp hwmon0 coretemp
printf 'Package id 0\n' >"$work/coretemp/hwmon0/temp1_label"
printf '45000\n' >"$work/coretemp/hwmon0/temp1_input"
printf '47000\n' >"$work/coretemp/hwmon0/temp2_input"
expect_line "coretemp package sensor" coretemp \
  "$(printf 'cpu_temp\t%s/hwmon0/temp1_input' "$work/coretemp")"
expect_key_absent "coretemp emits no platform sensors" coretemp platform_sensor

echo "macsmc_hwmon - labelled temps and power rails become platform sensors"
hwmon_tree macsmc hwmon2 macsmc_hwmon
printf 'NAND Flash Temperature  \n' >"$work/macsmc/hwmon2/temp1_label"
printf '38500\n' >"$work/macsmc/hwmon2/temp1_input"
printf '45000\n' >"$work/macsmc/hwmon2/temp2_input"
printf '29970000\n' >"$work/macsmc/hwmon2/power1_input"
printf 'Total System Power\n' >"$work/macsmc/hwmon2/power1_label"
printf 'Fan 1 \n' >"$work/macsmc/hwmon2/fan1_label"
printf '2417\n' >"$work/macsmc/hwmon2/fan1_input"
printf '1200\n' >"$work/macsmc/hwmon2/fan1_min"
printf '5779\n' >"$work/macsmc/hwmon2/fan1_max"
expect_line "macsmc labelled temp with trailing padding trimmed" macsmc \
  "$(printf 'platform_sensor\t%s/hwmon2/temp1_input\ttemp\tNAND Flash Temperature' "$work/macsmc")"
expect_line "macsmc unlabelled temp gets a numbered fallback" macsmc \
  "$(printf 'platform_sensor\t%s/hwmon2/temp2_input\ttemp\tTemperature 2' "$work/macsmc")"
expect_line "macsmc power rail keeps its label" macsmc \
  "$(printf 'platform_sensor\t%s/hwmon2/power1_input\tpower\tTotal System Power' "$work/macsmc")"
expect_line "macsmc fan record carries index, label and bounds" macsmc \
  "$(printf 'fan\t%s/hwmon2/fan1_input\t1\tFan 1\t1200\t5779' "$work/macsmc")"
expect_key_absent "macsmc emits no cpu_temp (there is no package sensor)" macsmc cpu_temp

echo "macsmc alongside coretemp - both are reported, neither masks the other"
hwmon_tree mixed-hwmon hwmon0 coretemp
printf 'Package id 0\n' >"$work/mixed-hwmon/hwmon0/temp1_label"
printf '52000\n' >"$work/mixed-hwmon/hwmon0/temp1_input"
hwmon_tree mixed-hwmon hwmon3 macsmc_hwmon
printf 'WiFi/BT Module Temp\n' >"$work/mixed-hwmon/hwmon3/temp1_label"
printf '45000\n' >"$work/mixed-hwmon/hwmon3/temp1_input"
expect_line "mixed coretemp still wins cpu_temp" mixed-hwmon \
  "$(printf 'cpu_temp\t%s/hwmon0/temp1_input' "$work/mixed-hwmon")"
expect_line "mixed macsmc still lists its sensors" mixed-hwmon \
  "$(printf 'platform_sensor\t%s/hwmon3/temp1_input\ttemp\tWiFi/BT Module Temp' "$work/mixed-hwmon")"

echo
if (( failures == 0 )); then echo "all discovery fixtures passed"; else
  echo "$failures failing check(s)"; exit 1; fi
