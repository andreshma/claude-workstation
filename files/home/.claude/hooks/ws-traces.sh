#!/usr/bin/env bash
#
# ws-traces.sh — Claude Code hook for almost every event: one JSON line per event, to mine later
# (estimation per ticket, bottlenecks, human wait, cost per type of work). ADR-008, phase F2.
#
# What it stores (never the content: no prompts, no full commands, no files, no outputs):
#   tool         (PostToolUse/Failure) tool, MCP server and method, summarized action, duration, wait for your
#                approval within that duration, ok/error type, input and output bytes, lines +/− and extension
#                (Edit/Write), programs on the Bash line, skill, subagent type and model, permission mode.
#                Summarized action: Bash → program and subcommand («git commit»); Edit/Write/Read → path relative to
#                the repo; WebFetch → domain; Task/Agent → subagent type; MCP → method; Skill → name.
#   prompt       (UserPromptSubmit) characters, words, «/x» command if it is one, whether it is a question, has code.
#   turn         (Stop/StopFailure) duration of the turn since your prompt.
#   notice       (Notification) type (permission, inactivity…) and the tool asking for permission.
#   denied       (PermissionDenied) tool and action.
#   subagent     (SubagentStart/Stop) type and duration.
#   compaction   (PreCompact) manual/auto and size of the transcript.
#   session      (SessionStart/End) source or reason, initial commit, uncommitted files; on close: commits made and
#                lines +/− since the start (diff against the initial commit).
# Common: ts, ts_ms, session, project, branch, ticket (from the branch: ABC-123), repo and worktree (ws-repo.sh, ADR
# 0042: project is the repository's name, so a worktree or subfolder counts for its repository).
# Destination: ~/.local/share/ws-telemetry/traces/YYYY-MM-DD.jsonl (0700). ws-telemetry compresses those older
# than 35 days and deletes those older than 13 months. Silent; always exit 0 (it never blocks Claude).
set -uo pipefail
input="$(cat)"
DIR="${WS_TRACES_DIR:-$HOME/.local/share/ws-telemetry/traces}"
RUN="${XDG_RUNTIME_DIR:-/tmp}/ws-traces-$(id -u)"
mkdir -p "$DIR" "$RUN/t" "$RUN/s" 2>/dev/null && chmod 700 "$DIR" "$RUN" 2>/dev/null
now="$(date +%s%3N)"
clean() { printf '%s' "${1//[^A-Za-z0-9_-]/}"; }

IFS=$'\x1f' read -r ev tuid ses cwd ntype agent < <(jq -r '[.hook_event_name // "", .tool_use_id // "", .session_id // "",
  .cwd // "", .notification_type // "", .agent_id // ""] | join("\u001f")' <<<"$input" 2>/dev/null)
ses="$(clean "${ses:-s}")"; S="$RUN/s/$ses"

# Timestamps (no trace written)
case "$ev" in
  PreToolUse) printf '%s' "$now" > "$RUN/t/$(clean "${tuid:-$ses}")"; exit 0 ;;
  "") exit 0 ;;
esac

