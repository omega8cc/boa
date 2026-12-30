#!/bin/bash

export HOME=/root
export SHELL=/bin/bash
export PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:/usr/libexec

_pthOml="/var/log/boa/nginx.incident.log"

# Defaults before the cnf source below so the cnf value wins; the
# variable is the supported switch, the marker stays honoured for
# one release while fleets converge.
_ALLOW_NGINX_RESTART=NO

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

# Run only on fully installed system
# Whether this box finished installing lives in /etc/boa/control. A stamp an
# earlier release wrote in /var/log/boa is copied there first, and still counts
# when the copy cannot be made: a box never reads as not installed.
_rnp_installed() {
  local _n="/etc/boa/control/reset_no_new_password.pid"
  local _o="/var/log/boa/reset_no_new_password.pid"
  [ -e "${_n}" ] && return 0
  [ -e "${_o}" ] || return 1
  mkdir -p /etc/boa/control 2> /dev/null
  chmod 0755 /etc/boa /etc/boa/control 2> /dev/null
  { cp "${_o}" "${_n}.$$" && chmod 0644 "${_n}.$$" \
    && mv -f "${_n}.$$" "${_n}"; } 2> /dev/null || rm -f "${_n}.$$" 2> /dev/null
  return 0
}
_rnp_installed || exit 0

# Sanitize to allow only digits and minus sign
export _B_NICE=${_B_NICE//[^0-9-]/}

# Validate and set default if necessary
if ! [[ "${_B_NICE}" =~ ^-?[0-9]+$ ]]; then
  _B_NICE=0
fi

# Clamp the value within -20 to 19
if (( _B_NICE < -20 )); then
  _B_NICE=-20
elif (( _B_NICE > 19 )); then
  _B_NICE=19
fi

renice ${_B_NICE} -p $$ &> /dev/null

_cd="/run/nginx-monitor.cooldown"
# when the last restart for a memory error ran (_nginx_oom_detection)
_ngxOomSt="/run/nginx-monitor.oom-restart"
# when the last restart for the serving master's own bind error ran
_ngxBindSt="/run/nginx-monitor.bind-restart"
: "${_NGINX_COOLDOWN_SECS:=30}"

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

###
### Load + normalize _INCIDENT_REPORT
###
### Legacy values:
###   NO  becomes OFF (see below)
###   YES becomes MINI (see below)
###
### Current values:
###   OFF  == Total silence, no email alerts
###   ALL  == Very noisy, good for debugging
###   MINI == Only the most important alerts (default)
###   CRIT == Only critical if _lvl=ALERT
###
_normalize_incident_report() {
  : "${_INCIDENT_REPORT:=MINI}"
  _INCIDENT_REPORT="${_INCIDENT_REPORT^^}"
  _INCIDENT_REPORT="${_INCIDENT_REPORT//[^A-Z]/}"
  ###
  ### Map legacy + validate
  ###
  case "${_INCIDENT_REPORT}" in
    NO)   _INCIDENT_REPORT="OFF"  ;;
    YES)  _INCIDENT_REPORT="MINI" ;;
    OFF|ALL|MINI|CRIT) : ;;
    *)    _INCIDENT_REPORT="MINI" ;;
  esac
}
_normalize_incident_report

_incident_email_report() {
  if ! _check_uptime_grace_period >/dev/null; then return 1; fi
  # The heals mail at ALL alone. An ALERT is mailed at every level but OFF:
  # an nginx kept for a configuration nginx -t rejects takes no new one, and
  # one that is down cannot start until the file is fixed.
  local _send=NO
  [ "${_INCIDENT_REPORT}" = "ALL" ] && _send=YES
  [ "${3}" = "ALERT" ] && [ "${_INCIDENT_REPORT}" != "OFF" ] && _send=YES
  if [ -n "${_MY_EMAIL}" ] && [ "${_send}" = "YES" ]; then
    # One alert per cooldown, not one per pass. A service that keeps failing
    # used to send a mail every time a watchdog acted, which buries the signal
    # exactly when it matters most. Nothing is lost: every incident is still
    # written to the log below, and the mail body is the tail of that log, so
    # the next alert that does go out carries the ones that did not. An older
    # lock.inc without the helper simply sends as before.
    local _sfx=""
    if command -v _incident_email_ratelimit >/dev/null 2>&1; then
      if ! _incident_email_ratelimit "${2:-nginx}"; then
        echo "$(date) INFO: alert for '${1}' held back, one was already sent this cooldown" >> ${_pthOml}
        return 1
      fi
      if [ "${_INCIDENT_SUPPRESSED:-0}" -gt 0 ]; then
        _sfx=" (+${_INCIDENT_SUPPRESSED} more since the last alert)"
      fi
    fi
    _hName="$(cat /etc/hostname 2>/dev/null | tr -d '\n' || hostname -f 2>/dev/null)"
    echo "Sending Incident Report Email on $(date)" >> ${_pthOml}
    s-nail -s "Incident Report: ${1}${_sfx} on ${_hName} at $(date)" ${_MY_EMAIL} < <(tail -n 200 "${_pthOml}")
  fi
}

_nginx_error_log_aside() {
  # error.log to a dated name no move this minute has taken: a restart and a
  # bind stand-down in the same minute must never overwrite each other's copy.
  local _base _to _n=1
  [ -e "/var/log/nginx/error.log" ] || return 0
  _base="/var/log/nginx/$(date +%y%m%d-%H%M)-error.log"
  _to="${_base}"
  while [ -e "${_to}" ] && [ "${_n}" -lt 100 ]; do
    _to="${_base}.${_n}"
    _n=$(( _n + 1 ))
  done
  mv -f /var/log/nginx/error.log "${_to}"
}

# Seconds a process has run, from the kernel's start ticks: the process's
# against those of a subshell made now (field 22 of each stat line, read
# after the name, which may hold spaces or parentheses). Never ps's figure:
# procps 4.0.0 to 4.0.4 give a process that starts while ps reads the table
# an age of 4123168608 seconds, and in a container that shows its own
# uptime (lxcfs) every ps age is short by the time the host ran first, or
# wraps the same way. Prints nothing when the process is gone.
_proc_age() {
  local _s="" _p="" _n="" _hz="" _f=()
  [[ "${1}" =~ ^[0-9]+$ ]] || return 1
  read -r _s 2> /dev/null < "/proc/${1}/stat" || return 1
  read -r -a _f 2> /dev/null <<< "${_s##*) }"
  _p="${_f[19]}"
  _n=$(read -r _s 2> /dev/null < /proc/self/stat || exit 1
    read -r -a _f 2> /dev/null <<< "${_s##*) }"
    echo "${_f[19]}")
  [[ "${_p}" =~ ^[0-9]+$ ]] && [[ "${_n}" =~ ^[0-9]+$ ]] || return 1
  _hz=$(getconf CLK_TCK 2> /dev/null)
  [[ "${_hz}" =~ ^[1-9][0-9]*$ ]] || _hz=100
  [ "${_n}" -ge "${_p}" ] || _n="${_p}"
  echo $(( (_n - _p) / _hz ))
}

_nginx_start_in_flight() {
  # A start or restart in flight is not an outage: until Nginx has loaded
  # its config, bound its ports and daemonized it carries no master title
  # and has no /run/nginx.pid, and a heal inside that gap starts a second
  # Nginx that races it for the ports. The init script stays visible for
  # the whole gap; one older than two minutes is stuck, not starting.
  local _p _age
  for _p in $(pgrep -u root -U root -f '^(/[^ ]*/)?(ba|da)?sh (-c )?/etc/init.d/nginx (start|restart|stop|force-reload)( |$)' 2> /dev/null); do
    _age=$(_proc_age "${_p}")
    [[ -n "${_age}" ]] && [[ "${_age}" -lt 120 ]] && return 0
  done
  return 1
}

_nginx_pid_is_nginx() {
  # The process runs the nginx binary, or the one an upgrade replaced while
  # it ran: a package swaps the file (deleted), a source build's make install
  # renames it to nginx.old first. A title is whatever argv[0] its caller
  # chose, and a setuid program run under one keeps euid 0, so neither the
  # title nor the user tells root's nginx from a process another user named
  # after it; only root writes /usr/sbin.
  local _x
  _x="$(readlink "/proc/$1/exe" 2> /dev/null)"
  case "${_x}" in
    /usr/sbin/nginx|/usr/sbin/nginx.old) return 0 ;;
    "/usr/sbin/nginx (deleted)"|"/usr/sbin/nginx.old (deleted)") return 0 ;;
  esac
  return 1
}

_nginx_master_pids() {
  # The box's own master(s) only: run by root, both uids, from the nginx
  # binary. Any other user can run a process titled "nginx: master process"
  # (a site's PHP can exec one, a setuid program among them), which would
  # read as a second master and restart nginx for every site, or stand in
  # for a dead one. A barracuda pass probes quic_bpf with a throwaway master
  # that lives a second or two and carries its config path in its title;
  # counting it would read as a second master, and taking it for the real
  # one would stand a genuine outage down.
  local _p
  for _p in $(pgrep -u root -U root -af '^nginx: master process' 2> /dev/null \
    | grep -v 'boa-nginx-quic-bpf-probe' \
    | awk '{print $1}'); do
    _nginx_pid_is_nginx "${_p}" && echo "${_p}"
  done
}

