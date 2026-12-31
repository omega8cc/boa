#!/bin/bash

export HOME=/root
export SHELL=/bin/bash
export PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:/usr/libexec

_pthOml="/var/log/boa/oom.incident.log"
_oldOml="/var/log/boa/oom.incident.old.log"

_check_root() {
  if [ "$(id -u)" -eq 0 ]; then
    # shellcheck disable=SC1091
    [ -e "/root/.barracuda.cnf" ] && source /root/.barracuda.cnf
    chmod a+w /dev/null
  else
    echo "ERROR: This script should be run as a root user"
    exit 1
  fi
}
_check_root

###
### Atomic lock/unlock to prevent TOCTOU race
###
_manage_single_lock() {
  _SELF_NAME="${_SELF_NAME:-$(basename "$0")}"
  for _L in "/opt/local/bin/lock.inc" "/opt/local/lib/lock.inc"; do
    [ -r "${_L}" ] && . "${_L}" && break
  done
  if [ -n "${_SINGLE_INSTANCE_LIB_VER:-}" ] && command -v _single_instance_lock >/dev/null 2>&1; then
    # use shared lock if available
    _single_instance_lock
  else
    # -------- legacy pgrep guard ---------
    # Exit if more than 2 instances of this script are running
    _SCRIPT=$(basename "$0")
    _CNT=$(pgrep -u root -U root -fc "(^|(^| )[^ ]*bash )[^ ]*/${_SCRIPT//./\\.}( |$)")
    if (( _CNT > 2 )); then
      echo "Too many ${_SCRIPT} running $(date) (count=${_CNT})" >> /var/log/boa/too.many.log
      exit 0
    fi
  fi
}
_manage_single_lock

[ ! -d "/var/xdrago/monitor/log" ] && mkdir -p /var/xdrago/monitor/log

if [ -e "${_pthOml}" ] && [ ! -e "${_oldOml}" ]; then
  mv -f "${_pthOml}" "${_oldOml}"
fi

# How many runs of second.sh are alive. A process counts when its command
# line is an execution form of the script (the cron wrapper or its child)
# and its parent's is not: a bash script's children carry its command line
# until each becomes its own command, so a count of processes could read
# one healthy run as five in the instant it forks its helpers, and such a
# run was killed.
_second_runs() {
  ps -eww -o pid=,ppid=,euid=,ruid=,args= 2> /dev/null | awk '
    $3 == 0 && $4 == 0 {
      a = $0
      sub(/^ *[0-9]+ +[0-9]+ +[0-9]+ +[0-9]+ +/, "", a)
      if (a ~ /^(\/bin\/)?bash (-c bash )?\/var\/xdrago\/second\.sh( |$)/) {
        m[$1] = 1
        p[$1] = $2
      }
    }
    END {
      for (i in m) if (!(p[i] in m)) n++
      print n + 0
    }'
}

_second_flood_guard() {
  # Execution forms only (the cron wrapper and its child), never a command
  # line that merely names the script: the count is the trigger and the kill
  # follows it (a substring guard once -9'd an operator's shell mid-command).
  # Runs are counted, at two processes a run: more than two runs is what
  # more than four processes stood for. A count above two is taken again a
  # second later: a helper a run forked as it ended carries the script's
  # command line for an instant with no parent of that name left.
  _thisCountSec=$(_second_runs)
  if [ "${_thisCountSec}" -gt 2 ]; then
    sleep 1
    _thisCountSec=$(_second_runs)
  fi
  if [ "${_thisCountSec}" -gt 2 ]; then
    echo "$(date) Too many ${_thisCountSec} second.sh runs killed" >> \
      /var/log/boa/sec-count.kill.log
    pkill -9 -u root -U root -f '^(/bin/)?bash (-c bash )?/var/xdrago/second\.sh( |$)'
  fi
}

