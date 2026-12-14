#!/usr/bin/env bash
# One heavy job at a time on this Mac. A full `swift test`, an engine build, the WebKit pass,
# a release build and a performance measurement each take this lock, so they queue instead of
# running on top of each other (timing flakes at load ~50; one spoiled performance baseline).
# The jobs that wait get the lock in the order they came (a queue of tickets, below).
#
# Usage: scripts/heavy-job.sh [--try] [--timeout S] <name> -- <command…>
#        scripts/heavy-job.sh --status
#        scripts/heavy-job.sh [--try] [--timeout S] --hold <name> <seconds>
#        scripts/heavy-job.sh --release <name>
#        scripts/heavy-job.sh --detach <log> [--try] [--timeout S] <name> -- <command…>
#        scripts/heavy-job.sh [--timeout S] --await <name>
#
#   <name> -- <command…>   run the command holding the lock; the lock is freed when the command
#                          ends or this script is signalled (the signal is passed on to it)
#   --try                  if the lock is taken, or another job is first in the queue, exit 75
#                          instead of waiting
#   --timeout S            wait S seconds, then exit 75
#   --status               print "free", or who holds the lock, since when and with what command;
#                          then the jobs that wait, in the order they get the lock
#   --hold <name> <s>      take the lock for a window of <s> seconds (a performance slot, a
#                          release) and return; it is kept until the time runs out or
#                          --release <name>. The <s> seconds count from the moment the hold
#                          gets the lock, not from when it was asked for. A hold has the next
#                          turn: it waits only for the job that is running and for holds asked
#                          for before it. A command run as the same <name> runs inside the
#                          window, wherever it stood in the queue, and the window does not end
#                          while such a command is still running.
#                          Ask for the hold before its command gets the lock. A command of the
#                          same <name> that already has the lock is not a window: the hold waits
#                          for it to end and then opens a window with nothing in it. End that
#                          one with --release <name>, or stop the --hold while it still waits.
#   --release <name>       end a --hold early; only the name that holds it can
#   --detach <log>         start the job in the background (nohup, output to <log>) and return
#                          once it is recorded as started; prints the line to wait with
#   --await <name>         wait, printing nothing, until the newest job of that name has ended,
#                          then print one line and exit with its exit status. A job that is
#                          not there yet is waited for DARNI_HEAVY_JOB_AWAIT_GRACE seconds
#                          (default 30), then 66; 70 the job died without a result (SIGKILL);
#                          with --timeout S, 75 after S seconds (the job keeps running).
#                          <name> can also be the job id --detach printed.
#
# An agent's way to wait: start the job with --detach, then make ONE call to --await (in the
# background, if the tool allows) and let it wake you. Do not poll --status or tail the log.
#
# Waiting is the default; who holds the lock is printed at once and then once a minute.
# The lock is a directory (mkdir is atomic): ~/Library/Caches/darni-heavy-job.lock, with a file
# `owner` (pid, name, start time, command). A lock whose pid is gone is stale: the next job
# takes it over and says so.
#
# The queue is the directory beside it, darni-heavy-job.lock.queue. A job that waits takes a
# ticket there, a file `q.<class>.<number>` (class 0 a hold, 1 a command) with its pid, name and
# time; the number is one more than the highest there, so a job that frees the lock and asks
# again stands behind everybody who waited meanwhile. Only the first ticket tries for the lock.
# A ticket whose pid is gone is removed by whoever stands behind it. A ticket whose job gives no
# sign of life (it is stopped, or hung) is passed over after DARNI_HEAVY_JOB_ASLEEP seconds and
# keeps its place for when it wakes. The queue only decides who tries: the lock itself is the
# same mkdir as before, so a checkout with the older script (no queue) still shares the lock
# safely; its jobs just do not stand in line (--status says so of a holder).
#
# Records, beside the lock and never in it (the older script ignores them):
#   darni-heavy-job.history.tsv  one line per finished job: name, kind (run, join: inside a hold,
#                                hold: the window), start (when it asked), wait seconds, run
#                                seconds, exit status. --status gives the median run time of a
#                                name's last 20 successful runs.
#   darni-heavy-job.jobs/        per job <name>.<epoch>.<pid>.run (pid, name, command) when it asks
#                                for the lock, and .done (its exit status) when it ends, also when
#                                it gave up (75) or was stopped. Files older than 7 days go.
#
# Nesting: the command runs with DARNI_HEAVY_JOB_HELD=<name>. With that variable set, this
# script runs its command directly, so a script that holds the lock can call another script
# that takes it.
#
# From a script that needs the lock for a part of its run, source this file:
#   source "$SHELL_DIR/scripts/heavy-job.sh"
#   heavy_job_begin <name>     # waits; the lock belongs to the script's own pid
#   …
#   heavy_job_end              # also run at exit, when the script has no EXIT trap of its own
#
# Environment: DARNI_HEAVY_JOB_LOCK    another lock path (tests never touch the real one)
#              DARNI_HEAVY_JOB_POLL    seconds between tries while waiting (default 1); with
#                                      the queue a shorter one wins nothing over other jobs
#              DARNI_HEAVY_JOB_REPORT  seconds between "waiting for" lines (default 60)
#              DARNI_HEAVY_JOB_ASLEEP  seconds without a sign of life after which a waiting
#                                      job is passed over (default 30)
#              DARNI_HEAVY_JOB_AWAIT_GRACE  seconds --await waits for a job to appear (30)
# Exit status: the command's own; 75 the lock was not obtained (--try, --timeout);
#              64 wrong usage; 1 --release refused; --await: the job's own, 66 no such job,
#              70 no result, 75 --timeout.

