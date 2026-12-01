# shellcheck shell=bash
#
# accounts.sh — gives every new shell the PROFILE of its tab (ADR-021, ~/.local/lib/ws-profile.sh): its Claude
# account (CLAUDE_CONFIG_DIR) and, for a custom profile, its az, gh, kubectl and aws credentials (AZURE_CONFIG_DIR,
# GH_CONFIG_DIR, KUBECONFIG, AWS_CONFIG_FILE, AWS_SHARED_CREDENTIALS_FILE, AWS_PROFILE), WS_PROFILE and WS_MEMORY. So
# a Claude, an az, a gh, a kubectl or an aws typed by hand in a tab runs with the same identity as the tab's Claude.
# Which profile: the project pin of the folder the shell opens in (its repo or a repo.wt/… worktree:
# ws-profile project NAME [folder]) > the tab's profile (a split of a tab switched with ws-profile tab) > a nested
# shell of a profiled pane keeps it > the default for new tabs (ws-profile use NAME) > work.
# Shortcuts: claude-work / claude-personal / claude-as NAME start Claude once with that profile (not the tab's).
if [ -r "$HOME/.local/lib/ws-profile.sh" ]; then
  # shellcheck source=../../.local/lib/ws-profile.sh
  . "$HOME/.local/lib/ws-profile.sh"
  _ws_tab=""
  [[ -n "${TMUX:-}" && -n "${TMUX_PANE:-}" ]] && _ws_tab="$(tmux show -wqv -t "$TMUX_PANE" @cprofile 2>/dev/null)"
  # A nested shell (same pane, or no tmux) keeps what its parent set; a new pane does not inherit the server's copy.
  if [[ -z "$_ws_tab" && -n "${WS_PROFILE:-}" ]] && { [[ -z "${TMUX_PANE:-}" ]] || [[ "${WS_PROFILE_PANE:-}" == "$TMUX_PANE" ]]; }; then
    _ws_tab="$WS_PROFILE"
  elif [[ -z "$_ws_tab" && -z "${TMUX_PANE:-}" && -n "${CLAUDE_CONFIG_DIR:-}" ]]; then
    wsp_of_dir "$CLAUDE_CONFIG_DIR"; _ws_tab="${REPLY:--}"   # CLAUDE_CONFIG_DIR=… bash, as before the profiles
  fi
  wsp_pin "$PWD"
  # A CLAUDE_CONFIG_DIR of your own (not a profile's) is left alone unless the project pins a profile.
  if [[ -n "$REPLY" || "$_ws_tab" != - ]]; then
    [[ "$_ws_tab" == - ]] && _ws_tab=""
    wsp_resolve "$PWD" "$_ws_tab"
    if wsp_exports "$REPLY"; then eval "$REPLY"; fi
  fi
  if [[ $- == *i* ]] && ! wsp_exists "${WS_PROFILE:-work}"; then
    printf 'ws-profile: this tab runs as «%s», which is not set up (ws-profile new %s): Claude will ask you to log in\n' \
      "${WS_PROFILE:-}" "${WS_PROFILE:-}" >&2
  fi
  unset _ws_tab
fi
# Pins at use time (B-07): the profile is set when the shell starts, so after a cd into a project pinned to ANOTHER
# profile, claude, az, gh and aws would act with the wrong organisation's credentials. They refuse there and say how
# to get the right one; «command az …» runs the real one anyway (yours to decide, the guard blocks it from Claude).
_wsp_pin_ok() {
  declare -F wsp_pin >/dev/null || return 0
  wsp_pin "$PWD"
  [[ -z "$REPLY" || "$REPLY" == "${WS_PROFILE:-work}" ]] && return 0
  printf '✖ %s: this project is pinned to profile «%s» and this shell runs as «%s».\n  Open it in a new tab (it starts with %s), or here: eval "$(ws-profile --export %s)"; «command %s …» runs it anyway.\n' \
    "$1" "$REPLY" "${WS_PROFILE:-work}" "$REPLY" "$REPLY" "$1" >&2
  return 1
}
claude() { _wsp_pin_ok claude || return 1; command claude "$@"; }
az()     { _wsp_pin_ok az || return 1; command az "$@"; }
gh()     { _wsp_pin_ok gh || return 1; command gh "$@"; }
aws()    { _wsp_pin_ok aws || return 1; command aws "$@"; }
# …and the prompt says it once, right after the cd (interactive shells only).
_wsp_pin_prompt() {
  [[ "$PWD" == "${_WSP_PIN_LAST:-}" ]] && return 0
  _WSP_PIN_LAST="$PWD"
  declare -F wsp_pin >/dev/null || return 0
  wsp_pin "$PWD"
  [[ -z "$REPLY" || "$REPLY" == "${WS_PROFILE:-work}" ]] && return 0
  printf '\e[33m⚠ this project is pinned to profile «%s»; this shell runs as «%s» (claude, az, gh and aws refuse here)\e[0m\n' \
    "$REPLY" "${WS_PROFILE:-work}" >&2
}
if [[ $- == *i* && "${PROMPT_COMMAND:-}" != *_wsp_pin_prompt* ]]; then
  PROMPT_COMMAND="_wsp_pin_prompt${PROMPT_COMMAND:+; $PROMPT_COMMAND}"
fi
claude-as()       { local n="${1:?profile}"; shift; ( eval "$(ws-profile --export "$n")" && exec claude "$@" ); }
claude-work()     { claude-as work "$@"; }
claude-personal() { claude-as personal "$@"; }
claude-trabajo()  { claude-as work "$@"; }   # deprecated name, kept so old habits keep working
