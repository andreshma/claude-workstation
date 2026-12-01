#!/usr/bin/env bash
#
# tests/find-work.sh — the «work» view of the finder (tmux-find, ADR-031): one row per project with fixed-width
# columns, Enter and the project actions.
#   1) list on fixtures (WS_FIND_SRC_WTABS/CONVS, a fake HOME, .git files written by hand: no git runs): worktrees
#      grouped under their main repo, the sort order, the level icon per tab, profile labels from tabs and pins, the
#      PR/CI mark from @cbranch or tmux-branch's cache, the hidden fields Enter and the actions use
#  1b) recent work (R43): --within 24h, 7d and 30d keep only the projects active in the window, bad windows are refused,
#      the popup title changes only on tmux 3.6+ and only for the attached client that opened it, Alt+r is bound
#   2) fixed widths: every column keeps its screen width with extreme values (empty, 200 characters, CJK, emoji,
#      control characters, a 10-year-old and a future timestamp)
#   3) no network while listing: gh, git, az, curl, wget and ssh on PATH are stubs that record any call; the list
#      starts Python once (tmux-recent --projects), whatever the number of rows
#   4) Enter and every action build the right command (WS_FIND_DRY=1 prints it shell-quoted): parsed back, each
#      argument is exactly the path; an invalid profile name is refused
#   5) hostile project names (quotes, ;, $(…), #{…}, #(…), an escape sequence) run nothing: in the list, in the
#      dry commands, in a test run for real, and in a new tab opened by tmux-open on a private tmux server, whose
#      name and folder stay literal
#   6) performance: --list work with 30 tabs (a private tmux server) and 200 conversations (real tmux-recent)
#   7) the menu-escaping static scan still passes
# Every tmux server here is private (-L fw with its own TMUX_TMPDIR, never yours); where tmux cannot create its
# socket (Claude Code's sandbox) the live parts are skipped and say so.
# Usage: bash tests/find-work.sh      (exit 0 = all OK)
#        WS_TEST_TMUX=/path/to/tmux bash tests/find-work.sh    the live part with another tmux build (3.8: E-03)
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; T="$(realpath "$T")"
TMUXBIN="${WS_TEST_TMUX:-$(command -v tmux)}"
cleanup() {
  [[ -d "$T/tm" ]] && env -u TMUX TMUX_TMPDIR="$T/tm" "$TMUXBIN" -L fw kill-server 2>/dev/null
  rm -rf "$T"
}
trap cleanup EXIT
PASS=0 FAIL=0 SKIP=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "  ok   $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; fi; }
not() { ! "$@"; }
B="$ROOT/files/home/.local/bin"
F="$B/tmux-find"
unset TMUX TMUX_PANE CLAUDECODE XDG_CONFIG_HOME WS_PROFILE WS_FIND_DRY
export HOME="$T/home" XDG_RUNTIME_DIR="$T/run" LC_ALL=C.UTF-8
export TMUX_TMPDIR="$T/no-server"   # a plain «tmux» in this test finds no server: never yours
mkdir -p "$HOME/.config/tmux-claude" "$HOME/.config/ws-profiles/acme" "$XDG_RUNTIME_DIR" "$TMUX_TMPDIR"
NOW=2000000000
export WS_FIND_NOW=$NOW

# Stubs: any network command records its call (and fails); python3 records each start, then runs the real one.
STUB="$T/stub"; mkdir -p "$STUB"
REALPY="$(command -v python3)"
for c in gh git az curl wget ssh code lazygit; do
  printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\nexit 1\n' "$c" "$T" > "$STUB/$c"; chmod +x "$STUB/$c"
done
printf '#!/bin/sh\necho "python3" >> "%s/py"\nexec "%s" "$@"\n' "$T" "$REALPY" > "$STUB/python3"; chmod +x "$STUB/python3"
# No real Claude ever starts: what a new tab types (claude-resume …) is recorded instead.
for c in claude claude-resume; do
  printf '#!/bin/sh\necho "%s $*" >> "%s/claude-calls"\nexec sleep 300\n' "$c" "$T" > "$STUB/$c"; chmod +x "$STUB/$c"
done
export PATH="$STUB:$PATH"