_hj_lock() { printf '%s' "${DARNI_HEAVY_JOB_LOCK:-$HOME/Library/Caches/darni-heavy-job.lock}"; }
# Beside the lock, not in it: a job that frees the lock removes the whole lock directory.
_hj_queue() { printf '%s.queue' "$(_hj_lock)"; }
_hj_say() { echo "heavy-job: $*" >&2; }

# _hj_field KEY FILE: the value of KEY in an owner file (read as text, never run).
_hj_field() { sed -n "/^$1=/{s///p;q;}" "$2" 2>/dev/null || true; }

# When a pid started; empty when it is gone. Kept with the pid, so a reused pid is not the owner.
_hj_pstart() {
  local started
  started="$(LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null || true)"
  started="${started#"${started%%[![:space:]]*}"}"
  printf '%s' "${started%"${started##*[![:space:]]}"}"
}

_hj_alive() {
  local pid recorded now tries=0
  pid="$(_hj_field pid "$1")"
  [[ $pid =~ ^[0-9]+$ ]] || return 1
  now="$(_hj_pstart "$pid")"
  # An empty answer from ps is not proof the holder is gone: under heavy load ps can come back
  # empty for a live process, and two waiters then took over one lock together. Only a pid that
  # kill -0 no longer finds is gone; while it is found, ask ps again, and if ps still says
  # nothing, count the holder alive.
  while [[ -z $now ]]; do
    kill -0 "$pid" 2>/dev/null || return 1
    (( tries++ < 3 )) || return 0
    sleep 0.2
    now="$(_hj_pstart "$pid")"
  done
  recorded="$(_hj_field pstart "$1")"
  [[ -z $recorded || $recorded == "$now" ]]
}

_hj_age() {
  local modified
  modified="$(stat -f %m "$1" 2>/dev/null || true)"
  [[ $modified =~ ^[0-9]+$ ]] || { echo 0; return 0; }
  echo $(( $(date +%s) - modified ))
}

_hj_clock() { date -r "$1" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "$1"; }

# The records beside the lock: <lock without .lock>.history.tsv and <…>.jobs.
_hj_base() { local lock; lock="$(_hj_lock)"; printf '%s' "${lock%.lock}"; }
_hj_history() { printf '%s.history.tsv' "$(_hj_base)"; }
_hj_jobs() { printf '%s.jobs' "$(_hj_base)"; }

# _hj_job_start NAME COMMAND: this job's .run file; _HJ_JOB is its id. A record that cannot be
# written never stops a job.
_hj_job_start() {
  local jobs id
  _HJ_JOB="" _HJ_ASKED="$(date +%s)" _HJ_GOT=""
  jobs="$(_hj_jobs)"
  mkdir -p "$jobs" 2>/dev/null || return 0
  id="$1.$_HJ_ASKED.$$"
  {
    printf 'pid=%s\n' "$$"
    printf 'pstart=%s\n' "$(_hj_pstart "$$")"
    printf 'name=%s\n' "$1"
    printf 'asked=%s\n' "$_HJ_ASKED"
    printf 'command=%s\n' "${2//$'\n'/ }"
  } >"$jobs/$id.run.new" 2>/dev/null && mv -f "$jobs/$id.run.new" "$jobs/$id.run" 2>/dev/null && _HJ_JOB="$id"
  return 0
}

# _hj_job_done STATUS: the .done file of this job, once.
_hj_job_done() {
  local jobs id="${_HJ_JOB:-}"
  _HJ_JOB=""
  [[ -n $id ]] || return 0
  jobs="$(_hj_jobs)"
  printf '%s\n' "$1" >"$jobs/$id.done.new" 2>/dev/null && mv -f "$jobs/$id.done.new" "$jobs/$id.done" 2>/dev/null
  find "$jobs" -type f -mtime +7 -delete 2>/dev/null || true
  return 0
}

# _hj_record NAME KIND ASKED GOT STATUS: one line of the history, appended in one write.
_hj_record() {
  local history now
  [[ $3 =~ ^[0-9]+$ && $4 =~ ^[0-9]+$ ]] || return 0
  history="$(_hj_history)"
  now="$(date +%s)"
  [[ -e $history ]] || ( set -C; printf 'name\tkind\tstart\twait_s\trun_s\texit\n' >"$history" ) 2>/dev/null || true
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$(date -r "$3" '+%Y-%m-%dT%H:%M:%S%z')" $(( $4 - $3 )) $(( now - $4 )) "$5" \
    >>"$history" 2>/dev/null || true
}

# _hj_median NAME [KIND]: the median run seconds of NAME's last 20 successful runs, and how many
# runs that is ("754 5"); nothing when there are none.
_hj_median() {
  local history
  history="$(_hj_history)"
  [[ -f $history ]] || return 0
  awk -F'\t' -v name="$1" -v kind="${2:-}" \
    'NR > 1 && $1 == name && $6 == "0" && (kind == "" || $2 == kind) && $5 ~ /^[0-9]+$/ { runs[n++ % 20] = $5 }
     END { if (!n) exit; if (n > 20) n = 20
           for (i = 0; i < n; i++) for (j = i + 1; j < n; j++) if (runs[j] + 0 < runs[i] + 0) { t = runs[i]; runs[i] = runs[j]; runs[j] = t }
           m = (n % 2) ? runs[(n - 1) / 2] : int((runs[n / 2 - 1] + runs[n / 2]) / 2)
           print m, n }' "$history" 2>/dev/null
}

# 754 → "13 min"; 40 → "40 s".
_hj_minutes() { if (( $1 < 90 )); then echo "$1 s"; else echo "$(( ($1 + 30) / 60 )) min"; fi; }

# _hj_write_owner PID NAME KIND UNTIL TOKEN COMMAND [fresh]: written beside the file, then
# renamed over it; with "fresh" (a lock this job has just made) linked into place instead, which
# fails if a contender has written one first.
_hj_write_owner() {
  local lock new command="${6//$'\n'/ }"
  lock="$(_hj_lock)"
  new="$lock/owner.new.$$"
  {
    printf 'pid=%s\n' "$1"
    printf 'pstart=%s\n' "$(_hj_pstart "$1")"
    printf 'name=%s\n' "$2"
    printf 'kind=%s\n' "$3"
    printf 'started=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
    printf 'until=%s\n' "$4"
    printf 'token=%s\n' "$5"
    printf 'command=%s\n' "$command"
    printf 'queue=1\n'   # written by a script that stands in the queue
  } >"$new" 2>/dev/null || return 1
  if [[ ${7:-} == fresh ]]; then
    ln "$new" "$lock/owner" 2>/dev/null || { rm -f "$new"; return 1; }
    rm -f "$new"
  else
    mv -f "$new" "$lock/owner" 2>/dev/null
  fi
}

_hj_describe() {
  local owner="$1" name pid
  name="$(_hj_field name "$owner")"
  pid="$(_hj_field pid "$owner")"
  if [[ ! -f $owner ]]; then
    echo "a job that is taking or freeing the lock"
  elif [[ "$(_hj_field kind "$owner")" == hold ]]; then
    echo "$name (a hold, pid $pid) since $(_hj_field started "$owner"), until $(_hj_clock "$(_hj_field until "$owner")")"
  else
    echo "$name (pid $pid) since $(_hj_field started "$owner"): $(_hj_field command "$owner")"
  fi
}

# Commands running inside a hold leave join.<pid> in the lock; true while one of them is alive.
_hj_joined() {
  local lock file pid
  lock="$(_hj_lock)"
  for file in "$lock"/join.*; do
    [[ -e $file ]] || continue
    pid="${file##*.}"
    if [[ -n "$(_hj_pstart "$pid")" && "$(_hj_pstart "$pid")" == "$(cat "$file" 2>/dev/null || true)" ]]; then return 0; fi
    rm -f "$file"
  done
  return 1
}

# The queue. _HJ_TICKET is this job's ticket while it waits; beat.<ticket> beside it is
# rewritten at every try, and its age says whether the job is still trying.
_hj_beat() { printf '%s/beat.%s' "${1%/*}" "${1##*/}"; }

_hj_ticket_describe() {
  local what="pid"
  [[ "$(_hj_field kind "$1")" != hold ]] || what="a hold, pid"
  echo "$(_hj_field name "$1") ($what $(_hj_field pid "$1")), waiting since $(_hj_field since "$1")"
}

# _hj_asleep TICKET: its job has given no sign of life for too long (a job that polls slowly is
# given that much longer).
_hj_asleep() {
  local age limit="${DARNI_HEAVY_JOB_ASLEEP:-30}" poll
  [[ $limit =~ ^[0-9]+$ ]] || limit=30
  age="$(_hj_age "$(_hj_beat "$1")")"
  (( age > limit )) || return 1
  poll="$(_hj_field poll "$1")"
  poll="${poll%%.*}"
  [[ $poll =~ ^[0-9]+$ ]] || poll=0
  (( age > limit + 2 * poll ))
}

# _hj_enqueue NAME KIND: a ticket at the back of its class. The ticket is written beside the
# queue's tickets and linked into place: ln fails if the number is taken, and a ticket is whole
# from the moment it is there.
_hj_enqueue() {
  local name="$1" class=1 queue new file last ticket tries=0
  [[ $2 != hold ]] || class=0
  queue="$(_hj_queue)"
  mkdir -p "$queue" 2>/dev/null || return 1
  new="$queue/new.$$"
  {
    printf 'pid=%s\n' "$$"
    printf 'pstart=%s\n' "$(_hj_pstart "$$")"
    printf 'name=%s\n' "$name"
    printf 'kind=%s\n' "$2"
    printf 'since=%s\n' "$(date '+%Y-%m-%d %H:%M:%S')"
    printf 'poll=%s\n' "${DARNI_HEAVY_JOB_POLL:-1}"
  } >"$new" 2>/dev/null || return 1
  while (( tries++ < 200 )); do
    last=""
    for file in "$queue/q.$class".*; do [[ ! -e $file ]] || last="$file"; done
    last="${last##*.}"
    [[ $last =~ ^[0-9]+$ ]] || last=0
    ticket="$(printf '%s/q.%s.%010d' "$queue" "$class" $(( 10#$last + 1 )))"
    # Named before it is there: a signal in between would leave a ticket nobody gives back.
    _HJ_TICKET="$ticket"
    echo "$SECONDS" >"$(_hj_beat "$ticket")" 2>/dev/null || true
    if ln "$new" "$ticket" 2>/dev/null; then
      rm -f "$new"
      return 0
    fi
  done
  _HJ_TICKET=""
  rm -f "$new"
  return 1
}

# Gives the ticket back, and what a signal in the middle of _hj_enqueue left behind. Never
# another job's ticket: _hj_enqueue names a number before it has it, and a number can have been
# given out again.
_hj_dequeue() {
  local ticket="${_HJ_TICKET:-}" queue pid
  _HJ_TICKET=""
  queue="$(_hj_queue)"
  [[ ! -e "$queue/new.$$" ]] || rm -f "$queue/new.$$" 2>/dev/null || true
  [[ -n $ticket ]] || return 0
  pid="$(_hj_field pid "$ticket")"
  [[ -z $pid || $pid == "$$" ]] || return 0
  rm -f "$ticket" "$(_hj_beat "$ticket")" 2>/dev/null || true
}

# _hj_turn NAME KIND: 0 it is this job's turn to try for the lock; 1 _HJ_AHEAD is the ticket
# that goes first. Tickets sort in the order of their turns: holds, then commands, each by
# number. A job that could get no ticket tries for the lock as the older script did.
_hj_turn() {
  local file
  _HJ_AHEAD=""
  if [[ -z ${_HJ_TICKET:-} || ! -e $_HJ_TICKET ]]; then
    _hj_enqueue "$1" "$2" || { _HJ_TICKET=""; return 0; }
  fi
  echo "$SECONDS" >"$(_hj_beat "$_HJ_TICKET")" 2>/dev/null || true
  for file in "$(_hj_queue)"/q.*; do
    [[ $file != "$_HJ_TICKET" ]] || return 0
    [[ -n "$(_hj_field pid "$file")" ]] || continue   # gone since the list was made
    if ! _hj_alive "$file"; then
      rm -f "$file" "$(_hj_beat "$file")" 2>/dev/null || true
      continue
    fi
    ! _hj_asleep "$file" || continue
    _HJ_AHEAD="$file"
    return 1
  done
  return 0
}

# What stands between this job and the lock, for the lines it prints.
_hj_blocked_by() {
  local lock ahead="${_HJ_AHEAD:-}"
  lock="$(_hj_lock)"
  if [[ -d $lock || -z $ahead ]]; then
    echo "taken by $(_hj_describe "$lock/owner")"
  else
    echo "kept for $(_hj_ticket_describe "$ahead"), first in the queue"
  fi
}

# _hj_join NAME: mark this job as running inside the hold that has the lock (the caller has seen
# that the holder is alive). 0 joined; 1 the lock is not a hold of that name, or it just ended.
_hj_join() {
  local lock owner token
  lock="$(_hj_lock)"
  owner="$lock/owner"
  [[ "$(_hj_field kind "$owner")" == hold && "$(_hj_field name "$owner")" == "$1" ]] || return 1
  token="$(_hj_field token "$owner")"
  _hj_pstart "$$" >"$lock/join.$$" 2>/dev/null || return 1
  # The hold may have ended between the look and the mark.
  if [[ "$(_hj_field token "$owner")" != "$token" ]]; then rm -f "$lock/join.$$"; return 1; fi
  return 0
}

# _hj_own NAME KIND SECONDS TOKEN COMMAND [fresh]: the owner file of a lock just taken. A hold's window
# of SECONDS starts here, when it has the lock: _HJ_UNTIL is its end.
_hj_own() {
  _HJ_UNTIL=""
  [[ -z $3 ]] || _HJ_UNTIL=$(( $(date +%s) + $3 ))
  _hj_write_owner "$$" "$1" "$2" "$_HJ_UNTIL" "$4" "$5" "${6:-}"
}

# _hj_take NAME KIND SECONDS COMMAND: one try. 0 the lock is ours (_HJ_TOKEN names it); 3 we run
# inside a hold of the same name; 1 somebody else has it. SECONDS is a hold's length, else empty.
_hj_take() {
  local name="$1" kind="$2" seconds="$3" command="$4" lock owner token seen
  lock="$(_hj_lock)"
  owner="$lock/owner"
  token="$$.$RANDOM.$(date +%s)"
  mkdir -p "$(dirname "$lock")" 2>/dev/null || true
  if mkdir "$lock" 2>/dev/null; then
    # Until its owner file is there, a fresh lock looks like a lock whose holder just left, and a
    # waiter of an older checkout's script, which looked at the last holder as it left, can take it
    # over as stale. Its owner file then came first (the link fails), or it overwrites ours after
    # its takeover check: either way the lock is the contender's, and this job waits on.
    _hj_own "$name" "$kind" "$seconds" "$token" "$command" fresh || return 1
    local tries=0
    while [[ -d $lock/takeover ]] && (( tries++ < 100 )); do sleep 0.05; done
    [[ "$(_hj_field token "$owner")" == "$token" ]] || return 1
    _HJ_TOKEN="$token"
    return 0
  fi
  if [[ -f $owner ]]; then
    seen="$(_hj_field token "$owner")"
    if _hj_alive "$owner"; then
      [[ $kind == run ]] && _hj_join "$name" || return 1
      return 3
    fi
    # Freed while it was looked at (its owner file went with it): not stale, and the lock that
    # may be there now is somebody's fresh one.
    [[ -f $owner && "$(_hj_field token "$owner")" == "$seen" ]] || return 1
  elif [[ "$(_hj_age "$lock")" -lt 10 ]]; then
    return 1   # no owner file yet: being taken or freed this instant
  fi
  # Stale. Only one contender takes it over; the lock directory itself is never removed here,
  # so nobody's mkdir can succeed in between.
  if ! mkdir "$lock/takeover" 2>/dev/null; then
    [[ "$(_hj_age "$lock/takeover")" -lt 30 ]] || rmdir "$lock/takeover" 2>/dev/null || true
    return 1
  fi
  if [[ -f $owner ]] && _hj_alive "$owner"; then rmdir "$lock/takeover" 2>/dev/null || true; return 1; fi
  if [[ -f $owner ]]; then
    _hj_say "took over a stale lock: $(_hj_field name "$owner") (pid $(_hj_field pid "$owner"), since $(_hj_field started "$owner")) is gone"
  else
    _hj_say "took over a stale lock that named no owner"
  fi
  rm -f "$lock"/join.* 2>/dev/null || true
  _hj_own "$name" "$kind" "$seconds" "$token" "$command" || { rmdir "$lock/takeover" 2>/dev/null || true; return 1; }
  rmdir "$lock/takeover" 2>/dev/null || true
  _HJ_TOKEN="$token"
  return 0
}

# _hj_wait NAME KIND SECONDS COMMAND: waits in the queue and tries for the lock at its turn, until
# _hj_take is 0 or 3; 75 on --try or --timeout. A command also looks at every try whether a
# hold of its own name has the lock: it runs inside that window from any place in the queue.
_hj_wait() {
  local began=$SECONDS report=0 status lock name="$1" kind="$2" queued
  lock="$(_hj_lock)"
  while :; do
    status=1
    if _hj_turn "$name" "$kind"; then
      if _hj_take "$@"; then status=0; else status=$?; fi
    elif [[ $kind == run && "$(_hj_field kind "$lock/owner")" == hold && "$(_hj_field name "$lock/owner")" == "$name" ]] \
      && _hj_alive "$lock/owner" && _hj_join "$name"; then
      status=3
    fi
    if [[ $status != 1 ]]; then
      _hj_dequeue
      return "$status"
    fi
    if [[ ${_HJ_TRY:-0} == 1 ]]; then
      _hj_say "the lock is $(_hj_blocked_by); not waiting (--try)"
      _hj_dequeue
      return 75
    fi
    # SECONDS counts whole seconds, so "more than" is what makes the wait at least that long.
    if [[ -n ${_HJ_TIMEOUT:-} ]] && (( _HJ_TIMEOUT == 0 || SECONDS - began > _HJ_TIMEOUT )); then
      _hj_say "still $(_hj_blocked_by) after ${_HJ_TIMEOUT}s; giving up (--timeout)"
      _hj_dequeue
      return 75
    fi
    if (( SECONDS >= report )); then
      queued=""
      [[ ! -d $lock || -z ${_HJ_AHEAD:-} ]] || queued="; next in the queue is $(_hj_ticket_describe "$_HJ_AHEAD")"
      if [[ -d $lock || -z ${_HJ_AHEAD:-} ]]; then
        _hj_say "$name is waiting for $(_hj_describe "$lock/owner")$queued"
      else
        _hj_say "$name is waiting for $(_hj_ticket_describe "$_HJ_AHEAD"), first in the queue"
      fi
      report=$(( SECONDS + ${DARNI_HEAVY_JOB_REPORT:-60} ))
    fi
    sleep "${DARNI_HEAVY_JOB_POLL:-1}"
  done
}

# Frees the lock if it is still ours. Only the owner removes its lock, in one rename.
_hj_release() {
  local lock gone
  lock="$(_hj_lock)"
  [[ -n ${_HJ_TOKEN:-} && "$(_hj_field token "$lock/owner")" == "$_HJ_TOKEN" ]] || return 0
  gone="$lock.freed.$$"
  rm -rf "$gone"
  if mv "$lock" "$gone" 2>/dev/null; then rm -rf "$gone"; fi
  _HJ_TOKEN=""
}

# For a script that sources this file: the lock from here to heavy_job_end, held by the
# script's own pid. Inside another heavy job it does nothing.
heavy_job_begin() {
  local name="${1:?heavy_job_begin needs a name}" status command
  [[ -z ${DARNI_HEAVY_JOB_HELD:-} ]] || return 0
  command="$(ps -o command= -p "$$" 2>/dev/null || echo "$0")"
  _hj_job_start "$name" "$command"
  if _hj_wait "$name" run "" "$command"; then status=0; else status=$?; fi
  case "$status" in
    0) _HJ_STATE=lock ;;
    3) _HJ_STATE=join ;;
    *) _hj_job_done "$status"; return "$status" ;;
  esac
  _HJ_NAME="$name" _HJ_GOT="$(date +%s)"
  export DARNI_HEAVY_JOB_HELD="$name"
  [[ -n "$(trap -p EXIT)" ]] || trap heavy_job_end EXIT
}

