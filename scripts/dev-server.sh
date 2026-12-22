#!/usr/bin/env bash
# 在本机起一台测试用的 Cloudreve 社区版（只听 127.0.0.1，普通用户运行，数据每次清空）。
# 用法：scripts/dev-server.sh [版本=4.6.0] [端口=15212]；停止：scripts/dev-server.sh stop [端口=15212]
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)/.dev-server"
stop() { local f="$root/$1.pid"; if [ -f "$f" ]; then kill "$(cat "$f")" 2>/dev/null || true; rm -f "$f"; fi; }
if [ "${1:-}" = stop ]; then stop "${2:-15212}"; exit; fi
version="${1:-4.6.0}"; port="${2:-15212}"
[ "$port" = 5212 ] && { echo "5212 是正式服的端口，换一个" >&2; exit 1; }
case "$(uname -m)" in aarch64|arm64) arch=arm64 ;; *) arch=amd64 ;; esac
bin="$root/bin/$version"; run="$root/run/$port"
if [ ! -x "$bin/cloudreve" ]; then
  mkdir -p "$bin"
  gh release download "$version" -R cloudreve/cloudreve -p "cloudreve_${version}_linux_${arch}.tar.gz" -O - | tar -xz -C "$bin"
fi
stop "$port"; sleep 1
if ss -ltn | grep -q ":$port\b"; then echo "端口 $port 被占用" >&2; exit 1; fi
rm -rf "$run"; mkdir -p "$run/data"
# 数据存在程序所在目录，所以每台实例用自己的一份程序，清空才真的清空。
cp "$bin/cloudreve" "$run/cloudreve"
printf '[System]\nMode = master\nListen = 127.0.0.1:%s\n' "$port" > "$run/data/conf.ini"
(cd "$run" && exec setsid nohup ./cloudreve -c "$run/data/conf.ini" > server.log 2>&1 < /dev/null) & echo $! > "$root/$port.pid"
node "$(dirname "$0")/dev-server-setup.mjs" "http://127.0.0.1:$port"
