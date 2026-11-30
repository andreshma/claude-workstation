#!/usr/bin/env bash
#
# tests/menu-escaping.sh — untrusted names never become tmux or shell syntax (WS-SEC-028). A menu item's command is
# expanded as a format once, then PARSED as tmux commands: a tab named «x";kill-server;"y» or a folder named
# «a'b";touch PWNED;'c» pasted there would run. A key binding's shell command (run-shell, pipe-pane, a popup or a new
# window's command, if-shell, a #() job) is expanded once and handed to a shell: a tab named «x$(cmd)y» there runs cmd.
# The names that come from outside are the tab and session names (#W, #S and their long forms, set from folder and
# branch names), the pane title (#T, any program sets it with OSC 2), the folder and the running command:
#   1) static, menus (menu*.tmux): no item command carries #W, #S, #T, #{window_name}, #{session_name},
#      #{pane_title} or #{pane_current_path} unescaped, nor a shell argument without q:; titles and labels (rendered,
#      never parsed) may
#   2) static, every other tmux file (.tmux.conf, extras.tmux, ux.tmux, the themes): no shell command of a binding or a
#      #() job carries one of those names (a folder is allowed as #{q:pane_current_path}, and as a popup's or a new
#      window's start directory, which tmux uses as a path); status formats (rendered) may
#   3) live, on a private tmux server (its own socket, never yours) in a folder and a tab with hostile names: one
#      format pass leaves the escaped forms literal, run-shell's #{q:…} hands the shell the exact path, and Ctrl+b H
#      (the pane log, E-01) logs to a file with a clean name and runs nothing (skipped where tmux cannot create its
#      socket, e.g. inside Claude Code's sandbox)
#
# Usage: bash tests/menu-escaping.sh      (exit 0 = all OK)
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; T="$(realpath "$T")"
SOCK="$T/s" SOCK2="$T/e"
trap 'env -u TMUX tmux -S "$SOCK" kill-server 2>/dev/null; env -u TMUX tmux -S "$SOCK2" kill-server 2>/dev/null; rm -rf "$T"' EXIT
PASS=0 FAIL=0 SKIP=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "  ok   $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; fi; }
M="$ROOT/files/home/.config/tmux-claude"

cat > "$T/scan.py" <<'EOF'
"""scan.py menus|conf FILE... — prints FILE:LINE: what, for every untrusted name a command would parse or run."""
import re, sys
# The names that come from outside, unescaped (a doubled ## leaves them literal for a later pass).
NAMES = r"(?<!#)#(?:W|S|T)(?![A-Za-z0-9_{])|(?<!#)#\{(?:window_name|session_name|pane_title|pane_current_command)\}"
PATH = r"(?<!#)#\{pane_current_path\}"
SHELL = r"\b(?:run-shell|run|pipe-pane|pipep|if-shell|if|display-popup|popup|new-window|neww|split-window|splitw|respawn-pane|respawnp|respawn-window|respawnw)\b"
mode, bad = sys.argv[1], []
for p in sys.argv[2:]:
    text = open(p, encoding="utf-8").read().replace("\\\n", " ")   # join continued lines
    for n, line in enumerate(text.split("\n"), 1):
        if line.lstrip().startswith("#"):
            continue
        where = f"{p.rsplit('/', 1)[-1]}:{n}"
        if mode == "menus":
            m = re.match(r'^\s*("(?:[^"\\]|\\.)*"|\'[^\']*\') \S+ (.*)$', line)
            if not m:
                continue
            cmd = m.group(2)
            for pat, why in ((NAMES, "a tab, session or pane name"), (PATH, "#{pane_current_path}"),
                             (r"(?<!#)#\{q:", "#{q: expanded by the menu")):
                if re.search(pat, cmd):
                    bad.append(f"{where}: {why}")
            continue
        # A #() job anywhere (status formats included) runs a shell command.
        for job in re.findall(r"#\(([^)]*)\)", line):
            if re.search(NAMES, job) or re.search(PATH, job):
                bad.append(f"{where}: a name inside #(…)")
        if not re.search(SHELL, line):
            continue
        # A start directory (-c, -d), a target (-t) and a title (-T) are paths or text for tmux, not shell commands.
        rest = re.sub(r"\s-[cdtT]\s+(\"(?:[^\"\\]|\\.)*\"|'[^']*'|\S+)", " ", line)
        if re.search(NAMES, rest):
            bad.append(f"{where}: a tab, session or pane name in a shell command")
        if re.search(PATH, rest):
            bad.append(f"{where}: #{{pane_current_path}} in a shell command (use #{{q:pane_current_path}})")
print("\n".join(bad))
sys.exit(1 if bad else 0)
EOF
scan() { python3 -I "$T/scan.py" "$@"; }

echo "== 1. static: menus"
out="$(scan menus "$M"/menu*.tmux)"; [[ -n "$out" ]] && printf '%s\n' "$out"
check "no menu command pastes a tab, session or pane name or a folder path as text" test -z "$out"
check "shell arguments use ##{q:pane_current_path}" grep -q 'tmux-solo new ##{q:pane_current_path}' "$M/menu-claude-level.tmux"