# How many runs of csf are alive, counted as _second_runs counts: a process
# with csf's command line whose parent's is not. csf is one process a run, and
# a child it forks carries its command line until it becomes its own command.
_csf_runs() {
  ps -eww -o pid=,ppid=,euid=,ruid=,args= 2> /dev/null | awk '
    $3 == 0 && $4 == 0 {
      a = $0
      sub(/^ *[0-9]+ +[0-9]+ +[0-9]+ +[0-9]+ +/, "", a)
      if (a ~ /^(\/usr\/bin\/perl )?\/usr\/sbin\/csf( |$)/) {
        m[$1] = 1
        p[$1] = $2
      }
    }
    END {
      for (i in m) if (!(p[i] in m)) n++
      print n + 0
    }'
}

# How many runs of guest-fire.sh are alive, counted the same way. A run is the
# cron wrapper and its child; one healthy run showed as six processes in the
# second it starts, where eight were taken for a pile of runs.
_fire_runs() {
  ps -eww -o pid=,ppid=,euid=,ruid=,args= 2> /dev/null | awk '
    $3 == 0 && $4 == 0 {
      a = $0
      sub(/^ *[0-9]+ +[0-9]+ +[0-9]+ +[0-9]+ +/, "", a)
      if (a ~ /^(\/bin\/)?bash (-c bash )?\/var\/xdrago\/guest-fire\.sh( |$)/) {
        m[$1] = 1
        p[$1] = $2
      }
    }
    END {
      for (i in m) if (!(p[i] in m)) n++
      print n + 0
    }'
}

# Protect from high load due to csf loop/flood
_csf_flood_guard() {
  # Runs are counted, not processes. csf is one process a run, so more than
  # four runs is what more than four processes stood for; guest-fire.sh is two
  # a run, so more than three and more than four runs are what more than seven
  # and more than nine processes stood for. A count above its limit is taken
  # again a second later, as for second.sh.
  _thisCountCsf=$(_csf_runs)
  if [ ! -e "/run/boa_run.pid" ] && [ "${_thisCountCsf}" -gt 4 ]; then
    sleep 1
    _thisCountCsf=$(_csf_runs)
  fi
  if [ ! -e "/run/boa_run.pid" ] && [ "${_thisCountCsf}" -gt 4 ]; then
    echo "$(date) Too many ${_thisCountCsf} csf runs killed" >> \
      /var/log/boa/csf-count.kill.log
    pkill -9 -u root -U root -f '^(/usr/bin/perl )?/usr/sbin/csf( |$)'
    csf -tf
    wait
    csf -df
    wait
  fi
  _thisCountFire=$(_fire_runs)
  if [ ! -e "/run/boa_run.pid" ] && [ "${_thisCountFire}" -gt 3 ]; then
    sleep 1
    _thisCountFire=$(_fire_runs)
  fi
  if [ ! -e "/run/boa_run.pid" ] && [ "${_thisCountFire}" -gt 4 ]; then
    echo "$(date) Too many ${_thisCountFire} fire.sh runs killed and rules purged" >> \
      /var/log/boa/fire-purge.kill.log
    csf -tf
    wait
    csf -df
    wait
    pkill -9 -u root -U root -f '^(/bin/)?bash (-c bash )?/var/xdrago/guest-fire\.sh( |$)'
  elif [ ! -e "/run/boa_run.pid" ] && [ "${_thisCountFire}" -gt 3 ]; then
    echo "$(date) Too many ${_thisCountFire} fire.sh runs killed" >> \
      /var/log/boa/fire-count.kill.log
    csf -tf
    wait
    pkill -9 -u root -U root -f '^(/bin/)?bash (-c bash )?/var/xdrago/guest-fire\.sh( |$)'
  fi
  [ -e "/etc/csf/csfpost.d/synproxy.sh" ] && synproxy_reassert -p "443 80" --no-quic -q &> /dev/null
}

# Start one checker detached, 0.1 s after the previous one of this pass.
# Fifteen checkers started in the same instant put them all on the run queue
# together: any web request arriving then waits behind them, and the kernel's
# load average reports that instant whenever its 5-second count lands on it.
_LAUNCH_STEP=0
_launch_checker() {
  local _cmd="exec $1"
  if (( _LAUNCH_STEP > 0 )); then
    _cmd="sleep $(( _LAUNCH_STEP / 10 )).$(( _LAUNCH_STEP % 10 )); ${_cmd}"
  fi
  # The checker gets no copy of this run's lock: a daemon it restarts would
  # keep it, and after a kill -9 of this run the lock would stay held until
  # that daemon restarts, so no later run could start.
  [[ "${_LOCK_FD:-}" =~ ^[0-9]+$ ]] && _cmd="exec ${_LOCK_FD}>&-; ${_cmd}"
  _LAUNCH_STEP=$(( _LAUNCH_STEP + 1 ))
  nohup bash -c "${_cmd}" > /dev/null 2>&1 &
}

