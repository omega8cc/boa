#!/bin/bash
#
# Slow disk monitor: mails the operator (_MY_EMAIL alone) when a disk of this
# server has become slow while it is not under heavy load. Such a fault, most
# often in the storage under a virtual server, leaves no error in any log and
# every service still answers, only later.
#
# The source is sysstat's own history, which graceful.sh switches on: a sample
# every ten minutes, kept 28 days. Nothing is measured here and the disk gets
# no test load. The figures are the kernel's: how long a request took on
# average, how many requests a second, how many kB a second.
#
# The rule, chosen on a month of samples of five servers, one with a real
# fault and one with a day of real heavy load:
#
#   slow sample  a request took _DISK_WAIT_MS (10) ms or more, at no more than
#                20,000 kB/s and at least 2 requests a second
#   start        10 of the last 12 samples are slow (two hours)
#   over         144 samples in a row (a day of use) with none slow; with 12,
#                the faulty server was once reported as mended when it was not,
#                and a disk that is slow for some hours every night would be
#                reported twice a night. An idle disk or one under heavy load
#                shows nothing, so such samples do not count
#
# A disk that has always been slow is not a change: the start also asks that a
# request now takes 5 times as long as on the disk's best kept day. The best
# day, not the middle one of all days: on a server that was slow for weeks
# before this monitor arrived, the middle one is slow already. With fewer than
# 3 kept days there is nothing to compare with and the rule above stands
# alone. A disk slow on every kept day is reported once, since that may as well
# be a fault older than the history, and again only if it gets worse.
#
# Mails: one at the start, one a week while it lasts, one when it is over.
# A standby and a proxy are watched like any other server: nobody looks at a
# standby until it is needed. In a container the figures are the host's, so
# nothing is read there.
#
# Settings in /root/.barracuda.cnf, only read here:
#   _DISK_WAIT_ALERT=NO   switches the monitor off (unset means YES)
#   _DISK_WAIT_MS=10      the limit in ms; anything but digits means 10
#
# minute.sh starts it once a minute; it works every ten.

export HOME=/root
export SHELL=/bin/bash
export PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:/usr/libexec

_pthDat="/var/log/boa/disk_wait"
_pthOml="/var/log/boa/disk_wait.incident.log"
_STAMP="${_pthDat}/.last_run"
_STATE="${_pthDat}/state"
_DAYS="${_pthDat}/days"
_SA_DIR="/var/log/sysstat"
_LOCK="/run/disk_wait.lock"

_MAX_KBS=20000
_WEEK=604800

# Every ten minutes: the half minute keeps a start a second early or late from
# moving the run by a minute.
[ -n "$(find "${_STAMP}" -mmin -9.5 ! -newermt now 2> /dev/null)" ] && exit 0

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

mkdir -p "${_pthDat}" || exit 0
exec 9> "${_LOCK}" || exit 0
flock -n 9 || exit 0
touch "${_STAMP}"
# Without a state that can be kept, every pass would be a first one and mail.
{ echo > "${_STATE}.tmp"; } 2> /dev/null || exit 0
renice 19 -p $$ &> /dev/null

_DISK_WAIT_ALERT="${_DISK_WAIT_ALERT^^}"
[ "${_DISK_WAIT_ALERT//[^A-Z]/}" = "NO" ] && exit 0

# Digits only and at most five of them, leading zeros off before (( )) reads
# them as octal; no usable number means 10.
if [[ "${_DISK_WAIT_MS}" =~ ^0*([1-9][0-9]{0,4})$ ]]; then
  _DISK_WAIT_MS="${BASH_REMATCH[1]}"
else
  _DISK_WAIT_MS=10
fi

# In a container the figures are the host's (the recognition set barracuda
# uses).
if [ -e "/.dockerenv" ] || [ -e "/run/systemd/container" ] \
  || { [ -e "/proc/vz" ] && [ ! -e "/proc/bc" ]; } \
  || { tr '\0' '\n' 2> /dev/null < /proc/1/environ | grep -q '^container='; }; then
  exit 0
fi

_NOW=$(date +%s)
_hName="$(cat /etc/hostname 2> /dev/null | tr -d '\n')"
[ -n "${_hName}" ] || _hName="$(hostname -f 2> /dev/null)"

