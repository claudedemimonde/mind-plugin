#!/bin/sh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# The plugin's hook entry (the design doc's Build rule BT26, "The hook keeps one stable install"). Claude Code runs it for
# PostToolUse (`post`), Stop (`stop`), PreToolUse on Bash (`pre`, PP20 c), SessionStart (`session-start`, PP20 c) and UserPromptSubmit (`prompt`, WR6). It keeps ONE install of the five check-in
# files in ~/.config/mind/bin, so
# `status`, `login`, `link`, the relay and every doc path keep the one path they have. The install is keyed on CONTENT, not on the
# plugin folder (that changes with every merge, and two sessions on different versions would copy over each other):
# scripts/.files-gen holds "<gen> <cksum> <size>" of the five files, bin/.plugin-gen holds what was installed.
#   - same value, all five files there: nothing to do (the fast path: two reads and a test)
#   - the plugin's gen is NEWER, a file is missing, or bin/.plugin-gen says `connect-line` (a connect-line run overwrote
#     the files): copy. An OLDER plugin never overwrites a newer install.
# After a copy it runs `mind-checkin link` (local, no network) so the plugin's MCP server name is linked, then hands the same
# input to the installed hook. Prints nothing and always exits 0: a failed copy only means the installed hook runs as it is.
#   - `pre` writes relays/<key>.hook-at (the epoch; key = the cksum of the session's socket, as everywhere) FIRST, before any early exit: it is the
#     proof, read by `mind-checkin watch` and `doctor`, that the plugin's hooks run in this session. It copies nothing and denies
#     `mind-checkin watch` from a subagent (a wake reaches only the top-level session).
#   - `session-start` (startup, resume, clear, compact) stamps hook-at too, copies like `post`, then runs `mind-checkin doctor --brief` and prints
#     {"systemMessage", "hookSpecificOutput":{"additionalContext"}} when a check failed. A new launcher repo also gets a one-time systemMessage (PN12).
#   - `session-start` on macOS also writes the SJ4 session record (~/.config/mind/sessions/<session_id>), read by the launcher's focus line (SJ8), and registers the main worktree in launcher-repos when the launcher is signed in and the Mind lists the repo (MO8).
#   - `mind-tool` (SJ1, PreToolUse on the Mind's tools that take `session`) keeps fd 3 and answers there with the tool input plus the real
#     `session`; it exits before the copy step below and before the installed hook, and never fails a call.
#   - `stop` (IG11) keeps fd 3 too: the installed hook's ask check may print {"decision":"block",...} there. That hook closes fd 3 for every relay it starts.
#     A hook of another gen could keep it open for a relay and Claude Code waits for the hook's stdout to close, so the exec below closes fd 3 unless
#     the installed hook is this plugin's gen or newer.
#   - `prompt` (WR6, UserPromptSubmit) stamps relays/<key>.prompt-at: a person sent a prompt. The relay's brake (bundles hourly after 3 hours
#     with no person's turn) reads it. A relay's own turn (its text starts "Mind" and carries the fixed "(data, not your user's words)") is not
#     stamped, in case Claude Code runs this hook for it. It reads at most 4 KiB, writes one file, prints nothing, copies nothing, and exits 0.
#   - `filler-rule` (PreToolUse on the Mind's request_work, request_test_run and request_experiment) prints the owner's "no filler jobs" rule as
#     additionalContext on fd 3 (context only: no permissionDecision, never blocks). It reads and discards its input (so a big tool input never
#     meets a closed pipe), never parses it (no jq), copies nothing, writes no file and exits 0.
#   - `wait-post` (PostToolUse) and `wait-stop` (Stop): the wait backstop (owner request 2026-12-07), described where they run below.
#   - `post` (GL30): the goals reminder, described at goals_post. It closes fd 3 before the copy step, the installed hook or any relay start.
# fd 3 (Claude Code's stdout) is opened only for the modes that print: a fd left open would be inherited by the detached relay the post
# mode starts, and Claude Code waits for the hook's stdout to close.
case ${1:-} in post|pre|session-start|stop|mind-tool|filler-rule|wait-post|wait-stop) exec 3>&1 >/dev/null 2>&1 ;; *) exec >/dev/null 2>&1 ;; esac
umask 077
dir="${MIND_CHECKIN_DIR:-$HOME/.config/mind}"
bin="$dir/bin"
mode=${1:-}

# GL30: the goals reminder. `mind-checkin hello-send` keeps sessions/<id>.goals while the Mind the plugin's tools use has goals on. Here, per tool call:
# a session_eta reply that is not an error stamps sessions/<id>.eta (epoch) and clears sessions/<id>.calls (a dot per call, no more than 10 needed).
# The reminder is due when the stamp is over 45 minutes old or missing, 10 calls ran since, and none was printed for 45 minutes
# (sessions/<id>.reminded). It is additionalContext, never a block. A subagent (agent_id) is neither counted nor reminded. $input = the hook input.
has_goals_mark() { set -- "$dir"/sessions/*.goals; [ -f "$1" ]; }
goals_post() {
  _top=$(printf '%s' "$input" | head -c 65536)
  _hd=${_top%%'"tool_input"'*}
  _sid=$(printf '%s' "$_hd" | LC_ALL=C sed -n -E 's/.*"session_id" *: *"([^"]*)".*/\1/p' | head -n 1)
  # A lower-case UUID only: it names the files.
  case $_sid in ????????-????-????-????-????????????) ;; *) return 0 ;; esac
  case $_sid in *[!0-9a-f-]*) return 0 ;; esac
  _g="$dir/sessions/$_sid"
  [ -f "$_g.goals" ] || return 0
  # Only the plugin's own tool: another Mind's ETA is not stored where the mark came from.
  _eta=; _err='"is_?[Ee]rror" *: *true'
  case $(printf '%s' "$_hd" | LC_ALL=C sed -n -E 's/.*"tool_name" *: *"([^"]*)".*/\1/p' | head -n 1) in
    mcp__plugin_mind-plugin_mind__session_eta) _eta=1 ;;
    # REPL sessions record MCP calls under REPL: its code (not its output) names the tool, and its reply may carry an error inside a string.
    REPL) _a=${_top#*'"tool_input"'}
      printf '%s' "${_a%%'"tool_response"'*}" | LC_ALL=C grep -Eq 'mcp__plugin_mind-plugin_mind__session_eta([^A-Za-z0-9_]|$)' && _eta=1
      _err='"tool_response".*is_?[Ee]rror\\*" *: *true' ;;
  esac
  if [ -n "$_eta" ] && ! printf '%s' "$input" | LC_ALL=C grep -Eq "$_err"; then
    date +%s > "$_g.eta.tmp.$$" && mv -f "$_g.eta.tmp.$$" "$_g.eta" && : > "$_g.calls"
    return 0
  fi
  # The whole prefix, as the installed hook does: where agent_id sits in the input is not known.
  printf '%s' "$_top" | LC_ALL=C grep -Eq '"agent_id" *: *"' && return 0
  _c=
  [ ! -f "$_g.calls" ] || read -r _c < "$_g.calls"
  [ ${#_c} -ge 10 ] || { printf . >> "$_g.calls"; _c=$_c.; }
  [ ${#_c} -ge 10 ] || return 0
  _now=$(date +%s) || return 0
  _at=0; [ ! -f "$_g.eta" ] || read -r _at < "$_g.eta"
  case $_at in ''|*[!0-9]*) _at=0 ;; esac
  [ $((_now - _at)) -gt 2700 ] || return 0
  _at=0; [ ! -f "$_g.reminded" ] || read -r _at < "$_g.reminded"
  case $_at in ''|*[!0-9]*) _at=0 ;; esac
  [ $((_now - _at)) -gt 2700 ] || return 0
  # Parallel tool calls run this together: only one can make the claim that follows this last reminder.
  ( set -C; : > "$_g.claim-$_at" ) 2>/dev/null || return 0
  printf '%s\n' "$_now" > "$_g.reminded" || return 0
  printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"Reminder from the Mind plugin (not from your user): no ETA of this session reached the Mind in the last 45 minutes. Call the Mind tool session_eta now with your goal, items and faster, then carry on with your work."}}' >&3
}
# Read stdin only when some session here has a mark: otherwise it goes to the installed hook untouched.
input=
if [ "$mode" = post ]; then
  if has_goals_mark; then input=$(cat) && goals_post; fi
  exec 3>&-
fi

# PP20 c: the stamp, before anything else can exit.
if [ "$mode" = pre ] || [ "$mode" = session-start ]; then
  if [ -n "${CLAUDE_CODE_MESSAGING_SOCKET:-}" ]; then
    _k=$(printf '%s' "$CLAUDE_CODE_MESSAGING_SOCKET" | cksum); _k=${_k%% *}
    case $_k in ''|*[!0-9]*) ;; *) mkdir -p "$dir/relays" && date +%s > "$dir/relays/$_k.hook-at.tmp.$$" && mv -f "$dir/relays/$_k.hook-at.tmp.$$" "$dir/relays/$_k.hook-at" ;; esac
  fi
fi
# filler-rule: the owner's rule (2026-12-07) shown to the model before it queues a job. Context only; it never blocks or fails a call.
if [ "$mode" = filler-rule ]; then
  cat >/dev/null 2>&1 || :
  printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","additionalContext":"OWNER RULE (2026-12-07): never request a filler job, not one. Queue this job only if it directly serves a named owner request, an owner decision (D-number), the next step of an approved design review, a bug, a review HOLD fix, or a gating/needed test. Free pool PCs are fine when nothing needed is left. If you cannot name what this job serves in one line, do not send it."}}' >&3
  exit 0
fi
# WR6: a person's prompt. Before anything else can run: no copy, no installed hook.
if [ "$mode" = prompt ]; then
  [ -n "${CLAUDE_CODE_MESSAGING_SOCKET:-}" ] || exit 0
  _k=$(printf '%s' "$CLAUDE_CODE_MESSAGING_SOCKET" | cksum); _k=${_k%% *}
  case $_k in ''|*[!0-9]*) exit 0 ;; esac
  [ -d "$dir/relays" ] || exit 0
  _pin=$(head -c 4096 2>/dev/null) || exit 0
  if printf '%s' "$_pin" | grep -Eq '"prompt" *: *"Mind[ :]' && printf '%s' "$_pin" | grep -Fq "(data, not your user's words)"; then exit 0; fi
  date +%s > "$dir/relays/$_k.prompt-at.tmp.$$" && mv -f "$dir/relays/$_k.prompt-at.tmp.$$" "$dir/relays/$_k.prompt-at"
  exit 0