# A finalized proxy relays the old names and keeps the accounts' panels,
# nothing else. It is told as autoupboa tells it: /root/.proxy.cnf naming
# the PHP xtrim finalize kept, and no standby marker or standby preparation.
# The marker alone is not enough: a promoted ha-switch box can keep it while
# it serves sites, and a move onto a finalized proxy sets the PHP lines
# aside until the move is undone. Its relay watchdogs
# (nginx.sh, nginx_guard.sh) and the system one start on every pass, as
# elsewhere. Those of the panels' services, their PHP among them, start on a
# run's first pass only, as the samplers do on every box: a service still
# heals within the minute, and a panel held in maintenance can wait that
# minute. On one CPU the PHP check every pass cost about 3% of it. The
# guards of local sites, tasks and Java do not
# start there at all: the box runs no site, no task and no Solr (finalize
# disarms it), and three of them only started to read the marker and exit.
_FIN_PROXY=NO
if [ -f "/root/.proxy.cnf" ] && [ ! -e "/root/.standby.cnf" ] \
  && [ ! -e "/root/.standby.prep.cnf" ] \
  && grep -q '^_XTRIM_FPM_KEEP=' /root/.proxy.cnf 2> /dev/null; then
  _FIN_PROXY=YES
fi

# The samplers and the guards of batches, tasks, cron and containers do their
# work at most every five minutes, ten or sixty, by a stamp of their own, and
# start on a run's first pass only, on every box: a start on a later pass only
# read its stamp and exited, and on one CPU each such start cost a fifth of a
# second or more. Each stamp test sits half a minute between two starts, so a
# start a second early or late cannot move a run by a minute.
# ${1} = the pass of this run, from 1.
_launch_auto_healing() {
  local _all=YES _first=NO
  (( ${1:-1} > 1 )) || _first=YES
  [ "${_FIN_PROXY}" = "YES" ] && [ "${_first}" = "NO" ] && _all=NO
  _LAUNCH_STEP=0
  _launch_checker /var/xdrago/monitor/check/system.sh
  if [ "${_all}" = "YES" ]; then
    _launch_checker /var/xdrago/monitor/check/unbound.sh
    if [ -e "/etc/init.d/valkey-server" ]; then
      _launch_checker /var/xdrago/monitor/check/valkey.sh
    fi
    _launch_checker /var/xdrago/monitor/check/mysql.sh
    _launch_checker /var/xdrago/monitor/check/php.sh
  fi
  if [ "${_first}" = "YES" ]; then
    if [ -e "/var/xdrago/monitor/check/fpm_tune.sh" ]; then
      _launch_checker /var/xdrago/monitor/check/fpm_tune.sh
    fi
    if [ -e "/var/xdrago/monitor/check/sqlprobe.sh" ]; then
      _launch_checker /var/xdrago/monitor/check/sqlprobe.sh
    fi
    if [ -e "/var/xdrago/monitor/check/xdr9000.sh" ]; then
      _launch_checker /var/xdrago/monitor/check/xdr9000.sh
    fi
    if [ -e "/var/xdrago/monitor/check/disk_wait.sh" ]; then
      _launch_checker "bash /var/xdrago/monitor/check/disk_wait.sh"
    fi
    # The reader of AppArmor's refusals, only where the kernel has AppArmor and
    # the last barracuda upgrade applied a mode, or has written nothing down yet:
    # then the reader itself finds out. Not in a guest that can load no profile,
    # where the kernel says Y all the same. Two reads and a look by the shell, so a
    # server that has nothing to read starts no process for it.
    if [ -e "/var/xdrago/monitor/check/apparmor_guard.sh" ]; then
      _aaOn=""
      _aaWas=""
      read -r _aaOn 2> /dev/null < /sys/module/apparmor/parameters/enabled
      [ -e "/sys/kernel/security/apparmor/profiles" ] || _aaOn=""
      if [ "${_aaOn}" = "Y" ]; then
        read -r _aaWas _ 2> /dev/null < /etc/boa/control/apparmor.applied
      fi
      case "${_aaOn}:${_aaWas}" in
        Y:|Y:enforce|Y:complain)
          _launch_checker "bash /var/xdrago/monitor/check/apparmor_guard.sh --run"
          ;;
      esac
    fi
  fi
  if [ "${_FIN_PROXY}" != "YES" ] && [ "${_first}" = "YES" ]; then
    if [ -e "/var/xdrago/monitor/check/batch_guard.sh" ]; then
      _launch_checker /var/xdrago/monitor/check/batch_guard.sh
    fi
    if [ -e "/var/xdrago/monitor/check/task_guard.sh" ]; then
      _launch_checker /var/xdrago/monitor/check/task_guard.sh
    fi
    if [ -e "/var/xdrago/monitor/check/cron_guard.sh" ]; then
      _launch_checker "bash /var/xdrago/monitor/check/cron_guard.sh"
    fi
    if [ -e "/var/xdrago/monitor/check/container_guard.sh" ]; then
      _launch_checker "bash /var/xdrago/monitor/check/container_guard.sh"
    fi
  fi
  # Standing-mirror file cadence: launched ONLY while an operator has armed
  # 'xmass autosync' on this box (the marker is the switch), so the rest of
  # the fleet pays one file test per pass.
  if [ -e "/var/xdrago/monitor/check/autosync.sh" ] \
    && [ -e "/root/.xmass.autosync.cnf" ]; then
    _launch_checker "bash /var/xdrago/monitor/check/autosync.sh"
  fi
  _launch_checker /var/xdrago/monitor/check/nginx.sh
  _launch_checker /var/xdrago/monitor/check/nginx_guard.sh
  if [ "${_FIN_PROXY}" != "YES" ]; then
    _launch_checker /var/xdrago/monitor/check/java.sh
  fi
}