# Seconds this server's clock is ahead of UTC, to cut the samples into its own
# days: a sysstat file's day may be UTC's.
_OFFSET="$(date +%z)"
_OFFSET="${_OFFSET:0:1}$(( 10#${_OFFSET:1:2} * 3600 + 10#${_OFFSET:3:2} * 60 ))"
_TODAY=$(( (_NOW + _OFFSET) / 86400 ))

# Nothing to read is no alert: one line a day says why.
_nothing_to_read() {
  local _mark="${_pthDat}/.nothing_to_read"
  if [ "$(cat "${_mark}" 2> /dev/null)" != "${_TODAY}" ]; then
    echo "$(date) INFO: no disk is watched: ${1}" >> "${_pthOml}"
    echo "${_TODAY}" > "${_mark}"
  fi
  exit 0
}
[ "${_SYSSTAT_HISTORY}" = "NO" ] && _nothing_to_read "_SYSSTAT_HISTORY=NO in /root/.barracuda.cnf"
command -v sadf > /dev/null 2>&1 || _nothing_to_read "sysstat is not installed"

# This server's whole disks, each with sysstat's other spelling of it: a
# partition, a loop device or a volume on top of a disk is not one.
_disk_names() {
  local _d _n
  for _d in /sys/block/*; do
    _n="${_d##*/}"
    [[ "${_n}" =~ ^((v|s|xv)d[a-z]+|nvme[0-9]+n[0-9]+)$ ]] || continue
    echo "${_n} dev$(tr ':' '-' < "${_d}/dev")"
  done 2> /dev/null
}
_DISKS="$(_disk_names)"
[ -n "${_DISKS}" ] || _nothing_to_read "no disk of a known kind under /sys/block"

# sysstat's daily files, the newest first. Compressed days are not read.
# shellcheck disable=SC2010
mapfile -t _FILES < <(ls -t "${_SA_DIR}" 2> /dev/null | grep -E '^sa[0-9]{2}([0-9]{6})?$' | head -n 31)
[ "${#_FILES[@]}" -gt 0 ] || _nothing_to_read "sysstat has no history in ${_SA_DIR} yet"

# The samples of the files named, "disk epoch requests/s kB/s ms", by disk and
# time. Columns go by their names in sadf's header: their places moved between
# versions.
_samples() {
  local _f
  for _f in "$@"; do
    LC_ALL=C timeout -k 5 20 sadf -d -U -- -d "${_SA_DIR}/${_f}" 2> /dev/null 9>&-
  done | LC_ALL=C awk -F ';' -v names="${_DISKS//$'\n'/ }" '
    BEGIN { n = split(names, a, " "); for (i = 1; i < n; i += 2) { name[a[i]] = a[i]; name[a[i + 1]] = a[i] } }
    /^#/ { split("", c); for (i = 1; i <= NF; i++) { h = $i; sub(/^# */, "", h); c[h] = i }
      ok = c["timestamp"] && c["DEV"] && c["tps"] && c["rkB/s"] && c["wkB/s"] && c["await"]; next }
    ok && ($c["DEV"] in name) && $c["timestamp"] ~ /^[0-9]+$/ && $c["await"] ~ /^[0-9.]+$/ {
      print name[$c["DEV"]], $c["timestamp"], $c["tps"] + 0, $c["rkB/s"] + $c["wkB/s"], $c["await"] + 0 }' \
    | LC_ALL=C sort -u -k 1,1 -k 2,2n
}

# Shared by the readers below. kind(): 1 a slow sample, 2 a good one, 0 one
# that shows nothing. median(): of v[1..n], which it sorts.
_AWK_LIB='
  function kind(r, kb, ms) { return r < 2 ? 0 : ms < W ? 2 : kb <= K ? 1 : 0 }
  function median(v, n,  i, j, t) {
    for (i = 2; i <= n; i++) { t = v[i]; for (j = i - 1; j > 0 && v[j] > t; j--) v[j + 1] = v[j]; v[j + 1] = t }
    return n ? (v[int((n + 1) / 2)] + v[int((n + 2) / 2)]) / 2 : 0
  }'