_stop_nginx_processes() {
  # Ask the recorded master to quit first: QUIT lets in-flight requests
  # finish, where the old unconditional -9 severed every connection on the
  # box. The -9 still follows, but only for what survives the grace, matched
  # by the title nginx sets at argv position 0 (master, workers, cache manager
  # and loader): a title SUBSTRING also hit any grep, tail or pgrep whose argv
  # carried "nginx: " -- during the very outage being cleared -- and a bare
  # process name would take a plain `nginx -t` or `-s reload` in flight with it.
  local _mpid _w=0
  _mpid=$( { tr -dc '0-9' < /run/nginx.pid; } 2>/dev/null )
  # With the pidfile missing or naming something else, the one master the
  # box lists still gets its QUIT before the -9.
  if [ -z "${_mpid}" ] || [ "$(cat /proc/${_mpid}/comm 2>/dev/null)" != "nginx" ]; then
    _mpid=$(_nginx_master_pids)
    [ "$(printf '%s\n' "${_mpid}" | grep -c .)" -eq 1 ] || _mpid=
  fi
  # The number must still BE nginx: a pidfile left by a -9'd master outlives
  # its owner on tmpfs, and a recycled pid would receive root's SIGQUIT.
  if [ -n "${_mpid}" ] \
    && [ "$(cat /proc/${_mpid}/comm 2>/dev/null)" = "nginx" ] \
    && kill -0 "${_mpid}" 2>/dev/null; then
    kill -QUIT "${_mpid}" 2>/dev/null
    while kill -0 "${_mpid}" 2>/dev/null && [ "${_w}" -lt 10 ]; do
      sleep 1
      _w=$(( _w + 1 ))
    done
  fi
  pkill -9 -f '^nginx: ' || true
}

_box_going_down() {
  # Init has left the running levels for a halt (0) or a reboot (6). Its stop
  # scripts take Nginx away, and they run beside each other, so this watchdog
  # can still be running while they do: a heal then only races them, and a
  # start that fails says nothing about the box. A quic_bpf trial in that race
  # once latched the fragment off for good on a box that had nothing wrong.
  case "$(runlevel 2> /dev/null)" in
    *" 0"|*" 6") return 0 ;;
  esac
  return 1
}

# The load pause (second.sh) stopped nginx, and its latch holds the heals
# below off until the load has fallen. A finalized proxy's pause keeps nginx,
# the relay that is all the box serves, so the latch holds nothing there: a
# relay that stopped for any other reason is healed on the next pass, as on a
# box with no load.
_nginx_load_paused() {
  [ -e "/root/.proxy.cnf" ] && return 1
  [ -e "/run/max_load.pid" ] || [ -e "/run/critical_load.pid" ]
}

# A heal stops nginx and starts it again. With a configuration nginx -t
# rejects (one broken line in a file root keeps under /data/conf is enough)
# that start fails, so whatever still serves would be stopped for nothing and
# every site would stay down. Tested the way a start loads it: the init
# script's configtest brings the store's copies up to date first. Status 0
# means refused: nothing was stopped and no start was tried.
_nginx_conf_refused() {
  local _out _why _oom _state
  _out=$(service nginx configtest 2>&1) && return 1
  _why=$(printf '%s\n' "${_out}" | grep -m1 -E '\[(emerg|alert|crit)\]' | cut -c1-300)
  # A test that ran out of memory says nothing about the files, and the
  # memory heal exists for exactly that state: the heal goes ahead. Only
  # nginx's own allocation failure counts: an error can quote a file's text,
  # and that text can carry the same words.
  _oom=$(printf '%s\n' "${_out}" \
    | grep -m1 -E '^nginx: \[(emerg|alert|crit)\] [a-z_]+\([^")]*\) failed \(12: Cannot allocate memory\)' \
    | cut -c1-300)
  if [ -n "${_oom}" ]; then
    echo "$(date) INFO: NGX $1: nginx -t ran out of memory (${_oom}); not read as a configuration error" >> "${_pthOml}"
    return 1
  fi
  if command -v ss > /dev/null 2>&1 \
    && ss -Hltn 2> /dev/null | grep -qE ':(80|443) '; then
    _state="what still serves is kept with the configuration it loaded"
  else
    _state="Nginx is down and cannot start until nginx -t passes"
  fi
  echo "$(date) NGX $1: not restarted, nginx -t fails (${_why:-no reason given}); ${_state}" >> "${_pthOml}"
  _incident_email_report "NGX $1: nginx -t fails, not restarted" "nginx-conf" "ALERT"
  return 0
}

_nginx_quic_bpf_shed() {
  # A start that failed with the quic_bpf fragment in place. The eBPF init
  # behind it runs only on a real start (nginx -t skips it) and a failed init
  # refuses to start Nginx. The barracuda pass probes before it writes the
  # fragment, but a probe cannot cover what changes later -- a kernel, a
  # limit, a rebuilt binary -- so shed the fragment here, leave the latch
  # that keeps the pass from writing it again, start once more and say so.
  # On positive evidence first: the error log was rotated just before the
  # restart, so a BPF line in it belongs to this start, and an unknown
  # directive means the binary lost the module. Failing that, by trial:
  # start without the fragment, then once more with it, and keep it shed
  # only if it made the difference both ways -- a start that fails for some
  # other reason (a busy port, a broken vhost) gets its fragment back, and
  # so does one that failed for a reason that has since passed.
  local _frag="/etc/nginx/main.d/quic_bpf.conf"
  local _latch="/etc/nginx/main.d/quic_bpf.failed"
  local _tried="/run/boa_nginx_quic_bpf_trial.pid"
  local _how="" _w=0 _now _last
  # Only a monitor killed in the middle of the trial below leaves this, and a
  # trial cut short proved nothing: the fragment goes back.
  if [ -e "${_frag}.trial" ]; then
    if [ -e "${_frag}" ]; then
      rm -f "${_frag}.trial"
    else
      mv -f "${_frag}.trial" "${_frag}"
    fi
  fi
  [ -e "${_frag}" ] || return 0
  _box_going_down && return 0
  while [ -z "$(_nginx_master_pids)" ] && [ "${_w}" -lt 4 ]; do
    sleep 0.5
    _w=$(( _w + 1 ))
  done
  [ -z "$(_nginx_master_pids)" ] || return 0
  if grep -qE "ngx_quic_bpf_module failed|failed to create BPF" /var/log/nginx/error.log 2> /dev/null; then
    _how="the error log shows the eBPF init failing"
  elif nginx -t 2>&1 | grep -q "quic_bpf"; then
    _how="this Nginx no longer knows the directive"
  fi
  if [ -n "${_how}" ]; then
    rm -f "${_frag}"
    service nginx restart
  elif nginx -t > /dev/null 2>&1; then
    # At most one trial in ten minutes: an outage with some other cause must
    # not pay a second restart on every pass, yet the trial has to come
    # round again once that cause has cleared.
    _now=$(date +%s)
    _last=$( { tr -dc '0-9' < "${_tried}"; } 2> /dev/null )
    if [ -n "${_last}" ] && [ $(( _now - _last )) -ge 0 ] \
      && [ $(( _now - _last )) -lt 600 ]; then
      return 0
    fi
    echo "${_now}" > "${_tried}"
    mv -f "${_frag}" "${_frag}.trial"
    service nginx restart
    _w=0
    while [ -z "$(_nginx_master_pids)" ] && [ "${_w}" -lt 6 ]; do
      sleep 0.5
      _w=$(( _w + 1 ))
    done
    if [ -z "$(_nginx_master_pids)" ]; then
      # Inconclusive, not negative: something else kept Nginx down.
      mv -f "${_frag}.trial" "${_frag}"
      return 0
    fi
    # Started without it. The cause of the failed start may have passed in
    # the meantime, so start once more with the fragment: only a second
    # failure with it in place is the fragment's doing.
    mv -f "${_frag}.trial" "${_frag}"
    _box_going_down && return 0
    service nginx restart
    _w=0
    while [ -z "$(_nginx_master_pids)" ] && [ "${_w}" -lt 6 ]; do
      sleep 0.5
      _w=$(( _w + 1 ))
    done
    if [ -n "$(_nginx_master_pids)" ]; then
      echo "$(date) INFO: NGX a start failed with quic_bpf on, but the next start with it worked; the fragment stays" >> ${_pthOml}
      return 0
    fi
    _box_going_down && return 0
    rm -f "${_frag}"
    service nginx restart
    _how="Nginx started without the fragment and failed again with it"
  else
    return 0
  fi
  echo "$(date) Nginx did not start with quic_bpf on (${_how}); the fragment was removed. Delete this file to let the next barracuda pass probe again." > "${_latch}"
  echo "$(date) NGX failed to start with quic_bpf on (${_how}); fragment removed, latch left at ${_latch}, restarted" >> ${_pthOml}
  _incident_email_report "Nginx failed to start with quic_bpf on, fragment removed"
}