# Fake repositories, written by hand: a .git dir (HEAD, config) or, for a worktree, a .git file pointing into the
# main repo's .git/worktrees/<name>/ (its own HEAD there).
W="$T/w"
repo() {   # repo <dir> <branch> [origin url]
  mkdir -p "$1/.git"; printf 'ref: refs/heads/%s\n' "$2" > "$1/.git/HEAD"
  [[ -n "${3:-}" ]] && printf '[core]\n\tbare = false\n[remote "origin"]\n\turl = %s\n\tfetch = +refs/heads/*\n' "$3" > "$1/.git/config"
  return 0
}
worktree() {   # worktree <main> <dir> <branch>
  local n="${2##*/}"; mkdir -p "$2" "$1/.git/worktrees/$n"
  printf 'gitdir: %s/.git/worktrees/%s\n' "$1" "$n" > "$2/.git"
  printf 'ref: refs/heads/%s\n' "$3" > "$1/.git/worktrees/$n/HEAD"
}
HOSTILE=$'\e[31m'"h'q\";touch PWNED;'\$(touch \$HOME.PWNED2)#{pane_id}#(touch \$HOME.PWNED3)"
# What the payloads would create: a file (the hostile folder itself is a directory) in the temp tree, next to HOME
# ($HOME.PWNED*), in the current directory or in /.
no_pwned() { ! { find "$T" -type f -name '*PWNED*'; find "$PWD" / -maxdepth 1 -type f -name '*PWNED*'; } 2>/dev/null | grep -q .; }
LONG="a-very-long-project-name-that-goes-on-and-on-$(printf 'x%.0s' {1..150})"
CJK="日本語のプロジェクト名前がとても長い"
repo "$W/kit" main git@github.com:o/kit.git; worktree "$W/kit" "$W/kit.wt/feat-x" feat/x
repo "$W/api" main; mkdir -p "$W/api/src/deep"
repo "$W/pinned" release/2.0 https://github.com/o/pinned.git
repo "$W/$LONG" "feature/$(printf 'b%.0s' {1..80})"
repo "$W/$CJK" "🚀-ブランチ"
repo "$W/$HOSTILE" main; mkdir -p "$W/$HOSTILE/tests"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$PWD" > "%s/ran"\n' "$T" > "$W/$HOSTILE/tests/run.sh"
repo "$W/solo" main; repo "$W/old" main
mkdir -p "$W/notes" "$W/gone" "$W/favonly"
printf '{"scripts":{"test":"jest"}}\n' > "$W/api/package.json"
touch -d @$(( NOW - 86400 * 3 )) "$W/favonly"
: > "$W/pinned/.git/index"; touch -d @$(( NOW - 86400 * 10 )) "$W/pinned/.git/index"   # its last checkout

# The profile «acme» (label Acme Corp) is pinned to «pinned»; favorites: notes and the hostile project.
printf 'label=Acme Corp\ncolour=colour33\n' > "$HOME/.config/ws-profiles/acme/profile.conf"
printf 'acme %s\n' "$W/pinned" > "$HOME/.config/ws-profiles/projects.conf"
printf '%s\n' "$W/notes" "$W/$HOSTILE" "$W/favonly" "$W/missing-folder" > "$HOME/.config/tmux-claude/favorites"
# tmux-branch's cache for «pinned» (no tab): the key is md5(«origin url|branch»), as tmux-branch computes it.
mkdir -p "$XDG_RUNTIME_DIR/tmux-branch-$UID"
k="$(printf '%s|%s' https://github.com/o/pinned.git release/2.0 | md5sum | cut -c1-16)"
printf 'CI✔ #48✓' > "$XDG_RUNTIME_DIR/tmux-branch-$UID/$k"

# Tabs: group session window path @cphase @cstall level-icon (#{E:@ws_lvl_ico}) @cprofile_label @cprofile @cbranch
# activity @cts @cdet
tab() { local IFS=$'\t'; echo "$*"; }
{
  tab dev dev @1 "$W/kit" "done" - 🔐 - - "CI✔ #12" $(( NOW - 600 )) $(( NOW - 600 )) -
  tab dev dev @2 "$W/kit.wt/feat-x" permission - 🔒 Acme acme "CI● #13📝" $(( NOW - 3600 )) $(( NOW - 120 )) "Bash: npm test"
  tab dev mon @2 "$W/kit.wt/feat-x" permission - 🔒 - - - $(( NOW - 1 )) $(( NOW - 1 )) -   # linked session
  tab api api @3 "$W/api/src/deep" tool - 🔓 - personal - $(( NOW - 30 )) $(( NOW - 30 )) "Read: x"
  tab x x @4 "$W/$LONG" thinking 1 ⚡ "$(printf 'L%.0s' {1..40})" acme "$(printf '✖%.0s' {1..30})" $(( NOW - 7200 )) 0 -
  tab x x @5 "$W/solo" "done" - ⚡ - - - $(( NOW - 86400 * 400 )) 0 -
  tab x x @6 "$W/$CJK" yourturn - 🔐 "日本語ラベル" - "#1📝✎" $(( NOW - 5000 )) 0 -
} > "$T/wtabs"
# Conversations (tmux-recent --projects): mtime folder file branch.
conv() { mkdir -p "$T/c"; : > "$T/c/$2.jsonl"; printf '%s\t%s\t%s\t%s\n' "$1" "$3" "$T/c/$2.jsonl" "${4:-main}"; }
{
  conv $(( NOW - 60 )) k1 "$W/kit" main
  conv $(( NOW - 300 )) k2 "$W/kit.wt/feat-x" feat/x
  conv $(( NOW - 86400 * 2 )) n1 "$W/notes" ""
  conv $(( NOW - 86400 * 5 )) h1 "$W/$HOSTILE" main
  conv $(( NOW - 86400 * 4 )) o1 "$W/old" main
  conv $(( NOW - 86400 * 6 )) g1 "$W/gone" main
  conv $(( NOW - 86400 )) r1 "$W/old.wt/removed" fix/y      # a removed worktree of «old»
} > "$T/convs"
rmdir "$W/gone"
export WS_FIND_SRC_WTABS="$T/wtabs" WS_FIND_SRC_CONVS="$T/convs"
L() { "$F" --list work; }
LIST="$(L)"; printf '%s\n' "$LIST" > "$T/list"
row() { grep -F -- $'\t'"$1"$'\t' "$T/list" | head -1; }           # the row whose root is $1
field() { cut -d $'\t' -f "$2" <<<"$1"; }
plain() { sed -E 's/\x1b\[[0-9;]*m//g' <<<"$1"; }                     # visible text without colours

