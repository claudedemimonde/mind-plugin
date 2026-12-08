#!/bin/sh
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# The Project Mind check-in hook (DESIGN.md "Build" BT13, BT15), run by Claude Code as
# PostToolUse after every tool call. POSIX sh only: no Node, no jq. It prints nothing and
# always exits 0, so the common case must cost almost nothing.
#
#   - No sign-in on this machine: leave at once.
#   - report / raise_decision: note the task in the session's binding file (append only, so
#     parallel tool calls cannot lose one). `report` with status done removes it.
#   - every tool call, first (BS2): once per 5 minutes per session, `mind-checkin hello-send`, detached: the session says hello to the Minds that know its repo.
#   - any other tool: once per 5 minutes per session, hand the bindings to `mind-checkin send`,
#     detached, so a slow network never slows a tool call.
#   - run with the argument `stop` (the Stop hook, a turn ended): first the ask check (IG11: a turn that asks a person something but posted nothing to the Mind
#     is blocked ONCE, JSON on fd 3), else only restart a dead relay (BT16).
#   - run with the argument `watch` by `mind-checkin watch` (BT30), with a synthetic payload: register the session and start the relay now.
#
# A binding line is   <epoch> TAB <mcp server name> TAB <task id> TAB B|D   (B = bound, D = dropped).
exec >/dev/null 2>&1
# Every file this hook writes (follows, own ids, bindings) names tasks and ids: nobody else on the machine reads them.
umask 077
# Bytes, not characters: head -c can cut a character in half, and macOS sed fails on what is left.
LC_ALL=C
export LC_ALL
dir="${MIND_CHECKIN_DIR:-$HOME/.config/mind}"
here=$(cd "${0%/*}" 2>/dev/null && pwd) || exit 0

