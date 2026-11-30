#!/usr/bin/env bash
#
# tests/telegram-approvals.sh — Telegram approvals with the PIN and the ▶ Run allow list (WS-AI-007, WS-AI-018),
# with a simulated Telegram API and a simulated tmux (no tmux server, no network, temporary HOME):
# "don't ask again" is never a button and is refused if forged, a plain approval is one tap, approving a risky dialog
# (ask rule, MCP tool) needs the PIN and is sent only if the dialog is still on screen, `approve pin` asks for every
# approval, only read-only commands of the allow list get ▶ Run, and a kit release with a bad signature alerts.
#
# Usage: bash tests/telegram-approvals.sh      (exit 0 = all OK)
set -uo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
PASS=0 FAIL=0
check() { local d="$1"; shift; if "$@" >/dev/null 2>&1; then PASS=$((PASS+1)); echo "  ok   $d"; else FAIL=$((FAIL+1)); echo "  FAIL $d"; fi; }
not()   { ! "$@"; }
W="$ROOT/files/home/.local/bin/ws-telegram"
export HOME="$T/home" G="$T/g"; mkdir -p "$HOME/.claude" "$G/cfg" "$G/st" "$G/log" "$G/bin"; unset TMUX TMUX_PANE WS_PROFILE CLAUDE_CONFIG_DIR
mkdir -p "$HOME/.local/bin" "$HOME/.local/lib"; cp "$ROOT/files/home/.local/bin/ws-redact" "$HOME/.local/bin/"   # the kit's redactor (D-02)
cp "$ROOT/files/home/.local/lib/ws_secrets.py" "$ROOT/files/home/.local/lib/ws-secret-patterns.txt" "$HOME/.local/lib/"
cp "$ROOT/files/home/.claude/settings.json" "$HOME/.claude/settings.json"   # the kit's ask rules and excluded commands
printf 'chat_id=42\nbot=test_bot\n' > "$G/cfg/config"

# Simulated tmux: the screen is $G/screen; keys typed go to $G/keys. Nothing else exists.
cat > "$G/bin/tmux" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  capture-pane) cat "$G/screen" 2>/dev/null ;;
  send-keys) shift; while (( $# )); do [[ "$1" == -t ]] && { shift 2; continue; }; [[ "$1" == -l ]] && { shift; continue; }; printf '%s\n' "$1" >> "$G/keys"; shift; done ;;
  display|display-message) if [[ "$*" == *pane_current_command* ]]; then echo claude; elif [[ "$*" == *pane_current_path* ]]; then cat "$G/cwd"; else echo "1 tab"; fi ;;
  show|show-options) [[ "$*" == *@cprofile* ]] && cat "$G/profile" 2>/dev/null ;;   # the tab's profile (D6)
  has-session|load-buffer|paste-buffer|list-panes) : ;;