echo "== 1. list"
check "one row per project (kit + worktree, api, pinned, long, cjk, hostile, solo, old, notes, favonly)" \
  test "$(wc -l < "$T/list")" == 10
check "the worktree is grouped under its main repo: no row of its own" not grep -qF $'\t'"$W/kit.wt/feat-x"$'\t'"$W/kit.wt" "$T/list"
r="$(row "$W/kit")"
check "kit: the waiting tab (the worktree's) is the row's ref" test "$(field "$r" 1)" == "tab:dev:@2"
check "kit: the actions run in its tab's folder (the worktree)" test "$(field "$r" 4)" == "$W/kit.wt/feat-x"
check "kit: its latest conversation is the main repo's (newer)" test "$(field "$r" 5)" == "$T/c/k1.jsonl"
check "kit: the linked session (monitor 2) is not counted" not grep -q 'tab:mon:' "$T/list"
order="$(cut -f3 "$T/list" | sed "s|^$W/||" | tr '\n' ' ')"
want="kit $CJK api $LONG old notes favonly $HOSTILE pinned solo "
check "sorted: waiting (kit, cjk) · running (api, long) · then the most recently touched" test "$order" == "$want"
[[ "$order" == "$want" ]] || echo "       got: $order"
p="$(plain "$(field "$r" 2)")"
check "kit: 🔒 full level, the tab's profile label, the worktree's branch, approve, its @cbranch, 1m" \
  bash -c '[[ "$1" == "🔒 Acme     kit "*" feat/x "*"✋ approve "*"CI● #13📝 "*"  1m" ]]' _ "$p"
check "api: 🔓 bare, «personal», 🔧 Read, age now" bash -c '[[ "$1" == "🔓 personal api "*"🔧 Read"*" now" ]]' _ "$(plain "$(field "$(row "$W/api")" 2)")"
check "the icon the tab gives (⚡ solo)" bash -c '[[ "$1" == "⚡ "* ]]' _ "$(plain "$(field "$(row "$W/$LONG")" 2)")"
check "the icon the tab gives (🔐 normal)" bash -c '[[ "$1" == "🔐 "* ]]' _ "$(plain "$(field "$(row "$W/$CJK")" 2)")"
r="$(row "$W/pinned")"; p="$(plain "$(field "$r" 2)")"
check "no tab: blank icon, the pinned profile's label, the CI mark from tmux-branch's cache" \
  bash -c '[[ "$1" == "   Acme Co… pinned "*"release/2.0"*"CI✔ #48✓"*" 10d" ]]' _ "$p"
check "no tab and no conversation: a dir: row on the root" test "$(field "$r" 1)" == "dir:$W/pinned"
r="$(row "$W/old")"
check "no tab with a conversation: a conv: row (its own, not the removed worktree's), «○ no tab», 1d (the removed worktree counts as activity)" \
  bash -c '[[ "$(cut -f1 <<<"$1")" == conv:*o1.jsonl && "$2" == *"○ no tab"*"  1d" ]]' _ "$r" "$(plain "$(field "$r" 2)")"
check "a conversation whose folder is gone is left out (and a removed worktree has no row)" \
  bash -c '! grep -qF -e "$1/gone" -e "$1/old.wt" "$2"' _ "$W" "$T/list"
check "a favorite never touched: its folder's age (3d)" bash -c '[[ "$1" == *"  3d" ]]' _ "$(plain "$(field "$(row "$W/favonly")" 2)")"
check "a favorite that no longer exists is left out" not grep -qF "missing-folder" "$T/list"
check "every row: ref, text, root, folder, conversation" bash -c '! grep -qvP "^(tab:[^:\t]+:@[0-9]+|dir:/[^\t]*|conv:/[^\t]*\.jsonl)\t[^\t]+\t/[^\t]*\t/[^\t]*\t[^\t]*$" "$1"' _ "$T/list"
check "the default view of tmux-find is work" test "$("$F" --list)" == "$LIST"

echo "== 1b. recent work (R43)"
# roots <list> — the project of each row, relative to the fixture folder, in order.
roots() { cut -f3 <<<"$1" | sed "s|^$W/||" | tr '\n' ' '; }
r24="$("$F" --list work --within 24h)"
check "24 h: only what moved in the last day (kit, cjk, api, long, old's removed worktree at exactly 1 d)" \
  test "$(roots "$r24")" == "kit $CJK api $LONG old "
[[ "$(roots "$r24")" == "kit $CJK api $LONG old " ]] || echo "       got: $(roots "$r24")"
check "7 d: also notes (2 d), the favorite (3 d) and the hostile project (5 d), in the same order as the full view" \
  test "$(roots "$("$F" --list work --within 7d)")" == "kit $CJK api $LONG old notes favonly $HOSTILE "
check "30 d: also pinned (10 d); solo (400 d) never" \
  test "$(roots "$("$F" --list work --within 30d)")" == "kit $CJK api $LONG old notes favonly $HOSTILE pinned "