mode=${1:-} # `stop` = run by the Stop hook; read before `set --` below replaces the arguments
set -- "$dir"/origins/*/refresh
[ -f "$1" ] || exit 0
input=$(cat) || exit 0

# BT16 - messages to sessions. The relay (mind-relay) is started HERE, by this same PostToolUse hook (and again by its Stop entry, so a relay that died
# while the session idles comes back). One relay per socket path, not per session id: /clear gives a new id on the same socket, and the
# relay polls the union of the bindings of every id registered for it. $1 = session id, $2 = "register" to add the id to the set.
# Cloud, -p and headless sessions (no socket in the environment) get none; a Unix without nc gets none. Windows (Git Bash) gets one through PowerShell
# when powershell is there (WN1-WN8, DESIGN.md "Windows relay and hooks"): the socket is a named pipe, the relay is started detached by Start-Process.
relay_ensure() {
  _sock=${CLAUDE_CODE_MESSAGING_SOCKET:-}
  [ -n "$_sock" ] && [ -n "${CLAUDE_CODE_MESSAGING_TOKEN:-}" ] || return 0
  # The key is a cksum of the socket path. A resumed session keeps its id but gets a new socket, so the cache names the socket too.
  _rk=; _rs=
  [ -f "$dir/sessions/$1.rk" ] && read -r _rk _rs < "$dir/sessions/$1.rk"
  if [ "$_rs" != "$_sock" ]; then
    _rk=$(printf '%s' "$_sock" | cksum); _rk=${_rk%% *}
    printf '%s %s\n' "$_rk" "$_sock" > "$dir/sessions/$1.rk"
    # A resumed session keeps its id but gets a new socket, so the new key's session set has never heard of it: this call registers
    # it (its bindings and follows are then polled by the relay of the new socket, not left with the old one).
    set -- "$1" register
  fi
  case $_rk in ''|*[!0-9]*) return 0 ;; esac
  mkdir -p "$dir/relays" || return 0
  if [ "${2:-}" = register ] && ! grep -qx -- "$1" "$dir/relays/$_rk.sids" 2>/dev/null; then
    printf '%s\n' "$1" >> "$dir/relays/$_rk.sids"
    tail -n 20 "$dir/relays/$_rk.sids" > "$dir/relays/$_rk.sids.tmp.$$" && mv -f "$dir/relays/$_rk.sids.tmp.$$" "$dir/relays/$_rk.sids"
  fi
  _rp=
  [ -f "$dir/relays/$_rk.pid" ] && read -r _rp < "$dir/relays/$_rk.pid"
  case $_rp in
    ''|*[!0-9]*) ;;
    *)
      if kill -0 "$_rp" 2>/dev/null; then
        # PP20 b2: a relay that runs another install than the installed one (no relays/KEY.gen = one that predates the gen, or an older gen) is
        # told to stop, ONCE: its sh runs the TERM trap only when the curl or sleep it waits for ends (up to a minute), so this call neither waits
        # nor starts the new one; relays/KEY.replacing (epoch) holds further TERMs off for 60 s, and the first hook call after the old relay has
        # exited starts the new one (the dead pid is simply ignored; the start lock keeps parallel hooks to one relay). A relay writes its gen
        # before its pid, so a live pid with no gen is an old relay, never a new one. No installed gen (a checkout, a test): nothing to compare.
        _ig=; _rg=
        [ -f "$dir/bin/.plugin-gen" ] && read -r _ig < "$dir/bin/.plugin-gen"
        [ -f "$dir/relays/$_rk.gen" ] && read -r _rg < "$dir/relays/$_rk.gen"
        if [ -z "$_ig" ] || [ "$_rg" = "$_ig" ]; then return 0; fi
        _tt=0
        [ -f "$dir/relays/$_rk.replacing" ] && read -r _tt < "$dir/relays/$_rk.replacing"
        case $_tt in ''|*[!0-9]*) _tt=0 ;; esac
        _tn=$(date +%s) || return 0
        [ $((_tn - _tt)) -ge 60 ] || return 0
        # Only a process that is this socket's relay is signalled, never an unrelated one that reused the pid.
        _pa=$(ps -o args= -p "$_rp" 2>/dev/null)
        # Git Bash's ps has no -o: its /proc names the command line (NUL separated).
        [ -n "$_pa" ] || _pa=$(tr '\000' ' ' < "/proc/$_rp/cmdline" 2>/dev/null)
        case $_pa in *mind-relay*" $_rk"*) ;; *) return 0 ;; esac
        printf '%s\n' "$_tn" > "$dir/relays/$_rk.replacing"
        kill -TERM "$_rp" 2>/dev/null
        return 0
      fi
      ;;
  esac
  # Not running. Try again at most once a minute per session, unless this call just bound a task.
  _rn=$(date +%s) || return 0
  if [ "${2:-}" != register ]; then
    _rl=0
    [ -f "$dir/stamps/$1.rt" ] && read -r _rl < "$dir/stamps/$1.rt"
    case $_rl in ''|*[!0-9]*) _rl=0 ;; esac
    [ $((_rn - _rl)) -ge 60 ] || return 0
  fi
  mkdir -p "$dir/stamps" || return 0
  printf '%s\n' "$_rn" > "$dir/stamps/$1.rt"
  _win=; case $(uname -s 2>/dev/null) in MINGW*|MSYS*|CYGWIN*) _win=1 ;; esac
  if [ -n "$_win" ]; then command -v powershell >/dev/null 2>&1 || return 0; else command -v nc >/dev/null 2>&1 || return 0; fi
  [ -f "$here/mind-relay" ] || return 0
  # Only a sign-in that holds a RELAY token gets one; a check-in-only sign-in starts nothing.
  grep -qx 'mind:relay' "$dir"/origins/*/scope 2>/dev/null || return 0
  # D-826: a MIND_URL this computer is not signed in to would start a relay that exits at once, on every tool call.
  if [ -n "${MIND_URL:-}" ]; then
    _mo=$(printf '%s' "$MIND_URL" | sed -n -E 's|^([Hh][Tt][Tt][Pp][Ss]?://[^/?#]+).*|\1|p' | tr 'A-Z' 'a-z')
    # Only that origin's own relay sign-in counts (mind-relay's find_origin): a check-in-only or signed-out folder would start a relay that exits.
    _mf=
    for _md in "$dir"/origins/*/; do
      [ -s "$_md/refresh" ] && grep -qx 'mind:relay' "$_md/scope" 2>/dev/null && grep -qixF -- "$_mo" "$_md/origin" 2>/dev/null && { _mf=1; break; }
    done
    [ -n "$_mo" ] && [ -n "$_mf" ] || return 0
  fi
  if ! mkdir "$dir/relays/$_rk.lock" 2>/dev/null; then
    # A claim older than a minute belongs to a start that died.
    if [ -n "$(find "$dir/relays/$_rk.lock" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then rm -rf "$dir/relays/$_rk.lock"; mkdir "$dir/relays/$_rk.lock" 2>/dev/null || return 0; else return 0; fi
  fi
  if [ -n "$_win" ]; then
    # WN3/WN5: Windows. Claude's WINDOWS pid (tasklist knows no other): CLAUDE_PID when tasklist shows it, else our parent's, skipping a shell
    # that was only in between (see the walk below). Then the relay is started by PowerShell's Start-Process, hidden: it has its own console, so it
    # outlives this hook's console and a kill of the hook's process tree. The script is fixed text on stdin; the paths and arguments are in the environment.
    win_up() { MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' tasklist /FI "PID eq $1" /NH /FO CSV 2>/dev/null | grep -q "^\"[^\"]*\",\"$1\","; }
    _cp=${CLAUDE_PID:-}
    case $_cp in ''|*[!0-9]*) _cp= ;; *) win_up "$_cp" || _cp= ;; esac
    if [ -z "$_cp" ]; then
      # Walk up from our parent while it is a Git Bash shell. A Git Bash process has /proc/PID/winpid; a native Windows parent (Claude Code
      # itself) has no /proc entry: Git Bash names its pid 1. Then Windows is asked for the parent of the last shell we passed (this hook when
      # our own parent already is native): that parent is Claude. MIND_CHECKIN_PROC replaces /proc in tests.
      _pr=${MIND_CHECKIN_PROC:-/proc}
      _lw=; [ ! -r "$_pr/$$/winpid" ] || read -r _lw < "$_pr/$$/winpid"
      _cp=$PPID; _hop=0
      while :; do
        _wp=; [ "$_cp" = 1 ] || [ ! -r "$_pr/$_cp/winpid" ] || read -r _wp < "$_pr/$_cp/winpid"
        case $_wp in
          ''|*[!0-9]*)
            _cp=
            case $_lw in ''|*[!0-9]*) ;; *)
              _cp=$(MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' powershell -NoProfile -NonInteractive -Command "(Get-CimInstance Win32_Process -Filter 'ProcessId=$_lw').ParentProcessId" </dev/null 2>/dev/null 3>&- | tr -d '\r' | head -n 1) ;;
            esac
            break ;;
        esac
        _comm=$(cat "$_pr/$_cp/exename" 2>/dev/null); _comm=${_comm##*/}
        case $_comm in sh|sh.exe|bash|bash.exe|dash|dash.exe) ;; *) _cp=$_wp; break ;; esac
        [ "$_hop" -lt 3 ] || { _cp=$_wp; break; }
        _lw=$_wp; _cp=$(cat "$_pr/$_cp/ppid" 2>/dev/null); _hop=$((_hop + 1))
        case $_cp in ''|*[!0-9]*) _cp=; break ;; esac
      done
    fi
    # The paths reach Start-Process through the environment, never the script text: a quote-like character in a profile name (PowerShell also
    # reads U+2018-U+201E as quotes) cannot end a string, and a non-ASCII name is not re-decoded in the OEM code page PowerShell reads stdin in.
    _sh=$(command -v sh); [ ! -f "$_sh.exe" ] || _sh=$_sh.exe
    _sw=$(cygpath -w "$_sh" 2>/dev/null); _rw=$(cygpath -w "$here/mind-relay" 2>/dev/null)
    case $_cp in ''|*[!0-9]*) _sw= ;; esac
    case $_rw in *\"*) _sw= ;; esac
    if [ -z "$_sw" ] || [ -z "$_rw" ] || ! win_up "$_cp"; then rmdir "$dir/relays/$_rk.lock"; return 0; fi
    printf '%s\n' 'Start-Process -WindowStyle Hidden -FilePath $env:MIND_RELAY_SH -ArgumentList $env:MIND_RELAY_ARGS' \
      | MIND_RELAY_SH=$_sw MIND_RELAY_ARGS="\"$_rw\" $_rk $_cp" MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*' \
        powershell -NoProfile -NonInteractive -Command - >/dev/null 2>&1 3>&-
    return 0
  fi
  # Claude's pid: its own CLAUDE_PID when it is alive, else our parent, skipping a shell that was only in between.
  _cp=${CLAUDE_PID:-}
  case $_cp in ''|*[!0-9]*) _cp= ;; *) kill -0 "$_cp" 2>/dev/null || _cp= ;; esac
  if [ -z "$_cp" ]; then
    _cp=$PPID; _hop=0
    while [ "$_hop" -lt 3 ]; do
      _comm=$(ps -o comm= -p "$_cp" 2>/dev/null); _comm=${_comm##*/}
      case $_comm in sh|-sh|bash|-bash|dash|-dash|zsh|-zsh|ash|ksh) _cp=$(ps -o ppid= -p "$_cp" 2>/dev/null | tr -d ' ') ;; *) break ;; esac
      case $_cp in ''|*[!0-9]*) rmdir "$dir/relays/$_rk.lock"; return 0 ;; esac
      _hop=$((_hop + 1))
    done
  fi
  # 3>&-: the Stop hook has Claude Code's stdout on fd 3 (IG11); a relay that kept it open would make Claude Code wait for it.
  ( sh "$here/mind-relay" "$_rk" "$_cp" </dev/null >/dev/null 2>&1 3>&- & )
  return 0
}