# An account asks for a restart by leaving a file in its static/control.
# The restart is box-wide, so each account is honoured at most once in
# _ACCT_REQ_SECS for each service, and only for a regular file, not a link,
# owned by one of its identities in its own real static/control. Any other
# entry of a request's name is removed and never acted on.
_ACCT_REQ_SECS=900
_ACCT_REQ_DIR="/run/boa_acct_requests"
# each account's uids, read once a pass (_acct_req_in_ctrl)
declare -A _ACCT_REQ_U=()
# The uids of root and of every identity of the account $1 as passwd names
# them, comma-separated, as _acct_walk_uids gives them, with passwd cut to
# the account's own lines first. Status 1, and nothing, unless the account
# itself is in passwd.
_acct_req_uids() {
  local _a="${1}" _n _p _u _r _x="0" _self=NO
  case "${_a}" in
    ""|*[!a-z0-9_-]*) return 1 ;;
  esac
  while IFS=: read -r _n _p _u _r; do
    [[ "${_n}" =~ ^${_a}(\.[a-z0-9]+(-dev)?|\.[0-9]+\.web)?$ ]] || continue
    [[ "${_u}" =~ ^[1-9][0-9]*$ ]] || continue
    _x="${_x},${_u}"
    [ "${_n}" = "${_a}" ] && _self=YES
  done < <(getent passwd 2> /dev/null | grep -E "^${_a}[.:]")
  [ "${_self}" = "YES" ] || return 1
  echo "${_x}"
}
# Run "$@" with the account $1's uids last, inside its real static/control:
# the directory the shell is in, as the kernel names it (never bash's own
# pwd, which reads back the path cd was given), and root's or one of the
# account's.
_acct_req_in_ctrl() {
  local _a="${1}" _u _want
  shift
  if [ -z "${_ACCT_REQ_U[${_a}]+x}" ]; then
    _ACCT_REQ_U[${_a}]="$(_acct_req_uids "${_a}")"
  fi
  _u="${_ACCT_REQ_U[${_a}]}"
  [ -n "${_u}" ] || return 1
  _want="$(cd -P -- /data/disk 2> /dev/null && /bin/pwd -P)/${_a}/static/control"
  ( cd -P -- "/data/disk/${_a}/static/control" 2> /dev/null \
    && [ "$(/bin/pwd -P)" = "${_want}" ] \
    && [[ ",${_u}," == *",$(stat -c %u . 2> /dev/null),"* ]] \
    && "$@" "${_u}" )
}
# Inside the real static/control: remove ./$1, a directory only when empty.
_acct_req_drop() {
  if [ -d "./${1}" ] && [ ! -L "./${1}" ]; then
    rmdir -- "./${1}" 2> /dev/null
  else
    rm -f -- "./${1}" 2> /dev/null
  fi
  return 0
}
# Inside the real static/control: status 0 when ./$1 is a request that
# counts, a regular file and not a link, owned by one of the uids $2;
# anything else of that name is removed.
_acct_req_judge() {
  local _o
  if [ -f "./${1}" ] && [ ! -L "./${1}" ]; then
    _o=$(stat -c %u -- "./${1}" 2> /dev/null)
    [ -n "${_o}" ] && [[ ",${2}," == *",${_o},"* ]] && return 0
  fi
  _acct_req_drop "${1}"
  return 1
}
# Fills _ACCT_REQ with the accounts whose request, under any of the names
# $2..., counts for the service $1 this pass. A request made again inside
# the account's allowance is removed and noted once, not acted on.
_acct_req_scan() {
  local _svc="${1}" _p _a _n _hit _st _ts _now
  shift
  _ACCT_REQ=()
  _now=$(date +%s)
  for _p in /data/disk/*/static/control; do
    _a="${_p#/data/disk/}"
    _a="${_a%%/*}"
    [[ "${_a}" =~ ^[a-z0-9_-]+$ ]] || continue
    _hit=NO
    for _n in "$@"; do
      [ -e "${_p}/${_n}" ] || [ -L "${_p}/${_n}" ] || continue
      _acct_req_in_ctrl "${_a}" _acct_req_judge "${_n}" && _hit=YES
    done
    [ "${_hit}" = "YES" ] || continue
    _st="${_ACCT_REQ_DIR}/${_svc}.${_a}"
    _ts=$(tr -dc '0-9' 2> /dev/null < "${_st}")
    if [[ "${_ts}" =~ ^[1-9][0-9]{0,11}$ ]] && [ $(( _now - _ts )) -ge 0 ] \
      && [ $(( _now - _ts )) -lt "${_ACCT_REQ_SECS}" ]; then
      for _n in "$@"; do
        _acct_req_in_ctrl "${_a}" _acct_req_drop "${_n}"
      done
      if [ ! -e "${_st}.noted" ]; then
        mkdir -p -m 0700 "${_ACCT_REQ_DIR}" 2> /dev/null
        : > "${_st}.noted"
        echo "$(date) INFO: ${_svc} restart asked again by ${_a} within $(( _ACCT_REQ_SECS / 60 )) minutes; request removed, not acted on" >> "${_pthOml}"
      fi
      continue
    fi
    _ACCT_REQ+=("${_a}")
  done
}
# Removes the counted requests, under any of the names $2..., of every
# account in _ACCT_REQ and starts each one's allowance for the service $1.
_acct_req_take() {
  local _svc="${1}" _a _n
  shift
  mkdir -p -m 0700 "${_ACCT_REQ_DIR}" 2> /dev/null
  for _a in "${_ACCT_REQ[@]}"; do
    for _n in "$@"; do
      _acct_req_in_ctrl "${_a}" _acct_req_drop "${_n}"
    done
    date +%s > "${_ACCT_REQ_DIR}/${_svc}.${_a}"
    rm -f "${_ACCT_REQ_DIR}/${_svc}.${_a}.noted"
  done
}
# Status 0 when the static/control of any account holds an entry under any
# of the names $@, of any kind: what counts is for _acct_req_scan to judge.
# Tested before the plan greps, so a pass no account asked starts none.
_acct_req_any() {
  local _p _n
  for _p in /data/disk/*/static/control; do
    for _n in "$@"; do
      { [ -e "${_p}/${_n}" ] || [ -L "${_p}/${_n}" ]; } && return 0
    done
  done
  return 1
}