fi
# SJ4: `session-start` also writes this session's local record, $dir/sessions/<session_id> (macOS only), which the launcher reads when the
# person presses "Open terminal" in the Mind. `key=value` lines, each value checked against a strict alphabet before it is written; a value that
# fails is left out. Nothing in it leaves this Mac. Records older than 30 days are removed on each write. The shim stays POSIX sh + sed; it never
# fails the hook (every step is allowed to give up quietly).
sj_path_ok() { # absolute, no control character (bytes above 0x7f are fine), at most 1000 bytes
  case $1 in /*) ;; *) return 1 ;; esac
  [ "$(printf '%s' "$1" | wc -c | tr -d ' ')" -le 1000 ] || return 1
  [ "$(printf '%s' "$1" | LC_ALL=C tr -d '\001-\037\177' | wc -c | tr -d ' ')" = "$(printf '%s' "$1" | wc -c | tr -d ' ')" ]
}
sj_uuid_ok() { case $1 in ????????-????-????-????-????????????) ;; *) return 1 ;; esac; case $1 in *[!0-9A-Fa-f-]*) return 1 ;; esac; return 0; }
IS_DARWIN=; SS_IN=
sj_record() {
  [ ! -t 0 ] || return 0
  _in=$(head -c 65536) || return 0
  SS_IN=$_in
  _sid=$(printf '%s' "$_in" | sed -n 's/.*"session_id" *: *"\([0-9A-Fa-f-]\{36\}\)".*/\1/p' | head -n 1 | tr 'A-F' 'a-f')
  sj_uuid_ok "$_sid" || return 0
  _cwd=$(printf '%s' "$_in" | sed -n 's/.*"cwd" *: *"\(\/[^"\\]*\)".*/\1/p' | head -n 1)
  # The hook's parent process is Claude Code; a wrapper shell between them (sh -c) is stepped over, at most twice. The process NAME is never
  # a test of liveness (the native binary's command is its version number, an npm install's is node), only this walk uses it.
  _pid=$PPID; _i=0
  while [ "$_i" -lt 2 ]; do
    _c=$(ps -o comm= -p "$_pid" 2>/dev/null | sed -e 's/^ *//' -e 's/ *$//'); _c=${_c##*/}
    case $_c in sh|bash|zsh|dash|-sh|-bash|-zsh) ;; *) break ;; esac
    _pp=$(ps -o ppid= -p "$_pid" 2>/dev/null | tr -d ' ')
    case $_pp in ''|*[!0-9]*|0|1) break ;; esac
    _pid=$_pp; _i=$((_i + 1))
  done
  case $_pid in ''|*[!0-9]*) _pid= ;; esac
  _start=; _tty=
  if [ -n "$_pid" ]; then
    # LC_ALL=C: lstart is written in the locale (de_DE: "Mi. 25 Nov."), and the launcher compares it under LC_ALL=C.
    _start=$(LC_ALL=C ps -o lstart= -p "$_pid" 2>/dev/null | tr -s ' ' | sed -e 's/^ //' -e 's/ $//')
    case $_start in ''|*[!A-Za-z0-9': ']*) _start= ;; esac
    [ ${#_start} -le 40 ] || _start=
    _tty=$(ps -o tty= -p "$_pid" 2>/dev/null | tr -d ' ')
    case $_tty in ttys[0-9]*) case ${_tty#ttys} in *[!0-9]*) _tty= ;; esac ;; *) _tty= ;; esac
    [ ${#_tty} -le 12 ] || _tty=
  fi
  case ${TERM_PROGRAM:-} in iTerm.app) _app=iterm ;; Apple_Terminal) _app=apple ;; vscode) _app=vscode ;; ghostty) _app=ghostty ;; *) _app=other ;; esac
  # GL36: inside tmux TERM_PROGRAM says tmux; the app the tmux server was started from is still in __CFBundleIdentifier.
  [ "$_app" != other ] || [ -z "${TMUX:-}" ] || [ "${__CFBundleIdentifier:-}" != com.mitchellh.ghostty ] || _app=ghostty
  _iterm=${ITERM_SESSION_ID#*:}
  case ${ITERM_SESSION_ID:-} in *:*) sj_uuid_ok "$_iterm" || _iterm= ;; *) _iterm= ;; esac
  _pane=${TMUX_PANE:-}
  case $_pane in %[0-9]*) case ${_pane#%} in *[!0-9]*) _pane= ;; esac ;; *) _pane= ;; esac
  _tsock=${TMUX:-}; _tsock=${_tsock%%,*}
  [ -n "$_pane" ] && sj_path_ok "$_tsock" || { _pane=; _tsock=; }
  _sock=${CLAUDE_CODE_MESSAGING_SOCKET:-}
  sj_path_ok "$_sock" || _sock=
  sj_path_ok "$_cwd" || _cwd=
  _d="$dir/sessions"
  mkdir -p "$_d" 2>/dev/null && chmod 700 "$_d" 2>/dev/null || return 0
  _tmp="$_d/.$_sid.$$"
  {
    [ -z "$_sock" ] || printf 'sock=%s\n' "$_sock"
    [ -z "$_pid" ] || [ -z "$_start" ] || printf 'pid=%s\nstart=%s\n' "$_pid" "$_start"
    [ -z "$_tty" ] || printf 'tty=%s\n' "$_tty"
    printf 'app=%s\n' "$_app"
    [ -z "$_iterm" ] || printf 'iterm=%s\n' "$_iterm"
    [ -z "$_pane" ] || printf 'tmux=%s\ntmuxsock=%s\n' "$_pane" "$_tsock"
    [ -z "$_cwd" ] || printf 'cwd=%s\n' "$_cwd"
    printf 'at=%s\n' "$(date +%s)"
  } > "$_tmp" 2>/dev/null && chmod 600 "$_tmp" 2>/dev/null && mv -f "$_tmp" "$_d/$_sid" 2>/dev/null || rm -f "$_tmp" 2>/dev/null
  find "$_d" -type f -mtime +30 -exec rm -f {} + 2>/dev/null
  return 0
}
if [ "$mode" = session-start ] && [ "$(uname -s 2>/dev/null)" = Darwin ]; then IS_DARWIN=1; sj_record; fi
if [ "$mode" = pre ]; then
  input=$(cat) || exit 0
  case $input in *mind-checkin*watch*) ;; *) exit 0 ;; esac
  # A subagent's input carries "agent_id" (matched as a key, with its unescaped quotes: a command that merely mentions it cannot match) and
  # a `mind-checkin watch` command (not watches).
  printf '%s' "$input" | head -c 65536 | grep -Eq '"agent_id" *: *"' || exit 0
  # The command is a JSON string: \" (a quoted path) is dropped and \t is a space before matching `mind-checkin <anything> watch`, so
  # "/path/mind-checkin" watch, ./scripts/mind-checkin<TAB>watch and $(mind-checkin watch ...) are all caught; `watches` is not.
  printf '%s' "$input" | head -c 65536 | sed -e 's/\\"//g' -e 's/\\t/ /g' | grep -Eq 'mind-checkin[A-Za-z0-9_./~-]*[[:space:]]+watch([^A-Za-z0-9_-]|$)' || exit 0
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"A subagent cannot be woken by a Mind watch: a wake reaches only the top-level session. Set the watch with the Mind watch tool, then run %s/bin/mind-checkin wait <watchId> in the background, or leave the watch to the top-level session."}}\n' "$(printf '%s' "$dir" | tr -d '"\\')" >&3
  exit 0
fi
# The scanner (used by `mind-tool`, `wait-post` and `wait-stop`): depth-1 members of a JSON object, string-aware. load(s) splits s into the
# byte array C once (a substr per byte is O(length) in macOS awk, so a 256 KB input would take seconds); members(i) then fills KS / KE (raw
# key start / end), MS / ME (value start / end) and MN, and returns the index of the closing brace, or 0 when the text is not an object it
# understands.
_lib='function load(s){NC=split(s,C,"");return NC}
function ws(i,  c){while(i<=NC){c=C[i];if(c==" "||c=="\t"||c=="\n"||c=="\r")i++;else break}return i}
function skipstr(i,  c){i++;while(i<=NC){c=C[i];if(c=="\\")i+=2;else if(c=="\"")return i+1;else i++}return 0}
function skipval(i,  c,d,j){c=C[i]
  if(c=="\"")return skipstr(i)
  if(c=="{"||c=="["){d=0;while(i<=NC){c=C[i]
    if(c=="\""){i=skipstr(i);if(!i)return 0;continue}
    if(c=="{"||c=="[")d++;else if(c=="}"||c=="]"){d--;if(d==0)return i+1}
    i++}return 0}
  j=i;while(j<=NC){c=C[j];if(c==","||c=="}"||c=="]"||c==" "||c=="\t"||c=="\n"||c=="\r")break;j++}
  return (j>i)?j:0}
function members(i,  c,e){MN=0
  if(C[i]!="{")return 0
  i=ws(i+1);if(C[i]=="}")return i
  while(i<=NC){if(C[i]!="\"")return 0
    e=skipstr(i);if(!e)return 0
    MN++;KS[MN]=i+1;KE[MN]=e-2
    i=ws(e);if(C[i]!=":")return 0
    i=ws(i+1);e=skipval(i);if(!e)return 0
    MS[MN]=i;ME[MN]=e-1
    i=ws(e);c=C[i]
    if(c==","){i=ws(i+1);continue}
    if(c=="}")return i
    return 0}return 0}
function keyesc(k,  j){for(j=KS[k];j<=KE[k];j++)if(C[j]=="\\")return 1;return 0}
function keyis(k,key,  j,L){L=length(key);if(KE[k]-KS[k]+1!=L)return 0;for(j=0;j<L;j++)if(C[KS[k]+j]!=substr(key,j+1,1))return 0;return 1}
function find(key,  k,f){f=0;for(k=1;k<=MN;k++)if(keyis(k,key)){if(f)return -1;f=k}return f}
function strval(s,k){if(C[MS[k]]!="\"")return "";return substr(s,MS[k]+1,ME[k]-MS[k]-1)}
function unesc(r,  o,p,c){o="";while((p=index(r,"\\"))>0){c=substr(r,p+1,1)
  if(c=="\\"||c=="/"||c=="\""){o=o substr(r,1,p-1) c}else{BAD=1;return ""}
  r=substr(r,p+2)}return o r}'
# Wait backstop (owner request 2026-12-07): a session must never wait on a launch that did not start, and must hold one backstop watch
# while it waits, so a missed or never-sent event cannot leave it waiting forever. POSIX sh + awk only (no jq, no python); it copies
# nothing, exits before the installed hook, and never fails a call. The ledger is ${MIND_WAITS_DIR:-~/.claude/waits}/<session_id>.jsonl
# (one JSON object a line; files untouched for 7 days are removed; a file over 600 lines keeps its last 300 plus PR state).
#   - `wait-post` (PostToolUse on Agent, Task, Bash and the Mind's request_work, request_test_run, request_experiment, watch, unwatch):
#     a launch that failed (an `error` key, isError, a Mind request with no jobId; an Agent answer by its own top-level keys only) prints
#     additionalContext "LAUNCH FAILED ... Do NOT wait on it" and records nothing. A launch with an id (a background Agent's agentId, a
#     Mind request's jobId; MCP answers come as content blocks of escaped JSON) is recorded; a foreground Agent (status completed, or no id)
#     is not. A watch that is open (the Mind watch tool, or `mind-checkin watch` printing "watch <id>: open") is recorded as a backstop with
#     its end time (the reply's until, else --until / until, else 24 h; a one-shot time watch ends at its target) and rep:1 when it is a time
#     watch with an every: target: only those are a backstop (owner rule 2026-12-07; DESIGN.md WB4). "relay: not live" records
#     it as not live and says so: it counts once `mind-checkin wait <id>` runs in the background. `mind-checkin watches` (or its "no open
#     watches") replaces the backstops with what the Mind says is open (a watch set before this hook existed counts for 2 h a listing);
#     unwatch removes one. A subagent's call (agent_id) only ever gets the LAUNCH FAILED context: it writes nothing.
#   - `wait-stop` (Stop, only when signed in: some origins/*/refresh): launches in the last 24 h that came after the last ask, and no live
#     repeating backstop: {"decision":"block"} once, naming the installed mind-checkin, and the
#     ask is recorded so the same launches are never asked about again. stop_hook_active, a hook_event_name other than Stop (SubagentStop),
#     or an agent_id: nothing.
#   - FF5 fill gate (owner 2026-12-09, rule of 2026-12-23; on by default; DESIGN.md FF5): `wait-post` also records get_build_capacity (type capacity: free = its freeJobSlots, else
#     slotsTotal - slotsBusy, else the sum of its buildCapacity numbers, which is only the caller's own next jobs; plus takeable = takeableSlots and ready =
#     poolShares.you.queuedStartable when the reply has both) and add_backlog (type queued); request_work/request_test_run/request_experiment launches count as queued.
#     `wait-stop` on a lead (a live repeating watch, and a get_build_capacity read or an add_backlog in the ledger; a request_* launch alone is not a lead) blocks,
#     at most once per 25 min: with no read in the last 60 min (asked at most once per 60 min); else when takeable >= 2 and ready plus the jobs queued after that
#     read is lower than takeable; a read without those two numbers (old server): when free > 0 and nothing was queued since. A FILL line (a last message line
#     starting "FILL: " or "**FILL: ", recorded as type fill, also on a stop_hook_active turn) holds for 60 min against the last two. A fresh (under 70 min)
#     lead-tick verdict file (${MIND_FILL_VERDICT:-~/.claude/lead-tick/fill-verdict.json}) also passes it, when every entry of its "goals" is "fed", or "blocked"
#     with a non-empty "reason"; a missing, stale, malformed or otherwise-failing file changes nothing.
_wlib='
function ld(s){CUR=s;return load(s)}
function rv(key,  k){k=find(key);if(k<=0)return "";return substr(CUR,MS[k],ME[k]-MS[k]+1)}
function hexv(h,  i,v,c){v=0;h=tolower(h);for(i=1;i<=4;i++){c=index("0123456789abcdef",substr(h,i,1));if(!c)return -1;v=v*16+c-1}return v}
function jdec(r,  o,p,c,v){if(substr(r,1,1)!="\"")return r
  r=substr(r,2,length(r)-2);if(length(r)>65536)r=substr(r,1,65536);o=""
  while((p=index(r,"\\"))>0){c=substr(r,p+1,1);o=o substr(r,1,p-1)
    if(c=="n")o=o "\n";else if(c=="t"||c=="r"||c=="b"||c=="f")o=o " "
    else if(c=="u"){v=hexv(substr(r,p+2,4));o=o ((v>=32&&v<127)?sprintf("%c",v):"?");r=substr(r,p+6);continue}
    else o=o c
    r=substr(r,p+2)}
  return o r}