# Proof by round trip, at no token cost. The relay writes relays/KEY.posted-at ("epoch version idle window") after each post into this
# session; idle is 1 when the session was idle at that moment (relays/KEY.idle-at, written by the Stop hook, newer than busy-at, written
# by every tool call). Any hook event after an idle post (a tool call, or a Stop at the end of a text-only turn) shows the session woke:
# the version is proven (ok-versions) and the file is cleared. A post into a busy session proves nothing and counts as no miss. An older
# post is left for the relay to judge. Runs for PostToolUse and Stop. $1 = session id; sets RK to the relay key, or empty.
relay_prove() {
  RK=
  [ -f "$dir/sessions/$1.rk" ] || return 0
  _pk=; read -r _pk _ < "$dir/sessions/$1.rk"
  case $_pk in ''|*[!0-9]*) return 0 ;; esac
  RK=$_pk
  [ -f "$dir/relays/$_pk.posted-at" ] || return 0
  _pe=; _pv=; _pi=; _pw=; read -r _pe _pv _pi _pw < "$dir/relays/$_pk.posted-at"
  case $_pe in ''|*[!0-9]*) return 0 ;; esac
  case $_pv in ''|*[!0-9.]*) return 0 ;; esac
  case $_pw in ''|*[!0-9]*) _pw=600 ;; esac
  [ "$_pi" = 1 ] || return 0
  _pn=$(date +%s) || return 0
  [ $((_pn - _pe)) -lt "$_pw" ] || return 0
  grep -Fqx -- "$_pv" "$dir/ok-versions" 2>/dev/null || printf '%s\n' "$_pv" >> "$dir/ok-versions"
  rm -f "$dir/relays/$_pk.posted-at" "$dir/relays/$_pk.misses"
}
# $1 = idle or busy: stamps the epoch the relay reads when it posts. Needs RK (set by relay_prove).
relay_stamp() {
  [ -n "$RK" ] && [ -d "$dir/relays" ] || return 0
  date +%s > "$dir/relays/$RK.$1-at" 2>/dev/null
  return 0
}

# Claude Code writes session_id first and tool_name before tool_input; read only what precedes
# tool_input, so nothing a tool carries can pose as a top-level field.
prefix=$(printf '%s' "$input" | head -c 65536)
top=${prefix%%'"tool_input"'*}
sid=$(printf '%s' "$top" | sed -n -E 's/.*"session_id" *: *"([^"]*)".*/\1/p' | head -n 1 | tr -cd 'A-Za-z0-9_-' | cut -c1-64)
tool=$(printf '%s' "$top" | sed -n -E 's/.*"tool_name" *: *"([^"]*)".*/\1/p' | head -n 1)
[ -n "$sid" ] || exit 0
# PP20 a: a subagent's tool call carries "agent_id" in the input. A wake reaches only the top-level session, so a subagent's watch or job
# reply is not noted (the subagent runs `mind-checkin wait` instead). The field's place in the input is not known (assumed, not
# captured), so the whole input is searched; the match needs the unescaped quote pair of a key, so text a tool carries (its quotes are
# escaped inside a string) cannot pose as one.
sub=
case $(printf '%s' "$prefix" | grep -Ec '"agent_id" *: *"') in 0) ;; *) sub=1 ;; esac
# The socket's relays/KEY.watches holds this session's open watches (PP20 a); the key is the one relay_ensure cached for the session.
keyed_watches() {
  _kk=
  [ -f "$dir/sessions/$1.rk" ] && read -r _kk _ < "$dir/sessions/$1.rk"
  case $_kk in ''|*[!0-9]*) return 1 ;; esac
  [ -s "$dir/relays/$_kk.watches" ]
}