esac
exit 0
EOF
# Simulated Telegram API: logs every call; getUpdates delivers $G/cb ("<from> <option>") or $G/msg ("<from> <reply-to> <text>").
cat > "$G/bin/curl" <<'EOF'
#!/usr/bin/env bash
cfg=""; while (( $# )); do [[ "$1" == -K ]] && cfg="$2"; shift; done
m="$(sed -n 's|.*/bot[^/]*/\([A-Za-z]*\)".*|\1|p' "$cfg")"; body="$(cat)"
printf '%s %s\n' "$m" "$body" >> "$G/calls"
case "$m" in
  sendMessage) echo '{"ok":true,"result":{"message_id":7}}' ;;
  getUpdates)
    if [[ -f "$G/msg" ]]; then read -r from rmid txt < "$G/msg"; rm -f "$G/msg"
      jq -nc --argjson f "$from" --argjson r "$rmid" --arg t "$txt" '{ok: true, result: [{update_id: 9, message: {message_id: 99, from: {id: $f}, chat: {id: $f}, text: $t, reply_to_message: {message_id: $r}}}]}'
    elif [[ -f "$G/cb" ]]; then read -r from opt < "$G/cb"; rm -f "$G/cb"
      n="$(cat "$G/nonce" 2>/dev/null)"; rm -f "$G/nonce"   # a given code ($G/nonce), or the first one pending
      [[ -n "$n" ]] || n="$(basename "$(ls "$G"/st/pending/*.json 2>/dev/null | head -1)" .json)"
      printf '{"ok":true,"result":[{"update_id":5,"callback_query":{"id":"c1","from":{"id":%s},"message":{"chat":{"id":%s}},"data":"%s:%s"}}]}\n' "$from" "$from" "$n" "$opt"
    else echo '{"ok":true,"result":[]}'; fi ;;
  *) echo '{"ok":true,"result":true}' ;;
esac
EOF
chmod 755 "$G/bin"/*
export PATH="$G/bin:$PATH" WS_TELEGRAM_CFG="$G/cfg" WS_TELEGRAM_ST="$G/st" WS_TELEGRAM_LOG="$G/log" WS_TELEGRAM_TOKEN=test \
       WS_TELEGRAM_CURL="$G/bin/curl" WS_TELEGRAM_NO_SERVICE=1
tg() { bash "$W" "$@"; }
reset() { rm -rf "$G/st" "$G/calls" "$G/keys"; mkdir -p "$G/st"; }
dialog() { printf ' %s\n   %s\n Do you want to proceed?\n ❯ 1. Yes\n   2. Yes, and don'"'"'t ask again for %s commands\n   3. No, and tell Claude what to do differently (esc)\n' "$1" "$2" "$2" > "$G/screen"; }
keyboard() { grep '^sendMessage' "$G/calls" | grep 'inline_keyboard' | tail -1; }

echo "1) a plain permission dialog"
reset; dialog "Bash command" "npm test"
WS_TELEGRAM_PIN=4821 tg notify wait %1 "Claude needs your permission to use Bash"
check "the notification keeps the 3 options on screen" jq -e '.options | length == 3' "$G"/st/outbox/*.json
WS_TELEGRAM_PIN=4821 tg service --once
check "\"don't ask again\" is not a button" not grep -q "2 · Yes, and" <(keyboard)
check "  and the message says it is answered on the PC" grep -q 'answered only on the PC' "$G/calls"
check "a plain dialog is not marked 🔐" not grep -q '🔐' <(keyboard)
echo "42 2" > "$G/cb"; WS_TELEGRAM_PIN=4821 tg service --once
check "a forged \"don't ask again\" press sends no key" not test -s "$G/keys"
check "  and is logged" grep -q refused_persistent "$G"/log/*.jsonl
reset; dialog "Bash command" "npm test"; WS_TELEGRAM_PIN=4821 tg notify wait %1 "Claude needs your permission"; WS_TELEGRAM_PIN=4821 tg service --once
echo "42 1" > "$G/cb"; WS_TELEGRAM_PIN=4821 tg service --once
check "\"Yes\" on a plain dialog is one tap" grep -qx 1 "$G/keys"
reset; dialog "Bash command" "npm test"; WS_TELEGRAM_PIN=4821 tg notify wait %1 "Claude needs your permission"; WS_TELEGRAM_PIN=4821 tg service --once
echo "42 3" > "$G/cb"; WS_TELEGRAM_PIN=4821 tg service --once
check "\"No\" is one tap" grep -qx 3 "$G/keys"

echo "2) a risky dialog (ask rule: terraform apply)"
reset; dialog "Bash command" "terraform apply -auto-approve"
WS_TELEGRAM_PIN=4821 tg notify wait %1 "Claude needs your permission to use Bash"
check "the dialog is marked risky" jq -e '.risky == true' "$G"/st/outbox/*.json
WS_TELEGRAM_PIN=4821 tg service --once
check "the approving button is marked 🔐" grep -q '🔐 1 · Yes' <(keyboard)
echo "42 1" > "$G/cb"; WS_TELEGRAM_PIN=4821 tg service --once
check "pressing it sends no key" not test -s "$G/keys"
check "  and asks for the PIN" bash -c "grep -q 'To approve option 1' '$G/calls' && test -f '$G/st/to-run/7.json'"
echo "42 7 0000" > "$G/msg"; WS_TELEGRAM_PIN=4821 tg service --once
check "a wrong PIN sends nothing" not test -s "$G/keys"
echo "42 7 4821" > "$G/msg"; WS_TELEGRAM_PIN=4821 tg service --once
check "the right PIN sends the key" grep -qx 1 "$G/keys"
check "  once (the request is single-use)" not test -f "$G/st/to-run/7.json"
reset; dialog "Bash command" "cd infra && terraform destroy"
WS_TELEGRAM_PIN=4821 tg notify wait %1 "perm"; WS_TELEGRAM_PIN=4821 tg service --once
echo "42 1" > "$G/cb"; WS_TELEGRAM_PIN=4821 tg service --once
dialog "Bash command" "something else"
echo "42 7 4821" > "$G/msg"; WS_TELEGRAM_PIN=4821 tg service --once
check "an ask rule after && is risky too, and a changed screen sends nothing after the PIN" bash -c "! test -s '$G/keys' && grep -q 'screen changed' '$G/calls'"
reset; printf ' Tool use\n   azure - keyvault_secret_get (MCP)\n Do you want to proceed?\n ❯ 1. Yes\n   2. No (esc)\n' > "$G/screen"
WS_TELEGRAM_PIN=4821 tg notify wait %1 "perm"; check "an MCP tool dialog is risky" jq -e '.risky == true' "$G"/st/outbox/*.json
reset; dialog "Bash command" "gh pr create --fill"
WS_TELEGRAM_PIN=4821 tg notify wait %1 "perm"; check "an excluded command (runs outside the sandbox) is risky" jq -e '.risky == true' "$G"/st/outbox/*.json
reset; dialog "Bash command" "terraform apply"; tg notify wait %1 "perm"; tg service --once
echo "42 1" > "$G/cb"; tg service --once
check "without a PIN configured a risky approval is refused" bash -c "! test -s '$G/keys' && grep -q 'has none' '$G/calls'"

echo "3) approve pin: every approval asks"
reset; tg approve pin >/dev/null; dialog "Bash command" "npm test"
WS_TELEGRAM_PIN=4821 tg notify wait %1 "perm"; WS_TELEGRAM_PIN=4821 tg service --once
echo "42 1" > "$G/cb"; WS_TELEGRAM_PIN=4821 tg service --once
check "a plain approval asks for the PIN" bash -c "! test -s '$G/keys' && test -f '$G/st/to-run/7.json'"
echo "42 3" > "$G/cb"; rm -f "$G"/st/to-run/*; reset; dialog "Bash command" "npm test"
WS_TELEGRAM_PIN=4821 tg notify wait %1 "perm"; WS_TELEGRAM_PIN=4821 tg service --once; echo "42 3" > "$G/cb"; WS_TELEGRAM_PIN=4821 tg service --once
check "  but \"No\" stays one tap" grep -qx 3 "$G/keys"
check "ws-telegram approve shows the mode" grep -q 'Status: pin' <(tg approve)
tg approve risky >/dev/null

echo "4) ▶ Run allow list"
reset; : > "$G/screen"
tg notify "done" %2 'Finished: run `! git status` and `! npm test` and `! ls -la | sh`'
check "a read-only command of the allow list is runnable" jq -e 'select(.command == "git status") | .dangerous == false' "$G"/st/outbox/*_c*.json
check "npm test (runs repo code) is not" jq -e 'select(.command == "npm test") | .dangerous == true' "$G"/st/outbox/*_c*.json
check "a pipe into a shell is not" jq -e 'select(.command == "ls -la | sh") | .dangerous == true' "$G"/st/outbox/*_c*.json
check "the selftest passes (allow list, persistent and risky detection)" bash -c "[[ \$(HOME='$ROOT/files/home' bash '$W' selftest) == ok ]]"
reset; tg notify "done" %2 'Finished: run `! ps auxeww` and `! cat ~/.aws/credentials` and `! kubectl get secret db -o yaml` and `! tail -f app.log`'
check "ps, a file outside the repo, a Kubernetes secret and tail -f get no ▶ Run (T4)" \
  bash -c "[[ \$(jq -s '[.[] | select(.dangerous == true)] | length' '$G'/st/outbox/*_c*.json) == 4 ]]"
# ▶ Run of cat in a repository: a file inside runs; a link in the repository to a file outside does not.
mkdir -p "$T/repo" "$HOME/.aws"; echo "aws_secret_access_key=x" > "$HOME/.aws/credentials"; echo hello > "$T/repo/README.md"
ln -sf "$HOME/.aws/credentials" "$T/repo/notes.txt"; echo "$T/repo" > "$G/cwd"; tg run no-pin >/dev/null
runit() {   # runit <command>: Claude proposes it in %2, ▶ Run is pressed, and the background run ends (at most 6 s)
  reset; tg notify "done" %2 "Finished: run \`! $1\`"; tg service --once; echo "42 r" > "$G/cb"
  WS_TELEGRAM_WAIT=1 tg service --once; for _ in $(seq 60); do grep -qE 'result below|not run' "$G/calls" 2>/dev/null && break; sleep 0.1; done
}
runit "cat notes.txt"
check "cat of a link out of the repository is not run (T4)" bash -c "! grep -q 'cat notes.txt' '$G/keys' 2>/dev/null && grep -q 'only files inside the tab' '$G/calls'"
runit "cat README.md"
check "  cat of a file inside it is" grep -qx 'cat README.md' "$G/keys"
tg run pin >/dev/null

echo "5) one code, one dialog (T1)"
# Two dialogs with the same options and a different subject: an edit of a.ts and of b.ts, or two commands.
# edit <file> [cursor on 1] [cursor on 2] [line above] [lines below]
edit() { printf '%s\n──────────────────────────────\n Edit file\n %s\n+ a line of %s\n Do you want to make this edit to %s?\n %s1. Yes\n %s2. Yes, allow all edits during this session (shift+tab)\n   3. No, and tell Claude what to do differently (esc)\n%s' \
  "${4:-}" "$1" "$1" "$1" "${2:-❯ }" "${3:-  }" "${5:-}" > "$G/screen"; }
plain() { printf ' Bash command\n   %s\n Do you want to proceed?\n ❯ 1. Yes\n   2. No, and tell Claude what to do differently (esc)\n' "$1" > "$G/screen"; }
code() { basename "$(ls "$G"/st/pending/*.json | head -1)" .json; }
reset; edit a.ts; WS_TELEGRAM_PIN=4821 tg notify wait %1 "Claude needs your permission to use Edit"; WS_TELEGRAM_PIN=4821 tg service --once
edit b.ts; echo "42 1" > "$G/cb"; WS_TELEGRAM_PIN=4821 tg service --once
check "the code of an edit of a.ts does not approve an edit of b.ts with the same options" bash -c "! test -s '$G/keys' && grep -q 'screen changed' '$G/calls'"
reset; plain "terraform apply -target=module.a"; WS_TELEGRAM_PIN=4821 tg notify wait %1 "perm"; WS_TELEGRAM_PIN=4821 tg service --once
echo "42 1" > "$G/cb"; WS_TELEGRAM_PIN=4821 tg service --once
plain "terraform apply -target=module.b"; echo "42 7 4821" > "$G/msg"; WS_TELEGRAM_PIN=4821 tg service --once
check "the right PIN for command A sends nothing while command B (same options) is on screen" bash -c "! test -s '$G/keys' && grep -q 'screen changed' '$G/calls'"
reset; edit a.ts; WS_TELEGRAM_PIN=4821 tg notify wait %1 "perm"; WS_TELEGRAM_PIN=4821 tg service --once; A="$(code)"
edit b.ts; WS_TELEGRAM_PIN=4821 tg notify wait %1 "perm"
check "a new dialog in the tab drops the codes of the earlier one" not test -f "$G/st/pending/$A.json"
WS_TELEGRAM_PIN=4821 tg service --once; echo "$A" > "$G/nonce"; echo "42 1" > "$G/cb"; WS_TELEGRAM_PIN=4821 tg service --once
check "  and its button sends nothing" bash -c "! test -s '$G/keys' && grep -q 'replaced by a newer dialog' '$G/calls'"
reset; plain "terraform apply"; WS_TELEGRAM_PIN=4821 tg notify wait %1 "perm"; WS_TELEGRAM_PIN=4821 tg service --once
echo "42 1" > "$G/cb"; WS_TELEGRAM_PIN=4821 tg service --once; plain "terraform destroy"; WS_TELEGRAM_PIN=4821 tg notify wait %1 "perm"
check "  and its pending approval PIN request" not test -f "$G/st/to-run/7.json"
mkdir -p "$G/st/pending"; echo '{"pane":"%2","hash":"x","options":[],"mid":"8","expires":9999999999}' > "$G/st/pending/0123456789.json"
WS_TELEGRAM_PIN=4821 tg notify wait %1 "another dialog"
check "  but not the codes of another tab" test -f "$G/st/pending/0123456789.json"
reset; edit a.ts; WS_TELEGRAM_PIN=4821 tg notify wait %1 "perm"; WS_TELEGRAM_PIN=4821 tg service --once
edit a.ts "  " "❯ " "older output above" $' Esc to cancel · Tab to amend\n status line 12:01\n'
echo "42 1" > "$G/cb"; WS_TELEGRAM_PIN=4821 tg service --once
check "the same dialog with the cursor moved, new output above its rule and a status line below still answers" grep -qx 1 "$G/keys"
check "the dialog text spans from the top rule to the last option" bash -c "[[ \$(printf 'old\n────────────────────\n Bash command\n   rm x\n ❯ 1. Yes\n   2. No\n hint\n' | HOME='$ROOT/files/home' bash -c 'source <(sed -n \"/^dialog_text() {/,/^}/p\" \"$W\"); dialog_text' | paste -sd'|') == 'Bash command|rm x|1. Yes|2. No' ]]"

echo "6) a tab with a custom (client) profile gets minimal messages (D6)"
reset; echo acme > "$G/profile"; dialog "Bash command" "terraform apply -target=module.acme_billing"
WS_TELEGRAM_PIN=4821 tg notify wait %1 "Claude needs your permission to use Bash"
check "the approval names the tab and the tool kind" jq -e '.text | test("Claude · 1 tab") and test("Approval needed: Bash")' "$G"/st/outbox/*.json
WS_TELEGRAM_PIN=4821 tg service --once
check "  sent with no screen text, and the buttons say only Yes or No" \
  bash -c "! grep -q acme_billing '$G/calls' && grep -q '🔐 1 · Yes\"' <(grep '^sendMessage' '$G/calls' | grep inline_keyboard | tail -1) && grep -q '3 · No\"' <(grep '^sendMessage' '$G/calls' | grep inline_keyboard | tail -1)"
echo "42 1" > "$G/cb"; WS_TELEGRAM_PIN=4821 tg service --once; echo "42 7 4821" > "$G/msg"; WS_TELEGRAM_PIN=4821 tg service --once
check "  approving with the PIN still works, and no reply shows the dialog" bash -c "grep -qx 1 '$G/keys' && grep -q 'approved 1 · Yes' '$G/calls' && ! grep -q acme_billing '$G/calls'"
reset; echo acme > "$G/profile"; : > "$G/screen"
tg notify "done" %2 'Finished in 3m 2s: the acme invoices are fixed. Run `! git status` and tell me.'
check "a finished turn: no answer text and no proposed command" bash -c "! grep -q invoices '$G'/st/outbox/*.json && ! ls '$G'/st/outbox/*_c*.json && grep -q 'Claude is waiting for you' '$G'/st/outbox/*.json"
reset; echo acme > "$G/profile"; printf ' Tool use\n   acme-erp - invoices_list (MCP)\n Do you want to proceed?\n ❯ 1. Yes\n   2. No (esc)\n' > "$G/screen"
WS_TELEGRAM_PIN=4821 tg notify wait %1 "Claude needs your permission to use mcp__acme-erp__invoices_list"
check "an MCP tool is named only as such (not its server or tool)" bash -c "jq -e '.text | test(\"an MCP tool\")' '$G'/st/outbox/*.json && ! jq -r .text '$G'/st/outbox/*.json | grep -q acme"
reset; rm -f "$G/profile"; dialog "Bash command" "terraform apply -target=module.acme_billing"
WS_PROFILE=acme WS_TELEGRAM_PIN=4821 tg notify wait %1 "Claude needs your permission to use Bash"
check "a custom WS_PROFILE in the tab's own hook is enough (no @cprofile yet)" bash -c "! jq -r .text '$G'/st/outbox/*.json | grep -q acme_billing"
reset; echo work > "$G/profile"; dialog "Bash command" "terraform apply -target=module.billing"
WS_TELEGRAM_PIN=4821 tg notify wait %1 "Claude needs your permission to use Bash"
check "work and personal tabs keep the screen tail" bash -c "jq -r .text '$G'/st/outbox/*.json | grep -q module.billing"
rm -f "$G/profile"

echo "7) kit release with a bad signature"
for c in ws-kit-update ws-restore-lite ws-telemetry ws-health cmd.exe; do printf '#!/bin/sh\nexit 0\n' > "$G/bin/$c"; done
printf '#!/bin/sh\necho "Kit release v9.9.9 found, but the signature does not verify: not offered."\nexit 11\n' > "$G/bin/ws-kit-update"
chmod 755 "$G/bin"/*; reset; printf 'alerts=on\nsummary_hour=99\nbudgets=off\nweekly_day=8\n' > "$G/cfg/settings"
tg check >/dev/null 2>&1
check "exit 11 of ws-kit-update --check raises a security alert" grep -qs 'signature does not verify' "$G"/st/outbox/*_a.json

printf '\n%d ok, %d failed\n' "$PASS" "$FAIL"
(( FAIL == 0 ))