###
### Stand down while the database is being deliberately restarted
###
export _SQL_MUTATION_MAX_MINS=${_SQL_MUTATION_MAX_MINS//[^0-9]/}
: "${_SQL_MUTATION_MAX_MINS:=15}"

# Pass-scoped state for the standby block below: the cached restart answer,
# the cached marker-gap role, and the two "this pass could not tell, so it
# changed nothing" flags the release paths read.
_NGX_SQL_MUT_RC=""
_NGX_GAP_ROLE=""
_NGX_GAP_UNKNOWN=NO
_NGX_FTPS_GAP_UNKNOWN=NO

_sql_mutation_in_flight() {
  # move_sql.sh stops Nginx and every PHP-FPM pool to restart the database, and
  # it never brings them back: these watchdogs are the intended recovery. That
  # only works if they wait for the restart to finish. Restarting the web tier
  # mid-teardown stands it in front of a database that is still down, so workers
  # pile onto failed connections and the whole herd arrives at a cold cache the
  # moment the database returns; that cascade is what turns a brief database
  # fault into a site-wide one. runner.sh and system.sh already stand down on
  # the same two markers: mysql_restart_running.pid, written by move_sql.sh,
  # and boa_mysql_auto_healing.pid, held by the database watchdog for the
  # length of its heal.
  #
  # Honoured only while the marker is recent, deliberately. clear.sh reaps a
  # leaked mysql_restart_running.pid an hour after the writer died, and an hour
  # with no web auto-healing is a worse outcome than the cascade this avoids; a
  # marker older than the bound is treated as abandoned rather than authoritative.
  #
  # Answered once per pass and cached: the standby role read below asks as
  # well as the health checks at the tail, and one pass must not write the
  # stand-down line twice.
  [ -n "${_NGX_SQL_MUT_RC}" ] && return "${_NGX_SQL_MUT_RC}"
  local _m
  for _m in /run/mysql_restart_running.pid /run/boa_mysql_auto_healing.pid; do
    [ -e "${_m}" ] || continue
    if [ -z "$(find "${_m}" -mmin "+${_SQL_MUTATION_MAX_MINS}" 2>/dev/null)" ]; then
      echo "$(date) INFO: MySQL restart in progress (${_m##*/}); standing down this pass" >> ${_pthOml}
      _NGX_SQL_MUT_RC=0
      return 0
    fi
  done
  _NGX_SQL_MUT_RC=1
  return 1
}

# Asked again past the cached answer, after the grace and before the restart
# of a stopped Nginx: move_sql.sh writes its marker and only then stops
# Nginx, so the stop the grace watched may be its own, and a restart now
# would bring Nginx up in the middle of the database restart.
_sql_mutation_began() {
  _NGX_SQL_MUT_RC=""
  _sql_mutation_in_flight
}

_restart_nginx() {
  touch /run/boa_nginx_auto_healing.pid
  sleep 3
  # A database restart begun during the grace stops Nginx itself, and a
  # restart now would bring it up in the middle of that one; the symptom is
  # found again on a later pass. A requested restart goes ahead, its request
  # already consumed.
  if [ "$2" != "requested" ] && _sql_mutation_began; then
    echo "$(date) INFO: NGX $1 but a database restart began; standing down" >> ${_pthOml}
    [ -e "/run/boa_nginx_auto_healing.pid" ] && rm -f /run/boa_nginx_auto_healing.pid
    exit 0
  fi
  if [ "$2" != "requested" ] && _nginx_start_in_flight; then
    echo "$(date) INFO: NGX $1 but an Nginx start is in flight; standing down" >> "${_pthOml}"
    [ -e "/run/boa_nginx_auto_healing.pid" ] && rm -f /run/boa_nginx_auto_healing.pid
    exit 0
  fi
  # A box going down is taking Nginx away itself, a requested restart's
  # included: a restart now only races its stop scripts.
  if _box_going_down; then
    echo "$(date) INFO: NGX $1 but the box is going down; standing down" >> "${_pthOml}"
    [ -e "/run/boa_nginx_auto_healing.pid" ] && rm -f /run/boa_nginx_auto_healing.pid
    exit 0
  fi
  echo "$(date) NGX $1 detected" >> ${_pthOml}
  # The hard-restart entry used by the OOM/bind/state detectors carried no
  # cooldown at all, so a symptom that survives a restart re-ran the whole
  # teardown on every pass; the down-detection path has always had one.
  _now=$(date +%s)
  if [ -s "${_cd}" ]; then
    _ts=$(cat "${_cd}" 2>/dev/null | tr -d '\n')
    if [ -n "${_ts}" ] && [ $((_now - _ts)) -ge 0 ] && [ $((_now - _ts)) -lt "${_NGINX_COOLDOWN_SECS}" ]; then
      echo "$(date) INFO: NGX $1 but in cooldown; skipping restart" >> ${_pthOml}
      [ -e "/run/boa_nginx_auto_healing.pid" ] && rm -f /run/boa_nginx_auto_healing.pid
      return 0
    fi
  fi
  # the hourly checks' hours start only with a restart that runs
  case "$1" in
    "Nginx OOM") touch "${_ngxOomSt}" ;;
    "Nginx BIND PORT error, serving master") touch "${_ngxBindSt}" ;;
  esac
  if _nginx_conf_refused "$1"; then
    date +%s > "${_cd}"
    echo >> ${_pthOml}
    [ -e "/run/boa_nginx_auto_healing.pid" ] && rm -f /run/boa_nginx_auto_healing.pid
    exit 0
  fi
  echo "Killing all Nginx processes and restarting Nginx..."
  _stop_nginx_processes
  _nginx_error_log_aside
  service nginx restart
  _nginx_quic_bpf_shed
  date +%s > "${_cd}"
  if pidof nginx > /dev/null; then
    echo "Nginx service restarted successfully."
    _NGINX_RESTARTED=true
    echo "$(date) NGX $1 incident Nginx service restarted" >> ${_pthOml}
  else
    echo "Failed to restart Nginx."
    echo "$(date) NGX $1 incident Nginx restart failed" >> ${_pthOml}
  fi
  echo "$(date) NGX $1 incident response completed" >> ${_pthOml}
  _incident_email_report "NGX $1"
  echo >> ${_pthOml}
  [ -e "/run/boa_nginx_auto_healing.pid" ] && rm -f /run/boa_nginx_auto_healing.pid
  exit 0
}

_nginx_oom_detection() {
  # A memory error counts when nginx itself reported one: the errno right
  # after nginx's own message, before any quoted path or request field (a
  # referrer, a host, a path carry text a request chose), on a line whose
  # own "<pid>#" is root's master or one of its children. A decoded %0A in a
  # logged path still starts a line of its own, and pids are only hidden,
  # not secret (they are handed out in order), so a restart for memory runs
  # at most once an hour: the hour starts when such a restart runs
  # (_restart_nginx), never when one stood down.
  local _mp _live _p _hit=NO _now _ts
  [ -e "/var/log/nginx/error.log" ] || return 0
  _live=" $(for _mp in $(_nginx_master_pids); do
    echo "${_mp}"; ps -o pid= --ppid "${_mp}"; done 2> /dev/null | tr -s ' \n' '  ') "
  # nginx's own message ends where a quoted path or the request context
  # (", client: ...") begins; the one quoted name nginx writes itself with
  # ENOMEM is the process it failed to fork.
  local _pre='^[0-9]{4}/[0-9]{2}/[0-9]{2} [0-9:]{8} \[(alert|emerg|crit)\] [0-9]+#[0-9]+: (\*[0-9]+ )?'
  for _p in $( { tail --lines=500 /var/log/nginx/error.log 2> /dev/null \
      | LC_ALL=C sed -E 's/("|, client: ).*$//' \
      | LC_ALL=C grep -aE "${_pre}"'.*failed \(12: Cannot allocate memory\)'
    tail --lines=500 /var/log/nginx/error.log 2> /dev/null \
      | LC_ALL=C grep -aE "${_pre}"'fork\(\) failed while spawning "[a-z ]+" \(12: Cannot allocate memory\)'
    } | LC_ALL=C sed -nE 's/^[0-9/]{10} [0-9:]{8} \[[a-z]+\] ([0-9]+)#.*/\1/p' | sort -u); do
    [[ "${_live}" == *" ${_p} "* ]] && _hit=YES
  done
  [ "${_hit}" = "YES" ] || return 0
  _now=$(date +%s)
  _ts=$(stat -c %Y "${_ngxOomSt}" 2> /dev/null)
  if [[ "${_ts}" =~ ^[0-9]+$ ]] && (( _now - _ts >= 0 && _now - _ts < 3600 )); then
    echo "$(date) INFO: NGX memory error, a restart for one ran in the last hour" >> ${_pthOml}
    return 0
  fi
  _thisErrLog="$(date) Nginx OOM error"
  echo "${_thisErrLog}" >> ${_pthOml}
  _restart_nginx "Nginx OOM"
}

_nginx_bind_check_fix() {
  local _bnd _mst _pid _p _own=NO _now _ts
  # nginx's own bind() line only, read before any quoted field or request
  # context: the error log also carries text a request chose (a referrer, a
  # logged path), and the master's pid is judged from each line's own
  # "<pid>#" alone.
  _bnd=$(tail --lines=8 /var/log/nginx/error.log 2> /dev/null \
    | LC_ALL=C sed -E 's/("|, client: ).*$//' \
    | LC_ALL=C grep -aE '^[0-9]{4}/[0-9]{2}/[0-9]{2} [0-9:]{8} \[emerg\] [0-9]+#[0-9]+: (bind\(\) to [^ ]+|listen\(\) to [^ ]+ backlog -?[0-9]+) failed \(98: Address already in use\)')
  [ -n "${_bnd}" ] || return 0
  # A start still in flight may yet win the ports: its lines are judged on a
  # later pass, once it has a master.
  _nginx_start_in_flight && return 0
  # A start that loses the ports to a master already serving them logs these
  # lines and exits; restarting the master that won is an outage of its own.
  # Act while no single master serves, when the serving master wrote the lines
  # itself (a reload that could not bind), or when /run/nginx.pid does not name
  # it: the restart rebuilds that file too.
  _mst=$(_nginx_master_pids)
  _pid=$( { tr -dc '0-9' < /run/nginx.pid; } 2> /dev/null )
  if [ "$(printf '%s\n' "${_mst}" | grep -c .)" -eq 1 ] \
    && [ "${_pid}" = "${_mst}" ] \
    && command -v ss > /dev/null 2>&1 \
    && ss -Hltn 2> /dev/null | grep -qE ':(80|443) '; then
    for _p in $(printf '%s\n' "${_bnd}" \
      | LC_ALL=C sed -nE 's/^[0-9/]{10} [0-9:]{8} \[[a-z]+\] ([0-9]+)#.*/\1/p'); do
      [ "${_p}" = "${_mst}" ] && _own=YES
    done
    if [ "${_own}" = "NO" ]; then
      # Memory errors in the same log are the OOM check's to judge, on this
      # pass or the first one after its cooldown, so the log stays while
      # they are in it.
      if tail --lines=500 /var/log/nginx/error.log 2> /dev/null \
        | grep -q "Cannot allocate memory"; then
        return 0
      fi
      _nginx_error_log_aside
      kill -USR1 "${_mst}" 2> /dev/null
      echo "$(date) INFO: NGX bind error left by an exited start, master ${_mst} serving; log moved aside, no restart" >> "${_pthOml}"
      return 0
    fi
    # The serving master's own bind error (a reload that could not bind)
    # gets one restart an hour: a decoded %0A in a logged path can start a
    # line of this form, and pids are only hidden, not secret. The hour
    # starts when that restart runs (_restart_nginx).
    _now=$(date +%s)
    _ts=$(stat -c %Y "${_ngxBindSt}" 2> /dev/null)
    if [[ "${_ts}" =~ ^[0-9]+$ ]] && (( _now - _ts >= 0 && _now - _ts < 3600 )); then
      echo "$(date) INFO: NGX bind error of the serving master, a restart for one ran in the last hour" >> "${_pthOml}"
      return 0
    fi
    _thisErrLog="$(date) Nginx BIND PORT error of the serving master, service will be restarted"
    echo "${_thisErrLog}" >> ${_pthOml}
    _restart_nginx "Nginx BIND PORT error, serving master"
  fi
  _thisErrLog="$(date) Nginx BIND PORT error, service will be restarted"
  echo "${_thisErrLog}" >> ${_pthOml}
  _restart_nginx "Nginx BIND PORT error"
}