# IG11 - the Stop hook asks once. A turn that ends on a question to the person ("last_assistant_message" asks something) with nothing posted to the
# Mind this turn is blocked from ending ONCE: {"decision":"block","reason":...} on fd 3 (the shim's stdout; the hook's own stdout is /dev/null), exit 0.
# Skipped, silently, when: the input says stop_hook_active (so it cannot loop) or carries an agent_id (a subagent); there is no
# CLAUDE_CODE_MESSAGING_SOCKET (a headless `claude -p` job); fd 3 is not open (an older shim sent stop's stdout to /dev/null); no origin names a server;
# the message asks nothing; or a Mind tool was used this turn (sessions/<id>.asked-at, written by asked_note below, is newer than the previous Stop).
# POSIX sh and awk, no network, 2 s between steps; any failure returns 1 and the turn ends as it would have. $1 = session id. Returns 0 only when it blocked.
ask_check() {
  _as=$1
  [ -n "${CLAUDE_CODE_MESSAGING_SOCKET:-}" ] || return 1
  _t0=$(date +%s) || return 1
  # The previous Stop: the larger of the relay's idle stamp and this check's own (the relay key needs a bound session; ours does not).
  _prev=0; _rk=
  [ -f "$dir/sessions/$_as.rk" ] && read -r _rk _ < "$dir/sessions/$_as.rk"
  case $_rk in ''|*[!0-9]*) ;; *) [ -f "$dir/relays/$_rk.idle-at" ] && read -r _prev < "$dir/relays/$_rk.idle-at" ;; esac
  case $_prev in ''|*[!0-9]*) _prev=0 ;; esac
  _so=0; [ -f "$dir/sessions/$_as.stop-at" ] && read -r _so < "$dir/sessions/$_as.stop-at"
  case $_so in ''|*[!0-9]*) _so=0 ;; esac
  [ "$_so" -le "$_prev" ] || _prev=$_so
  mkdir -p "$dir/sessions" 2>/dev/null && printf '%s\n' "$_t0" > "$dir/sessions/$_as.stop-at" 2>/dev/null
  # Never twice in a row, whatever the input says: a block leaves sessions/<id>.blocked, and the next Stop (the end of the turn that
  # block made) only removes it. stop_hook_active says the same; this does not depend on reading it.
  if [ -e "$dir/sessions/$_as.blocked" ]; then rm -f "$dir/sessions/$_as.blocked"; return 1; fi
  { true >&3; } 2>/dev/null || return 1
  set -- "$dir"/origins/*/servers
  [ -f "$1" ] || return 1
  _in=$(printf '%s' "$input" | head -c 262144)
  case $(printf '%s' "$_in" | grep -Ec '"stop_hook_active" *: *true|"agent_id" *: *"') in 0) ;; *) return 1 ;; esac
  # The message: a JSON string, cut at its closing quote and unescaped; fenced code, quoted lines, inline code and text inside double quotes
  # ("..." or curly, one line) are dropped; then only the last paragraph is asked "does a sentence end in ?" and "does it hold one of the phrases".
  _ask=$(printf '%s' "$_in" | awk '
    function dropq(s, o, c,   out, a, b, r) {
      out = ""
      while ((a = index(s, o)) > 0) {
        r = substr(s, a + length(o)); b = index(r, c)
        if (b == 0) break
        out = out substr(s, 1, a - 1); s = substr(r, b + length(c))
      }
      return out s
    }
    BEGIN { RS = "\001" }
    NR == 1 {
      k = index($0, "\"last_assistant_message\"")
      if (k == 0) exit 1
      s = substr($0, k + 24)
      if (!match(s, /^ *: *"/)) exit 1
      rest = substr(s, RLENGTH + 1); msg = ""; found = 0
      while ((q = index(rest, "\"")) > 0) {
        pre = substr(rest, 1, q - 1)
        b = 0; j = length(pre)
        while (j > 0 && substr(pre, j, 1) == "\\") { b++; j-- }
        msg = msg pre
        if (b % 2 == 0) { found = 1; break }
        msg = msg "\""
        rest = substr(rest, q + 1)
      }
      if (!found) exit 1
      gsub(/\\\\/, "\001", msg); gsub(/\\n/, "\n", msg); gsub(/\\r/, "", msg); gsub(/\\t/, " ", msg)
      gsub(/\\"/, "\"", msg); gsub(/\\\//, "/", msg); gsub(/\001/, "\\", msg)
      n = split(msg, L, "\n"); fence = 0; para = ""; last = ""; kept = ""; pd = ""; lastd = ""
      for (i = 1; i <= n; i++) {
        line = L[i]
        if (line ~ /^[ \t]*(```|~~~)/) { fence = !fence; continue }
        if (fence) continue
        if (line ~ /^[ \t]*>/) continue
        # AD3: the D-numbers a paragraph names, read before the inline code is cut (they are usually in backticks).
        t = " " line
        while (match(t, /[^A-Za-z0-9]D-[0-9]+/)) { pd = pd " " substr(t, RSTART + 1, RLENGTH - 1); t = substr(t, RSTART + RLENGTH) }
        gsub(/`[^`]*`/, "", line)
        line = dropq(dropq(line, "\"", "\""), "\342\200\234", "\342\200\235")
        kept = kept line "\n"
        if (line ~ /^[ \t]*$/) { if (para != "") { last = para; lastd = pd }; para = ""; pd = "" } else para = para " " line
      }
      if (para != "") { last = para; lastd = pd }
      ph = "(^|[^a-z])(needs you|waiting for you|should i|do you want|your call)([^a-z]|$)"
      qm = "\\?([] \t)\"\047*_]|$)"
      lq = tolower(last); nq = gsub(qm, "&", lq)
      if (tolower(last) ~ qm || tolower(last) ~ ph) print "ask " nq lastd
      exit 0
    }' 2>/dev/null)
  case $_ask in ask\ [0-9]*) ;; *) return 1 ;; esac
  # AD3: a paragraph that names D-numbers, every one raised by THIS session (sessions/<id>.dec, third field), and holds at most one question, points at
  # a decision that exists: it is not asked again. One foreign number, or two sentences ending in ?, and it is checked as any other.
  set -- $_ask
  _nq=$2; shift 2
  if [ "$_nq" -lt 2 ] && [ $# -gt 0 ] && [ -s "$dir/sessions/$_as.dec" ]; then
    _all=1
    for _dn in "$@"; do
      awk -F'\t' -v n="${_dn#D-}" '$3 == n { f = 1 } END { exit !f }' "$dir/sessions/$_as.dec" 2>/dev/null || { _all=; break; }
    done
    [ -z "$_all" ] || return 1
  fi
  [ $(( $(date +%s) - _t0 )) -lt 2 ] || return 1
  # Marked asked this turn: a stamp newer than the previous Stop. With no previous Stop known, only a recent stamp counts (a resumed session's old one does not).
  _aa=0; [ -f "$dir/sessions/$_as.asked-at" ] && read -r _aa < "$dir/sessions/$_as.asked-at"
  case $_aa in ''|*[!0-9]*) _aa=0 ;; esac
  _this=
  if [ "$_aa" -gt "$_prev" ]; then
    if [ "$_prev" -gt 0 ] || [ $((_t0 - _aa)) -lt 21600 ]; then _this=1; fi
  fi
  [ -z "$_this" ] || return 1
  printf '%s\n' '{"decision":"block","reason":"You asked a person something but posted nothing to the Mind. Pick one. (1) Small and reversible (under 30 minutes to undo) and you know the answer: do it now, say what you did, and end the turn. (2) Already raised: name its D-number in your message and end the turn. (3) Otherwise post it with raise_decision: kind decide (with options) or do, impact blocked | slowed | nice, goalId = the task of the goal you work on. If the person is chatting with you right now, pass revealAfterMinutes: 15 and withdraw it if they answer here. If you have no Mind tools, say so in one line. Then end the turn."}' >&3 || return 1
  : > "$dir/sessions/$_as.blocked" 2>/dev/null
  return 0
}

# PU7: `mind-checkin self-update`, detached, at most once a minute machine-wide, so a newer plugin copy's scripts are installed at the next tool call
# (or turn end) of any session, with no restart. The hot path forks nothing: stamps/self-update-due carries a time a minute after the last start, and
# `true >` gives self-update-now the time of this call (the same trick as the hello stamp). MIND_SELF_UPDATE is set by self-update itself (the shim
# it runs starts this hook once), so that run never starts another.
selfupdate_note() {
  [ -z "${MIND_SELF_UPDATE:-}" ] || return 0
  _us="$dir/stamps/self-update"
  if [ -f "$_us-due" ] && true > "$_us-now" && [ "$_us-due" -nt "$_us-now" ]; then return 0; fi
  _ul=0
  [ -f "$_us" ] && read -r _ul < "$_us"
  case $_ul in ''|*[!0-9]*) _ul=0 ;; esac
  _un=$(date +%s) || return 0
  [ $((_un - _ul)) -ge 60 ] || return 0
  mkdir -p "$dir/stamps" || return 0
  printf '%s\n' "$_un" > "$_us"
  _ud=$(date -r "$((_un + 60))" +%Y%m%d%H%M.%S 2>/dev/null || date -d "@$((_un + 60))" +%Y%m%d%H%M.%S 2>/dev/null) && [ -n "$_ud" ] && touch -t "$_ud" "$_us-due" 2>/dev/null
  if [ "${MIND_CHECKIN_FOREGROUND:-}" = 1 ]; then
    sh "$here/mind-checkin" self-update </dev/null
  else
    ( sh "$here/mind-checkin" self-update </dev/null >/dev/null 2>&1 3>&- & )
  fi
  return 0
}

# SK6 - background agents. At a Stop, the subagents dir of this session's transcript (<transcript minus .jsonl>/subagents) is looked at: when an
# agent-*.meta.json is neither finished nor worktreeCleanlyRemoved, sessions/<id>.agents (line 1 the dir, line 2 the epoch it was first seen) is
# written, so the relay has a reason to stay up and check the transcripts' ages (mind-relay agents_check). No live agent: the marker is removed.
# The path is the FIRST transcript_path of the input and must lie under ~/.claude/projects (no "..", plain characters only).
agents_note() {
  [ -z "$sub" ] || return 0
  _tp=$(printf '%s' "$top" | grep -oE '"transcript_path" *: *"([^"\\]|\\.)*"' | head -n 1 | sed -E 's/^"transcript_path" *: *"//; s/"$//')
  case $_tp in "$HOME"/.claude/projects/*.jsonl) ;; *) return 0 ;; esac
  case $_tp in *..*|*[!A-Za-z0-9_./-]*) return 0 ;; esac
  _sd=${_tp%.jsonl}/subagents
  _am="$dir/sessions/$sid.agents"
  _live=
  [ -d "$_sd" ] && _live=$(grep -L -E '"(finished|worktreeCleanlyRemoved)" *: *true' "$_sd"/agent-*.meta.json 2>/dev/null | head -n 1)
  if [ -z "$_live" ]; then rm -f "$_am"; return 0; fi
  _old=; [ -f "$_am" ] && read -r _old < "$_am"
  [ "$_old" = "$_sd" ] && return 0
  mkdir -p "$dir/sessions" || return 0
  printf '%s\n%s\n' "$_sd" "$(date +%s)" > "$_am"
}

# The Stop hook (`sh mind-checkin-hook.sh stop`, run when a turn ends): a session that ended its turn to wait would otherwise lose its
# relay for good, because only a later tool call restarts it. Cheap: no network unless the relay is started; prints nothing.
if [ "$mode" = watch ]; then
  relay_ensure "$sid" register
  exit 0
fi
if [ "$mode" = stop ]; then
  selfupdate_note
  # SK6: before the ask check, which may end this hook.
  agents_note
  # IG11: a block is printed on fd 3 and ends this hook: the relay is proven and restarted by the next Stop.
  ask_check "$sid" && exit 0
  relay_prove "$sid"
  relay_stamp idle
  [ -s "$dir/sessions/$sid.bind" ] || [ -s "$dir/sessions/$sid.follow" ] || [ -s "$dir/sessions/$sid.jobs" ] || [ -s "$dir/sessions/$sid.watches" ] || [ -s "$dir/sessions/$sid.agents" ] || keyed_watches "$sid" || exit 0
  if [ -s "$dir/sessions/$sid.agents" ]; then relay_ensure "$sid" register; else relay_ensure "$sid"; fi
  exit 0
fi
relay_prove "$sid"
relay_stamp busy

# BS2 - the hello: this session says it exists, so the Mind can list it under a task even when it never called report or raise_decision. Runs before every
# early exit below (the bind branch, the "nothing bound" exit); a subagent (agent_id) sends nothing. Own stamp, once per 5 minutes per session; the send
# is detached like the check-in's, never blocks and prints nothing. The cwd and the transcript path are the hook input's own top-level fields.
hello_note() {
  [ -z "$sub" ] || return 0
  # Only a Claude Code session id (a lower-case UUID) says hello: the server takes nothing else, and it names the stamp files.
  _hx='[0-9a-f]'
  case $sid in $_hx$_hx$_hx$_hx$_hx$_hx$_hx$_hx-$_hx$_hx$_hx$_hx-$_hx$_hx$_hx$_hx-$_hx$_hx$_hx$_hx-$_hx$_hx$_hx$_hx$_hx$_hx$_hx$_hx$_hx$_hx$_hx$_hx) ;; *) return 0 ;; esac
  _hs="$dir/stamps/$sid.hello"
  # The hot path, no fork: stamps/<id>.hello-due carries a time 5 minutes after the last hello (set below); `true >` gives hello-now the time of
  # this call (a regular builtin: a failed redirection does not end the hook). Due newer than now: not yet.
  if [ -f "$_hs-due" ] && true > "$_hs-now" && [ "$_hs-due" -nt "$_hs-now" ]; then return 0; fi
  _hl=0
  [ -f "$_hs" ] && read -r _hl < "$_hs"
  case $_hl in ''|*[!0-9]*) _hl=0 ;; esac
  _hn=$(date +%s) || return 0
  [ $((_hn - _hl)) -ge 300 ] || return 0
  mkdir -p "$dir/stamps" || return 0
  printf '%s\n' "$_hn" > "$_hs"
  # BSD date -r EPOCH, else GNU / busybox date -d @EPOCH; neither: no due file, and every call takes the date path above (as before).
  _hd=$(date -r "$((_hn + 300))" +%Y%m%d%H%M.%S 2>/dev/null || date -d "@$((_hn + 300))" +%Y%m%d%H%M.%S 2>/dev/null) && [ -n "$_hd" ] && touch -t "$_hd" "$_hs-due" 2>/dev/null
  # The cwd and the transcript path: top-level JSON strings. \\ \/ \" are unescaped; any other escape (\u, \n...) reads as no value (no cwd: the
  # folder name is "Claude Code session"). A Windows path (C:\\Users\\x) is kept.
  _hc=$(printf '%s' "$top" | sed -n -E 's/.*"cwd" *: *"(([^"\\]|\\.)*)".*/\1/p' | head -n 1 | hello_unesc)
  _ht=$(printf '%s' "$top" | sed -n -E 's/.*"transcript_path" *: *"(([^"\\]|\\.)*)".*/\1/p' | head -n 1 | hello_unesc)
  if [ "${MIND_CHECKIN_FOREGROUND:-}" = 1 ]; then
    MIND_HELLO_CWD=$_hc MIND_HELLO_TP=$_ht sh "$here/mind-checkin" hello-send "$sid" </dev/null
  else
    ( MIND_HELLO_CWD=$_hc MIND_HELLO_TP=$_ht sh "$here/mind-checkin" hello-send "$sid" </dev/null >/dev/null 2>&1 3>&- & )
  fi
  return 0
}
# stdin: a JSON string's body; stdout: it unescaped, or nothing when it holds an escape other than \\ \/ \".
hello_unesc() {
  awk '{ o = ""; r = $0
    while ((p = index(r, "\\")) > 0) { c = substr(r, p + 1, 1); if (c != "\\" && c != "/" && c != "\"") exit; o = o substr(r, 1, p - 1) c; r = substr(r, p + 2) }
    print o r; exit }'
}
hello_note
selfupdate_note