check "the rows of the window are the full view's rows, unchanged" \
  bash -c 'while IFS= read -r l; do grep -qxF -- "$l" "$2" || exit 1; done <<<"$1"' _ "$r24" "$T/list"
check "no window: the default view keeps its 14 days (every row)" test "$(wc -l <<<"$("$F" --list work)")" == 10
for bad in 0h 24 1w 91d '24h;x' -1d; do
  check "--within $bad is refused (exit 2)" bash -c '"$1" --list work --within "$2" >/dev/null 2>&1; [[ $? == 2 ]]' _ "$F" "$bad"
done
# The popup title (tmux 3.6+ modify a popup from inside it): a fake tmux answers the version and the clients and
# records display-popup; the functions come from the script itself.
title_calls() {   # title_calls <version> <recorded client> <listed clients> <title>
  bash -c '
    source <(sed -n "/^TITLE_CLIENT=/,/^# The list. fzf/p" "$1")
    V="$2" C="$3" L="$4" TT="$5"
    tmux() { case "$1" in
      display) [[ "$*" == *version* ]] && echo "$V" ;;
      show) echo "$C" ;;
      list-clients) printf "%s\n" $L ;;
      display-popup) echo "display-popup $*" ;;
    esac; }
    WS_POPUP_SESSION=f1 TMUX=x; popup_title_init; popup_title "$TT"; popup_title "$TT"' _ "$F" "$@" 2>/dev/null
}
check "title: tmux 3.8 retitles the popup of the recorded client, once per change" \
  test "$(title_calls 3.8 /dev/pts/3 /dev/pts/3 ' Recent work · 7 d ')" == "display-popup display-popup -c /dev/pts/3 -T  Recent work · 7 d "
check "title: tmux 3.4 is never asked (display-popup there would do nothing)" test -z "$(title_calls 3.4 /dev/pts/3 /dev/pts/3 ' Recent work · 7 d ')"
check "title: a recorded client that is not attached is never targeted (it would open a new popup)" \
  test -z "$(title_calls 3.8 /dev/pts/9 /dev/pts/3 ' Recent work · 7 d ')"
check "Alt+r opens the work view of the last 24 h (.tmux.conf)" \
  grep -qE "^bind -n M-r .*display-popup .*-T ' Recent work ' .*tmux-find --within 24h\"$" "$ROOT/files/home/.tmux.conf"
check "Ctrl+b R runs exactly what Alt+r runs (NVIDIA Overlay grabs Alt+R)" bash -c '
  m="$(sed -n "s/^bind -n M-r //p" "$1")"; r="$(sed -n "s/^bind R //p" "$1")"; [[ -n "$m" && "$r" == "$m" ]]' _ "$ROOT/files/home/.tmux.conf"
check "  and R is bound nowhere else in the kit's tmux configuration" \
  test "$(cat "$ROOT/files/home/.tmux.conf" "$ROOT"/files/home/.config/tmux-claude/*.tmux | grep -cE '^bind(-key)?( -r)? +R ')" == 1
check "the finder keys record their client for the title (Ctrl+b f, Alt+s, Alt+r, Ctrl+b R)" \
  test "$(grep -cE "^bind (-n M-[sr]|f|R) set -gF @ws_find_client '#\{client_name\}'" "$ROOT/files/home/.tmux.conf")" == 4
check "tmux-help shows Alt+r, Ctrl+b R and Alt+d" bash -c 'grep -q "Alt+r" "$1" && grep -q "{Y}R\${R} too, for when NVIDIA Overlay" "$1" && grep -q "Alt+d" "$1"' _ "$B/tmux-help"
check "USAGE lists Ctrl+b R with the NVIDIA Overlay conflict" grep -qE '^\| `R` \| Finder: recent work.*NVIDIA Overlay' "$ROOT/docs/USAGE.md"