# Reads every kept file into ${_DAYS}: "D disk day samples ms requests/s
# slow%" for each day, the figures being medians, and "S disk epoch": the
# first slow sample after the last six good hours.
_read_days() {
  local _i _old=()
  for (( _i = ${#_FILES[@]} - 1; _i >= 0; _i-- )); do
    _old+=("${_FILES[${_i}]}")
  done
  {
    echo "T ${_TODAY}"
    _samples "${_old[@]}" | LC_ALL=C awk -v W="${_DISK_WAIT_MS}" -v K="${_MAX_KBS}" -v off="${_OFFSET}" "${_AWK_LIB}"'
      function day_out() {
        if (n) printf "D %s %d %d %.1f %.0f %.0f\n", disk, day, n, median(ms, n), median(rq, n), 100 * bad / n
        n = bad = 0
      }
      function disk_out() { day_out(); if (since) print "S", disk, since; since = good = 0; day = -1 }
      $1 != disk { disk_out(); disk = $1 }
      { d = int(($2 + off) / 86400); if (d != day) { day_out(); day = d }
        k = kind($3, $4, $5)
        if (k == 1) { if (!since || good >= 36) since = $2; good = 0; bad++ } else if (k == 2) good++
        if ($3 >= 2) { n++; ms[n] = $5 + 0; rq[n] = $3 + 0 } }
      END { disk_out() }'
  } > "${_DAYS}.tmp" && mv -f "${_DAYS}.tmp" "${_DAYS}"
}

# "days ms" for a disk: how many kept days before today can be compared with
# (two hours of use at least), and the median of the best of them.
_best_day() {
  awk -v d="${1}" -v t="${_TODAY}" '$1 == "D" && $2 == d && $3 < t && $4 >= 12 {
    n++; if (n == 1 || $5 + 0 < m) m = $5 + 0 } END { print n + 0, m + 0 }' "${_DAYS}"
}

# "ms/requests a second", the middle of the days before the one of epoch $2,
# or "-" when none is kept.
_before() {
  LC_ALL=C awk -v d="${1}" -v s="$(( (${2} + _OFFSET) / 86400 ))" "${_AWK_LIB}"'
    $1 == "D" && $2 == d && $3 < s && $4 >= 12 { n++; ms[n] = $5 + 0; rq[n] = $6 + 0 }
    END { if (n) printf "%.1f/%.0f\n", median(ms, n), median(rq, n); else print "-" }' "${_DAYS}"
}

# True when the awk expression on the numbers given (a, b) is.
_is() {
  LC_ALL=C awk -v a="${2}" -v b="${3:-0}" -v W="${_DISK_WAIT_MS}" "BEGIN { exit !(${1}) }"
}

_when() {
  LC_ALL=C date -d "@${1}" '+%-d %B %Y, %H:%M %Z'
}

# Every mail here is an ALERT, so of the levels of _INCIDENT_REPORT only OFF
# (or its older spelling, NO) holds one back.
_INCIDENT_REPORT="${_INCIDENT_REPORT^^}"
_INCIDENT_REPORT="${_INCIDENT_REPORT//[^A-Z]/}"

# The mail limit of the other monitors, with a key for each disk. Their wait
# after a boot or during a BOA pass is not taken over: a disk judged on two
# hours is no noise of a restart.
for _L in "/opt/local/bin/lock.inc" "/opt/local/lib/lock.inc"; do
  # shellcheck disable=SC1090
  [ -r "${_L}" ] && . "${_L}" && break
done

# $1 disk, $2 subject, the text on standard input. 1 = not sent, try again.
_incident_email_report() {
  local _mail="${_MY_EMAIL//\\@/@}"
  if [ -z "${_mail}" ] || [ "${_INCIDENT_REPORT}" = "OFF" ] || [ "${_INCIDENT_REPORT}" = "NO" ]; then
    echo "$(date) INFO: not mailed, _MY_EMAIL is empty or _INCIDENT_REPORT is OFF: ${2}" >> "${_pthOml}"
    return 0
  fi
  if command -v _incident_email_ratelimit > /dev/null 2>&1; then
    _incident_email_ratelimit "disk-wait-${1}" || return 1
  fi
  if timeout -k 5 120 s-nail -s "Incident Report on ${_hName}: ${2}" "${_mail}" 9>&-; then
    echo "$(date) Mailed: ${2}" >> "${_pthOml}"
    return 0
  fi
  echo "$(date) WARN: s-nail failed, trying again in half an hour: ${2}" >> "${_pthOml}"
  return 1
}

# The state of each disk, one line: disk, status (ok, new = slow and not mailed
# yet, slow), case, since, the best day's ms, "ms/requests" of the days before
# ("-" for either: not known), last mail, newest sample seen, good samples in a
# row, last slow sample. What came before is kept from the start on: a long
# fault must not become its own normal once the history holds nothing else.
declare -A _STATUS _CASE _SINCE _BEST _BEFORE _MAILED _SEEN _GOOD _LASTSLOW

_state_load() {
  local _d _st _cs _si _be _bf _ma _se _go _la
  while read -r _d _st _cs _si _be _bf _ma _se _go _la; do
    [[ "${_d} ${_st} ${_cs}" =~ ^[a-z0-9]+\ (ok|new|slow)\ (change|always|first)$ ]] || continue
    [[ "${_be} ${_bf}" =~ ^(-|[0-9]{1,9}(\.[0-9]+)?)\ (-|[0-9]{1,9}\.[0-9]/[0-9]{1,9})$ ]] || continue
    [[ "${_si} ${_ma} ${_se} ${_go} ${_la}" =~ ^[0-9]{1,11}(\ [0-9]{1,11}){4}$ ]] || continue
    _STATUS[${_d}]="${_st}"; _CASE[${_d}]="${_cs}"; _SINCE[${_d}]="${_si}"
    _BEST[${_d}]="${_be}"; _BEFORE[${_d}]="${_bf}"; _MAILED[${_d}]="${_ma}"
    _SEEN[${_d}]="${_se}"; _GOOD[${_d}]="${_go}"; _LASTSLOW[${_d}]="${_la}"
  done < <(cat "${_STATE}" 2> /dev/null)
}

_state_save() {
  local _d
  for _d in "${!_STATUS[@]}"; do
    echo "${_d} ${_STATUS[${_d}]} ${_CASE[${_d}]} ${_SINCE[${_d}]} ${_BEST[${_d}]} ${_BEFORE[${_d}]}" \
      "${_MAILED[${_d}]} ${_SEEN[${_d}]} ${_GOOD[${_d}]} ${_LASTSLOW[${_d}]}"
  done > "${_STATE}.tmp" && mv -f "${_STATE}.tmp" "${_STATE}"
}

# The text of a mail: $1 disk, $2 its case or "over", $3 and $4 a request's
# time and the requests a second over the last two hours.
_report() {
  local _d="${1}" _case="${2}" _ms="${3}" _rq="${4}"
  local _bms="not known" _brq="not known" _since _day _dms _drq _bad
  _since="$(_when "${_SINCE[${_d}]}")"
  if [ "${_BEFORE[${_d}]}" != "-" ]; then
    _brq="${_BEFORE[${_d}]#*/}"
    _bms="${_BEFORE[${_d}]%/*} ms"
  else
    _since="at least ${_since}"
  fi

  case "${_case}" in
    over)
      echo "The disk ${_d} of ${_hName} answers normally again: a whole day of use without"
      echo "one slow answer. It was slow from ${_since},"
      echo "to $(_when "${_LASTSLOW[${_d}]}")."
      ;;
    always)
      echo "The disk ${_d} of ${_hName} is slow, and has been on every day this server"
      echo "still has figures for, so since ${_since}."
      ;;
    *)
      echo "The disk ${_d} of ${_hName} has been slow since ${_since}."
      ;;
  esac
  echo
  printf '%-22s%12s%12s\n' "" "now" "before" \
    "Time a request takes" "${_ms} ms" "${_bms}" \
    "Requests a second" "${_rq}" "${_brq}"
  echo
  if [ "${_case}" = "over" ]; then
    echo "If your hosting provider has an open ticket about it, tell them when it ended."
  elif [ "${_BEFORE[${_d}]}" = "-" ]; then
    echo "This server has no figures from before, so it cannot tell a fault from a disk"
    echo "that was never faster. The disk is not under heavy load. If this server used to"
    echo "be faster, ask your hosting provider to check the storage under it."
  elif _is 'a > 2 * b' "${_rq}" "${_brq}"; then
    echo "The disk also gets more requests than before, though it is not under heavy"
    echo "load. Look first at what this server is doing; if nothing explains it, ask your"
    echo "hosting provider to check the storage under this server."
  else
    echo "The load on the disk did not grow, so the cause is most likely the storage under"
    echo "this server, and your hosting provider is the one to ask: to check that storage,"
    echo "or to move this server to another host. The table below can go into the ticket."
  fi
  echo
  echo "Day          Time a request takes   Requests a second   Slow answers"
  awk -v d="${_d}" -v s="$(( (_SINCE[${_d}] + _OFFSET) / 86400 - 5 ))" \
    '$1 == "D" && $2 == d && $3 >= s { print $3, $5, $6, $7 }' "${_DAYS}" \
    | while read -r _day _dms _drq _bad; do
      printf '%s   %20s   %17s   %11s%%\n' "$(date -u -d "@$(( _day * 86400 ))" +%F)" "${_dms} ms" "${_drq}" "${_bad}"
    done
  echo
  echo "Each figure is the middle one of that day's ten-minute samples, taken from this"
  echo "server's own sysstat history. An answer of ${_DISK_WAIT_MS} ms or more is slow."
  echo
  case "${_case}" in
    change|first) echo "The next mail about this disk comes in a week, or when it is over." ;;
    always)       echo "The next mail about this disk comes when it is over, or when it gets worse." ;;
  esac
  echo "Settings: _DISK_WAIT_ALERT and _DISK_WAIT_MS in /root/.barracuda.cnf."
  echo
  echo "--"
  echo "This email has been sent by BOA disk_wait.sh"
}