# IG11 - the ask check's proof that the session posted: `sessions/<id>.asked-at` (epoch) when this tool call put something to the Mind - a Mind tool
# (raise_decision, wait_for_decisions, watch, request_work, request_test_run, request_experiment) whose reply is not an error, a Bash
# `mind-checkin watch`, or a REPL call whose input names one of those tools (REPL sessions record MCP calls under REPL). A subagent's call counts too.
asked_note() {
  case $tool in
    mcp__*__raise_decision|mcp__*__wait_for_decisions|mcp__*__watch|mcp__*__request_work|mcp__*__request_test_run|mcp__*__request_experiment|Bash|REPL) ;;
    *) return 0 ;;
  esac
  _ar=${prefix#*'"tool_input"'}
  [ "$_ar" != "$prefix" ] || return 0
  _aargs=${_ar%%'"tool_response"'*}
  _aresp=${_ar#*'"tool_response"'}
  case $tool in
    Bash) printf '%s' "$_aargs" | sed -e 's/\\"//g' -e 's/\\t/ /g' | grep -Eq 'mind-checkin[A-Za-z0-9_./~-]*[[:space:]]+watch([^A-Za-z0-9_-]|$)' || return 0 ;;
    REPL) printf '%s' "$_aargs" | grep -Eq -e 'mcp__[A-Za-z0-9_-]*__(raise_decision|wait_for_decisions|watch|request_work|request_test_run|request_experiment)([^A-Za-z0-9_]|$)' -e '(^|[^A-Za-z0-9_])(raise_decision|wait_for_decisions|request_work|request_test_run|request_experiment)([^A-Za-z0-9_]|$)' || return 0 ;;
    *) if [ "$_aresp" != "$_ar" ] && printf '%s' "$_aresp" | grep -Eq '"is_?[Ee]rror" *: *true'; then return 0; fi ;;
  esac
  mkdir -p "$dir/sessions" || return 0
  date +%s > "$dir/sessions/$sid.asked-at.tmp.$$" && mv -f "$dir/sessions/$sid.asked-at.tmp.$$" "$dir/sessions/$sid.asked-at"
  return 0
}
asked_note

