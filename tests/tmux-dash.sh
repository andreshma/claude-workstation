#!/usr/bin/env bash
#
# tests/tmux-dash.sh — the dashboard's git cache (tmux-dash --git-info): it never waits for a slow repository.
#   1) a fast repository is queried at once and cached; a folder that is no repository gives «-»
#   2) a current value (under 60 s) is served without running git
#   3) a value older than 60 s is served at once and refreshed by one detached background job, which updates it
#   4) a slow repository seen for the first time shows its branch with «…» after the 2 s timeout, and the background
#      job (30 s timeout) fills in the real count
#   5) several readers of the same stale folder start one refresh, not one each; a lock left by a killed job expires
#   6) --fresh (Ctrl+R) queries again, and where that times out keeps the cached value instead of «…»
#   7) a background refresh that times out again leaves the cached value as it was
# git is a stub on PATH (per-folder delay in <folder>/.delay, every status call recorded); the cache lives in a
# temporary XDG_RUNTIME_DIR. No tmux server and no real repository is touched.
# Usage: bash tests/tmux-dash.sh      (exit 0 = all OK)
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; T="$(realpath "$T")"; trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "  ok   $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; fi; }
not()   { ! "$@"; }

export XDG_RUNTIME_DIR="$T/run"; mkdir -p "$XDG_RUNTIME_DIR"
D="$T/tmux-dash"; cp "$ROOT/files/home/.local/bin/tmux-dash" "$D"; chmod 755 "$D"
CACHE="$XDG_RUNTIME_DIR/tmux-dash-$(id -u)"
CALLS="$T/calls"; : > "$CALLS"; export CALLS
# The git stub: a folder with a .git entry is a repository on branch «main» with <folder>/.count changes; a status
# sleeps <folder>/.delay seconds first (its own output closed, so a timeout really ends the pipeline).
B="$T/bin"; mkdir -p "$B"
cat > "$B/git" <<'SH'
#!/usr/bin/env bash
d="$2"; shift 2
[[ -e "$d/.git" ]] || exit 128
case "$1" in
  branch) echo main ;;
  rev-parse) echo .git ;;
  status) echo "$d" >> "$CALLS"; echo $$ > "$d/.pid"; sleep "$(cat "$d/.delay" 2>/dev/null || echo 0)" </dev/null >/dev/null 2>&1
          for ((i = 0; i < $(cat "$d/.count" 2>/dev/null || echo 0); i++)); do echo " M f$i"; done ;;
esac
SH
chmod 755 "$B/git"; export PATH="$B:$PATH"

repo() { mkdir -p "$T/$1/.git"; echo "$2" > "$T/$1/.delay"; echo "$3" > "$T/$1/.count"; }
key() { printf '%s' "$1" | md5sum | cut -c1-12; }
cache_of() { echo "$CACHE/$(key "$T/$1")"; }
info() { "$D" --git-info "$T/$1" "${@:2}"; }
calls() { grep -cx "$T/$1" "$CALLS"; }
# timed <max seconds> <cmd…> — the command's stdout goes to $T/out; fails if it took longer.
timed() { local max="$1" s e; shift; s=$(date +%s%N); "$@" > "$T/out"; e=$(date +%s%N); (( (e - s) / 1000000 <= max * 1000 )); }
# eventually <cmd…> — true once the command succeeds, polling for up to 8 s.
eventually() { local i; for ((i = 0; i < 40; i++)); do "$@" && return 0; sleep 0.2; done; return 1; }
is() { [[ "$(cat "$1" 2>/dev/null)" == "$2" ]]; }
TABV=$'\t'

echo "1) a fast repository, a folder that is no repository"
repo fast 0 3
check "a fast repository answers at once" timed 1 info fast
check "  with its branch and change count" is "$T/out" "main${TABV}3"
check "  and is cached" is "$(cache_of fast)" "main${TABV}3"
mkdir -p "$T/plain"
info plain > "$T/out"
check "a folder that is no repository gives - -" is "$T/out" "-${TABV}-"

echo "2) a current value is served without git"
n=$(calls fast); info fast > "$T/out"
check "no status run for a value under 60 s" test "$(calls fast)" = "$n"

echo "3) a stale value is served at once and refreshed in the background"
repo slow3 3 7
store_old() { printf '%s' "$2" > "$(cache_of "$1")"; touch -d '-5 min' "$(cache_of "$1")"; }
store_old slow3 "main${TABV}1"
check "a value older than 60 s comes back at once, even when git takes 3 s" timed 1 info slow3
check "  and it is the cached value" is "$T/out" "main${TABV}1"
check "  the background job updates the cache" eventually is "$(cache_of slow3)" "main${TABV}7"
check "  and removes its lock" eventually not test -d "$(cache_of slow3).lock"

echo "4) a slow repository seen for the first time"
repo slow4 4 5
check "it answers within the 2 s timeout" timed 3 info slow4
check "  with the branch and «…»" is "$T/out" "main${TABV}…"
check "  the background job fills in the count" eventually is "$(cache_of slow4)" "main${TABV}5"

echo "5) one refresh per folder"
repo slow5 2 4; store_old slow5 "main${TABV}0"
for _ in 1 2 3 4 5; do info slow5 >/dev/null & done; wait
check "five readers of a stale folder start one refresh" eventually is "$(cache_of slow5)" "main${TABV}4"
check "  one status call, not five" test "$(calls slow5)" = 1
repo lock5 0 2; store_old lock5 "main${TABV}0"; mkdir "$(cache_of lock5).lock"
info lock5 >/dev/null; sleep 1
check "a fresh lock (a refresh running) starts no other" test "$(calls lock5)" = 0
touch -d '-2 min' "$(cache_of lock5).lock"; info lock5 >/dev/null
check "a lock older than 60 s (a killed job) expires and the refresh runs" eventually is "$(cache_of lock5)" "main${TABV}2"

echo "6) --fresh (Ctrl+R)"
check "a fast repository is queried again even with a current value" bash -c "n=\$(grep -cx '$T/fast' '$CALLS'); '$D' --git-info '$T/fast' --fresh >/dev/null; [[ \$(grep -cx '$T/fast' '$CALLS') -gt \$n ]]"
repo slow6 4 9; printf '%s' "main${TABV}2" > "$(cache_of slow6)"
check "a slow one answers within the timeout" timed 3 info slow6 --fresh
check "  keeping the cached value, not «…»" is "$T/out" "main${TABV}2"
check "  and its background refresh still lands" eventually is "$(cache_of slow6)" "main${TABV}9"

echo "7) a background refresh that times out again"
repo stuck 40 1; store_old stuck "main${TABV}6"
info stuck > "$T/out"
check "the value is served" is "$T/out" "main${TABV}6"
# The job's own timeout is 30 s; killing the git stub early stands for it (git ends on a signal, as under timeout).
eventually test -s "$T/stuck/.pid"; kill "$(cat "$T/stuck/.pid")" 2>/dev/null
eventually not test -d "$(cache_of stuck).lock"
check "  and stays as it was when the refresh fails" is "$(cache_of stuck)" "main${TABV}6"

echo "8) the dashboard binds Ctrl+R to --rows --fresh and no longer empties the cache"
check "Ctrl+R reloads with --fresh" grep -q -- "ctrl-r:reload('\$0' --rows --fresh)" "$D"
check "  without rm on the cache" not grep -q "rm -f '\$CACHE'" "$D"

echo
echo "$PASS ok, $FAIL failed"
(( FAIL == 0 ))