# heavy_job_end [STATUS]: STATUS (default: the status of the command before it, the script's
# exit status in an EXIT trap) goes into the history and the job's .done file.
heavy_job_end() {
  local status="${1:-$?}" kind
  case "${_HJ_STATE:-}" in
    lock) _hj_release; kind=run ;;
    join) rm -f "$(_hj_lock)/join.$$"; kind=join ;;
    *) return 0 ;;
  esac
  _HJ_STATE=""
  unset DARNI_HEAVY_JOB_HELD
  _hj_record "${_HJ_NAME:-}" "$kind" "${_HJ_ASKED:-}" "${_HJ_GOT:-}" "$status"
  _hj_job_done "$status"
}

# A waiter's EXIT trap: the ticket back, and a .done file with the status it ends with.
_hj_waiter_exit() {
  local status=$?
  _hj_dequeue
  _hj_job_done "$status"
}

# The comment at the top of this file, to its last line.
_hj_usage() { awk 'NR > 1 { if ($0 !~ /^#/) exit; sub(/^# ?/, ""); print }' "${BASH_SOURCE[0]}"; }

_hj_run() {
  local name="$1" status child signalled=0
  shift
  if [[ -n ${DARNI_HEAVY_JOB_HELD:-} ]]; then exec "$@"; fi
  _hj_job_start "$name" "$*"
  trap _hj_waiter_exit EXIT   # a waiter that is stopped gives its ticket back
  # and its .done file says how it was stopped
  trap 'exit 143' TERM
  trap 'exit 130' INT
  trap 'exit 129' HUP
  if _hj_wait "$name" run "" "$*"; then status=0; else status=$?; fi
  case "$status" in
    0) _HJ_STATE=lock ;;
    3) _HJ_STATE=join ;;
    *) exit "$status" ;;
  esac
  _HJ_NAME="$name" _HJ_GOT="$(date +%s)"
  export DARNI_HEAVY_JOB_HELD="$name"
  trap heavy_job_end EXIT
  # The command runs in the background so that a signal reaches this script at once. A
  # background command ignores SIGINT, so every signal is passed on as SIGTERM.
  trap 'signalled=15; [[ -z ${child:-} ]] || kill -TERM "$child" 2>/dev/null' TERM
  trap 'signalled=2; [[ -z ${child:-} ]] || kill -TERM "$child" 2>/dev/null' INT
  trap 'signalled=1; [[ -z ${child:-} ]] || kill -TERM "$child" 2>/dev/null' HUP
  if { : <&0; } 2>/dev/null; then "$@" <&0 & else "$@" & fi
  child=$!
  [[ $signalled == 0 ]] || kill -TERM "$child" 2>/dev/null
  wait "$child"; status=$?
  while kill -0 "$child" 2>/dev/null; do wait "$child"; status=$?; done
  if [[ $signalled != 0 ]]; then
    wait "$child" 2>/dev/null
    status=$(( 128 + signalled ))
  fi
  heavy_job_end "$status"
  exit "$status"
}