_nginx_health_check_fix() {
  # Initialize a flag to indicate whether Nginx service has been restarted
  _NGINX_RESTARTED=false
  # Root's master(s) and their own children only: a process any user titles
  # "nginx: worker process" and stops would read as a stuck worker, and no
  # such process can be a child of the master.
  local _mp _mpids
  _mpids=$(_nginx_master_pids)
  _NGINX_PROCESSES=$(for _mp in ${_mpids}; do
    ps -o user=,pid=,ppid=,stat=,args= -p "${_mp}" --ppid "${_mp}"; done 2> /dev/null)
  # Check for multiple master processes (shouldn't happen)
  if [ "${_NGINX_RESTARTED}" = false ]; then
    _MASTER_COUNT=$(_nginx_master_pids | grep -c .)
    if [ "${_MASTER_COUNT}" -gt 1 ]; then
      # Double-check after a short grace to avoid flapping
      sleep 5
      _MASTER_COUNT=$(_nginx_master_pids | grep -c .)
      if [ "${_MASTER_COUNT}" -gt 1 ]; then
        echo "Multiple (${_MASTER_COUNT}) Nginx master processes detected. Possible stuck processes."
        echo "$(date) NGX multiple (${_MASTER_COUNT}) master processes detected" >> ${_pthOml}
        _restart_nginx "_MASTER_COUNT ${_MASTER_COUNT}"
      fi
    fi
  fi
  # Check the state of the master process
  if [ "${_NGINX_RESTARTED}" = false ]; then
    # The state's first letter: the master is a session leader, so ps prints
    # "Ss", "Ts", "Ds", and a whole-string match never fired. A moment in
    # uninterruptible sleep (a reload, a slow disk) is not a stuck master,
    # so a D is read again after the same grace as the count. A defunct
    # master never gets here (no title, no exe link): the up check heals it.
    _MASTER_STATE=$(for _mp in ${_mpids}; do ps -o stat= -p "${_mp}"; done 2> /dev/null | tr -d ' ')
    if [ "${_MASTER_STATE:0:1}" = "D" ]; then
      sleep 5
      _MASTER_STATE=$(for _mp in ${_mpids}; do ps -o stat= -p "${_mp}"; done 2> /dev/null | tr -d ' ')
    fi
    if [ "${_MASTER_STATE:0:1}" = "T" ] \
      || [ "${_MASTER_STATE:0:1}" = "D" ]; then
      echo "Nginx master process is in an abnormal state: ${_MASTER_STATE}."
      echo "$(date) NGX master process is in an abnormal state: ${_MASTER_STATE}" >> ${_pthOml}
      echo "$(date) NGX ${_NGINX_PROCESSES}" >> ${_pthOml}
      _restart_nginx "_MASTER_STATE ${_MASTER_STATE}"
    fi
  fi
  # Check the state of the worker processes
  if [ "${_NGINX_RESTARTED}" = false ]; then
    _WORKER_STATE=$(for _mp in ${_mpids}; do ps -o stat=,args= --ppid "${_mp}"; done 2> /dev/null \
      | awk '$2 == "nginx:" && $3 == "worker" { print $1 }')
    if [[ "${_WORKER_STATE}" =~ "Z" ]] \
      || [[ "${_WORKER_STATE}" =~ "T" ]]; then
      echo "Nginx worker process is in an abnormal state: ${_WORKER_STATE}."
      echo "$(date) NGX worker process is in an abnormal state: ${_WORKER_STATE}" >> ${_pthOml}
      echo "$(date) NGX ${_NGINX_PROCESSES}" >> ${_pthOml}
      _restart_nginx "_WORKER_STATE ${_WORKER_STATE}"
    fi
  fi
  # Final status message
  if [ "${_NGINX_RESTARTED}" = false ]; then
    echo "Nginx is running normally. No anomalies detected."
  else
    echo "Nginx was restarted due to detected anomalies."
    echo "$(date) NGX service was restarted due to detected anomalies" >> ${_pthOml}
  fi
}

_nginx_if_up_check_fix() {
  # Standard check first
  if [ -x "/etc/init.d/nginx" ]; then
    if [ -z "$(_nginx_master_pids)" ] \
      || [ ! -e "/run/nginx.pid" ]; then
      # Double-check after a short grace to avoid flapping
      sleep 3
      if [ -z "$(_nginx_master_pids)" ] \
        || [ ! -e "/run/nginx.pid" ]; then
        _sql_mutation_began && exit 0
        if _box_going_down; then
          echo "$(date) INFO: Nginx not up but the box is going down; standing down" >> "${_pthOml}"
          return 0
        fi
        if _nginx_start_in_flight; then
          echo "$(date) INFO: Nginx not up yet but a start is in flight; standing down" >> "${_pthOml}"
          return 0
        fi
        _now=$(date +%s)
        if [ -s "${_cd}" ]; then
          _ts=$(cat "${_cd}" 2>/dev/null | tr -d '\n')
          if [ -n "${_ts}" ] && [ $((_now - _ts)) -lt "${_NGINX_COOLDOWN_SECS}" ]; then
            echo "$(date) INFO: Nginx unhealthy but in cooldown; skipping restart" >> ${_pthOml}
            return 0
          fi
        fi
        # Positive evidence beats absence -- but only for the pidfile
        # artefact: a LIVE master whose /run/nginx.pid went missing is not
        # an outage, and restarting a serving nginx for it would be one.
        # When the MASTER is gone the opposite holds: workers inherit the
        # listen sockets and keep serving headless, so a listening port is
        # exactly what the one state this restart exists to clear looks
        # like, and standing down on it would leave the box unhealable.
        if [ -n "$(_nginx_master_pids)" ] \
          && command -v ss >/dev/null 2>&1 \
          && ss -Hltn 2>/dev/null | grep -qE ':(80|443) '; then
          echo "$(date) INFO: Nginx master alive and serving; missing pidfile treated as an artefact, standing down" >> ${_pthOml}
          return 0
        fi
        if _nginx_conf_refused "Nginx Server was down"; then
          date +%s > "${_cd}"
          echo >> ${_pthOml}
          exit 0
        fi
        _stop_nginx_processes
        _nginx_error_log_aside
        service nginx restart
        _nginx_quic_bpf_shed
        # Stamp cooldown after attempting recovery
        date +%s > "${_cd}"
        # A start that passed nginx -t can still fail (a port held by another
        # program, a missing certificate): the line says which it was.
        local _upHow="Nginx Server was down, restarted"
        [ -n "$(_nginx_master_pids)" ] || _upHow="Nginx Server was down, start failed"
        _thisErrLog="$(date) ${_upHow}"
        echo "${_thisErrLog}" >> ${_pthOml}
        _incident_email_report "${_upHow}"
        echo >> ${_pthOml}
        exit 0
      fi
    fi
  fi
}

_if_nginx_restart() {
  # A passive mirror (replication standby): the sentinel is the ACTIVE box's
  # self-service request, delivered here only because static/control rides the
  # sync leg. Never consume it on the standby -- acting restarts a box that
  # serves nothing, and deleting the file eats a request that was never ours.
  # The web hold's own breadcrumb counts too: inside a marker gap the hold
  # is kept on the breadcrumb alone, and a stand-down on the bare marker ate
  # the ACTIVE box's synced request there and restarted the mirror with it.
  # In the shipped flow no pass reaches here with the breadcrumb on disk (a
  # held pass and a no-answer pass both exit before the tail; a released one
  # removed the breadcrumb first), so this second line is belt against a
  # later removal of that exit, not the guard itself.
  [ -e "/root/.standby.cnf" ] && return 0
  [ -e "/var/log/boa/.standby_web_held.pid" ] && return 0
  # Nothing to do unless an account asked: the plan's greps wait for that.
  _acct_req_any run-nginx-restart.pid || return 0

  _PrTestPower=$(grep "POWER" /root/.*.octopus.cnf 2>&1)
  _PrTestPhantom=$(grep "PHANTOM" /root/.*.octopus.cnf 2>&1)
  _PrTestCluster=$(grep "CLUSTER" /root/.*.octopus.cnf 2>&1)
  _PrTestUltra=$(grep "ULTRA" /root/.*.octopus.cnf 2>&1)
  _PrTestMonster=$(grep "MONSTER" /root/.*.octopus.cnf 2>&1)
  if [[ "${_PrTestPower}" =~ "POWER" ]] \
    || [[ "${_PrTestPhantom}" =~ "PHANTOM" ]] \
    || [[ "${_PrTestCluster}" =~ "CLUSTER" ]] \
    || [[ "${_PrTestUltra}" =~ "ULTRA" ]] \
    || [[ "${_PrTestMonster}" =~ "MONSTER" ]] \
    || [ -e "/etc/boa/.allow.nginx.restart.cnf" ] \
    || [ "${_ALLOW_NGINX_RESTART}" = "YES" ]; then
    _acct_req_scan nginx run-nginx-restart.pid
    if [ "${#_ACCT_REQ[@]}" -ge 1 ]; then
      # The requests are consumed only when the restart can actually run:
      # _restart_nginx now refuses inside the cooldown, and a request eaten
      # by a refusal would simply vanish. Leave them for the next pass instead.
      _now=$(date +%s)
      if [ -s "${_cd}" ]; then
        _ts=$(cat "${_cd}" 2>/dev/null | tr -d '\n')
        if [ -n "${_ts}" ] && [ $((_now - _ts)) -ge 0 ] && [ $((_now - _ts)) -lt "${_NGINX_COOLDOWN_SECS}" ]; then
          echo "$(date) INFO: Nginx restart requested but in cooldown; request kept for the next pass" >> ${_pthOml}
          return 0
        fi
      fi
      # A restart now would race the start in flight for the ports.
      if _nginx_start_in_flight; then
        echo "$(date) INFO: Nginx restart requested but a start is in flight; request kept for the next pass" >> "${_pthOml}"
        return 0
      fi
      _acct_req_take nginx run-nginx-restart.pid
      _thisErrLog="$(date) Nginx Server Restart Requested"
      echo "${_thisErrLog} by ${_ACCT_REQ[*]}" >> ${_pthOml}
      _restart_nginx "Nginx Server Restart Requested" requested
    fi
  fi
}