# One disk: $1 its name, $2 the samples of this pass.
_judge_disk() {
  local _d="${1}" _cnt _slow _ms _rq _first _newest _good _last _n _best _sbj
  : "${_STATUS[${_d}]:=ok}" "${_CASE[${_d}]:=first}" "${_SINCE[${_d}]:=0}"
  : "${_BEST[${_d}]:=-}" "${_BEFORE[${_d}]:=-}" "${_MAILED[${_d}]:=0}"
  : "${_SEEN[${_d}]:=0}" "${_GOOD[${_d}]:=0}" "${_LASTSLOW[${_d}]:=0}"
  # a clock that was ahead must not hide the samples taken since
  [ "${_SEEN[${_d}]}" -le "${_NOW}" ] || _SEEN[${_d}]=0

  # The last 12 samples, none from before a gap; the good ones in a row go on
  # from where the last pass left them.
  read -r _cnt _slow _ms _rq _first _newest _good _last < <(LC_ALL=C awk -v d="${_d}" \
    -v W="${_DISK_WAIT_MS}" -v K="${_MAX_KBS}" -v seen="${_SEEN[${_d}]}" \
    -v good="${_GOOD[${_d}]}" -v last="${_LASTSLOW[${_d}]}" "${_AWK_LIB}"'
    $1 == d { i++; t[i] = $2; r[i] = $3 + 0; m[i] = $5 + 0; k[i] = kind($3, $4, $5)
      if ($2 > seen) { if (k[i] == 1) { good = 0; last = $2 } else if (k[i] == 2) good++ } }
    END {
      for (j = (i > 12 ? i - 11 : 1); j <= i; j++) if (t[i] - t[j] < 10800) {
        c++; if (k[j] == 1) { s++; if (!f) f = t[j] }
        if (r[j] >= 2) { n++; ms[n] = m[j]; rq[n] = r[j] } }
      printf "%d %d %.1f %.0f %d %d %d %d\n", c, s, median(ms, n), median(rq, n), f, t[i], good, last }' <<< "${2}")
  [ "${_cnt:-0}" -gt 0 ] || return 0
  _SEEN[${_d}]="${_newest}"; _GOOD[${_d}]="${_good}"; _LASTSLOW[${_d}]="${_last}"

  if [ "${_STATUS[${_d}]}" = "ok" ]; then
    [ "${_slow}" -ge 10 ] || return 0
    read -r _n _best < <(_best_day "${_d}")
    if [ "${_BEST[${_d}]}" != "-" ]; then
      # an earlier fault of this disk: what it was compared with then holds
      if [ "${_n:-0}" -lt 3 ] || _is 'a < b' "${_BEST[${_d}]}" "${_best}"; then
        _best="${_BEST[${_d}]}"
      fi
      _n=3
    fi
    if [ "${_n:-0}" -lt 3 ]; then
      _CASE[${_d}]=first
    else
      if _is 'a >= 5 * b' "${_ms}" "${_best}"; then
        _CASE[${_d}]=change
      elif [ "${_MAILED[${_d}]}" -eq 0 ] && _is 'a >= W / 2' "${_best}"; then
        _CASE[${_d}]=always
      else
        return 0
      fi
      _BEST[${_d}]="${_best}"
    fi
    _STATUS[${_d}]=new; _SINCE[${_d}]="${_first}"
    echo "$(date) SLOW: ${_d}: ${_slow} of the last 12 samples took ${_DISK_WAIT_MS} ms or more a request (now ${_ms} ms, its best day ${_BEST[${_d}]} ms) at ${_rq} requests/s" >> "${_pthOml}"
    # Read once more: the fault may have begun before these two hours, by weeks
    # when it is older than this monitor.
    _read_days
    _first="$(awk -v d="${_d}" '$1 == "S" && $2 == d { print $3 }' "${_DAYS}")"
    [ "${_first:-0}" -gt 0 ] && [ "${_first}" -lt "${_SINCE[${_d}]}" ] && _SINCE[${_d}]="${_first}"
    _BEFORE[${_d}]="$(_before "${_d}" "${_SINCE[${_d}]}")"
  elif [ "${_good}" -ge 144 ]; then
    if [ "${_STATUS[${_d}]}" = "slow" ]; then
      _read_days
      _report "${_d}" over "${_ms}" "${_rq}" \
        | _incident_email_report "${_d}" "Disk ${_d} answers normally again" || return 0
    fi
    _STATUS[${_d}]=ok
    echo "$(date) OVER: ${_d}: 144 samples in a row without a slow one (now ${_ms} ms)" >> "${_pthOml}"
    return 0
  fi

  if [ "${_STATUS[${_d}]}" = "slow" ]; then
    # Once a week, at a time when the disk is slow for half of the two hours at
    # least: a fault has milder days. A disk always slow is mailed again only
    # when it gets worse, and then at once.
    [ "${_slow}" -ge 6 ] || return 0
    [ "${_CASE[${_d}]}" = "always" ] || [ "$(( _NOW - _MAILED[${_d}] ))" -ge "${_WEEK}" ] || return 0
    _sbj="Disk ${_d} is still slow"
    if [ "${_CASE[${_d}]}" != "change" ]; then
      # nothing to compare with at the start: the days kept since may show it
      read -r _n _best < <(_best_day "${_d}")
      [ "${_n:-0}" -ge 3 ] && _is 'a >= 5 * b' "${_ms}" "${_best}" || return 0
      [ "${_CASE[${_d}]}" = "always" ] && _sbj="Disk ${_d} became much slower"
      _CASE[${_d}]=change; _BEST[${_d}]="${_best}"
    fi
    _read_days
  elif [ "${_CASE[${_d}]}" = "change" ]; then
    _sbj="Disk ${_d} became slow"
  else
    _sbj="Disk ${_d} is slow"
  fi
  # the first mail is tried again on each pass until it goes out
  if _report "${_d}" "${_CASE[${_d}]}" "${_ms}" "${_rq}" | _incident_email_report "${_d}" "${_sbj}"; then
    _STATUS[${_d}]=slow; _MAILED[${_d}]="${_NOW}"
  fi
}

_makeactions() {
  local _rows _new _d
  # Today's file alone, unless it does not hold two hours of every disk yet
  _rows="$(_samples "${_FILES[0]}")"
  if [ -n "${_FILES[1]}" ] \
    && ! awk 'NF { n[$1]++; a = 1 } END { for (d in n) if (n[d] < 12) exit 1; exit !a }' <<< "${_rows}"; then
    _rows="$(_samples "${_FILES[1]}" "${_FILES[0]}")"
  fi
  _new="$(awk '$2 + 0 > m { m = $2 + 0 } END { printf "%d\n", m }' <<< "${_rows}")"
  [ "${_new:-0}" -gt 0 ] || _nothing_to_read "sadf reads no disk sample in ${_SA_DIR}/${_FILES[0]}"
  [ "$(( _NOW - _new ))" -lt 3600 ] || _nothing_to_read "sysstat stopped, its newest sample is of $(_when "${_new}")"

  # Once a day: what each disk did on the days kept
  [ "$(head -n 1 "${_DAYS}" 2> /dev/null)" = "T ${_TODAY}" ] || _read_days

  _state_load
  for _d in $(cut -d ' ' -f 1 <<< "${_rows}" | sort -u); do
    _judge_disk "${_d}" "${_rows}"
  done
  _state_save
}

_makeactions
exit 0