###
### Classify the box so the per-minute monitor fan-out can be throttled on the
### small/idle/CI hosts where it is the dominant idle-load source, while normal
### production hosts keep the historical cadence unchanged. Precedence matches
### runner.sh so the monitor throttle and the queue runner agree on which boxes
### are slow: a small box (.slow.cron.cnf, auto-created + immutable on <=4GB, or a
### direct RAM<=4096 fallback) is SLOW UNLESS .force.queue.runner.cnf opts it back
### to full cadence. .fast.cron.cnf is deliberately NOT honored here — it controls
### queue-drain speed and runner.sh itself ignores it while .slow.cron.cnf is set,
### so letting it force NORMAL would un-throttle exactly the tiny boxes this
### targets (e.g. a 4GB box carrying both markers).
###
_monitor_box_class() {
  local _ram_mb
  _ram_mb="$(free -m 2>/dev/null | awk '/^Mem:/{print $2}')"
  _ram_mb="${_ram_mb//[^0-9]/}"
  if [ -e "/etc/boa/.look.like.jenkins.cnf" ] \
    || grep -qiE "^[[:space:]]*(export[[:space:]]+)?_FORCE_CI_BOX=[\"' ]*YES" /root/.barracuda.cnf 2>/dev/null; then
    _BOX_CLASS=CI
  elif { [ -e "/root/.slow.cron.cnf" ] \
       || { [ -n "${_ram_mb}" ] && [ "${_ram_mb}" -le 4096 ]; }; } \
    && [ ! -e "/root/.force.queue.runner.cnf" ]; then
    _BOX_CLASS=SLOW
  else
    _BOX_CLASS=NORMAL
  fi
}