###
### One definitive read of the database's own answer
###
_standby_role_read() {
  # Publishes _NGX_ROLE_ANSWER and, with it, _NGX_STANDBY_ROLE_WHY -- the
  # reason phrase a caller's single line quotes:
  #   REPLICA  a replica config is present
  #   LOCKED   no replica config but the DB is still read-only: a lost
  #            replica or an unlock that did not land, never a promotion
  #   PROMOTED clean read, no replica config, super_read_only 0
  #   UNKNOWN  the probe did not run clean, or the variable was unreadable
  # LOCKED is kept DISTINCT from REPLICA because the two holds below need
  # different answers from it: it drops the promoted latch (it is a
  # definitive "not promoted"), but it must never make the marker-gap arm
  # hold, which only a positive replica read may do.
  #
  # The return code decides, never emptiness alone: on Percona 5.7 the
  # first dialect always fails, and a dropped connection on the second
  # would otherwise read as "no replica config" on a running replica.
  # Every read has a limit: the replica status waits behind a STOP REPLICA,
  # and this pass holds the lock of every later one. Out of time is UNKNOWN,
  # and the second dialect is not asked then.
  local _rpl _rc _sro
  _rpl=$(timeout -k 2 10 mysql --connect-timeout=5 -e "SHOW REPLICA STATUS\G" 2>/dev/null)
  _rc=$?
  if [ "${_rc}" -ne "0" ] && [ "${_rc}" -ne "124" ] && [ "${_rc}" -ne "137" ]; then
    _rpl=$(timeout -k 2 10 mysql --connect-timeout=5 -e "SHOW SLAVE STATUS\G" 2>/dev/null)
    _rc=$?
  fi
  if [ "${_rc}" -ne "0" ]; then
    _NGX_ROLE_ANSWER=UNKNOWN
    _NGX_STANDBY_ROLE_WHY="the role probe did not run clean (credentials? mysqld down?)"
    return 0
  fi
  if [ -n "${_rpl}" ]; then
    _NGX_ROLE_ANSWER=REPLICA
    _NGX_STANDBY_ROLE_WHY="a replica config is still present"
    return 0
  fi
  _sro=$(timeout -k 2 10 mysql --connect-timeout=5 -N -e "SELECT @@super_read_only" 2>/dev/null | tr -dc '0-9')
  if [ "${_sro}" = "0" ]; then
    _NGX_ROLE_ANSWER=PROMOTED
    _NGX_STANDBY_ROLE_WHY=""
    return 0
  fi
  if [ "${_sro}" = "1" ]; then
    _NGX_ROLE_ANSWER=LOCKED
    _NGX_STANDBY_ROLE_WHY="the database is still read-only -- this box is not promoted, clear super_read_only"
    return 0
  fi
  _NGX_ROLE_ANSWER=UNKNOWN
  _NGX_STANDBY_ROLE_WHY="super_read_only was unreadable (credentials?)"
  return 0
}

###
### Is this marker-carrying box PROMOTED?
###
_standby_promoted() {
  # The web hold follows the DATABASE, never the xmass in-flight signal. That
  # signal opens at INIT as well as at the cutover, and a (re-)init is the
  # window in which a committed mirror, or a box holding a copied-in
  # production datadir, is most exposed: keyed on the signal, every init
  # released the web tier for its whole length, and a replica lost before the
  # role watchdog confirmed it left the tier open for as long as the signal's
  # age ceiling. The FTPS hold below already took this reasoning.
  #
  # PROMOTED = the role probe ran clean AND returned no replica config AND
  # super_read_only reads 0. Cutover step 11.5 proves exactly that before step
  # 12 starts nginx, and publishes the latch itself so no pass is waited on.
  #
  # Latched on disk, deliberately. A definitive read moves the latch; an
  # ambiguous one (mysqld restarting, an auth error, an empty variable)
  # changes NOTHING, so a database restart can neither open the tier on a
  # mirror nor shut it on a promoted box that still carries the marker (a
  # cutover parked at rename-failed, a step 15 whose removal was not
  # confirmed). Absent means HELD. It lives beside the other standby
  # breadcrumbs, so a reboot inherits the last proven answer.
  #
  # One probe a minute, every pass while an xmass window is open: a cutover
  # driven by bytes that do not publish the latch must not wait up to a
  # minute at step 12. A box without the marker never gets here.
  local _lat="/var/log/boa/.standby_promoted.pid"
  local _stm="/run/boa_standby_role_probed.pid"
  # A false answer always carries a reason, including on the passes that do
  # not probe: the latch is then the answer of the last definitive read, and
  # that is what the kept-hold line must report.
  _NGX_STANDBY_ROLE_WHY="the last role probe did not read this box as promoted"
  if [ -z "$(find "${_stm}" -mmin -1 2>/dev/null)" ] \
    || [ -n "$(find /run/boa_xmass_init.pid -mmin -2880 2>/dev/null)" ]; then
    touch "${_stm}" 2>/dev/null
    _standby_role_read
    case "${_NGX_ROLE_ANSWER}" in
      PROMOTED)
        if [ ! -e "${_lat}" ]; then
          echo "$(date) NGX standby: NO replica config and the DB is unlocked -- this box reads as PROMOTED, web tier released" >> ${_pthOml}
          mkdir -p /var/log/boa 2>/dev/null
          touch "${_lat}" 2>/dev/null
        fi
        ;;
      REPLICA|LOCKED)
        # Never remove a latch written AFTER this probe began: the cutover
        # publishes it the moment its own readback proves the unlock, and a
        # read taken a second earlier is already stale. No stamp means no
        # publish to protect: -nt reads true against a missing file, and
        # without that test a stale latch would be pinned for good.
        if [ -e "${_lat}" ] \
          && { [ ! -e "${_stm}" ] || [ ! "${_lat}" -nt "${_stm}" ]; }; then
          echo "$(date) NGX standby: replica config present or the DB locked -- this box reads as a STANDBY again, web tier held" >> ${_pthOml}
          rm -f "${_lat}"
        fi
        ;;
    esac
  fi
  if [ -e "${_lat}" ]; then
    _NGX_STANDBY_ROLE_WHY=""
    return 0
  fi
  return 1
}

###
### A marker GAP is not a promotion
###
# Every hold used to key on the bare presence of /root/.standby.cnf and
# released within one pass of its absence, while 'xmass sync --live' treats
# the same absence as an ACCIDENT and rewrites the marker on every run: a
# gap of seconds is an ordinary event on a healthy mirror. Measured on a
# 24 s gap: the DB hold released, this loop read the database as unlocked
# and opened the web tier, and the standby's own panel wrote 207 local
# transactions before the marker came back -- the replica's SQL thread died
# on a duplicate key and stayed dead.
#
# So a hold survives a gap on a box that still READS as a replica, and
# releases on a PROMOTED one: marker gone AND (a clean role probe with no
# replica config and an unlocked database, or the cutover's latch). A
# promotion by hand is "remove the marker AND reset the replica" -- the
# operator must reset it anyway, or the box keeps applying the source's
# binlog.
#
# Only a POSITIVE replica read may HOLD here, and that asymmetry is the
# point: an unreadable database is not evidence of anything, and a gap arm
# that held on "could not tell" would stop nginx and DROP 80/443 on a box
# being returned to service -- 'xmass restore-target' stops mysqld with
# this hold's breadcrumb still on disk. So LOCKED and UNKNOWN change
# NOTHING in either direction this pass: nothing is held, and the release
# paths below are skipped too (_NGX_GAP_UNKNOWN), so neither the chain nor
# the breadcrumb is removed on an answer that was never given.
#
# Cutover invariants this must not change: step 11.5 unlocks the database
# and publishes the latch while the marker is still present, so this hold
# is already released (chain gone, breadcrumb gone) before step 12 starts
# nginx; step 12 and step 15 remove the breadcrumbs themselves, so the arm
# below never engages on a promoted box.
_standby_hold_kept_log() {
  # One line per episode, shared by both holds below: this loop runs
  # several times a minute and the kept state lasts as long as the operator
  # leaves a half-promoted box alone. Cleared when the marker returns or
  # the box promotes. The reason is the one the read actually gave
  # (_NGX_STANDBY_ROLE_WHY): a line that guessed between the legs sent the
  # operator of a web-dark box after the wrong one.
  [ -e "/run/boa_standby_webkept_logged.pid" ] && return 0
  touch /run/boa_standby_webkept_logged.pid 2>/dev/null
  echo "$(date) NGX standby hold KEPT: marker gone but ${_NGX_STANDBY_ROLE_WHY} -- not a promotion (reset the replica to promote by hand; xmass sync restores the marker)" >> ${_pthOml}
  return 0
}