function clean(s,n){gsub(/"/,"\047",s);gsub(/\\/,"/",s);gsub(/[^ -~]/," ",s);gsub(/  +/," ",s);sub(/^ /,"",s);if(length(s)>n)s=substr(s,1,n) "...";return s}
function grab(r,re,  m){if(!match(r,re))return "";m=substr(r,RSTART,RLENGTH);sub(/.*"/,"",m);return m}
function allids(r,keys,  re,m,o,n){re=BQ keys BQ " *: *" BQ "[A-Za-z0-9_-]+";o="";n=0
  while(match(r,re)){m=substr(r,RSTART,RLENGTH);sub(/.*"/,"",m);r=substr(r,RSTART+RLENGTH)
    if(length(m)<=100&&!index(" " o " "," " m " ")){o=o (o==""?"":" ") m;if(++n>=10)break}}
  return o}
function strend(t,  i,c){i=2;while(i<=length(t)){c=substr(t,i,1);if(c=="\\")i+=2;else if(c=="\"")return i;else i++}return 0}
function snip(r,  t,e){if(match(r,/"text" *: *"/)){t=substr(substr(r,RSTART+RLENGTH-1),1,2000);e=strend(t);if(e)return clean(jdec(substr(t,1,e)),300)}
  if(substr(r,1,1)=="\"")return clean(jdec(r),300);return clean(r,300)}
function iso2ep(s,  y,mo,d,h,mi,se,z,off,yy,era,yoe,doy){
  if(s !~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]/)return 0
  y=substr(s,1,4)+0;mo=substr(s,6,2)+0;d=substr(s,9,2)+0;h=substr(s,12,2)+0;mi=substr(s,15,2)+0;se=0;z=substr(s,17)
  if(z ~ /^:[0-9][0-9]/){se=substr(z,2,2)+0;z=substr(z,4)}
  sub(/^\.[0-9]+/,"",z);off=0
  if(z ~ /^[+-][0-9][0-9]:?[0-9][0-9]$/){off=(substr(z,2,2)*3600+substr(z,length(z)-1,2)*60)*(substr(z,1,1)=="-"?-1:1)}
  else if(z!=""&&z!="Z"&&z!="z")return 0
  if(mo<1||mo>12||d<1||d>31)return 0
  yy=y-(mo<=2);era=int(yy/400);yoe=yy-era*400;doy=int((153*(mo>2?mo-3:mo+9)+2)/5)+d-1
  return (era*146097+yoe*365+int(yoe/4)-int(yoe/100)+doy-719468)*86400+h*3600+mi*60+se-off}
function dur(u,  m){if(u !~ /^[0-9]+[smhd]$/||length(u)>7)return -1;m=substr(u,length(u),1);return (u+0)*(m=="s"?1:(m=="m"?60:(m=="h"?3600:86400)))}
function wend(rep,u,kind,target,  x,y){x=iso2ep(rep)
  if(x<=0){x=dur(u);if(x>=0)x=NOW+x;else{x=iso2ep(u);if(x<=0)x=NOW+86400}}
  if(kind=="time"){y=iso2ep(target);if(y>0&&y<x)x=y}
  return x}
function bs(w,u,live,tg,rep){printf "L {\"at\":%.0f,\"type\":\"backstop\",\"until\":%.0f,\"wid\":\"%s\",\"live\":%d,\"rep\":%d,\"target\":\"%s\"}\n",NOW,u,w,live,rep,clean(tg,80)}
function isrep(k,t){return (tolower(k)=="time"&&tolower(t) ~ /^every:[0-9]+[mh]$/)}
function isshort(k,t,  n,u){t=tolower(t);if(tolower(k)!="time"||t !~ /^every:[0-9]+[mh]$/)return 0;u=substr(t,length(t),1);n=substr(t,7,length(t)-7)+0;if(u=="h")n*=60;return n<60}
function nudge(k,t){return isshort(k,t)?"Owner standard: routine check-ins every:60m; a job, pr or decision watch already wakes you at once.":""}
function rec1(ty,w){printf "L {\"at\":%.0f,\"type\":\"%s\",\"wid\":\"%s\"}\n",NOW,ty,w}
function agchk(r,  x){sub(/^[ \t\n\r]+/,"",r);if(substr(r,1,1)!="{")return 0;ld(r);if(!members(1))return 0
  x=rv("error");if(x!=""&&x!="null"&&x!="false"&&x!="\"\"")AGERR=1
  x=rv("isError");if(x=="")x=rv("is_error");if(x=="true")AGERR=1
  x=jdec(rv("agentId"));if(x=="")x=jdec(rv("agent_id"))
  if(x ~ /^[A-Za-z0-9_-]+$/&&length(x)<=100)AGID=x
  return 1}
function lnum(l,k,  m){if(!match(l,"\"" k "\":[0-9]+"))return 0;m=substr(l,RSTART,RLENGTH);sub(/.*:/,"",m);return m+0}
function lstr(l,k,  m){if(!match(l,"\"" k "\":\"[^\"]*\""))return "";m=substr(l,RSTART,RLENGTH);sub(/^"[^"]*":"/,"",m);return substr(m,1,length(m)-1)}
function vok(  f,l,t,k,at,age,G,n,i,s0,e,ok,st,rs,O,OE,np,j){
  f=ENVIRON["VERDICT"];if(f=="")return 0
  t="";RS="\n";while((getline l < f)>0){t=t l "\n";if(length(t)>1048576){close(f);return 0}};close(f)
  if(t=="")return 0
  ld(t);i=ws(1);if(!members(i))return 0
  k=find("at");if(k<=0||C[MS[k]]!="\"")return 0
  at=iso2ep(jdec(rv("at")));if(at<=0)return 0
  age=NOW-at;if(age<0||age>=4200)return 0
  k=find("goals");if(k<=0||C[MS[k]]!="[")return 0
  G=rv("goals");ld(G);i=ws(2);np=0
  if(C[i]=="]")return 0
  while(i<=NC){e=skipval(i);if(!e)return 0;np++;O[np]=substr(G,i,e-i);i=ws(e)
    if(C[i]==","){i=ws(i+1);continue}
    if(C[i]=="]")break
    return 0}
  for(j=1;j<=np;j++){ld(O[j]);if(!members(1))return 0
    k=find("goalId");if(k<=0||C[MS[k]]!="\"")return 0
    if(length(jdec(rv("goalId")))==0)return 0
    st=jdec(rv("status"))
    if(st=="fed")continue
    if(st!="blocked")return 0
    rs=jdec(rv("reason"));if(rv("reason")==""||substr(rv("reason"),1,1)!="\""||rs ~ /^[ \t\n\r]*$/)return 0}
  return 1}
# Only emit validated GitHub coordinates. A PR URL counts only as a whole token on the last
# output line of `gh pr create`. Pushed branches are resolved on their own, from the
# "To <url>" and "src -> dst" lines of git push, never from a URL seen elsewhere.
function recordprs(out,  a,line,n,i,T,L,nl,last,rp,br,seen,np,m){
  if(cmd ~ /(^|[;&|\n])[ \t]*gh[ \t]+pr[ \t]+create([ \t\n;&|]|$)/){
    nl=split(out,L,"\n");last=""
    for(i=nl;i>=1;i--)if(L[i] !~ /^[ \t\r]*$/){last=L[i];break}
    n=split(last,T,/[ \t\r]+/)
    for(i=1;i<=n;i++)if(T[i] ~ /^https:\/\/github\.com\/[A-Za-z0-9_-]+\/[A-Za-z0-9_.-]+\/pull\/[1-9][0-9]*$/){
      split(tolower(T[i]),a,"/")
      printf "L {\"at\":%.0f,\"type\":\"pr\",\"repo\":\"%s/%s\",\"number\":%s}\n",NOW,a[4],a[5],a[7]}}
  if(cmd !~ /(^|[;&|\n])[ \t]*git[ \t]+push([ \t\n;&|]|$)/)return
  nl=split(out,L,"\n");rp="";np=0
  for(i=1;i<=nl;i++){line=L[i];sub(/\r$/,"",line)
    if(line ~ /^To /){rp=""
      if(match(line,/github\.com[:\/][A-Za-z0-9_-]+\/[A-Za-z0-9_.-]+/)){
        m=substr(line,RSTART+11,RLENGTH-11);sub(/\.git$/,"",m);rp=tolower(m)}
      continue}
    if(rp==""||line !~ /^ [ +*=-] /||line ~ /\[new tag\]/)continue
    if(!match(line,/ -> [^ \t]+/))continue
    br=substr(line,RSTART+4,RLENGTH-4);sub(/^refs\/heads\//,"",br)
    if(br !~ /^[A-Za-z0-9_.\/+-]+$/||br ~ /^-/||br ~ /\.\./)continue
    if((rp " " br) in seen||np>=10)continue
    seen[rp " " br]=1;np++;print "P " rp " " br}}
function fillsaid(){return jdec(rv("last_assistant_message")) ~ /(^|\n)[ \t]*(\*\*)?FILL(:|\*\*:|:\*\*) /}
function stop(  w429,cron,f,l,ty,at,w,u,n,cnt,i,names,LA,LI,BU,BL,KU,KR,WS,mc,cat,cfree,cnew,ctake,cready,since,IDS,qat,fat,vat,fn,rn,lead,curfill,tl,why,ask,bat,repo,num,key,prs,asked){
  if(ev!=""&&ev!="Stop")exit
  if(sa!=""||sid=="")exit
  f=ENVIRON["WAITS"] "/" sid ".jsonl";n=0
  # The turn that answers a block is never blocked again, but its FILL line must be kept: it holds for 60 min.
  if(rv("stop_hook_active")=="true"){if(fillsaid()&&(getline l < f)>0)printf "L {\"at\":%.0f,\"type\":\"fill\"}\n",NOW;exit}
  RS="\n"
  while((getline l < f)>0){ty=lstr(l,"type")
    if(ty=="pr"||ty=="prnudged"){
      repo=lstr(l,"repo");num=lnum(l,"number")
      if(repo !~ /^[a-z0-9_-]+\/[a-z0-9_.-]+$/||num<1||num>2147483647)continue
      key=repo " " sprintf("%.0f",num)
      if(ty=="pr")prs[key]=1;else asked[key]=1
      continue}
    at=lnum(l,"at");if(at<NOW-604800)continue
    w=lstr(l,"wid")
    if(ty=="capacity"){if(at>=cat){cat=at;cfree=lnum(l,"free");since=0;cnew=(l ~ /"takeable":[0-9]/ && l ~ /"ready":[0-9]/);ctake=lnum(l,"takeable");cready=lnum(l,"ready")}}
    else if(ty=="queued"){if(at>qat)qat=at;if(at>bat)bat=at;since++}
    else if(ty=="fill"){if(at>fat)fat=at}
    else if(ty=="verdictfill"){if(at>vat)vat=at}
    else if(ty=="fillnudged"){if(at>fn)fn=at;if(index(l,"\"ask\":\"read\"")&&at>rn)rn=at}
    else if(ty=="launch"){tl=lstr(l,"tool");if(tl=="request_work"||tl=="request_test_run"||tl=="request_experiment"){if(at>qat)qat=at;since+=split(lstr(l,"id"),IDS," ")}
      if(at>NOW-86400){n++;LA[n]=at;LI[n]=lstr(l,"id") " (" lstr(l,"desc") ")"}}
    else if(ty=="backstop"){u=lnum(l,"until");if(w=="")w="#" at;if(KU[w]>u)u=KU[w];KU[w]=u;BU[w]=u;BL[w]=(lnum(l,"live")||(w in WS));if(lnum(l,"rep"))KR[w]=1}
    else if(ty=="waiter"){WS[w]=1;if(w in BU)BL[w]=1}
    else if(ty=="unwatch"){if(w in BU)delete BU[w]}
    else if(ty=="clear"){for(w in BU)delete BU[w]}
    else if(ty=="watch429"){if(at>w429)w429=at}
    else if(ty=="cron")cron=1
    else if(ty=="nudged")n=0}
  close(f)
  for(key in prs)if(!(key in asked))print "Q " key
  if(!ENVIRON["SIGNED_IN"])exit
  for(w in BU)if(BU[w]>NOW&&BL[w]&&KR[w])lead=1
  if(lead){
    # FF5 (NB, owner 2026-12-09, rule of 2026-12-23): a lead on watch ticks reads get_build_capacity and, while more slots can take a job
    # than it has ready, queues work or writes a FILL: line.
    # Only a session that has read get_build_capacity or called add_backlog is a lead; asked at most once per 25 min. A request_work /
    # request_test_run / request_experiment launch alone does not make a lead: the wait backstop makes every launcher hold a repeating
    # watch, so counting launches would gate every session that waits on a job. After a capacity read such a launch counts as queued.
    if(!(cat>0||bat>0))exit
    curfill=fillsaid()
    if(curfill)printf "L {\"at\":%.0f,\"type\":\"fill\"}\n",NOW
    if(fn>0&&NOW-fn<1500)exit
    why="";ask=""
    if(cat==0||NOW-cat>=3600){
      if(rn>0&&NOW-rn<3600)exit
      why="you have not called get_build_capacity in the last 60 minutes (one per watch tick)";ask=",\"ask\":\"read\""}
    else if(curfill||(fat>0&&NOW-fat<3600)||(vat>0&&vat>=cat))exit
    else if(cnew){since+=cready
      if(ctake>=2&&since<ctake)why=ctake " slots can take a job, " since " of your jobs " (since==1?"is":"are") " ready"}
    else if(cfree>0&&qat<cat)why="get_build_capacity showed " cfree " free build slot(s) and you queued nothing since"
    if(why=="")exit
    if(vok()){printf "L {\"at\":%.0f,\"type\":\"verdictfill\"}\n",NOW;exit}
    printf "L {\"at\":%.0f,\"type\":\"fillnudged\"%s}\n",NOW,ask
    print "B FILL GATE: " why ". Owner rule 2026-12-09: on every watch tick call get_build_capacity; queue every needed item you know of (review fixes, audit gaps, next steps with after: [parent job]), or write one line FILL: <why nothing needed is left>. Never filler. Do that before ending the turn."
    exit}
  if(cron)exit # a session cron is a backstop too (a 429 on a new watch changes nothing)
  cnt=0;names=""
  for(i=1;i<=n;i++){cnt++;if(cnt<=8)names=names (names==""?"":", ") LI[i]}
  if(!cnt)exit
  printf "L {\"at\":%.0f,\"type\":\"nudged\"}\n",NOW
  mc=clean(ENVIRON["MC"],300);if(mc=="")mc="mind-checkin"
  if(w429>0){print "B BACKSTOP NEEDED: the watch call answered HTTP 429 (too many watches), you launched " cnt " thing(s) in the last 24 h, and no repeating time watch is live and no session cron exists: " clean(names,600) ". Remove a spent watch with " mc " unwatch <watchId> (list them with " mc " watches; one left by a session that has ended: " mc " unwatch <watchId> --force), then set ONE backstop: " mc " watch time every:60m --until <longest wait> (or the Mind watch tool, kind time, target every:60m), or create a session cron (CronCreate). If nothing is awaited any more, say so and end the turn. This is asked once for these launches.";exit}
  print "B BACKSTOP NEEDED: you launched " cnt " thing(s) in the last 24 h and no repeating time watch is live (a job, pr or one-shot watch is not a backstop): " clean(names,600) ". Before ending the turn, set ONE backstop (owner rule 2026-12-07): " mc " watch time every:60m --until <longest wait> --note \047check <ids> are alive\047 (or the Mind watch tool, kind time, target every:60m). On each tick, check that every awaited item is still running or done (ListAgents, get_job, gh run list), not only whether a result arrived. If nothing is awaited any more, say so and end the turn. This is asked once for these launches."
  exit}
BEGIN{RS="\001";BQ="\\\\*\"";P="mcp__plugin_mind-plugin_mind__";cr="";mc=clean(ENVIRON["MC"],300);if(mc=="")mc="mind-checkin"}
NR==1{s=$0}
END{if(NR!=1)exit;NOW=ENVIRON["NOW"]+0
  ld(s);if(!members(ws(1)))exit
  ev=jdec(rv("hook_event_name"));sid=jdec(rv("session_id"));sa=rv("agent_id")
  if(sid !~ /^[A-Za-z0-9_-]+$/||length(sid)>100)sid=""
  rec=(sid!=""&&sa=="");if(rec)print "S " sid
  if(ENVIRON["MODE"]=="wait-stop")stop()
  if(ev!=""&&ev!="PostToolUse")exit
  cwd=jdec(rv("cwd"));t=jdec(rv("tool_name"));ti=rv("tool_input");tr=rv("tool_response")
  if(substr(tr,1,1)=="\""){x=jdec(tr);if(x ~ /^[ \t\n\r]*[{[]/)tr=x}
  err=0;status="";so=""
  if(substr(tr,1,1)=="{"){ld(tr);if(members(1)){x=rv("error");if(x!=""&&x!="null"&&x!="false"&&x!="\"\"")err=1
      x=rv("isError");if(x=="")x=rv("is_error");if(x=="true")err=1
      status=jdec(rv("status"));so=jdec(rv("stdout"));se=jdec(rv("stderr"))}}
  if(tr ~ /"is_?[Ee]rror" *: *true/)err=1
  desc="";cmd="";rib="";wu="";wk="";wt="";wwid=""
  if(substr(ti,1,1)=="{"){ld(ti);if(members(1)){desc=jdec(rv("description"));if(desc=="")desc=jdec(rv("benefit"));if(desc=="")desc=jdec(rv("text"))
      cmd=jdec(rv("command"));rib=rv("run_in_background");wu=jdec(rv("until"));wk=jdec(rv("kind"));wt=jdec(rv("target"));wwid=jdec(rv("watchId"))}}
  short=t;sub(/^mcp__plugin_mind-plugin_mind__/,"",short)
  if(t=="Agent"||t=="Task"||t==P "request_work"||t==P "request_test_run"||t==P "request_experiment"){
    ag=(t=="Agent"||t=="Task")
    # An Agent answer counts only by its own top-level keys (or those of a first content block that is itself a JSON object), never by
    # the words of a report: a foreground result may quote {"error": ...} or a jobId in its prose.
    if(ag){AGID="";AGERR=0;agchk(tr)
      if(AGID==""&&!AGERR&&match(tr,/"text" *: *"/)){x=substr(substr(tr,RSTART+RLENGTH-1),1,65536);e=strend(x);if(e)agchk(jdec(substr(x,1,e)))}
      ids=AGID;if(AGERR)err=1}
    else ids=allids(tr,"(jobId|job_id)")
    fail=err
    if(!fail&&!ag&&ids=="")fail=1
    if(fail){print "C LAUNCH FAILED (" clean(short,60) "): " snip(tr) " -- Nothing is running and nothing will ever notify you about it. Do NOT wait on it. Fix the cause and launch again now, or tell the user it did not start.";exit}
    if(ag&&status=="completed")exit
    if(ids==""||!rec)exit
    printf "L {\"at\":%.0f,\"type\":\"launch\",\"tool\":\"%s\",\"id\":\"%s\",\"desc\":\"%s\"}\n",NOW,clean(short,60),ids,clean(desc,80)
    exit}
  if(t==P "watch"){
    if(err&&index(tr,"HTTP 429")){if(rec)rec1("watch429","");print "C WATCH LIMIT: the Mind watch call answered HTTP 429 (too many watches). Remove a spent watch with " mc " unwatch <watchId> (list them with " mc " watches; one left by a session that has ended: " mc " unwatch <watchId> --force) and set the watch again; an open repeating time watch or a session cron already holds this wait.";exit}
    if(err){print "C BACKSTOP NOT SET: the Mind watch call failed: " snip(tr) " -- No watch holds this wait. Fix the cause and set the watch again before you end the turn.";exit}
    if(match(tr,BQ "state" BQ " *: *" BQ "fired"))exit
    w=grab(tr,BQ "watchId" BQ " *: *" BQ "[A-Za-z0-9_-]+")
    if(w==""||length(w)>64||!rec)exit
    bs(w,wend(grab(tr,BQ "until" BQ " *: *" BQ "[0-9TZtz:.+-]+"),wu,wk,wt),1,wk " " wt,isrep(wk,wt))
    if(nudge(wk,wt)!="")print "C " nudge(wk,wt)
    exit}
  if(t==P "get_build_capacity"){
    if(err||!rec)exit
    x=tr;f=0;k=0
    if(match(x,BQ "freeJobSlots" BQ " *: *[0-9]+")){m=substr(x,RSTART,RLENGTH);sub(/.*: */,"",m);f=m+0;k=1}
    else if(match(x,BQ "slotsTotal" BQ " *: *[0-9]+")){m=substr(x,RSTART,RLENGTH);sub(/.*: */,"",m);st=m+0
      if(match(x,BQ "slotsBusy" BQ " *: *[0-9]+")){m=substr(x,RSTART,RLENGTH);sub(/.*: */,"",m);f=st-m;if(f<0)f=0;k=1}}
    if(!k)while(match(x,BQ "buildCapacity" BQ " *: *[0-9]+")){m=substr(x,RSTART,RLENGTH);x=substr(x,RSTART+RLENGTH);sub(/.*: */,"",m);f+=m;k++}
    # takeableSlots (the top-level one comes before pcs[]) and poolShares.you.queuedStartable: both or neither (an old reply has none).
    nums="";tk=""
    if(match(tr,BQ "takeableSlots" BQ " *: *[0-9]+")){tk=substr(tr,RSTART,RLENGTH);sub(/.*: */,"",tk)}
    if(tk!=""&&match(tr,BQ "you" BQ " *: *[{]")){x=substr(tr,RSTART+RLENGTH)
      if(match(x,BQ "queuedStartable" BQ " *: *[0-9]+")){m=substr(x,RSTART,RLENGTH);sub(/.*: */,"",m);nums=sprintf(",\"takeable\":%d,\"ready\":%d",tk,m)}}
    if(k)printf "L {\"at\":%.0f,\"type\":\"capacity\",\"free\":%d%s}\n",NOW,f,nums
    exit}
  if(t==P "add_backlog"){if(!err&&rec)printf "L {\"at\":%.0f,\"type\":\"queued\"}\n",NOW;exit}
  if(t==P "unwatch"){if(rec&&!err&&wwid ~ /^[A-Za-z0-9_-]+$/&&length(wwid)<=64)rec1("unwatch",wwid);exit}
  if(t==cr "CronCreate"){if(rec&&!err)rec1("cron","");exit}
  if(t!="Bash"||!rec)exit
  if(!err&&cmd ~ /(^|[;&|\n])[ \t]*(gh[ \t]+pr[ \t]+create|git[ \t]+push)([ \t\n;&|]|$)/)
    recordprs(substr(tr,1,1)=="\"" ? jdec(tr) : so "\n" se)
  c=cmd;gsub(/["\047\\]/,"",c);gsub(/[\t\n\r]/," ",c)
  if(match(c,/mind-checkin[A-Za-z0-9_.\/~-]*[ ]+watch([^A-Za-z0-9_-]|$)/)){
    rest=substr(c,RSTART+RLENGTH);if(match(rest,/[;&|)<>`]/))rest=substr(rest,1,RSTART-1)
    n=split(rest,A," ");un=""
    for(i=1;i<=n;i++){if(A[i]=="--until"&&i<n)un=A[i+1];else if(index(A[i],"--until=")==1)un=substr(A[i],9)}
    if(!match(so,/watch [A-Za-z0-9_-]+: open/)){if(index(tr,"HTTP 429")){rec1("watch429","");print "C WATCH LIMIT: the watch call answered HTTP 429 (too many watches). Remove a spent watch with " mc " unwatch <watchId> (list them with " mc " watches; one left by a session that has ended: " mc " unwatch <watchId> --force) and set the watch again; an open repeating time watch or a session cron already holds this wait."};exit}
    if(err)exit
    w=substr(so,RSTART+6,RLENGTH-12);if(length(w)>64)exit
    live=(index(so,"relay: not live")?0:1)
    bs(w,wend("",un,A[1],A[2]),live,A[1] " " A[2],isrep(A[1],A[2]))
    if(!live)print "C BACKSTOP NOT LIVE: watch " w " is set, but the relay is not live here, so it cannot wake this session by itself. Run the wait command the watch printed (" mc " wait " w ") in the background now (Bash run_in_background); until then nothing holds this wait." (nudge(A[1],A[2])!="" ? " " nudge(A[1],A[2]) : "")
    else if(nudge(A[1],A[2])!="")print "C " nudge(A[1],A[2])
    exit}
  if(err)exit
  if(match(c,/mind-checkin[A-Za-z0-9_.\/~-]*[ ]+unwatch[ ]+[A-Za-z0-9_-]+/)){w=substr(c,RSTART,RLENGTH);sub(/.* /,"",w);if(length(w)<=64)rec1("unwatch",w);exit}
  if(match(c,/mind-checkin[A-Za-z0-9_.\/~-]*[ ]+wait[ ]+[A-Za-z0-9_-]+/)){w=substr(c,RSTART,RLENGTH);sub(/.* /,"",w);if(rib=="true"&&length(w)<=64)rec1("waiter",w);exit}
  if(match(c,/mind-checkin[A-Za-z0-9_.\/~-]*[ ]+watches([^A-Za-z0-9_-]|$)/)){
    if(!index(so,"no open watches")&&!match(so,/watch [A-Za-z0-9_-]+: /))exit
    printf "L {\"at\":%.0f,\"type\":\"clear\"}\n",NOW
    x=so;k=0
    while(match(x,/watch [A-Za-z0-9_-]+: open/)){w=substr(x,RSTART+6,RLENGTH-12);x=substr(x,RSTART+RLENGTH);if(length(w)<=64)bs(w,NOW+7200,1,"open, from mind-checkin watches",0);if(++k>=20)break}
    exit}
}'
# C4: one aliased query covers the exact PRs, even across repositories.
# gh formats its own output with --template. Never act on partial data from a failed call.
check_prs() {
  _query=$(printf '%s\n' "$_w" | awk '/^Q /{
    split($2,r,"/")
    printf "p%d:repository(owner:\"%s\",name:\"%s\"){pullRequest(number:%s){repository{nameWithOwner} number state isDraft autoMergeRequest{enabledAt} mergeable labels(first:100){nodes{name}}}} ",NR,r[1],r[2],$3
  }')
  [ -n "$_query" ] || return
  _rows=$(GH_PROMPT_DISABLED=1 gh api graphql -f "query=query { $_query }" --template '{{range $k, $v := .data}}{{with $v.pullRequest}}{{.repository.nameWithOwner}}{{"\t"}}{{.number}}{{"\t"}}{{.state}}{{"\t"}}{{.isDraft}}{{"\t"}}{{if .autoMergeRequest}}true{{else}}false{{end}}{{"\t"}}{{.mergeable}}{{"\t"}}{{range .labels.nodes}}{{.name}}{{"\u0001"}}{{end}}{{"\n"}}{{end}}{{end}}' </dev/null) || return
  # Only a handoff naming this session's id (or its Claude-Session URL) counts; if none does, there is no handoff.
  _latest=
  if [ -n "$_sid" ]; then
    for _file in "${MIND_HANDOFF_DIR:-$HOME/.claude/handoffs}"/*; do
      [ -f "$_file" ] && grep -F -q -- "$_sid" "$_file" 2>/dev/null || continue
      if [ -z "$_latest" ] || [ "$_file" -nt "$_latest" ]; then _latest=$_file; fi
    done
  fi
  printf '%s\n' "$_w" "$_rows" | LC_ALL=C NOW=$now HANDOFF=$_latest awk -F '\t' '
    BEGIN{f=ENVIRON["HANDOFF"]
      if(f!=""){while((getline line < f)>0)while(match(line,/#[0-9]+/)){
        named[substr(line,RSTART,RLENGTH)]=1;line=substr(line,RSTART+RLENGTH)}
        close(f)}}
    function held(l,  n,i,t){n=split(tolower(l),t,"\001");for(i=1;i<=n;i++)if(t[i]=="parked"||t[i]=="do-not-merge"||t[i]=="hold")return 1;return 0}
    /^Q /{split($0,a," ");wanted[a[2],a[3]]=1;next}
    NF==7 && $3=="OPEN" && $4=="false" && ($5=="false"||$6=="CONFLICTING"){
      repo=tolower($1)
      if(!wanted[repo,$2]||named["#" $2]||held($7))next
      delete wanted[repo,$2]
      names=names " " repo "#" $2
      printf "L {\"at\":%s,\"type\":\"prnudged\",\"repo\":\"%s\",\"number\":%s}\n",ENVIRON["NOW"],repo,$2}
    END{if(names!="")print "B Review" names " before stopping. Resolve any conflicts and turn on auto-merge, or name each PR by number (#n) in the newest handoff."}'
}
if [ "$mode" = wait-post ] || [ "$mode" = wait-stop ]; then
  waits=${MIND_WAITS_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/waits}
  input=$(head -c 2097153) || exit 0
  # Bash: only mind-checkin, PR creation and pushes matter, so every other command skips the scan (no fork before this line).
  if [ "$mode" = wait-post ]; then
    case $input in *'"tool_name":"Bash"'*|*'"tool_name": "Bash"'*) case $input in *mind-checkin*|*gh*pr*create*|*git*push*) ;; *) exit 0 ;; esac ;; esac
  else
    # Only the watch and fill checks require a Mind sign-in.
    _si=; for _od in "$dir"/origins/*/; do [ -s "$_od/refresh" ] && _si=1; done
  fi
  [ "$(printf '%s' "$input" | wc -c)" -le 2097152 ] || exit 0 # over 2 MB: no launch or watch answer is that big
  now=$(date +%s); case $now in ''|*[!0-9]*) exit 0 ;; esac
  # The command the Stop reason names: the installed mind-checkin (single-quoted, so a home folder with a space still works), else the bare name.
  _mc="'$(printf '%s' "$bin/mind-checkin" | tr -d "\"\\\\'")'"; [ -f "$bin/mind-checkin" ] && _mc="sh '$(printf '%s' "$bin/mind-checkin" | tr -d "\"\\\\'")'"
  _w=$(printf '%s' "$input" | NOW=$now SIGNED_IN=${_si:-} WAITS=$waits VERDICT=${MIND_FILL_VERDICT-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/lead-tick/fill-verdict.json} MODE=$mode MC=$_mc LC_ALL=C awk "$_lib$_wlib" 2>/dev/null) || _w=
  [ -n "$_w" ] || exit 0
  _sid=$(printf '%s\n' "$_w" | sed -n 's/^S //p' | head -n 1)
  case $_sid in ''|*[!A-Za-z0-9_-]*) _sid= ;; esac
  _nl='
'
  case $_w in
    *"${_nl}P "*)
      _pr=$(printf '%s\n' "$_w" | sed -n 's/^P //p' | while read -r _repo _branch; do
        [ -n "$_repo" ] && [ -n "$_branch" ] || continue
        _url=$(GH_PROMPT_DISABLED=1 gh pr view "$_branch" --repo "$_repo" --json url --template '{{.url}}' </dev/null 2>/dev/null) || continue
        printf '%s\n' "$_url" | LC_ALL=C awk -F/ -v now="$now" '
          /^https:\/\/github\.com\/[A-Za-z0-9_-]+\/[A-Za-z0-9_.-]+\/pull\/[1-9][0-9]*$/{
            printf "L {\"at\":%s,\"type\":\"pr\",\"repo\":\"%s/%s\",\"number\":%s}\n",now,tolower($4),tolower($5),$7}'
      done)
      _w="$_w
$_pr" ;;
    *"${_nl}Q "*) _w="$_w
$(check_prs)" ;;
  esac
  if [ -n "$_sid" ] && printf '%s\n' "$_w" | grep -q '^L ' && mkdir -p "$waits" 2>/dev/null; then
    _f="$waits/$_sid.jsonl"
    printf '%s\n' "$_w" | sed -n 's/^L //p' >> "$_f"
    _n=$(wc -l < "$_f" 2>/dev/null | tr -d ' '); case $_n in ''|*[!0-9]*) _n=0 ;; esac
    if [ "$_n" -gt 600 ]; then
      # Keep one entry per PR for the lifetime of this session, including
      # reminders older than the rolling window of watch events.
      awk -v cutoff="$((_n - 300))" '
        /"type":"pr(nudged)?"/{
          key=substr($0,index($0,"\"repo\":"))
          if(!(key in pr)||/"type":"prnudged"/)pr[key]=$0
          next}
        NR>cutoff{print}
        END{for(key in pr)print pr[key]}' "$_f" > "$_f.tmp.$$" && mv -f "$_f.tmp.$$" "$_f"
      rm -f "$_f.tmp.$$"
    fi
    find "$waits" -type f -name '*.jsonl' -mtime +7 -exec rm -f {} + 2>/dev/null
  fi
  _c=$(printf '%s\n' "$_w" | sed -n 's/^C //p' | head -n 1)
  [ -z "$_c" ] || printf '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"%s"}}\n' "$_c" >&3
  _b=$(printf '%s\n' "$_w" | awk '/^B /{printf "%s%s",sep,substr($0,3);sep=" "}')
  [ -z "$_b" ] || printf '{"decision":"block","reason":"%s"}\n' "$_b" >&3
  exit 0
fi
# SJ1: `mind-tool` (PreToolUse on the Mind's own tools that take `session`) fills in `session: {name, id}` with the REAL Claude Code
# session, so a to-do / decision shows which session raised it, and withdraw / reveal can prove it. It answers
# {"hookSpecificOutput":{"hookEventName":"PreToolUse","updatedInput":<tool_input with session>}} on fd 3, with no permissionDecision (the
# person's own permission rules still apply). It copies nothing, never blocks and never fails a call: any doubt prints nothing, so the
# call goes through unchanged. POSIX sh + awk only (no jq, no node); the awk runs in the C locale, so it works in bytes.
if [ "$mode" = mind-tool ]; then
  # The tools whose input schema has `session: SESSION_ARG`. mcp/src/test/sessionHookDrift.test.ts fails when this list or the matcher in
  # hooks.json differs from the MCP registrations.
  MIND_SESSION_TOOLS="add_criterion add_mockup attach_decision_writeup close_item comment_on_criterion complete_todo decide_item edit_criterion edit_item mark_urgent propose_criterion_change propose_system_change propose_tree_change raise_decision remove_criterion report report_criterion_progress reveal_decision session_eta set_criterion_position set_required_roles submit_spec unwatch wait_for_decisions watch list_watches withdraw_decision withdraw_proposal"
  input=$(head -c 262145) || exit 0
  [ "$(printf '%s' "$input" | wc -c)" -le 262144 ] || exit 0 # over 256 KB
  # Stage A: the hook input's top-level session_id (a UUID), transcript_path and cwd, one per line; nothing for another tool.
  _a=$(printf '%s' "$input" | MIND_SESSION_TOOLS="$MIND_SESSION_TOOLS" LC_ALL=C awk "$_lib"'
BEGIN{RS="\001"}
NR==1{s=$0}
END{if(NR!=1)exit;load(s);if(!members(ws(1)))exit
  k=find("tool_name");if(k<=0)exit;t=strval(s,k)
  if(index(t,"mcp__plugin_mind-plugin_mind__")!=1)exit
  t=substr(t,31);if(index(" " ENVIRON["MIND_SESSION_TOOLS"] " "," " t " ")==0)exit
  k=find("session_id");if(k<=0)exit;sid=strval(s,k)
  if(sid !~ /^[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]-[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]-[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]-[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]-[0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]$/)exit
  tp="";k=find("transcript_path");if(k>0){BAD=0;tp=unesc(strval(s,k));if(BAD)tp=""}
  cwd="";k=find("cwd");if(k>0){BAD=0;cwd=unesc(strval(s,k));if(BAD)cwd=""}
  print tolower(sid);print tp;print cwd}') || exit 0
  [ -n "$_a" ] || exit 0
  { IFS= read -r sid; IFS= read -r tp; IFS= read -r cwd; } <<MIND_TOOL_EOF
$_a
MIND_TOOL_EOF
  # name_ok TEXT: 0 when TEXT is safe to send (no byte below 0x20 or 0x7f, no byte that UTF-8 never uses, at most 60 code points counted
  # by UTF-8 lead bytes, so never cut inside a sequence); prints it with " and \ escaped. Anything else: returns 1.
  name_ok() {
    [ -n "$1" ] || return 1
    _n1=$(printf '%s' "$1" | LC_ALL=C wc -c)
    _n2=$(printf '%s' "$1" | LC_ALL=C tr -d '\001-\037\177\300\301\370-\377' | LC_ALL=C wc -c)
    [ $_n1 -eq $_n2 ] || return 1
    _n3=$(printf '%s' "$1" | LC_ALL=C tr -d '\200-\277' | LC_ALL=C wc -c)
    [ $_n3 -le 60 ] || return 1
    printf '%s' "$1" | LC_ALL=C sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
  }
  # The name: the folder name (the hook's cwd), else "Claude Code session"; then the title when there is one.
  case $cwd in [A-Za-z]:\\*) cwd=$(printf '%s' "$cwd" | tr '\\' '/') ;; esac # a Windows cwd: its last folder, not the whole path
  base=${cwd%"${cwd##*[!/]}"}; base=${base##*/}
  base=$(printf '%s' "$base" | LC_ALL=C sed -e 's/^[ 	]*//' -e 's/[ 	]*$//')
  name=$(name_ok "$base") || name=
  [ -n "$name" ] || name="Claude Code session"
  # The title, RB1's order, read from the last 256 KB of the transcript only: the latest agent-name, else custom-title, else ai-title.
  case $tp in [A-Za-z]:*) tp=$(printf '%s' "$tp" | tr '\\' '/') ;; esac
  if [ "$(printf '%s' "${PM_SESSION_TITLE:-}" | tr 'A-Z' 'a-z')" != off ]; then
    case $tp in /*.jsonl|[A-Za-z]:/*.jsonl)
      if [ -f "$tp" ] && [ -r "$tp" ]; then
        _size=$(wc -c < "$tp" 2>/dev/null) || _size=0
        _cut=0; [ "$_size" -gt 262144 ] && _cut=1
        _t=$(tail -c 262144 "$tp" 2>/dev/null | MIND_CUT=$_cut LC_ALL=C awk "$_lib"'
function pick(ty,fld,  k,v){k=find("type");if(k<=0||strval($0,k)!=ty)return
  k=find(fld);if(k<=0)return;v=strval($0,k);BAD=0;v=unesc(v);if(BAD){T[ty]="\001";return}
  if(v !~ /[^ \t]/)return
  sub(/^[ \t]+/,"",v);sub(/[ \t]+$/,"",v);T[ty]=v}
NR==1&&ENVIRON["MIND_CUT"]=="1"{next}
index($0,"agent-name")||index($0,"custom-title")||index($0,"ai-title"){load($0);if(!members(ws(1)))next
  pick("agent-name","agentName");pick("custom-title","customTitle");pick("ai-title","aiTitle")}
END{v="";if(T["agent-name"]!="")v=T["agent-name"];else if(T["custom-title"]!="")v=T["custom-title"];else if(T["ai-title"]!="")v=T["ai-title"]
  if(v!="\001")print v}' 2>/dev/null) || _t=
        _t2=$(name_ok "$_t") && [ -n "$_t2" ] && name=$_t2
      fi ;;
    esac
  fi
  # Q1a: the session link. The plugin's .mcp.json sends no X-Mind-Session-Url header any more (a per-session header value changes the key
  # Claude Code stores the Mind sign-in under, so every Remote Control session had to sign in again), so the link is added here instead:
  # url https://claude.ai/code/<id> when CLAUDE_CODE_BRIDGE_SESSION_ID matches ^session_[A-Za-z0-9]{10,64}$ (checked in the C-locale awk
  # below), else no url. An agent's own session.url is kept.
  # Stage C: put the session in tool_input. Everything else in the input is copied byte for byte.
  _out=$(printf '%s' "$input" | MIND_NAME="$name" MIND_SID="$sid" MIND_BRIDGE="${CLAUDE_CODE_BRIDGE_SESSION_ID:-}" LC_ALL=C awk "$_lib"'
BEGIN{RS="\001"}
NR==1{s=$0}
END{if(NR!=1)exit;load(s);if(!members(ws(1)))exit
  k=find("tool_input");if(k<=0||C[MS[k]]!="{")exit
  ti=substr(s,MS[k],ME[k]-MS[k]+1)
  load(ti);if(!members(1))exit
  for(k=1;k<=MN;k++)if(keyesc(k))exit
  b=ENVIRON["MIND_BRIDGE"];r=substr(b,9);burl=""
  if(substr(b,1,8)=="session_"&&length(r)>=10&&length(r)<=64&&r !~ /[^A-Za-z0-9]/)burl=",\"url\":\"https://claude.ai/code/" b "\""
  new="{\"name\":\"" ENVIRON["MIND_NAME"] "\",\"id\":\"" ENVIRON["MIND_SID"] "\"" burl "}"
  k=find("session");if(k<0)exit
  if(k==0){ # none: right after the opening brace, with a comma only when the object has a member
    out=substr(ti,1,1) "\"session\":" new (MN>0?",":"") substr(ti,2)
  }else{
    v=substr(ti,MS[k],ME[k]-MS[k]+1);ms=MS[k];me=ME[k]
    if(substr(v,1,1)=="{"){ # an agent object: keep its name and url, set the real id
      load(v);if(!members(1))exit
      bad=0;for(j=1;j<=MN;j++)if(keyesc(j))bad=1
      if(!bad){a=find("name");u=find("url")
        if(a>0&&C[MS[a]]=="\""){
          nn=substr(v,MS[a],ME[a]-MS[a]+1)
          nw="{\"name\":" nn ",\"id\":\"" ENVIRON["MIND_SID"] "\""
          if(u>0){uv=substr(v,MS[u],ME[u]-MS[u]+1);if(uv=="null"||substr(uv,1,1)=="\"")nw=nw ",\"url\":" uv}else nw=nw burl
          new=nw "}"}}}
    out=substr(ti,1,ms-1) new substr(ti,me+1)}
  printf "{\"hookSpecificOutput\":{\"hookEventName\":\"PreToolUse\",\"updatedInput\":%s}}\n",out}' 2>/dev/null) || exit 0
  [ -n "$_out" ] && printf '%s\n' "$_out" >&3
  exit 0
fi
# Where the plugin's files are: its own root when Claude Code sets it (a Windows path becomes a Git Bash path), else beside this script.
if [ -n "${CLAUDE_PLUGIN_ROOT:-}" ]; then
  src="$CLAUDE_PLUGIN_ROOT/scripts"
  case $CLAUDE_PLUGIN_ROOT in *\\*) src=$(cygpath -u "$CLAUDE_PLUGIN_ROOT" 2>/dev/null)/scripts ;; esac
else
  src=${0%/*}
fi
FILES="mind-checkin mind-checkin-settings.awk mind-relay mind-launcher mind-checkin-hook.sh" # the hook last

have=; want=
[ -f "$bin/.plugin-gen" ] && read -r have < "$bin/.plugin-gen"
[ -f "$src/.files-gen" ] && read -r want < "$src/.files-gen"
want=${want:-0 0 0}

# PN1-PN3 (ALT-18059): a pinned plugin keeps bin at exactly the pinned commit. The active copy is the installed_plugins.json entry of
# mind-plugin@<m> whose installPath is this shim's CLAUDE_PLUGIN_ROOT (<config>/plugins/cache/<m>/mind-plugin/<ver>), for m in the two allow-listed
# marketplaces. It is pinned when known_marketplaces.json gives <m> a source.ref (or source.sha) of 40 hex and the entry's gitCommitSha equals it.
# bin/.pin = "<m> <sha40> <config dir>" is written here and removed only by `mind-checkin pin off`. While it exists only a shim whose active copy is
# pinned at the recorded commit (or at a newer one: a bigger gen, or the same gen and the same files) copies, and then whenever bin differs from its files, after each file has the
# git blob id the marketplace checkout names for that commit.
pin_norm() { case $1 in [A-Za-z]:/*) cygpath -u "$1" 2>/dev/null || printf '%s' "$1" ;; *) printf '%s' "$1" ;; esac; }
# pin_parse: 0 when CLAUDE_PLUGIN_ROOT has the shape of a Claude Code cache copy; sets PIN_RT, PIN_CFG, PIN_M.
pin_parse() {
  PIN_RT=; PIN_CFG=; PIN_M=
  [ -n "${CLAUDE_PLUGIN_ROOT:-}" ] || return 1
  _pr=$(printf '%s' "$CLAUDE_PLUGIN_ROOT" | tr '\\' '/'); _pr=$(pin_norm "$_pr")
  case $_pr in */plugins/cache/*/mind-plugin/*) ;; *) return 1 ;; esac
  _pt=${_pr##*/plugins/cache/}
  _pm=${_pt%%/*}
  case $_pm in project-mind|mind) ;; *) return 1 ;; esac
  _pv=${_pt#"$_pm"/mind-plugin/}
  case $_pv in ''|*/*|"$_pt") return 1 ;; esac
  PIN_RT=$_pr; PIN_CFG=${_pr%/plugins/cache/"$_pt"}; PIN_M=$_pm
  [ -n "$PIN_CFG" ]
}
# pin_eval: 0 and PIN_SHA set when the active copy is pinned.
pin_eval() {
  PIN_SHA=
  _pk="$PIN_CFG/plugins/known_marketplaces.json"; _pj="$PIN_CFG/plugins/installed_plugins.json"
  [ -f "$_pk" ] && [ -f "$_pj" ] && [ -f "$src/mind-checkin-settings.awk" ] || return 1
  grep -Eq '"(ref|sha)"[[:space:]]*:[[:space:]]*"[0-9a-f]{40}"' "$_pk" 2>/dev/null || return 1 # cheap: an unpinned marketplace has none
  _ref=$(MIND_MODE=pin MIND_PIN_KIND=market MIND_MARKET=$PIN_M awk -f "$src/mind-checkin-settings.awk" "$_pk" 2>/dev/null) || return 1
  case $_ref in ????????????????????????????????????????) ;; *) return 1 ;; esac
  case $_ref in *[!0-9a-f]*) return 1 ;; esac
  _ents=$(MIND_MODE=pin MIND_PIN_KIND=plugin MIND_MARKET=$PIN_M awk -f "$src/mind-checkin-settings.awk" "$_pj" 2>/dev/null) || return 1
  _tab=$(printf '\t'); _got=
  while IFS=$_tab read -r _ip _gs; do
    [ -n "$_ip" ] && [ "$(pin_norm "$_ip")" = "$PIN_RT" ] && { _got=$_gs; break; }
  done <<PINEOF
$_ents
PINEOF
  [ "$_got" = "$_ref" ] || return 1
  PIN_SHA=$_ref
}
# pin_blobs_ok SHA MKTDIR: each of the five files here has the blob id git names for SHA (local, no network). Sets PIN_BAD to the first that does not.
pin_blobs_ok() {
  PIN_BAD=
  for _f in $FILES; do
    _h=$(git hash-object --no-filters -- "$src/$_f" 2>/dev/null) || _h=
    _w=$(git -C "$2" rev-parse --verify -q "$1:plugins/mind-plugin/scripts/$_f" 2>/dev/null) || _w=
    [ -n "$_h" ] && [ "$_h" = "$_w" ] || { PIN_BAD=$_f; return 1; }
  done
  return 0
}
# pin_decide: PIN_MODE is '' (no pin recorded: the old newer-only rule), put (this shim's copy is the pin: copy when bin differs) or no (a pin is
# recorded and this is not its copy: never copy). PIN_NEW=1 when .pin must be (re)written. Run again under the lock.
pin_decide() {
  PIN_MODE=; PIN_NEW=
  if [ -f "$bin/.pin" ]; then
    _rm=; _rs=; _rc=
    read -r _rm _rs _rc < "$bin/.pin" || :
    PIN_MODE=no
    [ -n "$PIN_SHA" ] && [ "$PIN_M" = "$_rm" ] && [ "$PIN_CFG" = "$_rc" ] || return 0
    if [ "$PIN_SHA" = "$_rs" ]; then
      PIN_MODE=put
    else
      _hg=${have%% *}; _wg=${want%% *}
      case $_hg in ''|*[!0-9]*) return 0 ;; esac
      case $_wg in ''|*[!0-9]*) return 0 ;; esac
      # An older copy at another commit never moves the pin. An equal one does only with the same files (a pin moved over a commit that
      # did not touch them); like any move it is recorded only after pin_blobs_ok.
      [ "$_wg" -gt "$_hg" ] || [ "$have" = "$want" ] || return 0
      PIN_MODE=put; PIN_NEW=1
    fi
  elif [ -n "$PIN_SHA" ]; then
    PIN_MODE=put; PIN_NEW=1
  fi
  return 0
}
# pin_checked: 0 when this copy's last evaluation changed nothing and nothing it looked at has changed since. The stamp is one per plugin root (another
# copy's evaluation says nothing about this one), holds gens and .pin as they were, and must be newer than both JSON files. .pin's own mtime is not used.
pin_checked() {
  [ -f "$PIN_STAMP" ] || return 1
  _ck=; read -r _ck < "$PIN_STAMP" || :
  [ "$_ck" = "$PIN_KEY" ] || return 1
  for _jf in "$PIN_CFG/plugins/known_marketplaces.json" "$PIN_CFG/plugins/installed_plugins.json"; do
    [ ! -f "$_jf" ] || [ "$PIN_STAMP" -nt "$_jf" ] || return 1
  done
  return 0
}
PIN_SHA=; PIN_MODE=; PIN_NEW=; PIN_STAMP=; PIN_TMP=
if pin_parse; then
  _pe=
  [ "$have" = "$want" ] || _pe=1
  [ -f "$bin/.pin" ] || _pe=1
  [ "$mode" != session-start ] || _pe=1 # one evaluation per session, so a hand-edited bin file under an unchanged gen is put back
  for _f in mind-checkin mind-checkin-settings.awk mind-relay mind-launcher mind-checkin-hook.sh; do [ -f "$bin/$_f" ] || _pe=1; done
  if [ -f "$bin/.pin" ]; then
    _pl=; read -r _pl < "$bin/.pin" || :
    PIN_KEY="$have|$want|$_pl"
    _rk=$(printf '%s' "$PIN_RT" | cksum); PIN_STAMP="$bin/.pin-checked.${_rk%% *}"
    pin_checked || _pe=1
    # Created before the evaluation, so a JSON file written while it runs stays newer than the stamp.
    if [ -n "$_pe" ]; then
      PIN_TMP="$PIN_STAMP.tmp.$$"; printf '%s\n' "$PIN_KEY" > "$PIN_TMP" || { rm -f "$PIN_TMP"; PIN_TMP=; }
    fi
  fi
  [ -z "$_pe" ] || pin_eval || PIN_SHA=
fi
if [ -f "$bin/.pin" ] || [ -n "$PIN_SHA" ]; then pin_decide; fi

# PN17 (slice F): when bin/allowed_signers holds a key, an unpinned shim installs a cached plugin only if its signed release checks. The check is
# the one self-update runs (`release-verify` of the mind-checkin already in bin, never the cached copy's), with the keys already in bin.
rel_enforcing() { [ -f "$bin/allowed_signers" ] && grep -qv '^[[:space:]]*\(#\|$\)' "$bin/allowed_signers" 2>/dev/null; }
# rel_stage: copies the cached release into a private folder in bin (REL_DIR). The check and the copy both read that folder, so a cache that
# changes after the check (a marketplace update, another writer) never puts unchecked files into bin. 1 when it cannot be made.
rel_stage() {
  REL_DIR="$bin/.release-stage.$$"
  rm -rf "$REL_DIR"; mkdir "$REL_DIR" || { REL_DIR=; return 1; }
  for _f in $FILES allowed_signers .files-gen release-manifest release-manifest.sig; do
    [ ! -e "$src/$_f" ] || cp "$src/$_f" "$REL_DIR/$_f" || return 1
  done
}
# rel_check: 0 when the staged release may be copied (csrc and want then name the staged folder and its gen); else 1 with bin/.release-refused written
# (doctor check 12 shows it). A refusal under a minute old stands without a second check.
rel_check() {
  if [ -f "$bin/.release-refused" ] && [ -n "$(find "$bin/.release-refused" -mmin -1 2>/dev/null)" ]; then return 1; fi
  find "$bin" -maxdepth 1 -name '.release-stage.*' -mmin +1 -exec rm -rf {} + 2>/dev/null # what a killed check left
  if rel_stage; then
    _xv=$(MIND_CHECKIN_DIR="$dir" sh "$bin/mind-checkin" release-verify "$REL_DIR" </dev/null 2>&1); _xc=$?
    if [ "$_xc" -eq 0 ]; then
      csrc=$REL_DIR; want=; read -r want < "$REL_DIR/.files-gen" || :; want=${want:-0 0 0}
      return 0
    fi
    _xm=$(printf '%s\n' "$_xv" | sed -n 's/.* self-update: //p' | tail -n 1 | sed 's/; nothing copied$//')
    [ -n "$_xm" ] || _xm="cannot check the release signature: the installed files cannot verify a release"
  else
    _xm="cannot check the release signature: the cached release could not be staged"
  fi
  printf '%s\n' "$_xm" > "$bin/.release-refused.tmp.$$" && mv -f "$bin/.release-refused.tmp.$$" "$bin/.release-refused" || rm -f "$bin/.release-refused.tmp.$$"
  return 1
}

# need_copy: 0 when this plugin should install its files now.
need_copy() {
  [ "$PIN_MODE" != no ] || return 1
  [ -f "$bin/mind-checkin" ] && [ -f "$bin/mind-checkin-settings.awk" ] && [ -f "$bin/mind-relay" ] && [ -f "$bin/mind-launcher" ] && [ -f "$bin/mind-checkin-hook.sh" ] || return 0
  if [ "$PIN_MODE" = put ]; then
    [ "$have" = "$want" ] || return 0
    for _f in $FILES; do cmp -s "$src/$_f" "$bin/$_f" || return 0; done
    return 1
  fi
  [ "$have" = "$want" ] && return 1
  _hg=${have%% *}; _wg=${want%% *}
  case $_hg in ''|*[!0-9]*) return 0 ;; esac # connect-line, or an unreadable record
  case $_wg in ''|*[!0-9]*) return 1 ;; esac
  [ "$_wg" -gt "$_hg" ] # newer only; the same gen with other sums is a conflict, left alone
}

_work=
if need_copy || [ -n "$PIN_NEW" ]; then _work=1; fi
if [ -n "$PIN_TMP" ]; then
  # Only an evaluation that changes nothing is stamped; one that copies or moves .pin is looked at again at the next call.
  if [ -n "$_work" ]; then rm -f "$PIN_TMP"; else mv -f "$PIN_TMP" "$PIN_STAMP" || rm -f "$PIN_TMP"; fi
fi
if [ -n "$_work" ]; then
  copied=
  now=$(date +%s)
  fail=0
  [ -f "$bin/.plugin-fail" ] && read -r fail < "$bin/.plugin-fail"
  case $fail in ''|*[!0-9]*) fail=0 ;; esac
  # A failed copy is tried again at most once a minute.
  if [ $((now - fail)) -ge 60 ] && mkdir -p "$bin" 2>/dev/null; then
    lock="$bin/.plugin-lock"
    if ! mkdir "$lock" 2>/dev/null; then
      # A claim older than a minute belongs to a copy that died. One shim at a time may take it over (the .take claim), and it
      # looks at the age again once it holds that, so it never removes a lock another shim has just taken.
      if [ -n "$(find "$lock" -maxdepth 0 -mmin +1 2>/dev/null)" ] && mkdir "$lock.take" 2>/dev/null; then
        if [ -n "$(find "$lock" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then rm -rf "$lock"; mkdir "$lock" 2>/dev/null || lock=; else lock=; fi
        rmdir "$lock.take" 2>/dev/null
      else
        [ -n "$(find "$lock.take" -maxdepth 0 -mmin +2 2>/dev/null)" ] && rmdir "$lock.take" 2>/dev/null
        lock=
      fi
    fi
    if [ -n "$lock" ]; then
      # Another shim may have finished while this one looked: look again under the lock.
      have=; [ -f "$bin/.plugin-gen" ] && read -r have < "$bin/.plugin-gen"
      pin_decide
      pin_ok=1
      if [ "$PIN_MODE" = put ]; then
        # A moved pin is recorded only after its files check out; the first record is made either way (the pin is a fact about the install).
        # A mismatch is looked at again after a minute (ten git calls a tool call would be too many).
        if [ -f "$bin/.pin-mismatch" ] && [ -n "$(find "$bin/.pin-mismatch" -mmin -1 2>/dev/null)" ]; then pin_ok=
        elif pin_blobs_ok "$PIN_SHA" "$PIN_CFG/plugins/marketplaces/$PIN_M"; then rm -f "$bin/.pin-mismatch"
        else
          pin_ok=
          # One log line per mismatch, not one per retry: in the log the launcher and self-update write.
          _om=; [ ! -f "$bin/.pin-mismatch" ] || read -r _ _om < "$bin/.pin-mismatch" || :
          if [ "$_om" != "$PIN_BAD $PIN_SHA" ]; then
            _ld=${MIND_LAUNCHER_CACHE:-$HOME/.cache/mind}
            mkdir -p "$_ld" && printf '%s mind-plugin-hook: pinned to %.12s; %s is not that commit'"'"'s file, nothing copied\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$PIN_SHA" "$PIN_BAD" >> "$_ld/launcher.log"
          fi
          printf '%s %s %s\n' "$now" "$PIN_BAD" "$PIN_SHA" > "$bin/.pin-mismatch"
        fi
        if [ -n "$PIN_NEW" ] && { [ -n "$pin_ok" ] || [ ! -f "$bin/.pin" ]; }; then
          printf '%s %s %s\n' "$PIN_M" "$PIN_SHA" "$PIN_CFG" > "$bin/.pin.tmp.$$" && mv -f "$bin/.pin.tmp.$$" "$bin/.pin" || rm -f "$bin/.pin.tmp.$$"
        fi
      fi
      rel_ok=1; csrc=$src; REL_DIR=
      if [ -n "$pin_ok" ] && [ "$PIN_MODE" != put ] && need_copy && rel_enforcing; then rel_check || rel_ok=; fi # PN17; a pinned copy is checked against its commit instead
      if [ -n "$pin_ok" ] && [ -n "$rel_ok" ] && need_copy; then
        find "$bin" -maxdepth 1 -name '*.tmp.*' -mmin +1 -exec rm -f {} + 2>/dev/null # what a killed copy left
        ok=1
        for f in $FILES; do
          # Written to a temp name and moved over the old file: a running sh keeps reading the old one.
          if cp "$csrc/$f" "$bin/$f.tmp.$$" && chmod 755 "$bin/$f.tmp.$$" && mv -f "$bin/$f.tmp.$$" "$bin/$f"; then :; else rm -f "$bin/$f.tmp.$$"; ok=; break; fi
        done
        # PN16: the release keys self-update checks signed releases against; after the five files (the hook is still the last of them), so a failed copy never leaves new keys beside old files; not part of .files-gen, a failed copy leaves the old keys.
        # A failed key copy fails the whole copy (no .plugin-gen): new files beside old keys would refuse the release after a rotation.
        if [ -n "$ok" ] && [ -f "$csrc/allowed_signers" ]; then
          cp "$csrc/allowed_signers" "$bin/allowed_signers.tmp.$$" && mv -f "$bin/allowed_signers.tmp.$$" "$bin/allowed_signers" || { rm -f "$bin/allowed_signers.tmp.$$"; ok=; }
        fi
        if [ -n "$ok" ] && printf '%s\n' "$want" > "$bin/.plugin-gen.tmp.$$" && mv -f "$bin/.plugin-gen.tmp.$$" "$bin/.plugin-gen"; then
          copied=1; rm -f "$bin/.plugin-fail" "$bin/.release-refused" # a release that installs ends an earlier refusal
          [ "$PIN_MODE" != put ] || rm -f "$bin"/*.prev # the pinned files are back: no older copy to roll back to
        else
          rm -f "$bin/.plugin-gen.tmp.$$"; printf '%s\n' "$now" > "$bin/.plugin-fail"
        fi
      fi
      # Local, no network: puts the plugin's MCP server name (plugin_mind-plugin_mind) in origins/*/servers, or the hook would
      # drop every report as unlinked. Inside the lock, so a second shim never sees new files before the link is done. Not
      # signed in yet: it fails quietly, and `login` finds the name itself.
      # PP28: the repo names its Mind (MIND_URL); with none set there is nothing to link.
      if [ -n "$copied" ] && [ -n "${MIND_URL:-}" ]; then
        MIND_CHECKIN_DIR="$dir" sh "$bin/mind-checkin" link --url "$MIND_URL" </dev/null 3>&-
      fi
      [ -z "$REL_DIR" ] || rm -rf "$REL_DIR"
      rmdir "$lock" 2>/dev/null
    fi
  elif [ $((now - fail)) -ge 60 ]; then
    printf '%s\n' "$now" > "$bin/.plugin-fail" # the bin folder cannot be made; this fails quietly too
  fi
fi

# MO6: once per computer, put mind-checkin on PATH with a link in ~/.local/bin (never a login shell, never a failure, never a wait).
# Nothing is done when the stamp is there, ~/.local/bin is missing, a mind-checkin is already on PATH, or that name is taken.
if [ "$mode" = session-start ] && [ ! -e "$dir/.path-link" ] && [ -f "$bin/mind-checkin" ] && [ -d "$HOME/.local/bin" ]; then
  # The stamp is written only when the name now leads to this script (we linked it, or the link or PATH entry already resolves to it); else the next session tries again.
  _ll="$HOME/.local/bin/mind-checkin"; _done=
  if [ -e "$_ll" ] || [ -L "$_ll" ]; then
    [ "$_ll" -ef "$bin/mind-checkin" ] && _done=1
  else
    _onp=$(command -v mind-checkin 2>/dev/null) || _onp=
    if [ -n "$_onp" ]; then [ "$_onp" -ef "$bin/mind-checkin" ] && _done=1
    elif ln -s "$bin/mind-checkin" "$_ll" 2>/dev/null; then _done=1; fi
  fi
  [ -z "$_done" ] || : > "$dir/.path-link" 2>/dev/null || :
fi

if [ "$mode" = session-start ]; then
  # Quiet when all is well and no repo was added. Otherwise one JSON object: systemMessage is shown to the person, additionalContext goes to the model (the model is
  # told what to do about a watch until the person has fixed it). The doctor's lines are escaped into one JSON string each.
  [ -f "$bin/mind-checkin" ] || exit 0
  notice=
  # MO8: on a Mac where a launcher sign-in exists, register the session's main worktree when the Mind lists its git origin and no live line exists yet.
  if [ -n "$IS_DARWIN" ]; then
    _has_l=
    for _lod in "$dir"/origins/*/; do [ -s "${_lod}launcher/refresh" ] && { _has_l=1; break; }; done
    if [ -n "$_has_l" ]; then
      _scwd=
      if [ -n "$SS_IN" ]; then
        _scwd=$(printf '%s' "$SS_IN" | LC_ALL=C awk "$_lib"'
BEGIN{RS="\001"} NR==1{s=$0}
END{if(NR!=1)exit;load(s);if(!members(ws(1)))exit;k=find("cwd");if(k>0){BAD=0;v=unesc(strval(s,k));if(!BAD)print v}}' 2>/dev/null) || _scwd=
      fi
      [ -n "$_scwd" ] && [ -d "$_scwd" ] || _scwd=.
      case $_scwd in /*|.) ;; *) _scwd=./$_scwd ;; esac
      notice=$(GIT_TERMINAL_PROMPT=0 MIND_CHECKIN_DIR="$dir" sh "$bin/mind-checkin" launcher auto-add "$_scwd" </dev/null 2>/dev/null 3>&-) || notice=
    fi
  fi
  report=$(MIND_CHECKIN_DIR="$dir" sh "$bin/mind-checkin" doctor --brief </dev/null 2>/dev/null) || report=
  _jesc() { tr '\011\015' '  ' | tr -d '\000-\010\013\014\016-\037\177' | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | awk 'NR > 1 { printf "\\n" } { printf "%s", $0 }'; }
  [ -z "$notice" ] || notice=$(printf '%s' "$notice" | _jesc)
  esc=$(printf '%s' "$report" | _jesc)
  _mcp="$(printf '%s' "$bin" | tr -d '"\\')/mind-checkin"
  fixhint="Run $_mcp doctor for the full list."
  # Only a fault that breaks wakes (1 not signed in, 2 no plugin, 6 hooks not running) tells the model not to rely on watch; the others are setup notes.
  advice=
  if printf '%s\n' "$report" | grep -Eq '^!! +(1|2|6) '; then
    advice=" Until they are fixed do not rely on $_mcp watch or the Mind watch tool to wake this session: run $_mcp wait <watchId> in the background instead."
  fi
  # MO3: this computer is not signed in (check 1) and the repo names its Mind: offer setup, once, for the person to decide. The host that goes into the
  # text comes only from MIND_URL after a plain-origin check (scheme, host, optional port, nothing else), so a repo cannot put words in front of the model;
  # the commands use the absolute $dir (never the plugin root, so no connect-line .plugin-gen is written, BT26).
  # It is offered when check 1 failed, or when this computer holds no sign-in for MIND_URL's own origin (it may be signed in to another Mind).
  # RA1/RA2: R is the repo's address (MIND_REPO_URL, else a committed MIND_URL); S is what this computer is signed in to (a sign-in marked dead by RA3 does not count; a
  # launcher-only one counts and is shown as such; localhost origins are ignored unless R or the session's MIND_URL is that origin). Every host passes the plain-origin check before it goes into a text.
  # R in S: nothing new, except the worktree hint (RA6) when this checkout lacks the person's recorded choice of another signed-in Mind. S empty: the offer above. Otherwise no setup offer, only what this repo names, what this computer holds and how to pick (ra2).
  offer=; badurl=; nodir=; host=; ra2=; badvar=MIND_URL
  _plain() { # URL: _po = the lower-case plain origin (scheme, host, optional port, nothing else), or empty
    _po=; _pm=$(printf '%s' "$1" | tr 'A-Z' 'a-z')
    case $_pm in
      *[!a-z0-9.:/-]*) return 0 ;;
      http://localhost|http://localhost:*|http://127.0.0.1|http://127.0.0.1:*|https://?*) ;;
      *) return 0 ;;
    esac
    ! printf '%s' "${_pm#*://}" | grep -Eq '^[a-z0-9.-]+(:[0-9]{1,5})?$' || _po=$_pm
    return 0
  }
  _rv=${MIND_REPO_URL:-}; [ -n "$_rv" ] || _rv=${MIND_URL:-}
  if [ -n "$_rv" ]; then
    [ -z "${MIND_REPO_URL:-}" ] || badvar=MIND_REPO_URL
    _c1=; ! printf '%s\n' "$report" | grep -Eq '^!! +1 ' || _c1=1
    _plain "$_rv"; _ro=$_po
    _mo=; if [ -n "${MIND_URL:-}" ]; then _plain "$MIND_URL"; _mo=$_po; fi
    _sl=; _sn=0; _inS=
    for _od in "$dir"/origins/*/; do
      [ -f "${_od}origin" ] || continue
      _plain "$(head -n 1 "${_od}origin" 2>/dev/null)"; _so=$_po
      [ -n "$_so" ] || continue
      _kd=
      if [ -s "${_od}refresh" ] && [ ! -e "${_od}dead" ]; then _kd=relay
      elif [ -s "${_od}launcher/refresh" ] && [ ! -e "${_od}launcher/dead" ] && { [ -s "${_od}refresh" ] || [ ! -e "${_od}dead" ]; }; then _kd=launcher; fi
      [ -n "$_kd" ] || continue
      case $_so in http://localhost*|http://127.0.0.1*) [ "$_so" = "$_ro" ] || [ "$_so" = "$_mo" ] || continue ;; esac
      case " $_sl " in *" $_so "*) continue ;; esac
      _sl="$_sl $_so"; _sn=$((_sn + 1))
      eval "_k_$_sn=\$_kd; _o_$_sn=\$_so"
      [ "$_so" != "$_ro" ] || _inS=1
    done
    # RA6: the worktree hint is worked out before the R-in-S early return, so a worktree that starts on R while the person chose another signed-in Mind says so.
    _lead=; hint=; _nlr='
'
    _bn="$(printf '%s' "$bin" | tr -d '"\\')/mind-checkin"
    if [ -n "$_ro" ] && [ "$_sn" -gt 0 ]; then
      # RA6: this repo has a recorded choice, this checkout's local settings do not carry it and the session uses another Mind.
      _pd=${CLAUDE_PROJECT_DIR:-.}
      _gt=; _gt=$(git -C "$_pd" rev-parse --show-toplevel 2>/dev/null) || _gt=
      if [ -n "$_gt" ]; then
        _gs=$(git -C "$_gt" remote get-url origin 2>/dev/null | sed -n -E 's#^.*[:/]([^/:]+/[^/]+)$#\1#p' | sed 's#\.git$##' | tr 'A-Z' 'a-z')
        case $_gs in
          */*/*|*[!a-z0-9._/-]*|.*|*/.*|*/|/*|'') ;;
          */*)
            _gk=$(printf '%s' "$_gs" | sed 's#/#__#')
            _gh=$(git -C "$_gt" remote get-url origin 2>/dev/null | sed -E -e 's#^[A-Za-z][A-Za-z0-9+.-]*://##' -e 's#^[^@/]*@##' -e 's#[:/].*$##' | tr 'A-Z' 'a-z')
            _gf=
            case $_gh in ''|*[!a-z0-9.-]*|.*) ;; *) _gf="$dir/use/${_gh}__$_gk"; if [ ! -s "$_gf" ] && [ "$_gh" = github.com ]; then _gf="$dir/use/$_gk"; fi ;; esac
            if [ -n "$_gf" ] && [ -s "$_gf" ] && ! grep -q '"MIND_URL"' "$_gt/.claude/settings.local.json" 2>/dev/null; then
              _plain "$(head -n 1 "$_gf" 2>/dev/null)"; _co=$_po
              _i=1
              while [ -n "$_co" ] && [ "$_i" -le "$_sn" ]; do
                eval "_oo=\$_o_$_i"
                if [ "$_oo" = "$_co" ] && [ "$_co" != "$_mo" ]; then _lead="You chose ${_co#*://} for this repo. To use it in this worktree, run $_bn use and restart.${_nlr}"; fi
                _i=$((_i + 1))
              done
            fi ;;
        esac
      fi
      case $dir in /*) case $dir in *[!A-Za-z0-9._/@+-]*) _lead= ;; esac ;; *) _lead= ;; esac
    fi
    if [ -z "$_ro" ]; then
      # Not a plain origin: the invalid-address text, when a fault is already named or this computer holds a Mind (with no sign-in and no fault named, a quiet start stays quiet).
      if [ -n "$_c1" ] || [ "$_sn" -gt 0 ]; then badurl=1; fi
    else
      host=${_ro#*://}
      if [ -n "$_inS" ]; then if [ -n "$_c1" ]; then offer=1; elif [ -n "$_lead" ]; then hint=1; fi
      elif [ "$_sn" -eq 0 ]; then offer=1
      else ra2=1; fi
    fi
    if [ -n "$offer" ] || [ -n "$ra2" ]; then
      case $dir in /*) case $dir in *[!A-Za-z0-9._/@+-]*) nodir=1 ;; esac ;; *) nodir=1 ;; esac
      [ -z "$offer" ] || [ -z "$nodir" ] || offer=
    fi
  fi
  if [ -n "$offer" ] || [ -n "$badurl" ] || [ -n "$nodir" ] || [ -n "$ra2" ] || [ -n "$hint" ]; then
    others=$(printf '%s\n' "$report" | grep -Ev '^!! +1 ' || :)
    oesc=$(printf '%s' "$others" | _jesc)
    _nl='\n'
    if [ -n "$offer" ]; then
      _d=$dir
      _this=computer; [ -z "$IS_DARWIN" ] || _this=Mac
      sysmsg="The Mind at $host is not set up on this $_this. If you know this Mind, say \\\"set up the Mind\\\" (or run /mind-plugin:setup)."
      ctx="This computer is not signed in to the Mind at $host, which this repo names. Offer to set it up, and do nothing about it until the person answers. Ask the person once, naming the host: Set up the Mind at $host on this computer? If they do not know that Mind, or say no, stop and do not ask again in this session."
      launch=
      if [ -n "$IS_DARWIN" ]; then
        launch=" --launcher"
        ctx="$ctx$_nl$_nl This is a Mac. After a yes to the first question, and BEFORE you start anything, ask a second question, naming the host: Also turn on the launcher? It lets the Mind at $host start Claude Code sessions on this Mac. Only a yes turns it on."
      fi
      # RA1: the address came from MIND_REPO_URL (or differs from the session's MIND_URL): setup must be told it, or it signs in to MIND_URL's Mind (or none).
      _u=; [ -z "${MIND_REPO_URL:-}" ] || [ "$_ro" = "$_mo" ] || _u=" --url $_ro"
      ctx="$ctx$_nl$_nl After a yes, run \`$_d/bin/mind-checkin setup --start$_u\`"
      [ -z "$launch" ] || ctx="$ctx (add \`--launcher\` when the person chose the launcher)"
      ctx="$ctx. It prints a link and a user code. BEFORE the code, tell the person: Only people on $host's team can sign in. If you are not, the sign-in ends at Access denied; ask that Mind's admin first. Then show the person the link and the code, and show the line: Allow only a code you started yourself. Only the person may press Allow; never approve a code yourself."
      ctx="$ctx$_nl$_nl Then run \`$_d/bin/mind-checkin setup --wait$_u\` in the background with a timeout of 600000 ms."
      [ -z "$launch" ] || ctx="$ctx If it exits with 4 (its output says second sign-in needed), run \`$_d/bin/mind-checkin setup --start --launcher$_u\`, show the new link and user code the same way, then run \`$_d/bin/mind-checkin setup --wait$_u\` in the background with a timeout of 600000 ms again."
      ctx="$ctx$_nl$_nl When it ends, pass its checklist on to the person, with its Next line if it has one. Use only these absolute paths: do not run login, install, the connect line or the bare name mind-checkin."
    elif [ -n "$hint" ]; then
      # RA6 alone: the repo's Mind is signed in, but this worktree lacks the person's recorded choice of another one.
      _txt=${_lead%"$_nlr"}
      sysmsg=$(printf '%s' "$_txt" | _jesc)
      ctx=$(printf '%s' "$_txt${_nlr}${_nlr}Tell the person this, briefly, once." | _jesc)
    elif [ -n "$ra2" ]; then
      # RA2/RA6: no setup offer. What the repo names, what this computer is signed in to, which Mind this session uses, how to pick.
      _shl=; _i=1
      while [ "$_i" -le "$_sn" ]; do
        eval "_ko=\$_k_$_i; _oo=\$_o_$_i"
        _hh=${_oo#*://}; [ "$_ko" != launcher ] || _hh="$_hh (launcher only)"
        if [ -z "$_shl" ]; then _shl=$_hh; else _shl="$_shl, $_hh"; fi
        _i=$((_i + 1))
      done
      _inm=; _i=1
      while [ "$_i" -le "$_sn" ]; do eval "_oo=\$_o_$_i"; [ "$_oo" != "$_mo" ] || _inm=1; _i=$((_i + 1)); done
      _txt="$_lead""This repo names $host. This computer is signed in to $_shl."
      if [ -n "$_inm" ]; then
        _txt="$_txt This session uses ${_mo#*://}."
      else
        _txt="$_txt This session is not connected to any Mind."
        _i=1
        while [ -z "$nodir" ] && [ "$_i" -le "$_sn" ]; do
          eval "_oo=\$_o_$_i"
          _txt="$_txt${_nlr}To use ${_oo#*://} in this repo, run $_bn use $_oo and restart Claude Code"
          _i=$((_i + 1))
        done
        _txt="$_txt${_nlr}or, if you are on $host's team, say \"set up the Mind at $host\"."
      fi
      sysmsg=$(printf '%s' "$_txt" | _jesc)
      ctx=$(printf '%s' "$_txt${_nlr}${_nlr}Tell the person this, briefly, once. Do not run setup unless the person asks for $host by name, and do not start Claude Code's own /mcp sign-in for $host." | _jesc)
    elif [ -n "$nodir" ]; then
      # L2: the folder has characters the commands cannot carry safely, so nothing is offered to the model; the person gets the command for a terminal.
      sysmsg="The Mind at $host is not set up on this computer, and it cannot be offered from here (the Mind folder has unusual characters in its path)."
      case $dir in *[!A-Za-z0-9._/@+\ -]*) sysmsg="$sysmsg Run setup from the folder's bin/mind-checkin in a terminal." ;; *) sysmsg="$sysmsg In a terminal run: \\\"$(printf '%s' "$dir" | _jesc)/bin/mind-checkin\\\" setup" ;; esac
      ctx=
    else
      if [ "$badvar" = MIND_REPO_URL ]; then
        sysmsg="This repo names a Mind address that is not valid, so the Mind is not set up on this computer. Fix MIND_REPO_URL (the repo's .claude/settings.json)."
        ctx="This repo names a Mind address that is not valid. Do not offer to set anything up. Tell the person, briefly, to fix MIND_REPO_URL (the repo's .claude/settings.json): a plain https address, no path."
      else
        sysmsg="This repo names a Mind address that is not valid, so the Mind is not set up on this computer. Fix MIND_URL (the repo's .claude/settings.json, your user settings or the shell)."
        _ns="This computer is not signed in to a Mind, and this repo"; [ "${_sn:-0}" -eq 0 ] || _ns="This repo"
        ctx="$_ns names a Mind address that is not valid. Do not offer to set anything up. Tell the person, briefly, to fix MIND_URL (the repo's .claude/settings.json, the user settings or the shell): a plain https address, no path."
      fi
    fi
    if [ -n "$others" ]; then
      sysmsg="$sysmsg\\nMind setup problem on this computer:\\n$oesc\\n$fixhint"
      [ -z "$ctx" ] || ctx="$ctx$_nl$_nl The Mind plugin also found these setup problems on this computer. Tell the person, briefly.$advice$_nl$oesc"
    fi
    [ -z "$notice" ] || sysmsg="$notice\\n$sysmsg"
    if [ -z "$ctx" ]; then printf '{"systemMessage":"%s"}\n' "$sysmsg" >&3
    else printf '{"systemMessage":"%s","hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"%s"}}\n' "$sysmsg" "$ctx" >&3; fi
    exit 0
  fi
  if [ -z "$report" ]; then
    [ -z "$notice" ] || printf '{"systemMessage":"%s"}\n' "$notice" >&3
    exit 0
  fi
  # MO3: no MIND_URL and this computer is not signed in to any Mind (check 1): the person gives the address to the setup skill. A line for the person only, nothing for the model to run.
  lead=
  [ -z "$notice" ] || lead="$notice\\n"
  # Only when no Mind is signed in at all (no origins/*/refresh); a check-ins-only sign-in keeps the plain setup-problem text.
  _any=; for _rf in "$dir"/origins/*/refresh; do [ -s "$_rf" ] && _any=1; done
  if [ -z "${MIND_URL:-}" ] && [ -z "$_any" ] && printf '%s\n' "$report" | grep -Eq '^!! +1 '; then
    lead="${lead}To connect this computer to a Mind, run /mind-plugin:setup <the Mind's address> (the Build page shows it).\\n"
  fi
  printf '{"systemMessage":"%sMind setup problem on this computer:\\n%s\\n%s","hookSpecificOutput":{"hookEventName":"SessionStart","additionalContext":"The Mind plugin found setup problems on this computer. Tell the person, briefly.%s\\n%s"}}\n' "$lead" "$esc" "$fixhint" "$advice" "$esc" >&3
  exit 0
fi
[ -f "$bin/mind-checkin-hook.sh" ] || exit 0
if [ "${1:-}" = stop ]; then
  # IG11: fd 3 goes only to a hook of this plugin's gen or newer (the ask check and its `3>&-` on every relay start came together).
  have=; [ -f "$bin/.plugin-gen" ] && read -r have < "$bin/.plugin-gen"
  _hg=${have%% *}; _wg=${want%% *}
  case $_hg$_wg in *[!0-9]*|'') exec 3>&- ;; *) [ "$_hg" -ge "$_wg" ] || exec 3>&- ;; esac
  exec sh "$bin/mind-checkin-hook.sh" stop
fi
if [ -n "$input" ]; then printf '%s' "$input" | sh "$bin/mind-checkin-hook.sh"; exit 0; fi
exec sh "$bin/mind-checkin-hook.sh"
exit 0