echo "== 2. static: key bindings and status jobs"
CONF=("$ROOT/files/home/.tmux.conf" "$M/extras.tmux" "$M/ux.tmux" "$M"/theme-*.tmux)
out="$(scan conf "${CONF[@]}")"; [[ -n "$out" ]] && printf '%s\n' "$out"
check "no binding's shell command or #() job carries a tab, session or pane name or a bare folder path" test -z "$out"
check "Ctrl+b H passes only the pane id (E-01)" grep -q "^bind H run-shell \"~/.local/bin/tmux-logs --pane-log '#{pane_id}'\"$" "$ROOT/files/home/.tmux.conf"
# The scan has to catch what it is there for: each mutant below is one line added to a copy.
mut() { cp "$1" "$T/mut.tmux"; printf '%s\n' "$2" >> "$T/mut.tmux"; ! scan "$3" "$T/mut.tmux"; }
check "mutant: a menu item that runs #{window_name}" mut "$M/menu-session.tmux" '  "Echo" e "run-shell \"echo #{window_name}\""' menus
check "mutant: a menu item that runs #S" mut "$M/menu-session.tmux" '  "Echo" e "run-shell \"echo #S\""' menus
check "mutant: a menu item that runs #{pane_title}" mut "$M/menu-session.tmux" '  "Echo" e "run-shell \"echo #{pane_title}\""' menus
check "mutant: the old Ctrl+b H (#{session_name} and #{window_name} in pipe-pane)" mut "$ROOT/files/home/.tmux.conf" \
  'bind H run-shell "mkdir -p ~/logs" \; pipe-pane -o "cat >> ~/logs/#{session_name}-#{window_name}.log"' conf
check "mutant: a binding whose run-shell carries #T" mut "$M/extras.tmux" 'bind Z run-shell "notify #T"' conf
check "mutant: a status job with a bare #{pane_current_path}" mut "$ROOT/files/home/.tmux.conf" \
  "set -g status-left '#(git -C #{pane_current_path} branch)'" conf
check "mutant: a popup whose command (not its -d) carries #W" mut "$M/ux.tmux" \
  'bind Z display-popup -E -d "#{pane_current_path}" "tmux-find #W"' conf

echo "== 3. live"
mkdir -p "$T/w/a'b\";touch PWNED;'c"
if env -u TMUX tmux -S "$SOCK" -f /dev/null new-session -d -s v -n 'x";kill-server;"y' -c "$T/w/a'b\";touch PWNED;'c" "sleep 60" 2>/dev/null; then
  tm() { env -u TMUX tmux -S "$SOCK" "$@"; }
  check "one format pass leaves ##W and ##{…} literal" test "$(tm display -p -t v "##W ##{pane_current_path} ##{q:pane_current_path}")" == '#W #{pane_current_path} #{q:pane_current_path}'
  check "the unescaped form would have pasted the hostile name" bash -c "[[ \"\$(env -u TMUX tmux -S '$SOCK' display -p -t v '#W')\" == *kill-server* ]]"
  tm run-shell -t v "cd '$T' && printf '%s\n' #{q:pane_current_path} > '$T/q.out'"
  check "run-shell's #{q:…} gives the shell the exact path" bash -c "[[ \"\$(cat '$T/q.out')\" == '$T/w/a'\\''b\";touch PWNED;'\\''c' ]]"
  check "…and nothing in the name ran (no file named PWNED anywhere)" bash -c "! find '$T' -name PWNED | grep -q ."
  check "the server is still there (no kill-server from a name)" tm has-session -t v
else
  SKIP=$((SKIP+1)); echo "  skip live checks: tmux cannot create its socket here"
fi
# Ctrl+b H with a hostile session and tab name, on its own server whose HOME is the temp dir: the binding's command is
# run as tmux would run it (run-shell, formats expanded for the pane). The server gets the system PATH, so the tmux the
# binding's script calls is the real one talking to this server (a caller's wrapper, as in find-work.sh, would not).
mkdir -p "$T/home"
# shellcheck disable=SC2016  # the names are literal: they must never be expanded by any shell
if env -u TMUX HOME="$T/home" PATH=/usr/local/bin:/usr/bin:/bin tmux -S "$SOCK2" -f /dev/null new-session -d -s 's$(touch $HOME/PWNED-S)' \
     -n 'x$(touch $HOME/PWNED-W)y' -c "$T" "sleep 60" 2>/dev/null; then
  te() { env -u TMUX tmux -S "$SOCK2" "$@"; }
  p="$(te display -p '#{pane_id}')"
  cmd="$(sed -n 's/^bind H run-shell "\(.*\)"$/\1/p' "$ROOT/files/home/.tmux.conf")"
  cmd="${cmd/\~\/.local\/bin\/tmux-logs/$ROOT/files/home/.local/bin/tmux-logs}"
  te run-shell -t "$p" "$cmd"; sleep 0.3
  check "Ctrl+b H with a hostile tab and session name runs nothing" bash -c "! find '$T' -name 'PWNED-*' | grep -q ."
  check "  and logs to one file with a clean name under ~/logs" bash -c \
    "ls '$T/home/logs' | grep -qxE '[A-Za-z0-9._-]+\.log' && [[ \$(ls '$T/home/logs' | wc -l) == 1 ]]"
  check "  the pane is being logged" test "$(te display -p -t "$p" '#{pane_pipe}')" == 1
  te run-shell -t "$p" "$cmd"; sleep 0.3
  check "  and a second Ctrl+b H turns it off" test "$(te display -p -t "$p" '#{pane_pipe}')" == 0
else
  SKIP=$((SKIP+1)); echo "  skip the Ctrl+b H check: tmux cannot create its socket here"
fi

echo
echo "Result: $PASS ok · $FAIL failed · $SKIP skipped"
(( FAIL == 0 ))
