#!/usr/bin/env bash
set -euo pipefail

json_string() {
  printf '%s' "$1" | LC_ALL=C awk 'BEGIN { ORS="" } {
    if (NR > 1) printf "\\n"
    for (i=1; i<=length($0); i++) {
      c=substr($0,i,1)
      if (c=="\\" || c=="\"") printf "\\%s", c
      else if (c=="\t") printf "\\t"
      else if (c !~ /[[:cntrl:]]/) printf "%s", c
    }
  }'
}

number_or_zero() {
  case ${1:-} in
    ''|*[!0-9]*) printf '0' ;;
    *) printf '%s' "$1" ;;
  esac
}

write_probe() {
  local root=${1:-.}
  local now os arch chip cpus memory disk host_status docker_status docker_arch docker_cpus docker_memory
  local docker_error ollama_status ollama_version ollama_error gpu_name gpu_memory models loaded
  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  os=$(uname -s 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)
  arch=$(uname -m 2>/dev/null || true)
  chip=""
  cpus=0
  memory=0
  disk=$(df -Pk "$root" 2>/dev/null | awk 'NR==2 { printf "%.0f", $4 * 1024 }' | cut -d. -f1)
  gpu_name=""
  gpu_memory=0

  case "$os" in
    darwin)
      chip=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || true)
      cpus=$(sysctl -n hw.logicalcpu 2>/dev/null || true)
      memory=$(sysctl -n hw.memsize 2>/dev/null || true)
      if [ -z "$chip" ] && command -v system_profiler >/dev/null 2>&1; then
        chip=$(system_profiler SPHardwareDataType 2>/dev/null | awk -F: '/Chip:/ { sub(/^[ \t]+/, "", $2); print $2; exit }' || true)
      fi
      ;;
    linux)
      if grep -qi microsoft /proc/sys/kernel/osrelease 2>/dev/null; then
        echo "Use the Windows launcher to measure the Windows host." >&2
        return 1
      fi
      chip=$(awk -F: '/model name|Hardware/ { sub(/^[ \t]+/, "", $2); print $2; exit }' /proc/cpuinfo 2>/dev/null || true)
      cpus=$(getconf _NPROCESSORS_ONLN 2>/dev/null || true)
      memory=$(awk '/MemTotal:/ { printf "%.0f", $2 * 1024; exit }' /proc/meminfo 2>/dev/null | cut -d. -f1)
      if command -v nvidia-smi >/dev/null 2>&1; then
        gpu_name=$(nvidia-smi --query-gpu=name --format=csv,noheader,nounits 2>/dev/null | head -n 1 || true)
        gpu_memory=$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null | awk 'NR==1 { printf "%.0f", $1 * 1024 * 1024 }' | cut -d. -f1)
      elif command -v rocm-smi >/dev/null 2>&1; then
        gpu_name=$(rocm-smi --showproductname 2>/dev/null | awk -F: '/Card series/ { sub(/^[ \t]+/, "", $2); print $2; exit }' || true)
        gpu_memory=$(rocm-smi --showmeminfo vram 2>/dev/null | awk '/Total Memory/ { print $(NF-1); exit }' || true)
      fi
      ;;
  esac
  cpus=$(number_or_zero "$cpus")
  memory=$(number_or_zero "$memory")
  disk=$(number_or_zero "$disk")
  gpu_memory=$(number_or_zero "$gpu_memory")
  host_status=ready
  if [ "$memory" -eq 0 ]; then echo "Could not measure host RAM." >&2; return 1; fi

  docker_status=unavailable
  docker_arch=""
  docker_cpus=0
  docker_memory=0
  docker_error="Docker is unavailable"
  if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
    docker_status=ready
    docker_arch=$(docker info --format '{{.Architecture}}' 2>/dev/null || true)
    docker_cpus=$(number_or_zero "$(docker info --format '{{.NCPU}}' 2>/dev/null || true)")
    docker_memory=$(number_or_zero "$(docker info --format '{{.MemTotal}}' 2>/dev/null || true)")
    docker_error=""
  fi

  ollama_status=unavailable
  ollama_version=""
  ollama_error="Ollama is unavailable at 127.0.0.1:11434"
  models=""
  loaded=""
  if command -v curl >/dev/null 2>&1 && curl -fsS --max-time 3 http://127.0.0.1:11434/api/tags >/dev/null 2>&1; then
    ollama_status=ready
    ollama_error=""
    ollama_version=$(curl -fsS --max-time 3 http://127.0.0.1:11434/api/version 2>/dev/null | sed -n 's/.*"version"[ ]*:[ ]*"\([^\"]*\)".*/\1/p' || true)
    if command -v jq >/dev/null 2>&1; then
      models=$(curl -fsS --max-time 3 http://127.0.0.1:11434/api/tags | jq -c '[.models[]? | {name: .name, size: (.size // 0)}]' 2>/dev/null || true)
      loaded=$(curl -fsS --max-time 3 http://127.0.0.1:11434/api/ps | jq -c '[.models[]? | {name: .name, size: (.size_vram // .size // 0)}]' 2>/dev/null || true)
    fi
  fi
  [ -n "$models" ] || models='[]'
  [ -n "$loaded" ] || loaded='[]'

  cat <<EOF
{
  "version": 1,
  "collectedAt": "$now",
  "host": {
    "status": "$host_status",
    "source": "local_host",
    "collectedAt": "$now",
    "os": "$(json_string "$os")",
    "architecture": "$(json_string "$arch")",
    "chip": "$(json_string "$chip")",
    "logicalCpus": $cpus,
    "memoryBytes": $memory,
    "diskAvailableBytes": $disk,
    "gpuName": "$(json_string "$gpu_name")",
    "gpuMemoryBytes": $gpu_memory
  },
  "docker": {
    "status": "$docker_status",
    "source": "docker_info",
    "collectedAt": "$now",
    "architecture": "$(json_string "$docker_arch")",
    "cpus": $docker_cpus,
    "memoryBytes": $docker_memory,
    "error": "$(json_string "$docker_error")"
  },
  "ollama": {
    "status": "$ollama_status",
    "source": "ollama_local_api",
    "collectedAt": "$now",
    "version": "$(json_string "$ollama_version")",
    "models": $models,
    "loaded": $loaded,
    "error": "$(json_string "$ollama_error")"
  }
}
EOF
}

write_probe "${1:-.}"