# BT23 - job results wake the session. The reply of request_work / request_test_run / request_experiment names the job ids; one group line
# `J <writtenEpoch> <jobId>...` goes to the session's own sessions/<id>.jobs (append only: the relay appends `D <jobId>` to the same file,
# it never rewrites it). The ids come from the REPLY, never from the input (a model's own words), and only for a server an origin names,
# so a local Mind's job id is never polled on the hosted one. A repeat (`created: false`) whose ids a line already holds writes nothing.
# A request is also a tool call: this only notes the job, and the hook goes on to the normal check-in path below (a bound session still checks in).
jobs_note() {
  [ -z "$sub" ] || return 0
  server=$(printf '%s' "$tool" | sed -E 's/^mcp__(.*)__request_(work|test_run|experiment)$/\1/')
  case $server in ''|*[!A-Za-z0-9_-]*) return 0 ;; esac
  rest=${prefix#*'"tool_input"'}
  resp=${rest#*'"tool_response"'}
  [ "$resp" != "$rest" ] || return 0
  if printf '%s' "$resp" | grep -Eq '"is_?[Ee]rror" *: *true'; then return 0; fi
  grep -qx -- "$server" "$dir"/origins/*/servers 2>/dev/null || return 0
  jids=$(printf '%s' "$resp" | grep -oE '\\*"jobId\\*" *: *\\*"[A-Za-z0-9_-]{1,64}' | sed -E 's/.*"([A-Za-z0-9_-]+)$/\1/' | awk '!s[$0]++' | head -n 10 | tr '\n' ' ')
  [ -n "$jids" ] || return 0
  mkdir -p "$dir/sessions" || return 0
  if printf '%s' "$resp" | grep -Eq '\\*"created\\*" *: *false' && [ -f "$dir/sessions/$sid.jobs" ]; then
    known=y
    for j in $jids; do grep -Eq "^J [0-9]+( [A-Za-z0-9_-]+)* $j( |\$)" "$dir/sessions/$sid.jobs" || known=; done
    [ -z "$known" ] || return 0
  fi
  printf 'J %s %s\n' "$(date +%s)" "${jids% }" >> "$dir/sessions/$sid.jobs" || return 0
  relay_ensure "$sid" register
  return 0
}
case $tool in
  mcp__*__request_work|mcp__*__request_test_run|mcp__*__request_experiment) jobs_note ;;
esac

# BT30 - a `watch` reply: `W <writtenEpoch> <watchId>` to the socket's relays/KEY.watches (PP20 a; sessions/<id>.watches when there is no socket;
# append only, the relay appends `D <watchId>`). Like the J line, the id comes from the REPLY, never the input, for a server an origin names.
# A repeat (`created: false`) of an id the file already holds writes nothing.
watch_note() {
  [ -z "$sub" ] || return 0
  server=$(printf '%s' "$tool" | sed -E 's/^mcp__(.*)__watch$/\1/')
  case $server in ''|*[!A-Za-z0-9_-]*) return 0 ;; esac
  rest=${prefix#*'"tool_input"'}
  resp=${rest#*'"tool_response"'}
  [ "$resp" != "$rest" ] || return 0
  if printf '%s' "$resp" | grep -Eq '"is_?[Ee]rror" *: *true'; then return 0; fi
  # Set, then look (BT29): a watch that fired in the creation request told the session in this very reply; a W line would wake it again.
  if printf '%s' "$resp" | grep -Eq '\\*"state\\*" *: *\\*"fired'; then return 0; fi
  grep -qx -- "$server" "$dir"/origins/*/servers 2>/dev/null || return 0
  wid=$(printf '%s' "$resp" | grep -oE '\\*"watchId\\*" *: *\\*"[A-Za-z0-9_-]{1,64}' | head -n 1 | sed -E 's/.*"([A-Za-z0-9_-]+)$/\1/')
  [ -n "$wid" ] || return 0
  wf="$dir/sessions/$sid.watches"
  if [ -n "${CLAUDE_CODE_MESSAGING_SOCKET:-}" ]; then
    wk=$(printf '%s' "$CLAUDE_CODE_MESSAGING_SOCKET" | cksum); wk=${wk%% *}
    wf="$dir/relays/$wk.watches"
  fi
  mkdir -p "${wf%/*}" || return 0
  grep -Eq "^W [0-9]+ $wid\$" "$wf" 2>/dev/null && return 0
  printf 'W %s %s\n' "$(date +%s)" "$wid" >> "$wf" || return 0
  relay_ensure "$sid" register
  return 0
}
case $tool in
  mcp__*__watch) watch_note ;;
