# 0035. Telegram: a PIN lockout that turns the channel off, and minimal messages for client tabs

- Status: Accepted
- Date: 2026-11-30

## Context and problem statement

Referred to in code and changelog as ADR-035. It amends [0010](0010-telegram-remote-control.md) (remote control) and
[0026](0026-telegram-notification-policy-and-pin-input.md) (PIN input).

The 360 review's red team of the sandbox (finding T2, confirmed) entered 12 wrong PINs and then the right one, which
was accepted. «3 wrong PINs in 1 h» only cancelled the pending requests and cleared its own count, and a right PIN
cleared it too: whoever holds the unlocked phone could press the 🔐 button again and keep guessing, three at a time.
With a 4-digit PIN that is 10,000 guesses with no ceiling.

The same review (T3, confirmed) pasted a text reply into a tab where Claude no longer ran: the text would have been
typed into the shell. A reply was accepted for 15 minutes after an open question and for 1 hour after any
notification of the tab, with no check of what ran in the tab by then.

The owner decided (D6, 2026-11-30) that tabs with a client's profile send nothing of the screen to Telegram. A
custom profile ([0021](0021-per-tab-profiles.md)) holds a client's organisation, tenant and credentials; until now its
notifications carried the last 18 lines of the screen (the command, the file, the diff), Claude's answer and the
commands it proposed, all stored by a third party (the Bot API) after redaction, which catches secrets but not
client data.

## Decision drivers

- A guess limit that nothing on the phone side resets (OWASP ASVS V2.2.1, anti-automation).
- Failing closed must not need the owner to be at the PC to stop the bleeding, and must need the owner at the PC to
  undo.
- Claude must not be able to undo it: the marker lives in `~/.config/ws-telegram`, which the guard and the deny rules
  protect, and the guard blocks every `ws-telegram` subcommand but `status`.
- Existing 4- and 5-digit PINs must keep working after the update.
- Client data stays on the PC; approving from the phone keeps working (D6).

## Considered options

- **A. 5 wrong PINs in 24 h turn Telegram off until `ws-telegram on` on the PC.** Bounded at 5 guesses a day, then
  zero; the owner sees why on the phone and in `ws-telegram status`. Costs a trip to the PC after a run of typos.
- **B. An exponential delay between attempts.** Keeps the channel up, but the delay lives in the service's state and
  a determined guesser with time still gets through.
- **C. Lock only the PIN (approvals and ▶ Run refused) and keep notifications.** Less disruptive, but the channel
  keeps answering someone who is guessing, and two states of "on" are harder to reason about.

For client tabs (D6):

- **D. Minimal messages: the tab and the tool kind, approvals still possible.** No client data leaves; the owner can
  still unblock a tab from the phone. Costs approving without seeing the command.
- **E. No Telegram in client tabs at all.** Nothing leaves, but a dialog waits for the owner at the PC.

## Decision

Option A, plus 6-digit PINs and the text-reply checks; for client tabs, option D (the owner's decision D6).

- Every wrong PIN (risky approval, ▶ Run or text reply) adds a line to `~/.local/state/ws-telegram/pin-fails-24h`.
  A right PIN and the existing 3-in-1-h cancel leave it alone. The 5th line within 24 h writes
  `~/.config/ws-telegram/locked`, drops every pending button code, PIN request and open question, sends one message
  saying what happened and how to undo it, and is audited (`pin_locked`). While the marker exists Telegram is off
  (`is_off`): the service exits, nothing is queued, and updates read in the same batch are ignored.
- `ws-telegram on` (or the menu's toggle) on the PC removes the marker and the count. `ws-telegram status` shows the
  lockout and when it happened.
- New PINs (`ws-telegram text pin`, the first `text on`) must have exactly 6 digits; a PIN of another shape is not
  left stored. A stored 4- or 5-digit PIN still works; `status`, `text on`, `run pin` and every digest say it is short.
- Text replies: accepted for 10 minutes after the notification they answer, and pasted only if the tab is the same
  (pane id, the pid of its shell and its window, stored with the notification), Claude still runs in it (the check
  ▶ Run already made) and it is not working again. Each refusal says why; nothing is pasted.
- Client tabs (D6): a tab whose profile is not `work` or `personal` (its `@cprofile`, or, from the tab's own hooks,
  `WS_PROFILE` or a `CLAUDE_CONFIG_DIR` under `~/.claude-profiles`; any of them is enough) gets minimal messages.
  An approval request names the tab and the kind of tool (Bash, Edit, WebFetch, «an MCP tool», never the MCP
  server's or tool's name); a finished turn says only that it finished or waits for you; no screen text, no answer,
  no proposed command (so no ▶ Run), and the buttons say only «Yes» or «No». Risky dialogs are still judged on the PC
  from the screen, so approving asks for the PIN exactly as in other tabs. The routing question, the digest's 🔎
  details, the daily summary and the «Claude stopped» alert leave that tab's text out too.

## Consequences

- Positive: at most 5 guesses before the channel stops; at 6 digits that is 5 in a million.
- Positive: the lockout is visible (phone, status, audit log) and only the owner at the PC undoes it.
- Negative: a run of 5 typos in a day turns Telegram off, security alerts included, until the owner is at the PC.
- Negative: a lockout cannot tell the owner's typos from someone else's guesses; the message says to change the PIN
  first if it was not them.
- Positive: a text reply can no longer reach a shell or a Claude started later in the same pane.
- Negative: a reply written more than 10 minutes after the notification, or after the tab was restarted with a new
  shell, is refused and has to be typed on the PC.
- Positive: no client screen, answer or command leaves the PC through Telegram.
- Negative: in a client tab the owner approves from the phone without seeing what; the risky-dialog PIN still
  applies, and `ws-telegram approve pin` makes every approval ask for it.