echo "== 2. fixed widths"
# The colour codes delimit the columns: icon+sp | label | sp | name | sp+branch+sp | state | sp | ci+sp+age;
# tmux-fit --width counts the screen columns as tmux and fzf draw them.
widths_ok() {
  local line seg w want=(3 8 1 20 18 12 1 15) i bad=0
  while IFS= read -r line; do
    i=0
    while IFS= read -r seg; do
      w="$("$B/tmux-fit" --width <<<"$seg")"
      (( w == want[i] )) || { echo "segment $i «$seg» is $w columns (want ${want[i]})" >&2; bad=1; }
      i=$((i + 1))
    done < <(sed -E 's/\x1b\[[0-9;]*m/\n/g' <<<"$line" | awk 'NR == 1 || $0 != ""' | grep -v '^$' || true)
    (( i == ${#want[@]} )) || { echo "$i segments in «$line»" >&2; bad=1; }
  done < <(cut -f2 "$T/list")
  return $bad
}
check "every column of every row keeps its screen width (empty, 200 chars, CJK, emoji, 400 days, future)" widths_ok
check "every row is 78 columns" bash -c 'while IFS= read -r l; do [[ "$("$1" --width <<<"$l")" == 78 ]] || exit 1; done < <(sed -E "s/\x1b\[[0-9;]*m//g" <(cut -f2 "$2"))' _ "$B/tmux-fit" "$T/list"
check "a long name is cut with …" bash -c '[[ "$1" == *"a-very-long-project…"* ]]' _ "$(plain "$(field "$(row "$W/$LONG")" 2)")"
check "a CJK name is cut by columns (two per character)" bash -c '[[ "$1" == *"日本語のプロジェク… "* ]]' _ "$(plain "$(field "$(row "$W/$CJK")" 2)")"
check "an escape sequence in a name is shown as ? (never sent to the terminal)" \
  bash -c '[[ "$1" == *"?[31mh'"'"'q\";touch PWN…"* && "$1" != *$'"'"'\e[31mh'"'"'* ]]' _ "$(field "$(row "$W/$HOSTILE")" 2)"
check "ages: now, 1m, 3d, 400 days" bash -c '[[ "$1" == *" now"* && "$1" == *"  1m"* && "$1" == *"  3d"* && "$1" == *"400d"* ]]' _ "$(plain "$(cut -f2 "$T/list")")"
check "a timestamp in the future (clock skew) shows «now»" \
  bash -c '[[ "$(WS_FIND_NOW=$(( $2 - 9999 )) "$1" --list work | head -1)" == *" now"* ]]' _ "$F" "$NOW"

echo "== 3. no network, one Python"
: > "$T/calls"; : > "$T/py"
unset WS_FIND_SRC_CONVS; mkdir -p "$HOME/.claude/projects/p"
printf '%s\n' '{"type":"user","cwd":"'"$W/api"'","gitBranch":"main","message":{"content":"'"$(printf 'pad%.0s' {1..80})"'"}}' > "$HOME/.claude/projects/p/a.jsonl"
"$F" --list work > /dev/null
check "listing ran no gh, git, az, curl, wget or ssh" test ! -s "$T/calls"
[[ -s "$T/calls" ]] && cat "$T/calls"
check "listing started Python once (tmux-recent --projects)" test "$(wc -l < "$T/py")" == 1
export WS_FIND_SRC_CONVS="$T/convs"

echo "== 4. Enter and the actions (dry)"
export WS_FIND_DRY=1
A() { "$F" --work-action "$@"; }
# argv_is <command line> <expected argv…> — the printed command, parsed back by the shell, is exactly that argv.
argv_is() { local -a got; eval "got=($1)"; shift; [[ "${#got[@]}" == "$#" ]] || return 1; local i=0 a; for a in "$@"; do [[ "${got[i]}" == "$a" ]] || return 1; i=$((i + 1)); done; }
r="$(row "$W/kit")"; IFS=$'\t' read -r ref _ root dir conv <<<"$r"
out="$(A go "$ref" "$root" "$dir" "$conv")"
check "Enter on a project with a tab: switches to it" bash -c '[[ "$1" == "tmux switch-client -t =dev"* && "$1" == *"tmux select-window -t "* ]]' _ "$out"
r="$(row "$W/old")"; IFS=$'\t' read -r ref _ root dir conv <<<"$r"
check "Enter without a tab: tmux-open --dir on the latest folder" argv_is "$(A go "$ref" "$root" "$dir" "$conv")" "$B/tmux-open" --dir "$W/old"
check "resume: tmux-recent --open on its latest conversation" argv_is "$(A resume "$ref" "$root" "$dir" "$conv")" "$B/tmux-recent" --open "$T/c/o1.jsonl"
check "new: tmux-open --dir … --new" argv_is "$(A new "$ref" "$root" "$dir" "$conv")" "$B/tmux-open" --dir "$W/old" --new
check "profile: tmux-open --dir … --profile acme" argv_is "$(A profile "$ref" "$root" "$dir" "$conv" acme)" "$B/tmux-open" --dir "$W/old" --profile acme
check "profile: an invalid name is refused" not A profile "$ref" "$root" "$dir" "$conv" 'acme;touch PWNED'
check "pin: ws-profile project acme <root>, without TMUX" argv_is "$(A pin "$ref" "$root" "$dir" "$conv" acme)" env -u TMUX "$B/ws-profile" project acme "$W/old"
check "gate: ws-gate pre-commit in the folder" test "$(A gate "$ref" "$root" "$dir" "$conv")" == "cd $(printf '%q' "$W/old") && $(printf '%q' "$B/ws-gate") pre-commit"
check "checks: gh pr checks in the folder (dry: gh not run)" test "$(A checks "$ref" "$root" "$dir" "$conv")" == "cd $(printf '%q' "$W/old") && gh pr checks"
check "editor: code <root>" argv_is "$(A editor "$ref" "$root" "$dir" "$conv" | head -1)" code "$W/old"
check "lazygit in the folder" test "$(A lazygit "$ref" "$root" "$dir" "$conv")" == "cd $(printf '%q' "$W/old") && lazygit"
r="$(row "$W/api")"; IFS=$'\t' read -r ref _ root dir conv <<<"$r"
check "tests: npm test where package.json has a test script (found at the root from a subfolder)" \
  test "$(A tests "$ref" "$root" "$dir" "$conv")" == "cd $(printf '%q' "$W/api") && npm test"
check "tests: none found says so" not A tests "dir:$W/pinned" "$W/pinned" "$W/pinned" ""
# B-13: the popup actions run with the profile a new tab there would get (the pin, else the default).
check "checks in a project pinned to acme: run with acme's profile; elsewhere with the default (work)" bash -c "
  [[ \$('$F' --work-action checks 'dir:$W/pinned' '$W/pinned' '$W/pinned' '' 2>&1 >/dev/null) == 'profile acme' ]] \
  && [[ \$('$F' --work-action checks 'dir:$W/old' '$W/old' '$W/old' '' 2>&1 >/dev/null) == 'profile work' ]]"
printf '#!/bin/sh\necho "$WS_PROFILE|$GH_CONFIG_DIR|$GIT_CONFIG_VALUE_1" > "%s/envran"\n' "$T" > "$W/pinned/ws-test"; chmod +x "$W/pinned/ws-test"
( unset WS_FIND_DRY; printf 'x' | "$F" --work-action tests "dir:$W/pinned" "$W/pinned" "$W/pinned" "" >/dev/null 2>&1 )
check "  run for real: the tests of the pinned project get acme's gh folder and git helper, not the server's" \
  test "$(cat "$T/envran" 2>/dev/null)" == "acme|$HOME/.config/ws-agent/acme/gh|!gh auth git-credential"
rm -f "$W/pinned/ws-test"
check "an unknown action is refused" not A rm "$ref" "$root" "$dir" "$conv"
r="$(row "$W/kit")"; IFS=$'\t' read -r ref _ root dir conv <<<"$r"
check "the actions list offers resume only with a conversation" bash -c '
  source <(sed -n "/^norm_path()/,/^# Enter on a row./p" "$1"); TAB=$'"'"'\t'"'"'; declare -A W_ROOT=() W_GITD=()
  a="$(work_actions "dir:$2" "$2" "$2" "")"; b="$(work_actions "conv:$3" "$2" "$2" "$3")"
  ! grep -q "^resume" <<<"$a" && grep -q "^resume" <<<"$b" && grep -q "^gate" <<<"$a" && grep -q "^pin" <<<"$a"' _ "$F" "$W/old" "$T/c/o1.jsonl"

echo "== 5. hostile names"
r="$(row "$W/$HOSTILE")"; IFS=$'\t' read -r ref _ root dir conv <<<"$r"
check "the hostile project is listed with its exact path" test "$root" == "$W/$HOSTILE"
for a in go new resume gate checks lazygit; do
  out="$(A "$a" "$ref" "$root" "$dir" "$conv" profile 2>&1)"
  check "dry $a: the path comes back as one exact argument" bash -c '
    eval "set -- ${1#cd }"; for x in "$@"; do [[ "$x" == "$2" || "$x" == "$2"/* ]] && exit 0; done; exit 1' _ "$out" "$W/$HOSTILE"
done
check "pin with a hostile folder: one exact argument" argv_is "$(A pin "$ref" "$root" "$dir" "$conv" acme)" env -u TMUX "$B/ws-profile" project acme "$W/$HOSTILE"
unset WS_FIND_DRY
out="$(printf 'x' | "$F" --work-action tests "$ref" "$root" "$dir" "$conv" 2>&1)"
check "tests run for real in the hostile folder: the command gets its exact path" test "$(cat "$T/ran" 2>/dev/null)" == "$W/$HOSTILE"
check "…and nothing in the name ran (no PWNED file anywhere)" no_pwned

echo "== 6. live: a private tmux server"
TM=(env -u TMUX TMUX_TMPDIR="$T/tm" "$TMUXBIN" -L fw)
mkdir -p "$T/tm"
if "${TM[@]}" -f /dev/null new-session -d -s dev -c "$W/kit" "sleep 300" 2>/dev/null; then
  tmx() { "${TM[@]}" "$@"; }
  # tmux-open needs the launcher functions: a fake functions.sh whose Claude command is a harmless echo.
  printf '_claude_cmd() { echo "claude-resume"; }\n_claude_mark() { :; }\n' > "$HOME/.config/tmux-claude/functions.sh"
  # Every tmux the scripts run reaches the private server only.
  mkdir -p "$T/bin"; printf '#!/bin/sh\nexec env TMUX_TMPDIR="%s" %s -L fw "$@"\n' "$T/tm" "$TMUXBIN" > "$T/bin/tmux"
  chmod +x "$T/bin/tmux"
  export PATH="$T/bin:$PATH"
  tmux new-window -d -t dev: -c "$W/api" "sleep 300"
  w1="$(tmux display -p -t dev:1 '#{window_id}')"
  tmux set -w -t "$w1" @cphase permission
  tmux set -w -t "$w1" @clevel full
  # Ctrl+b R: the recent-work lines of .tmux.conf, loaded into the private server, land in the prefix table and run
  # what Alt+r runs in the root table.
  grep -E '^bind (-n M-r|R) ' "$ROOT/files/home/.tmux.conf" > "$T/recent.conf"
  tmux source-file "$T/recent.conf"
  keycmd() { tmux list-keys -T "$1" "$2" | sed -E 's/^bind-key +(-r +)?-T +[^ ]+ +[^ ]+ +//'; }
  check "live: prefix R is bound and opens tmux-find --within 24h, the same command as Alt+r" bash -c "$(declare -f keycmd)
    r=\"\$(keycmd prefix R)\"; [[ \"\$r\" == *'tmux-find --within 24h'* && \"\$r\" == \"\$(keycmd root M-r)\" ]]"
  unset WS_FIND_SRC_WTABS
  # The level icon comes from the bar's format (R38): the kit's own @ws_lvl_ico, read from .tmux.conf.
  ico_fmt="$(sed -n "s/^set -g @ws_lvl_ico '\(.*\)'\$/\1/p" "$ROOT/files/home/.tmux.conf")"
  tmux set -g @ws_lvl_ico "$ico_fmt"
  r="$("$F" --list work | head -1)"
  check "live: the tab waiting for approval is first, as a tab: row with its icon" bash -c '[[ "$1" == "tab:dev:$2"$'"'"'\t'"'"'*"🔒"*"✋ approve"* ]]' _ "$r" "$w1"
  w0="$(tmux display -p -t dev:0 '#{window_id}')"
  tmux set -w -t "$w0" @clevel bare; tmux set -w -t "$w0" @csolo 1
  check "live: solo wins over the level (⚡), as in the bar" bash -c '"$1" --list work | grep -F "tab:dev:$2"$'"'"'\t'"'"' | grep -q "⚡"' _ "$F" "$w0"
  tmux set -wu -t "$w0" @csolo
  check "live: bare is 🔓" bash -c '"$1" --list work | grep -F "tab:dev:$2"$'"'"'\t'"'"' | grep -q "🔓"' _ "$F" "$w0"
  tmux set -wu -t "$w0" @clevel
  check "live: normal (no @clevel) is 🔐" bash -c '"$1" --list work | grep -F "tab:dev:$2"$'"'"'\t'"'"' | grep -q "🔐"' _ "$F" "$w0"
  check "the finder no longer maps levels itself (one mapping, @ws_lvl_ico)" not grep -q '"🔒"' "$F"
  : > "$T/calls"
  "$F" --list work >/dev/null
  check "live: listing ran no network command" test ! -s "$T/calls"
  # tmux-open with the hostile folder: a new tab whose name and folder stay literal, nothing runs.
  "$B/tmux-open" --dir "$W/$HOSTILE" --new >/dev/null 2>&1
  w2="$(tmux list-windows -t '=other' -F '#{window_id}' 2>/dev/null | head -1)"
  # Reference: a window given the same values with every # doubled by hand and, in the name, the control characters
  # as «?» (tmux 3.7 and later refuse them in a name, E-03). tmux prints names through its own escaping (\$), so the
  # hostile tab must print exactly as this one does.
  hn="${HOSTILE//[[:cntrl:]]/?}"
  wr="$(tmux new-window -d -P -F '#{window_id}' -t dev: -n "${hn//#/##}" -c "$W/${HOSTILE//#/##}" "sleep 300")"
  # shellcheck disable=SC2016  # the formats are tmux's, not the shell's
  fmtn='#{window_name}' fmtp='#{pane_start_path}'
  check "tmux-open --new: the tab is named literally after the hostile folder" \
    test -n "$w2" -a "$(tmux display -p -t "$w2" "$fmtn")" == "$(tmux display -p -t "$wr" "$fmtn")"
  check "tmux-open --new: its folder is the exact hostile path" \
    test -n "$w2" -a "$(tmux display -p -t "$w2" "$fmtp")" == "$(tmux display -p -t "$wr" "$fmtp")"
  check "…the reference holds the raw name (the format was not expanded)" \
    bash -c '[[ "$(tmux display -p -t "$1" "#{window_name}")" == *"#{pane_id}#(touch"* ]]' _ "$wr"
  sleep 0.5
  check "…and no #() or \$() in the name ran" no_pwned
  waitcall() { local i; for i in $(seq 1 30); do grep -qx "$1" "$T/claude-calls" 2>/dev/null && return 0; sleep 0.1; done; return 1; }
  check "tmux-open --new typed a new conversation into the new tab's shell (claude-resume --new)" waitcall 'claude-resume --new'
  check "the server is still there" tmux has-session -t dev
  # E-03: when tmux refuses to create the tab (a tmux that fails new-window and new-session), nothing is typed into
  # any pane. The wrapper records every send-keys; the launchers must stop before reaching one.
  mkdir -p "$T/failbin"
  printf '#!/bin/sh\ncase "$1" in new-window|new-session|split-window) echo "refused" >&2; exit 1 ;; send-keys) echo "$*" >> "%s/sent" ;; esac\nexec "%s" "$@"\n' \
    "$T" "$T/bin/tmux" > "$T/failbin/tmux"; chmod +x "$T/failbin/tmux"
  : > "$T/sent"
  PATH="$T/failbin:$PATH" "$B/tmux-open" --dir "$W/api" --new >/dev/null 2>&1
  check "E-03 tmux-open: a tab tmux refuses → it stops, nothing typed anywhere" test ! -s "$T/sent"
  mkdir -p "$HOME/.config/tmux-claude/templates"; printf '# t\nclaude\nright 30%% echo x\n' > "$HOME/.config/tmux-claude/templates/t.conf"
  : > "$T/sent"; PATH="$T/failbin:$PATH" "$B/tmux-template" t "$W/api" >/dev/null 2>&1
  check "E-03 tmux-template: the same" test ! -s "$T/sent"
  : > "$T/sent"; PATH="$T/failbin:$PATH" bash -c 'source "$1"; tw "$2"; two "$2"; tp "$2"' _ "$ROOT/files/home/.config/tmux-claude/functions.sh" "$W/api" >/dev/null 2>&1
  check "E-03 functions.sh tw, two and tp: the same" test ! -s "$T/sent"
  # A name with control characters (refused by tmux 3.7+): the tab opens, named with «?» in their place.
  mkdir -p "$W/ctl"$'\t'"x"$'\x7f'"y"
  "$B/tmux-open" --dir "$W/ctl"$'\t'"x"$'\x7f'"y" --new >/dev/null 2>&1
  check "E-03 tmux-open: a folder with control characters opens as ctl?x?y" \
    bash -c 'tmux list-windows -a -F "#{window_name}" | grep -qxF "ctl?x?y"'
  # Interactive, with the real fzf in a pane of the private server: opens on «work», Alt+Enter lists the actions.
  if command -v fzf >/dev/null; then
    pf="$(tmux new-window -d -P -F '#{pane_id}' -t dev: "env -u FZF_DEFAULT_OPTS '$F'")"
    tmux resize-window -t "$pf" -x 200 -y 50
    screen() { tmux capture-pane -p -t "$pf" 2>/dev/null; }
    waitfor() { local i; for i in $(seq 1 50); do screen | grep -qF -- "$1" && return 0; sleep 0.1; done; return 1; }
    check "interactive: opens on the work view" waitfor 'work> '
    check "interactive: the header shows the five views (Alt+1…5)" waitfor "Alt+1…5 jump"
    tmux send-keys -t "$pf" M-Enter
    check "interactive: Alt+Enter lists the project's actions" waitfor 'New Claude here'
    tmux send-keys -t "$pf" Escape
    check "interactive: Esc goes back to the list" waitfor 'work> '
    check "interactive: the default work view says its 14 days and offers Alt+d" waitfor '14 d · Alt+d 24 h'
    tmux send-keys -t "$pf" M-d
    check "interactive: Alt+d → recent work, 24 h (prompt and header)" bash -c "$(declare -f screen waitfor); pf='$pf'; waitfor 'work 24 h> ' && waitfor 'Recent: 24 h · Alt+d 7 d'"
    tmux send-keys -t "$pf" Tab; tmux send-keys -t "$pf" M-d
    check "interactive: Alt+d from another view comes back to work, 7 d" waitfor 'work 7 d> '
    tmux send-keys -t "$pf" M-d
    check "interactive: then 30 d" waitfor 'work 30 d> '
    tmux send-keys -t "$pf" M-d
    check "interactive: then 24 h again" waitfor 'work 24 h> '
    tmux send-keys -t "$pf" Escape
    pr="$(tmux new-window -d -P -F '#{pane_id}' -t dev: "env -u FZF_DEFAULT_OPTS '$F' --within 24h")"
    tmux resize-window -t "$pr" -x 200 -y 50
    check "interactive: --within 24h (Alt+r) opens on recent work, 24 h" bash -c "$(declare -f screen waitfor); pf='$pr'; waitfor 'work 24 h> '"
    tmux send-keys -t "$pr" Escape
  else
    SKIP=$((SKIP+1)); echo "  skip interactive checks: no fzf"
  fi
  # Performance: 30 tabs and 200 conversations (the real tmux-recent, its cache warm after the first run).
  for i in $(seq 1 28); do mkdir -p "$W/perf/p$i"; repo "$W/perf/p$i" main; tmux new-window -d -t dev: -c "$W/perf/p$i" "sleep 300"; done
  unset WS_FIND_SRC_CONVS
  for i in $(seq 1 200); do
    d="$W/perf/c$((i % 60))"; mkdir -p "$d"; k="$(sed 's/[^A-Za-z0-9]/-/g' <<<"$d")"; mkdir -p "$HOME/.claude/projects/$k"
    printf '%s\n' '{"type":"user","cwd":"'"$d"'","gitBranch":"main","message":{"content":"'"$(printf 'pad%.0s' {1..80})"'"}}' \
      '{"type":"assistant","message":{"content":[{"type":"text","text":"ok"}]}}' > "$HOME/.claude/projects/$k/s$i.jsonl"
  done
  unset WS_FIND_NOW
  "$F" --list work >/dev/null   # warms tmux-recent's cache
  : > "$T/py"
  best=999999
  for _ in 1 2 3 4 5; do
    s=$EPOCHREALTIME; n="$("$F" --list work | wc -l)"; e=$EPOCHREALTIME
    ms=$(( (${e/./} - ${s/./}) / 1000 )); (( ms < best )) && best=$ms
  done
  echo "       --list work: $n projects from $(tmux list-windows -a | wc -l) tabs and 200 conversations in $best ms (best of 5)"
  check "performance: under 300 ms (${best} ms)" test "$best" -lt "${WS_FIND_PERF_MS:-300}"
  check "performance: one Python start per list (5 lists → 5)" test "$(wc -l < "$T/py")" == 5
else
  SKIP=$((SKIP+1)); echo "  skip live checks: tmux cannot create its socket here"
fi

echo "== 7. menu escaping"
check "tests/menu-escaping.sh still passes" bash "$ROOT/tests/menu-escaping.sh"

echo
echo "Result: $PASS ok · $FAIL failed · $SKIP skipped"
(( FAIL == 0 ))