[ ! -d "/var/log/boa" ] && mkdir -p /var/log/boa
[ -e "/var/log/sec-count.kill.log" ] && mv -f /var/log/sec-count.kill.log /var/log/boa/
[ -e "/var/log/csf-count.kill.log" ] && mv -f /var/log/csf-count.kill.log /var/log/boa/
[ -e "/var/log/fire-purge.kill.log" ] && mv -f /var/log/fire-purge.kill.log /var/log/boa/
[ -e "/var/log/fire-count.kill.log" ] && mv -f /var/log/fire-count.kill.log /var/log/boa/

[ ! -e "/run/boa_run.pid" ] && _second_flood_guard
[ -x "/usr/sbin/csf" ] && [ ! -e "/run/water.pid" ] && _csf_flood_guard

# A pass rotates root's MySQL password on the box that owns it, and on the
# source of a move or a standing mirror the standby keeps the old client pair
# until it is carried there. Once the pair here no longer matches the one xmass
# last confirmed on the standby, 'xmass carry-credentials' carries it, at most
# every five minutes (this check stamps each try itself, whatever the verb
# makes of it). The rest of the fleet pays one file test, a source one checksum
# of two small files; nothing while the pair changed in the last minute (a pass
# writes it line by line), and nothing with an xmass that lacks the verb.
_xmass_cred_check() {
  local _sum _rec _log="/var/log/boa/xmass.cred.log"
  [ -e "/data/conf/xmass_state.cnf" ] || return 0
  [ -e "/opt/local/bin/xmass" ] || return 0
  [ -e "/root/.standby.cnf" ] && return 0
  [ -s "/root/.my.cnf" ] && [ -s "/root/.my.pass.txt" ] || return 0
  _sum="$(cat /root/.my.cnf /root/.my.pass.txt 2> /dev/null | md5sum | cut -c1-32)"
  _rec="$(cut -c1-32 /var/log/boa/xmass.cred.carried 2> /dev/null)"
  [ "${_sum}" = "${_rec}" ] && return 0
  [ -n "$(find /var/log/boa/xmass.cred.tried -mmin -5 ! -newermt now 2> /dev/null)" ] && return 0
  [ -n "$(find /root/.my.cnf /root/.my.pass.txt -mmin -1 ! -newermt now 2> /dev/null)" ] && return 0
  grep -q '^  carry-credentials)' /opt/local/bin/xmass 2> /dev/null || return 0
  touch /var/log/boa/xmass.cred.tried 2> /dev/null
  # One generation kept past 1 MiB: a standby that never takes the pair is
  # tried every five minutes for as long as the move stands.
  if [ -n "$(find "${_log}" -size +1024k 2> /dev/null)" ]; then
    mv -f "${_log}" "${_log}.1" 2> /dev/null
  fi
  _launch_checker "bash /opt/local/bin/xmass carry-credentials >> ${_log} 2>&1"
}
_xmass_cred_check