_standby_no_answer_log() {
  # The legs that answer NEITHER way (LOCKED, UNKNOWN) leave the box
  # firewalled off the web and its tenant channel shut, and they used to
  # write nothing at all: the reason the read composed was discarded, and
  # the only line such a box produced was the healer's misleading "Nginx
  # Server was down, restarted". This is the sole diagnostic for a
  # web-dark box, so it says what the read gave and that nothing moved.
  # Same stamp and cadence as the kept-hold line above -- one line per
  # episode, cleared when the marker returns or the box releases -- so the
  # two can never both speak for one episode.
  [ -e "/run/boa_standby_webkept_logged.pid" ] && return 0
  touch /run/boa_standby_webkept_logged.pid 2>/dev/null
  local _kept=""
  [ -e "/var/log/boa/.standby_web_held.pid" ] \
    && _kept="the firewall hold and the web breadcrumb"
  if [ -e "/var/log/boa/.standby_ftps_held.pid" ]; then
    [ -n "${_kept}" ] && _kept="${_kept} and "
    _kept="${_kept}the FTPS hold"
  fi
  : "${_kept:=the standby holds}"
  if [ "${_NGX_GAP_UNKNOWN}" = "YES" ]; then
    echo "$(date) NGX standby: marker gone but ${_NGX_STANDBY_ROLE_WHY} -- no answer, nothing changed this pass (${_kept} are kept)" >> ${_pthOml}
  else
    # Only the FTPS hold had no answer: a serving mirror's web tier is not
    # held, and this pass may just have released it, so the sentence must
    # not claim the whole pass stood still.
    echo "$(date) NGX standby: marker gone but ${_NGX_STANDBY_ROLE_WHY} -- no answer for the FTPS hold, it is kept" >> ${_pthOml}
  fi
  return 0
}

_standby_gap_role() {
  # The marker-GAP answer, shared by the two holds that key on their own
  # "was held" breadcrumb. Read once per pass and cached: both holds ask,
  # and a box that answered REPLICA to one must not answer PROMOTED to the
  # other within the same pass.
  #
  # The latch is read first: one file test, and it is the answer the
  # cutover PROVED at its step 11.5. second.sh reaps it within a minute of
  # the marker going, so a latch met here is a fresh one.
  #
  # Throttled to one probe a minute like the marker-present arm, and for a
  # harder reason: this is the ONE state the slice is built to sustain for
  # days (a half-promoted box, a LOST replica), and at nine passes a minute
  # every pass spent two to four mysql clients against a replica that is
  # applying the source's binlog. The stamp the marker arm writes is the
  # key, and the answer is cached beside it.
  #
  # The cache can only ever KEEP a hold, never take one down: PROMOTED is
  # the answer that releases, and it is never written to the cache, so a
  # release is always a fresh read (or the latch above, which is a file
  # test taken before it). The worst a stale cache can do is leave a box
  # held for the same minute the marker-present arm already waits.
  #
  # It cannot pin an answer across a re-seed either: the cache is read only
  # while the STAMP is present, second.sh reaps that stamp every minute the
  # marker is gone (its marker-gap reap) and xmass drops it at init, and
  # the answer file carries its own one-minute ceiling on top.
  # Only a box that was held and has lost its marker ever gets here.
  [ -n "${_NGX_GAP_ROLE}" ] && return 0
  local _stm="/run/boa_standby_role_probed.pid"
  local _ans="/run/boa_standby_role_answer"
  if [ -e "/var/log/boa/.standby_promoted.pid" ]; then
    _NGX_GAP_ROLE=PROMOTED
    _NGX_STANDBY_ROLE_WHY=""
    return 0
  fi
  # A database being torn down and restarted cannot be asked what it is.
  if _sql_mutation_in_flight; then
    _NGX_GAP_ROLE=UNKNOWN
    _NGX_STANDBY_ROLE_WHY="the database is being restarted"
    return 0
  fi
  if [ -e "${_stm}" ] && [ -n "$(find "${_ans}" -mmin -1 2>/dev/null)" ]; then
    local _cached
    _cached=$(head -1 "${_ans}" 2>/dev/null)
    case "${_cached}" in
      REPLICA|LOCKED|UNKNOWN)
        _NGX_GAP_ROLE="${_cached}"
        # The reason travels with the answer: a kept-hold line that guessed
        # between the legs sent the operator of a web-dark box after the
        # wrong one, and a cached answer must not reintroduce that guess.
        _NGX_STANDBY_ROLE_WHY=$(sed -n '2p' "${_ans}" 2>/dev/null)
        return 0
        ;;
    esac
  fi
  _standby_role_read
  _NGX_GAP_ROLE="${_NGX_ROLE_ANSWER}"
  touch "${_stm}" 2>/dev/null
  if [ "${_NGX_ROLE_ANSWER}" = "PROMOTED" ]; then
    rm -f "${_ans}"
  else
    { printf '%s\n%s\n' "${_NGX_ROLE_ANSWER}" "${_NGX_STANDBY_ROLE_WHY}" \
      > "${_ans}"; } 2>/dev/null
  fi
  return 0
}

_standby_held_without_marker() {
  # A box that WAS held (the web breadcrumb) and has lost its marker stays
  # held while it still reads as a REPLICA. The breadcrumb is what keeps a
  # normal box out of here for one file test, and what makes this
  # self-limiting: the release path below removes it, so a box released
  # once never re-enters.
  [ -e "/root/.standby.cnf" ] && return 1
  [ -e "/var/log/boa/.standby_web_held.pid" ] || return 1
  _standby_gap_role
  case "${_NGX_GAP_ROLE}" in
    REPLICA)
      _standby_hold_kept_log
      return 0
      ;;
    PROMOTED)
      return 1
      ;;
  esac
  # LOCKED or UNKNOWN: no answer, so no action -- and the release path must
  # not act either.
  _NGX_GAP_UNKNOWN=YES
  return 1
}

_standby_web_hold_wanted() {
  # serve.cnf semantics unchanged: a deliberately serving mirror is never
  # held here (and never wrote the breadcrumb, so it cannot reach the
  # marker-gap arm either).
  [ -e "/root/.standby.serve.cnf" ] && return 1
  if [ -e "/root/.standby.cnf" ]; then
    # The marker is back: the kept-hold episode is over, and a leaked stamp
    # would swallow the next one's line.
    [ -e "/run/boa_standby_webkept_logged.pid" ] \
      && rm -f /run/boa_standby_webkept_logged.pid
    _standby_promoted && return 1
    return 0
  fi
  _standby_held_without_marker
}

_standby_ftps_hold_wanted() {
  # FTPS keys on its OWN breadcrumb, never the web one: serve.cnf exempts
  # the web tier only, so a deliberately serving mirror never writes the
  # web breadcrumb -- borrowing it left exactly that box's tenant write
  # channel open for the whole of a marker gap, which is the one thing the
  # serve exemption is not meant to open. The breadcrumb is written by the
  # hold itself below, marker or gap, and removed when the box reads as
  # PROMOTED (the cutover and restore-target remove it too).
  [ -e "/root/.standby.cnf" ] && return 0
  [ -e "/var/log/boa/.standby_ftps_held.pid" ] || return 1
  _standby_gap_role
  case "${_NGX_GAP_ROLE}" in
    REPLICA)
      _standby_hold_kept_log
      return 0
      ;;
    PROMOTED)
      return 1
      ;;
  esac
  # LOCKED or UNKNOWN: no answer, so the breadcrumb stays and nothing is
  # killed this pass.
  _NGX_FTPS_GAP_UNKNOWN=YES
  return 1
}