_hj_hold() {
  local name="$1" seconds="$2" until status keeper lock asked
  lock="$(_hj_lock)"
  trap _hj_dequeue EXIT
  asked="$(date +%s)"
  if _hj_wait "$name" hold "$seconds" "a hold of ${seconds}s"; then status=0; else status=$?; fi
  [[ $status == 0 ]] || exit "$status"
  until="$_HJ_UNTIL"   # counted from the moment the lock was taken
  # A keeper process owns the lock from here: it frees it when the time is up or on --release.
  "$_HJ_SELF" --keeper "$_HJ_TOKEN" "$until" "$asked" "$(date +%s)" </dev/null >/dev/null 2>&1 &
  keeper=$!
  _hj_write_owner "$keeper" "$name" hold "$until" "$_HJ_TOKEN" "a hold of ${seconds}s" \
    || { kill "$keeper" 2>/dev/null; _hj_say "could not hand the lock to its keeper"; exit 1; }
  echo "heavy-job: $name holds the lock until $(_hj_clock "$until"); end it sooner with: heavy-job.sh --release $name"
}

_hj_keeper() {
  local until="$2" asked="${3:-}" got="${4:-}" lock stop=0 name
  _HJ_TOKEN="$1"
  lock="$(_hj_lock)"
  trap '' HUP INT
  trap 'stop=1' TERM
  while [[ "$(_hj_field token "$lock/owner")" == "$_HJ_TOKEN" ]]; do
    if [[ $stop == 1 ]] || { (( $(date +%s) >= until )) && ! _hj_joined; }; then
      name="$(_hj_field name "$lock/owner")"
      _hj_release
      _hj_record "$name" hold "$asked" "$got" 0
      exit 0
    fi
    sleep "${DARNI_HEAVY_JOB_POLL:-1}"
  done
}