esac

case $tool in
  mcp__*__report|mcp__*__raise_decision|mcp__*__follow_task)
    server=$(printf '%s' "$tool" | sed -E 's/^mcp__(.*)__(report|raise_decision|follow_task)$/\1/')
    kind=${tool##*__}
    case $server in ''|*[!A-Za-z0-9_-]*) exit 0 ;; esac
    rest=${prefix#*'"tool_input"'}
    args=${rest%%'"tool_response"'*}
    resp=${rest#*'"tool_response"'}
    # A reply that says it failed binds nothing (Claude Code fires PostToolUseFailure for real failures).
    if [ "$resp" != "$rest" ] && printf '%s' "$resp" | grep -Eq '"is_?[Ee]rror" *: *true'; then exit 0; fi
    if [ "$kind" = report ]; then field=taskId; else field=subjectId; fi
    if [ "$kind" = follow_task ]; then
      # BT18: the task and the expiry come from the REPLY, never the input (a model's own words): a follow that Mind did not accept binds nothing.
      # The reply may be plain JSON or JSON inside a JSON string (quotes escaped), hence the optional backslashes.
      fact=$(printf '%s' "$args" | sed -n -E 's/.*"action" *: *"(follow|unfollow)".*/\1/p' | head -n 1)
      [ -n "$fact" ] || exit 0
      task=$(printf '%s' "$resp" | grep -oE '\\*"taskId\\*" *: *\\*"[A-Za-z0-9_-]{1,100}' | head -n 1 | sed -E 's/.*"([A-Za-z0-9_-]+)$/\1/')
      fexp=0
      if [ "$fact" = follow ]; then
        fexp=$(printf '%s' "$resp" | grep -oE '\\*"expiresEpoch\\*" *: *[0-9]{9,11} *\}' | tail -n 1 | grep -oE '[0-9]{9,11}')
        case $fexp in ''|*[!0-9]*) exit 0 ;; esac
      fi
    else
      task=$(printf '%s' "$args" | sed -n -E "s/.*\"$field\" *: *\"([A-Za-z0-9_-]{1,100})\".*/\\1/p" | head -n 1)
    fi
    [ -n "$task" ] || exit 0
    # Only a server the sign-in file names counts, so a localhost task id is never posted to a hosted Mind.
    if ! grep -qx -- "$server" "$dir"/origins/*/servers 2>/dev/null; then
      # Leave a note (BT17): `mind-checkin status` names servers that report but are not linked. Never a task id.
      now=$(date +%s) || exit 0
      # One line per server per 5 minutes (the tail is enough to see that), and the file stays under 16 KB.
      seen=
      if [ -f "$dir/unlinked" ]; then
        seen=$(tail -n 50 "$dir/unlinked" | awk -F'\t' -v s="$server" -v min=$((now - 300)) '$2 == s && $1 >= min { print "y"; exit }')
      fi
      if [ -z "$seen" ]; then
        printf '%s\t%s\n' "$now" "$server" >> "$dir/unlinked" || exit 0
        if [ $(wc -c < "$dir/unlinked") -gt 16384 ]; then
          tail -n 200 "$dir/unlinked" > "$dir/unlinked.tmp.$$" && mv -f "$dir/unlinked.tmp.$$" "$dir/unlinked"
        fi
      fi
      exit 0
    fi
    if [ "$kind" = follow_task ]; then
      # A follow lives in its own file, never in the binding file: the parsers of that file drop a binding on any line that is not a live B.
      # <epoch> TAB <server> TAB <task> TAB <expiry epoch, 0 = unfollowed>. A follow never sends a check-in and never moves a bar.
      mkdir -p "$dir/sessions" || exit 0
      printf '%s\t%s\t%s\t%s\n' "$(date +%s)" "$server" "$task" "$fexp" >> "$dir/sessions/$sid.follow"
      relay_ensure "$sid" register
      exit 0
    fi
    # BT20: the id of what this session just wrote, so the relay can drop a notice about the session's own report.
    own=$(printf '%s' "$resp" | grep -oE '\\*"id\\*" *: *\\*"[A-Za-z0-9_-]{1,64}' | head -n 1 | sed -E 's/.*"([A-Za-z0-9_-]+)$/\1/')
    flag=B
    if [ "$kind" = report ] && printf '%s' "$args" | grep -Eq '"status" *: *"done"'; then flag=D; fi
    mkdir -p "$dir/sessions" || exit 0
    # NS2: an optional 5th field says why the binding was written: `w` for a report (the session works the task), `r` for a raise_decision
    # (it only asked). The 4th field stays B, so a parser that reads four fields still keeps the binding. A D line carries no 5th field.
    if [ "$flag" = B ]; then
      if [ "$kind" = raise_decision ]; then why=r; else why=w; fi
      printf '%s\t%s\t%s\t%s\t%s\n' "$(date +%s)" "$server" "$task" "$flag" "$why" >> "$dir/sessions/$sid.bind"
    else
      printf '%s\t%s\t%s\t%s\n' "$(date +%s)" "$server" "$task" "$flag" >> "$dir/sessions/$sid.bind"
    fi
    # NS4: the decision this session raised, apart from .own (which mixes report ids and is cut by count): `epoch TAB id`, 7 days, at most 1000 lines.
    if [ "$kind" = raise_decision ] && [ -n "$own" ]; then
      dnow=$(date +%s)
      # AD3: the third field is the D-number (the reply's "number"), empty when the reply has none.
      dnum=$(printf '%s' "$resp" | grep -oE '\\*"number\\*" *: *[0-9]{1,9}' | head -n 1 | grep -oE '[0-9]+$')
      printf '%s\t%s\t%s\n' "$dnow" "$own" "$dnum" >> "$dir/sessions/$sid.dec"
      # Rewritten only when there is something to cut (a first line past 7 days, or over 1000 lines): a rewrite on every raise could lose the id
      # that a parallel raise's hook appends between this read and the mv.
      dfirst=; read -r dfirst _ < "$dir/sessions/$sid.dec" || dfirst=
      case $dfirst in ''|*[!0-9]*) dfirst=0 ;; esac
      if [ "$dfirst" -lt $((dnow - 604800)) ] || [ "$(wc -l < "$dir/sessions/$sid.dec")" -gt 1000 ]; then
        awk -F'\t' -v min="$((dnow - 604800))" '$1 + 0 >= min' "$dir/sessions/$sid.dec" | tail -n 1000 > "$dir/sessions/$sid.dec.tmp.$$" && mv -f "$dir/sessions/$sid.dec.tmp.$$" "$dir/sessions/$sid.dec"
      fi
    fi
    if [ -n "$own" ]; then
      printf '%s\n' "$own" >> "$dir/sessions/$sid.own"
      if [ "$(wc -l < "$dir/sessions/$sid.own")" -gt 260 ]; then
        tail -n 200 "$dir/sessions/$sid.own" > "$dir/sessions/$sid.own.tmp.$$" && mv -f "$dir/sessions/$sid.own.tmp.$$" "$dir/sessions/$sid.own"
      fi
    fi
    relay_ensure "$sid" register
    exit 0
    ;;
esac

# Nothing bound in this session: nothing to send. A session that only follows still gets its relay (BT18), but never a check-in.
if [ ! -s "$dir/sessions/$sid.bind" ]; then
  { [ -s "$dir/sessions/$sid.follow" ] || [ -s "$dir/sessions/$sid.jobs" ] || [ -s "$dir/sessions/$sid.watches" ] || keyed_watches "$sid"; } && relay_ensure "$sid"
  exit 0
fi
relay_ensure "$sid"
now=$(date +%s) || exit 0
# The stamp holds the epoch of the last check-in, so no find (Windows has its own) is involved.
last=0
read -r last < "$dir/stamps/$sid" || last=0
case $last in ''|*[!0-9]*) last=0 ;; esac
if [ $((now - last)) -lt 300 ]; then exit 0; fi
mkdir -p "$dir/stamps" || exit 0
printf '%s\n' "$now" > "$dir/stamps/$sid"
if [ "${MIND_CHECKIN_FOREGROUND:-}" = 1 ]; then
  sh "$here/mind-checkin" send "$sid" </dev/null
else
  ( sh "$here/mind-checkin" send "$sid" </dev/null >/dev/null 2>&1 3>&- & )
fi
exit 0