# A passive mirror must not serve HTTP. A single rendered Drupal page writes
# its own panel/tenant database -- cache_bootstrap, the drupal_css_cache_files
# and drupal_js_cache_files aggregate registries, sessions, watchdog -- and on
# a replica those local writes both diverge the data and mint errant own-UUID
# GTIDs (measured: 13 transactions from one GET on an otherwise quiesced
# standby). Nothing on a standby needs the web tier before promotion, so hold
# nginx DOWN here and never heal it back up. This loop is the authoritative
# enforcer: it runs several times a minute, so an nginx a barracuda pass
# restarts underneath us is taken back down within seconds.
#
# Stands down once the box is PROMOTED (_standby_promoted above), not while
# an xmass window is open. Cutover step 12 (_xmass_prove_target_web) starts
# nginx and requires it to answer BEFORE step 15 removes the standby marker;
# step 11.5 runs first on every entry, resumes included, proves the database
# unlocked and publishes the latch, so step 12 never meets this hold. No init
# step needs the web tier, so an init window holds like any other minute.
#
# Operator escape hatch for a mirror that must genuinely serve:
# /root/.standby.serve.cnf
#
# FTPS on a standby: the same class of writer as the web tier -- an
# authenticated tenant upload lands in the synced trees and permanently
# shadows the active's copy under the -u legs. pure-ftpd has no init
# script; on a standby it exists only if something resurrected it (the
# system.sh healer stands aside on the marker OR on this hold's own
# breadcrumb, so the two do not fight across a gap), so kill on sight, log
# on transition only. Deliberately OUTSIDE the serve.cnf-exempt block
# below: serve is a web-only preview, never a tenant write channel. No
# cutover step needs FTPS, so the hold runs the whole cutover and step 15's
# removal of the standby marker is what releases it, within one monitor
# pass -- but a marker GAP is not that removal, so the same rule as the
# web tier applies: a box that was held and has lost its marker keeps FTPS
# down while it still reads as a REPLICA. The marker arm short-circuits,
# so a held mirror still pays one file test and no probe.
if _standby_ftps_hold_wanted; then
  # Written on every held pass, marker or gap: this is the record of "this
  # box was held as a standby" that the gap arm keys on, and a serve.cnf
  # mirror writes it too.
  mkdir -p /var/log/boa 2>/dev/null
  touch /var/log/boa/.standby_ftps_held.pid 2>/dev/null
  if pgrep -f '^pure-ftpd( |$)' > /dev/null 2>&1; then
    echo "$(date) FTPD replication standby: holding FTPS DOWN" >> ${_pthOml}
    pkill -9 -f '^pure-ftpd( |$)' > /dev/null 2>&1
  fi
elif [ "${_NGX_FTPS_GAP_UNKNOWN}" != "YES" ] \
  && [ -e "/var/log/boa/.standby_ftps_held.pid" ]; then
  # Released (PROMOTED): the breadcrumb goes with the hold, so this box
  # never re-enters the gap arm. A normal box pays one file test.
  rm -f /var/log/boa/.standby_ftps_held.pid
fi

# A serving standby is deliberate but must stay VISIBLE (2026-08-25 ruling:
# web-only scope, no expiry, operator-owned): one line an hour while the
# escape hatch holds, so a forgotten marker surfaces in the incident log
# instead of lingering silently for weeks.
if [ -e "/root/.standby.cnf" ] && [ -e "/root/.standby.serve.cnf" ]; then
  if [ -z "$(find /var/log/boa/.standby_serve_logged -mmin -60 2>/dev/null)" ]; then
    echo "$(date) NGX replication standby: SERVING deliberately via /root/.standby.serve.cnf (DB/tenant/backup holds stay)" >> ${_pthOml}
    mkdir -p /var/log/boa 2>/dev/null
    touch /var/log/boa/.standby_serve_logged
  fi
fi
if _standby_web_hold_wanted; then
  # Re-read the latch right before acting: the cutover may have published it
  # while the probe above was still reading a locked database.
  if [ -n "$(_nginx_master_pids)" ] \
    && [ ! -e "/var/log/boa/.standby_promoted.pid" ]; then
    # Log on TRANSITION only: an orphan pidfile alone would otherwise write
    # ~9 lines a minute into the incident log forever.
    echo "$(date) NGX replication standby: holding the web tier DOWN" >> ${_pthOml}
    service nginx stop &> /dev/null
    sleep 2
    if [ -n "$(_nginx_master_pids)" ]; then
      _stop_nginx_processes
    fi
  fi
  # The init script only clears the pidfile on its own success branch, and
  # _stop_nginx_processes never does; a stale one left here would make the
  # health checks re-enter every pass.
  if [ -e "/run/nginx.pid" ] \
    && [ -z "$(_nginx_master_pids)" ]; then
    rm -f /run/nginx.pid
  fi
  # Firewall half of the web hold (2026-08-25 ruling): insurance against a
  # future init-script regression -- a directly started nginx would serve
  # for up to a minute before this loop kills it. Loopback stays exempt
  # (! -i lo): local proofs and cutover's own checks are not the traffic
  # this blocks. csfpost.sh re-adds the same rules right after any csf
  # restart flushes them; this loop heals the drift within a minute both
  # ways. Cutover step 12 removes the chain itself before proving the port
  # externally, so promotion never waits on this loop. The latch is read
  # once more here for the same reason as above: a chain re-added under
  # step 12's external proof would park the cutover. With the latch present
  # this pass falls through to the release path below.
  if [ ! -e "/var/log/boa/.standby_promoted.pid" ]; then
    for _ipt in iptables ip6tables; do
      command -v "${_ipt}" > /dev/null 2>&1 || continue
      "${_ipt}" -w 5 -nL BOA_STANDBY_WEB > /dev/null 2>&1 \
        || "${_ipt}" -w 5 -N BOA_STANDBY_WEB > /dev/null 2>&1
      "${_ipt}" -w 5 -C INPUT -j BOA_STANDBY_WEB > /dev/null 2>&1 \
        || "${_ipt}" -w 5 -I INPUT -j BOA_STANDBY_WEB > /dev/null 2>&1
      "${_ipt}" -w 5 -C BOA_STANDBY_WEB ! -i lo -p tcp -m multiport --dports 80,443 -j DROP > /dev/null 2>&1 \
        || "${_ipt}" -w 5 -A BOA_STANDBY_WEB ! -i lo -p tcp -m multiport --dports 80,443 -j DROP > /dev/null 2>&1
    done
    # Breadcrumb for the release path: only a box that ever HELD pays the
    # iptables execs on release checks -- a normal box pays one file test.
    mkdir -p /var/log/boa 2>/dev/null
    touch /var/log/boa/.standby_web_held.pid 2>/dev/null
    echo "Replication standby: web tier held down."
    exit 0
  fi
fi

# Not held (no marker and never held, serve.cnf, or a PROMOTED box): the
# firewall half must not survive -- remove it so a promotion by hand
# (marker removed AND the replica reset, no cutover) opens the web path
# within a minute, and serve.cnf opens the web tier without touching the
# DB/tenant/backup holds. A marker gap on a box that still reads as a
# replica never reaches this path: the hold above exits the pass first.
# A gap the role read could not answer (LOCKED, UNKNOWN) does not reach it
# either -- removing the chain and the breadcrumb there would release the
# box on no evidence, and the breadcrumb is what the next pass needs to
# ask the question again.
# Logs on transition only
# (the chain exists exactly once after a release). A box that still carries
# the marker looks every pass, breadcrumb or not: a csf restart through a
# csfpost.sh block of an older vintage may re-assert the chain there, and
# that must not outlive one pass on a promoted box.
if [ "${_NGX_GAP_UNKNOWN}" != "YES" ] \
  && { [ -e "/var/log/boa/.standby_web_held.pid" ] \
    || [ -e "/root/.standby.cnf" ]; }; then
  for _ipt in iptables ip6tables; do
    command -v "${_ipt}" > /dev/null 2>&1 || continue
    if "${_ipt}" -w 5 -nL BOA_STANDBY_WEB > /dev/null 2>&1; then
      echo "$(date) NGX standby web-hold released: removing firewall hold (${_ipt})" >> ${_pthOml}
      while "${_ipt}" -w 5 -D INPUT -j BOA_STANDBY_WEB 2>/dev/null; do :; done
      "${_ipt}" -w 5 -F BOA_STANDBY_WEB > /dev/null 2>&1
      "${_ipt}" -w 5 -X BOA_STANDBY_WEB > /dev/null 2>&1
    fi
  done
  # The breadcrumb goes with the chain: it is what keeps a released box out
  # of the marker-gap arm above. The kept-hold stamp goes with it -- that
  # episode ended the moment this box released.
  rm -f /var/log/boa/.standby_web_held.pid /run/boa_standby_webkept_logged.pid
fi

# A gap the role read could not answer changes NOTHING for the whole pass,
# the health checks below included. Without this exit the pass that must
# change nothing handed the deliberately stopped nginx to the healer at the
# tail: no master process, no restart marker, so it restarted a box that is
# dark on purpose, mailed an outage report about it, and the next pass that
# read REPLICA again stopped it -- the healer-versus-enforcer flap, in the
# fail-open direction, while this same pass keeps the DROP chain and the
# breadcrumb in place. The hold arm exits on its own answer for the same
# reason; this is the no-answer half of it. The FTPS leg gets its line
# here too, but never this exit: a serving mirror's web tier is up on
# purpose and its health checks must still run.
if [ "${_NGX_GAP_UNKNOWN}" = "YES" ] \
  || [ "${_NGX_FTPS_GAP_UNKNOWN}" = "YES" ]; then
  _standby_no_answer_log
fi
if [ "${_NGX_GAP_UNKNOWN}" = "YES" ]; then
  echo "Replication standby: no role answer this pass, nothing changed."
  exit 0
fi

if ! _nginx_load_paused && ! _sql_mutation_in_flight && ! _box_going_down; then
  _nginx_if_up_check_fix
  _nginx_bind_check_fix
  _nginx_oom_detection
  _nginx_health_check_fix
  [ -d "/data/u" ] && _if_nginx_restart
fi

echo "Done!"
exit 0