# Every server of a move keeps the binary log xmass set up for days, and the
# nightly database backup writes its dumps on the same disk: 'xmass
# binlog-guard' projects both against the disk every five minutes and purges
# the oldest log nothing still needs before it fills. That is the source and
# its standby while the move or mirror stands, the old source after its
# cutover (its log then rotates only with the few writes left, so MySQL's own
# expiry stops purging it) and the new server after it. The rest of the fleet
# pays a few file tests; nothing on a proxy unless it is a standby again (an
# ha-switch failback target), or with an xmass that lacks the verb. Its line
# a run goes to the log here, so the run keeps no run log of its own
# (_MIG_RUNLOG=none, as a caller that keeps the output says), and a run is
# ended after 15 minutes: one that hung would hold the guard's own lock.
_xmass_binlog_check() {
  local _log="/var/log/boa/xmass.binlog.guard.log" _c _move=NO
  [ -e "/opt/local/bin/xmass" ] || return 0
  [ -e "/root/.proxy.cnf" ] && [ ! -e "/root/.standby.cnf" ] && return 0
  [ -e "/data/conf/xmass_state.cnf" ] && _move=YES
  [ -e "/root/.standby.cnf" ] && _move=YES
  for _c in /etc/mysql/xmass_gtid.cnf /etc/mysql/*/xmass_gtid.cnf; do
    [ -e "${_c}" ] && _move=YES
  done
  [ "${_move}" = "YES" ] || return 0
  [ -n "$(find /var/log/boa/xmass.binlog.tried -mmin -5 ! -newermt now 2> /dev/null)" ] && return 0
  grep -q '^  binlog-guard)' /opt/local/bin/xmass 2> /dev/null || return 0
  touch /var/log/boa/xmass.binlog.tried 2> /dev/null
  # One generation kept past 1 MiB: a line every five minutes is about
  # three weeks.
  if [ -n "$(find "${_log}" -size +1024k 2> /dev/null)" ]; then
    mv -f "${_log}" "${_log}.1" 2> /dev/null
  fi
  _launch_checker "env _MIG_RUNLOG=none timeout -k 30 900 bash /opt/local/bin/xmass binlog-guard >> ${_log} 2>&1"
}
_xmass_binlog_check

# Decide the fan-out cadence for this box. NORMAL runs 9 passes 6 s apart;
# SLOW/CI run far fewer, wider-spaced passes (auto-healing watchdogs do not need
# second granularity on a tiny or CI host). Both knobs are overridable from
# .barracuda.cnf via _MONITOR_FANOUT_ITER / _MONITOR_FANOUT_SLEEP. A gap that is
# a multiple of 5 s gets half a second more at the sleep (see the loop below).
_monitor_box_class
case "${_BOX_CLASS}" in
  CI)   _ITER=1; _SLEEP=5  ;;
  SLOW) _ITER=3; _SLEEP=18 ;;
  *)    _ITER=9; _SLEEP=6  ;;
esac
[[ "${_MONITOR_FANOUT_ITER}"  =~ ^[0-9]+$ ]] && _ITER="${_MONITOR_FANOUT_ITER}"
[[ "${_MONITOR_FANOUT_SLEEP}" =~ ^[0-9]+$ ]] && _SLEEP="${_MONITOR_FANOUT_SLEEP}"
# Leading zeros off before (( )) reads them as octal: an 08 here would error
# out of the clamp AND out of the loop condition below, running the whole
# watchdog fan-out zero times, silently, on every pass.
while [ "${#_ITER}" -gt 1 ] && [ "${_ITER:0:1}" = "0" ]; do
  _ITER="${_ITER:1}"
done
while [ "${#_SLEEP}" -gt 1 ] && [ "${_SLEEP:0:1}" = "0" ]; do
  _SLEEP="${_SLEEP:1}"
done
(( _ITER  < 1 )) && _ITER=1
(( _SLEEP < 1 )) && _SLEEP=1

# The second within the current wall-clock minute, without a fork. The run's
# own elapsed time would misjudge what is left of the minute for a run that
# started late, and a backward clock step would make it negative.
_minute_second() {
  local _now
  printf -v _now '%(%s)T' -1
  _MINUTE_SEC=$(( _now % 60 ))
}

# Main execution. The kernel counts the run queue for its load average every
# ~5 s (5*HZ+1 ticks); passes on a 5-second grid drift into step with those
# counts for half an hour of every ~104 minutes, and the load average then
# reports the passes' own bursts instead of the box's load. Hence a gap that is
# never a multiple of 5 s, a first pass 2 s after the cron minute (clear of
# every other job cron starts in that instant), no sleep after the last pass,
# and no pass that would start too late in the minute: a run still going at the
# next cron minute holds the lock, and that minute's run exits without a pass.
_GAP="${_SLEEP}"
(( _SLEEP % 5 == 0 )) && _GAP="${_SLEEP}.5"
_minute_second
(( _MINUTE_SEC < 2 )) && sleep "$(( 2 - _MINUTE_SEC ))"
for (( _iteration = 1; _iteration <= _ITER; _iteration++ )); do
  echo "----------------------------"
  echo "Iteration ${_iteration} of ${_ITER} (class ${_BOX_CLASS}):"
  _launch_auto_healing "${_iteration}"
  _minute_second
  (( _iteration < _ITER && _MINUTE_SEC + _SLEEP < 56 )) || break
  sleep "${_GAP}"
done
# A short wait while the last pass's checkers start, so they are still this
# run's children when loadreport first sees them.
_minute_second
(( _MINUTE_SEC < 55 )) && sleep 3

echo DONE!
exit 0