# _hj_detach LOG NAME COMMAND…: the job, in the background and out of this process group's
# reach (nohup, its own subshell); returns once its .run file is there, so an --await made
# right after waits for this job and not for an older one of the same name.
_hj_detach() {
  local log="$1" name="$2" child jobs tries=0 file id="" options=()
  shift 2
  # Inside a heavy job it would run at once without the lock, and outlive the job that has it.
  [[ -z ${DARNI_HEAVY_JOB_HELD:-} ]] || { _hj_say "--detach cannot be used inside the heavy job $DARNI_HEAVY_JOB_HELD"; exit 64; }
  [[ $_HJ_TRY == 0 ]] || options+=(--try)
  [[ -z $_HJ_TIMEOUT ]] || options+=(--timeout "$_HJ_TIMEOUT")
  : >>"$log" || { _hj_say "cannot write $log"; exit 64; }
  child="$( (nohup "$_HJ_SELF" ${options[@]+"${options[@]}"} "$name" -- "$@" </dev/null >>"$log" 2>&1 & echo $!) )"
  jobs="$(_hj_jobs)"
  while (( tries++ < 200 )); do
    for file in "$jobs/$name".*".$child.run"; do [[ ! -e $file ]] || id="${file##*/}"; done
    [[ -z $id ]] || break
    kill -0 "$child" 2>/dev/null || break
    sleep 0.05
  done
  id="${id%.run}"
  if [[ -z $id ]]; then
    _hj_say "started $name in the background (pid $child), output in $log; it wrote no job record, so --await cannot follow it"
    exit 0
  fi
  echo "heavy-job: started $name in the background (pid $child), output in $log"
  echo "heavy-job: wait for it with: $_HJ_SELF --await $id"
  exit 0
}