git_() { GIT_OPTIONAL_LOCKS=0 timeout "${T_GIT:-1}" git -C "${cwd:-.}" "$@" 2>/dev/null; }
branch="$(git_ branch --show-current || true)"
# The repository (H1, ADR 0042): its key, name and worktree, from ~/.local/lib/ws-repo.sh, looked up once per session
# and folder ($S.repo) so most events cost one git call, not three.
repo="" rname="" wt="" root=""
if [[ -r "$S.repo" ]] && IFS=$'\t' read -r c0 repo rname wt root < "$S.repo" && [[ "$c0" == "$cwd" ]]; then :
elif [[ -r "$HOME/.local/lib/ws-repo.sh" ]] && . "$HOME/.local/lib/ws-repo.sh"; then
  # 1 s per git call (the hook has 5 s); a folder git did not answer for (dir/…) is not cached and is tried again.
  WS_REPO_GIT_TIMEOUT="${T_GIT:-1}" wsr_of "${cwd:-.}"
  repo="$WSR_KEY" rname="$WSR_NAME" wt="$WSR_WORKTREE" root="$WSR_TOP"
  [[ "$repo" == dir/* ]] || printf '%s\t%s\t%s\t%s\t%s\n' "$cwd" "$repo" "$rname" "$wt" "$root" > "$S.repo" 2>/dev/null
else
  repo="" rname="" wt="" root=""
fi
[[ -n "$root" ]] || root="$(git_ rev-parse --show-toplevel || echo "$cwd")"
slurp() { cat "$1" 2>/dev/null || true; }
extra='{}'

case "$ev" in
  PostToolUse|PostToolUseFailure)
    m="$RUN/t/$(clean "${tuid:-$ses}")"; began="$(slurp "$m")"; rm -f "$m"
    asked="$(slurp "$S.wait")"; dur=""; wait_ms=""
    [[ -n "$began" ]] && dur=$(( now - began ))
    # If approval was requested after the tool started, that time was yours, not the tool's.
    if [[ -n "$asked" && -n "$began" ]] && (( asked >= began )); then wait_ms=$(( now - asked )); rm -f "$S.wait"; fi
    extra="$(jq -nc --arg d "$dur" --arg e "$wait_ms" '{dur_ms: ($d | tonumber? // null), wait_ms: ($e | tonumber? // null)}')" ;;
  UserPromptSubmit)
    printf '%s' "$now" > "$S.turn"; rm -f "$S.wait" ;;
  Stop|StopFailure)
    began="$(slurp "$S.turn")"; rm -f "$S.turn" "$S.wait"
    [[ -n "$began" ]] && extra="{\"dur_ms\":$(( now - began ))}" ;;
  Notification)
    [[ "$ntype" =~ permission|elicitation|needs_input ]] && printf '%s' "$now" > "$S.wait" ;;
  SubagentStart)
    printf '%s' "$now" > "$S.sub-$(clean "$agent")" ;;
  SubagentStop)
    f="$S.sub-$(clean "$agent")"; began="$(slurp "$f")"; rm -f "$f"
    [[ -n "$began" ]] && extra="{\"dur_ms\":$(( now - began ))}" ;;
  PreCompact)
    tp="$(jq -r '.transcript_path // empty' <<<"$input")"
    extra="{\"transcript_bytes\":$(stat -c %s "$tp" 2>/dev/null || echo null)}" ;;
  SessionStart)
    sha="$(T_GIT=3 git_ rev-parse HEAD || true)"     # git is slow on /mnt/c: with 1 s the starting commit was missed
    dirty="$(T_GIT=2 git_ status --porcelain | wc -l)"
    [[ -n "$sha" ]] && printf '%s %s' "$sha" "$now" > "$S.git"
    extra="$(jq -nc --arg s "${sha:0:12}" --arg n "$dirty" '{commit: $s, uncommitted: ($n | tonumber? // 0)}')" ;;
  SessionEnd)
    read -r sha began < <(slurp "$S.git"); rm -f "$S.git" "$S".sub-* "$S.turn" "$S.wait" "$S.repo"
    if [[ -n "${sha:-}" ]]; then
      n="$(git_ rev-list --count "$sha..HEAD" || echo 0)"
      st="$(T_GIT=3 git_ diff --shortstat "$sha" || true)"
      extra="$(jq -nc --arg n "$n" --arg st "$st" --arg i "${began:-}" --arg a "$now" '{commits: ($n | tonumber? // 0),
        files: (($st | capture("(?<x>[0-9]+) files? changed").x // "0") | tonumber),
        lines_added: (($st | capture("(?<x>[0-9]+) insertion").x // "0") | tonumber),
        lines_removed: (($st | capture("(?<x>[0-9]+) deletion").x // "0") | tonumber),
        dur_ms: (if $i == "" then null else (($a | tonumber) - ($i | tonumber)) end)}')"
    else
      # Without the starting commit (the session resumed with another id or git did not answer in time): take the time
      # of the first message of the conversation and count the commits and lines since then.
      tp="$(jq -r '.transcript_path // empty' <<<"$input" 2>/dev/null)"
      t0="$([[ -f "$tp" ]] && head -c 400000 "$tp" | jq -r 'select(.timestamp != null) | .timestamp' 2>/dev/null | head -1)"
      if [[ -n "$t0" ]]; then
        n="$(T_GIT=3 git_ rev-list --count --since="$t0" HEAD || true)"
        base="$(T_GIT=3 git_ rev-list -1 --before="$t0" HEAD || true)"
        st="$([[ -n "$base" ]] && T_GIT=3 git_ diff --shortstat "$base" || true)"
        [[ -n "$n" ]] && extra="$(jq -nc --arg n "$n" --arg st "$st" '{commits: ($n | tonumber? // 0), since: "conversation",
          files: (($st | capture("(?<x>[0-9]+) files? changed").x // "0") | tonumber),
          lines_added: (($st | capture("(?<x>[0-9]+) insertion").x // "0") | tonumber),
          lines_removed: (($st | capture("(?<x>[0-9]+) deletion").x // "0") | tonumber)}')"
      fi
    fi ;;
  PermissionDenied) ;;
  *) exit 0 ;;
esac

jq -c --argjson x "$extra" --arg ts_ms "$now" --arg branch "$branch" --arg root "$root" --arg ev "$ev" \
   --arg repo "$repo" --arg rname "$rname" --arg wt "$wt" '
  def rel(p): (p // "") as $p | if $p | startswith($root + "/") then ($p | ltrimstr($root + "/")) else ($p | split("/") | last) end;
  def lines(s): if (s // "") == "" then 0 else ((s | split("\n") | length)) end;
  def segments: [splits("\\s*(&&|\\|\\||;|\\|)\\s*")] | map(select(length > 0));
  def words(s): [s | splits("\\s+") | select(length > 0)];
  # Program of a Bash segment: without VAR=x variables, sudo, env, timeout N, nice; base name only.
  def program: words(.) | map(select(test("^[A-Za-z_][A-Za-z0-9_]*=") | not))
      | until((length == 0) or (.[0] | test("^(sudo|env|nice|time|command|exec|nohup|timeout|[0-9]+[smh]?)$") | not); .[1:]);
  def errtype(e): (e // "" | ascii_downcase) as $e
      | if $e == "" then null elif ($e | test("timed? ?out|timeout")) then "timeout"
        elif ($e | test("permission|denied|not allowed|forbidden|403|401")) then "permission"
        elif ($e | test("no such file|not found|enoent|does not exist|404")) then "not_found"
        elif ($e | test("interrupt|cancel|abort")) then "interrupted"
        elif ($e | test("network|connect|econn|dns|tls|ssl|socket")) then "network"
        elif ($e | test("syntax|parse|invalid|unexpected")) then "syntax"
        elif ($e | test("exit code|exited with|status [1-9]")) then "nonzero_exit"
        elif ($e | test("old_string|not unique|must read|modified since")) then "edit" else "other" end;
  (.tool_name // "") as $t | (.tool_input // {}) as $i | (.tool_response // null) as $r
  | ($t | if startswith("mcp__") then split("__") else null end) as $mp
  | {ts: (now | todate), ts_ms: ($ts_ms | tonumber), event: $ev, session: (.session_id // ""),
     project: (if $rname != "" then $rname else ((.cwd // "") | split("/") | last) end), branch: $branch,
     repo: (if $repo != "" then $repo else null end), worktree: (if $wt != "" then $wt else null end),
     ticket: (($branch | capture("(?<k>[A-Z][A-Z0-9]+-[0-9]+)").k) // ""), permission: (.permission_mode // null),
     subagent: ((.agent_id // null) != null), agent_type: (.agent_type // null)}
  + (if ($ev | test("^(PostToolUse|PostToolUseFailure|PermissionDenied)$")) then
      (if $t == "Bash" then (($i.command // "") | segments | map(program) | map(select(length > 0))
                              | map(select(.[0] != "cd"))) else [] end) as $segs
      # Plausible program names: lowercase, short and with few digits (a pasted token or key does not pass).
      | ($segs | map(.[0] | split("/") | last
          | select(test("^[a-z][a-z0-9._+-]{0,24}$") and ([scan("[0-9]")] | length) <= 3))) as $progs
      | {type: (if $ev == "PermissionDenied" then "denied" else "tool" end), tool: $t,
         mcp: ($mp // [] | .[1]), mcp_method: ($mp // [] | .[2:] | join("__") | select(length > 0) // null),
         action: (if $t == "Bash" then (if ($segs | length) == 0 then "" else
                    ([$progs[0] // ""] + (if $segs[0][1] == "-m" then $segs[0][2:3] else $segs[0][1:2] end
                      | map(select(test("^[a-z][a-z_-]{1,19}$"))))) | join(" ") end)
                  elif ($t | test("^(Edit|MultiEdit|Write|Read|NotebookEdit|NotebookRead)$")) then rel($i.file_path // $i.notebook_path)
                  elif $t == "WebFetch" then (($i.url // "") | capture("^https?://(?<h>[^/:]+)").h // "")
                  elif ($t | test("^(Task|Agent)$")) then ($i.subagent_type // "general")
                  elif $t == "Skill" then ($i.skill // $i.command // "")
                  elif $t == "SlashCommand" then (($i.command // "") | capture("^(?<c>/[A-Za-z0-9:_-]+)").c // "")
                  elif $mp then ($mp[2:] | join("__")) else "" end),
         programs: (if $t == "Bash" then ($progs | unique) else null end),
         # Commits made by this command: «git … commit» segments (with -c/-C before the subcommand), without --dry-run.
         commits: (if $t == "Bash" and $ev == "PostToolUse" then
                     ([$segs[] | select((.[0] | split("/") | last) == "git") | select(any(.[]; . == "--dry-run") | not)
                       | .[1:] | until(length == 0 or (.[0] | startswith("-") | not); if (.[0] | test("^-[cC]$")) then .[2:] else .[1:] end)
                       | select((.[0] // "") == "commit")] | length | select(. > 0) // null)
                   else null end),
         pipeline: (if $t == "Bash" then ($segs | length) else null end),
         background: (if $t == "Bash" then ($i.run_in_background // false) else null end),
         ext: (($i.file_path // $i.notebook_path // "") | capture("\\.(?<e>[A-Za-z0-9]{1,8})$").e // null),
         lines_added: (if $t == "Edit" then lines($i.new_string) elif $t == "Write" then lines($i.content)
                      elif $t == "MultiEdit" then ([$i.edits[]? | lines(.new_string)] | add // 0) else null end),
         lines_removed: (if $t == "Edit" then lines($i.old_string)
                        elif $t == "MultiEdit" then ([$i.edits[]? | lines(.old_string)] | add // 0) else null end),
         requested_model: ($i.model // null),
         ok: ($ev == "PostToolUse" and (($r | type) != "object" or ((($r.is_error // false) or ($r.interrupted // false)) | not))),
         exit_code: (if ($r | type) == "object" then ($r.exit_code // $r.exitCode // null) else null end),
         error_type: (if $ev == "PostToolUseFailure" then errtype(.error // ($r | tostring))
                      elif ($r | type) == "object" and ($r.is_error // false) then errtype($r.error // $r.content // "") else null end),
         interrupted: ((.is_interrupt // false) or (($r | type) == "object" and ($r.interrupted // false))),
         bytes_in: ($i | tostring | length), bytes_out: (($r // "") | tostring | length), id: (.tool_use_id // "")}
    elif $ev == "UserPromptSubmit" then (.prompt // "") as $p
      | {type: "prompt", chars: ($p | length), words: (words($p) | length),
         command: ($p | capture("^\\s*(?<c>/[A-Za-z0-9:_-]+)").c // null), question: ($p | test("\\?\\s*$")),
         has_code: ($p | test("```")), lines: lines($p)}
    elif ($ev | test("^Stop")) then {type: "turn", failed: ($ev == "StopFailure"),
         reason: (.error_type // .reason // null), continued: (.stop_hook_active // false)}
    elif $ev == "Notification" then {type: "notice", notice: (.notification_type // ""),
         tool: ((.message // "") | capture("permission to use (?<h>[A-Za-z0-9_]+)").h // null)}
    elif ($ev | test("^Subagent")) then {type: "subagent", phase: (if $ev == "SubagentStart" then "start" else "end" end),
         agent: (.agent_type // null), id: (.agent_id // "")}
    elif $ev == "PreCompact" then {type: "compaction", trigger: (.trigger // ""), has_instructions: ((.custom_instructions // "") != "")}
    elif $ev == "SessionStart" then {type: "session", phase: "start", source: (.source // ""), model: (.model // null)}
    elif $ev == "SessionEnd" then {type: "session", phase: "end", reason: (.reason // "")}
    else {type: "other"} end)
  + $x
  | with_entries(select(.value != null))' <<<"$input" >> "$DIR/$(date +%F).jsonl" 2>/dev/null || true

# Orphan timestamps: tools older than 2 h; sessions older than 3 days
find "$RUN/t" -type f -mmin +120 -delete 2>/dev/null || true
find "$RUN/s" -type f -mmin +4320 -delete 2>/dev/null || true
exit 0
