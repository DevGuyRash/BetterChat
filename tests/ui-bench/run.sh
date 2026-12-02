#!/bin/sh
set -eu
export PZ_GAME_DIR=${PZ_GAME_DIR:-"$HOME/.local/share/Steam/steamapps/common/ProjectZomboid/projectzomboid"}
root=$(cd "$(dirname "$0")/../.." && pwd)
game=${PZ_GAME_DIR:-"$HOME/.local/share/Steam/steamapps/common/ProjectZomboid/projectzomboid"}
mod="$root/Contents/mods/BetterChat"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cd "$scratch"
cp "$game/stdlib.lua" .
taskset -c 0,1 javac -J-XX:ActiveProcessorCount=2 --release 17 -cp "$game/projectzomboid.jar" -d . "$root/tests/ui-bench/UiBench.java"
sha256sum "$game/projectzomboid.jar" stdlib.lua
run() {
    echo "RUN $i $1 $size"
    taskset -c 0,1 "$game/jre64/bin/java" -Xms128m -Xmx512m -XX:ActiveProcessorCount=2 -XX:+UseSerialGC -Duser.home="$scratch" -cp ".:$game/projectzomboid.jar" UiBench "$root/tests/ui-bench" "$2" "$size" "${WORKLOAD:-workload.lua}"
}
i=1
while [ "$i" -le "${REPEATS:-5}" ]; do
    for size in typical large; do
        if [ -n "${BASELINE_MOD:-}" ]; then run baseline "$BASELINE_MOD"; fi
        run current "$mod"
    done
    i=$((i + 1))
done