# _hj_await NAME: no output until the newest job of NAME (or the job with that id) has ended.
_hj_await() {
  local name="$1" jobs file id rest best=-1 epoch code began=$SECONDS grace="${DARNI_HEAVY_JOB_AWAIT_GRACE:-30}"
  [[ $grace =~ ^[0-9]+$ ]] || grace=30
  jobs="$(_hj_jobs)"
  while :; do
    id=""
    if [[ -e "$jobs/$name.run" || -e "$jobs/$name.done" ]]; then
      id="$name"
    else
      best=-1
      for file in "$jobs/$name".*.run "$jobs/$name".*.done; do
        [[ -e $file ]] || continue
        rest="${file#"$jobs/$name."}"
        rest="${rest%.*}"
        [[ $rest =~ ^([0-9]+)\.([0-9]+)$ ]] || continue   # a job whose name only starts with NAME
        epoch="${BASH_REMATCH[1]}"
        if (( 10#$epoch > best )); then best=$(( 10#$epoch )); id="$name.$rest"; fi
      done
    fi
    if [[ -n $id ]]; then
      if [[ -f "$jobs/$id.done" ]]; then
        code="$(head -n 1 "$jobs/$id.done" 2>/dev/null)"
        [[ $code =~ ^[0-9]+$ ]] || { _hj_say "$id ended with no readable status"; exit 70; }
        echo "heavy-job: $id ended with exit $code"
        exit "$code"
      fi
      if [[ -f "$jobs/$id.run" ]] && ! _hj_alive "$jobs/$id.run"; then
        [[ ! -f "$jobs/$id.done" ]] || continue
        _hj_say "$id ended without a result (its process is gone)"
        exit 70
      fi
    elif (( SECONDS - began > grace )); then
      _hj_say "no job named $name"
      exit 66
    fi
    if [[ -n $_HJ_TIMEOUT ]] && (( SECONDS - began > _HJ_TIMEOUT )); then
      _hj_say "${id:-$name} has not ended after ${_HJ_TIMEOUT}s (--timeout); it keeps running"
      exit 75
    fi
    sleep "${DARNI_HEAVY_JOB_POLL:-1}"
  done
}

# _hj_seconds "YYYY-mm-dd HH:MM:SS": epoch seconds, or nothing.
_hj_seconds() { date -j -f '%Y-%m-%d %H:%M:%S' "$1" +%s 2>/dev/null || true; }

# With a history, every job gets its usual run time (the median), and the queue a time to clear
# when every job in it has one.
_hj_status() {
  local lock owner file place=0 note median kind left="" total=0 known=1 now started line
  lock="$(_hj_lock)"
  owner="$lock/owner"
  now="$(date +%s)"
  if [[ ! -d $lock ]]; then
    echo "free"
  elif [[ -f $owner ]] && ! _hj_alive "$owner"; then
    echo "free (a stale lock is left: $(_hj_field name "$owner"), pid $(_hj_field pid "$owner"), is gone; the next job takes it over)"
  else
    echo "held by $(_hj_describe "$owner")"
    [[ ! -f $owner || -n "$(_hj_field queue "$owner")" ]] \
      || echo "  (taken without a ticket, by an older heavy-job.sh: that checkout's jobs do not stand in the queue)"
    kind="$(_hj_field kind "$owner")"
    if [[ $kind == hold ]]; then
      left="$(_hj_field until "$owner")"
      [[ $left =~ ^[0-9]+$ ]] && left=$(( left > now ? left - now : 0 )) || left=""
    else
      median="$(_hj_median "$(_hj_field name "$owner")")"
      started="$(_hj_seconds "$(_hj_field started "$owner")")"
      if [[ -n $median && -n $started ]]; then
        left=$(( ${median% *} - (now - started) ))
        (( left > 0 )) || left=0
        echo "  usually runs $(_hj_minutes "${median% *}") (median of ${median#* } runs); about $(_hj_minutes "$left") left"
      fi
    fi
    if [[ -n $left ]]; then total=$left; else known=0; fi
  fi
  for file in "$(_hj_queue)"/q.*; do
    [[ -e $file ]] && _hj_alive "$file" || continue
    (( place++ > 0 )) || echo "waiting, in this order:"
    note=""
    ! _hj_asleep "$file" || note=" (no sign of life for $(_hj_age "$(_hj_beat "$file")")s: passed over until it wakes)"
    median="$(_hj_median "$(_hj_field name "$file")" "$( [[ "$(_hj_field kind "$file")" == hold ]] && echo hold || true)")"
    if [[ -n $median ]]; then
      note="$note; usually $(_hj_minutes "${median% *}")"
      total=$(( total + ${median% *} ))
    else
      known=0
    fi
    line="$(_hj_ticket_describe "$file")"
    [[ -e $file && $line != " ("* ]] || { known=0; continue; }   # given back while it was read
    echo "  $place. $line$note"
  done
  if (( place > 0 && known )); then echo "the queue is through in about $(_hj_minutes "$total")"; fi
}

_hj_end_hold() {
  local name="$1" lock owner token tries=0
  lock="$(_hj_lock)"
  owner="$lock/owner"
  if [[ ! -d $lock ]] || { [[ -f $owner ]] && ! _hj_alive "$owner"; }; then
    echo "free"
    return 0
  fi
  if [[ "$(_hj_field kind "$owner")" != hold ]]; then
    _hj_say "not released: the lock is taken by $(_hj_describe "$owner"), a running job; it frees the lock when it ends"
    return 1
  fi
  if [[ "$(_hj_field name "$owner")" != "$name" ]]; then
    _hj_say "not released: the lock is held by $(_hj_field name "$owner"); only --release $(_hj_field name "$owner") ends it"
    return 1
  fi
  token="$(_hj_field token "$owner")"
  kill -TERM "$(_hj_field pid "$owner")" 2>/dev/null || true
  while [[ "$(_hj_field token "$owner")" == "$token" ]]; do
    tries=$(( tries + 1 ))
    if (( tries > 300 )); then _hj_say "the hold of $name did not end"; return 1; fi
    sleep 0.1
  done
  echo "released $name"
}

_hj_main() {
  set -u
  local mode=run name="" seconds="" detach=""
  _HJ_TRY=0 _HJ_TIMEOUT=""
  _HJ_SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --try) _HJ_TRY=1 ;;
      --timeout)
        _HJ_TIMEOUT="${2:-}"
        [[ $_HJ_TIMEOUT =~ ^[0-9]+$ ]] || { _hj_say "--timeout needs a number of seconds"; exit 64; }
        shift ;;
      --status) mode=status ;;
      --hold)
        mode=hold name="${2:-}" seconds="${3:-}"
        [[ $seconds =~ ^[0-9]+$ ]] || { _hj_say "--hold needs a name and a number of seconds"; exit 64; }
        shift 2 ;;
      --release) mode=release name="${2:-}"; [[ $# -ge 2 ]] && shift ;;
      --keeper) _hj_keeper "${2:-}" "${3:-0}" "${4:-}" "${5:-}"; exit 0 ;;
      --await) mode=await name="${2:-}"; [[ $# -ge 2 ]] && shift ;;
      --detach)
        detach="${2:-}"
        [[ -n $detach ]] || { _hj_say "--detach needs a log file"; exit 64; }
        shift ;;
      -h|--help) _hj_usage; exit 0 ;;
      --) shift; break ;;
      -*) _hj_say "unknown option: $1"; exit 64 ;;
      *)
        [[ -z $name && $mode == run ]] || { _hj_say "unexpected argument: $1 (the command goes after --)"; exit 64; }
        name="$1" ;;
    esac
    shift
  done
  if [[ $mode == status ]]; then _hj_status; exit 0; fi
  [[ $name =~ ^[A-Za-z0-9._-]+$ ]] || { _hj_say "a job needs a name (letters, digits, . _ -); see --help"; exit 64; }
  case "$mode" in
    hold)
      # From inside a heavy job it would wait for that job, which waits for this command.
      [[ -z ${DARNI_HEAVY_JOB_HELD:-} ]] || { _hj_say "a hold cannot be taken from inside the heavy job $DARNI_HEAVY_JOB_HELD"; exit 64; }
      _hj_hold "$name" "$seconds" ;;
    release) _hj_end_hold "$name" || exit 1 ;;
    await) _hj_await "$name" ;;
    run)
      [[ $# -gt 0 ]] || { _hj_say "no command: heavy-job.sh <name> -- <command…>"; exit 64; }
      if [[ -n $detach ]]; then _hj_detach "$detach" "$name" "$@"; fi
      _hj_run "$name" "$@" ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then _hj_main "$@"; fi
