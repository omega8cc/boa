#!/bin/bash
#
# BOA service container watchdog — container_guard v1.9.
#
# Drupal 8+ compiles its service container once and keeps it in a cache; on
# BOA that cache is Valkey (db 8, or the account's own database where each
# account has its own login), one hash per site and container under
# <prefix>:container:service_container:..., whose "created" field is the time
# it was written. When a site's code calls the kernel's invalidateContainer()
# while it serves requests, the Redis module's deleteAll() writes the bin's
# stamp, <prefix>:container:_redis_last_delete_all, which marks every entry
# written before it as stale, and the next request compiles the container
# again. A site whose code does that on every request pays a full container
# build on each one: an observed store lost about 0.9 s a request this way
# for days, and nothing on the box said so.
#
# This watchdog reads every site's newest container time and stamp about
# every ten minutes and reports a site in one of two ways:
#
#   - thrown away: at three checks, each within an hour of the one before,
#     both had been written again since the previous check and the stamp was
#     the newer of the two (its code invalidates the container while it
#     serves requests, and the next request compiles it again);
#   - rebuilt: at six checks, with no quiet check between them (one where
#     the container and the stamp were not both written again), both had
#     been written again and the container was the newer (its code throws
#     the container away and compiles it again inside its requests:
#     drupal_flush_all_caches(), or invalidateContainer() then
#     rebuildContainer()). Someone clearing all caches from the admin pages
#     again and again for an hour looks the same, and the report says so.
#     A busy site of either kind can show the other
#     kind at some checks (a check lands inside one request); the advice for
#     both is the same.
#
# A cache rebuild (drush cr, the panel's Flush all caches), a Verify and a
# module install from the command line write the container and no stamp; a
# Migrate and the admin page's Clear all caches write the stamp and then the
# container; a Valkey restart empties both. So none of them, done once, is
# ever reported, and a stamp newer than a container that nothing has
# rewritten since (a site nobody visited after such an action) counts
# nothing. Code that rebuilds the container without throwing it away first
# (rebuildContainer() alone, a module install in every request) writes no
# stamp and is not seen. This report changes nothing on any site, cache or
# panel.
#
# It also heals one fault. A request whose kernel read its module list while
# the database did not answer (a database restart, the first seconds after a
# boot) compiles a container with no modules, and when the database answers
# again before the compile ends the container is saved: every later request
# of the site loads it and fails, and what those requests cache under it
# (entity types, routes) keeps the site failing after a full container
# replaces it. BOA's settings no longer save such a container
# (global-container-d8.php); one saved anyway is healed here. Each container
# is read once, by its key and its time, and one with no modules gets its
# site's own outage window opened in the site's flag folder, as a request
# opens one (global-if-valkey.inc): the site's next request clears the site's
# keys and compiles a full container. After a database start (its pid file
# newer than at the last check) the check runs within the minute, once the
# server answers and ten seconds have passed since it was ready, and also
# heals, once, every site whose container or entity types were written in
# those ten seconds, whatever its module count (a healthy site only rebuilds
# its caches). A site found with an empty container again within an hour of
# its heal is reported, not healed again. Once every request that was
# running at that start has ended (the start plus the longest request the
# site's pools allow plus ten seconds), each site whose window was opened
# since the start is cleared once more, once: requests that read its bad
# entries before that window was recovered may have written entries built
# from them after it, and a request that ran across the start opens its
# site's window as it ends (global-container-d8.php). The checks between the
# ten-minute ones run that sweep alone while a start has one due. Such a
# request knows the start from /var/tmp/fpm/mysql.ready, which BOA's mysql
# init script writes when the server answers; a start the script did not
# make is stamped here, at its first check. A window is opened, or one
# pending joined, only in a flag folder the sites' requests can clear one
# in, never in the fallback folder, and every file in those folders is read
# as those requests read it. At most fifty heals of empty containers, fifty
# of the sweep and five hundred of a start's writes a check, taken by account
# in turn (each account's first, then each one's second, ...), so no
# account's sites hold back another's; the rest wait for the next check and
# are counted by account in the incident log. A start's writes past its
# first check's five hundred are kept, each named there, and healed at the
# next checks, which run within the minute until none is left: the start is
# seen only then. The waits of one run for a window whose pass is under way
# share thirty seconds, and a pass marker that stays fresh past them, or
# whose time is in the future, counts as silent, so no folder can hold a
# run. Each heal gets an incident line, and the alert mail goes out at the
# MINI and ALL levels, held back as the other alerts are. Nothing is
# restarted, and no other site's keys are touched.
#
# A request that opens its site's window for one of those reasons (a
# container with no modules not saved, a run across a database start) leaves
# a note beside it, which no pool can log itself: every run relays each note
# it has not relayed yet to the system log (user.warning, ident
# boa-container) and the incident log, as a run starts and again as it ends,
# so within the minute while a start's sweep is kept and at the ten-minute
# checks otherwise. A pool can write those folders, so only a note of the one
# shape the requests write, naming a site of this box (of the folder's own
# account, in an account's folder) whose name is the one its file is for, is
# relayed; any other note at such a name is not, and the incident log says
# so, once.
#
# A site is named, with its account, by its own sites/<name>/services.yml or
# the sites/<name> deployment identifier its container's cache key carries,
# else by the vhost name whose md5 starts the prefix (a sites/default or
# sites/all yaml names no site). Each site gets one line a day in the
# incident log, at most fifty a run, the rest counted and named by a later
# check. The host's alert mail goes out at most once a day, from the first
# check that has a site to list: every site found that day so far, among
# them each site still counted as thrown away, and every site found since
# the last mail that went out (a failed mail leaves its sites listed).
# Valkey is read over its socket, or 127.0.0.1:6379 where there is none; a
# box that cannot be read gets one incident line a day saying so, and a
# database start is seen there all the same, so such a box keeps to a check
# every ten minutes.
#
# Opt-outs (in /root/.barracuda.cnf):
#   _USE_CONTAINER_GUARD=NO      fully off (unset means ON)
#
# Operator validation (--force skips the ten-minute self-throttle):
#
#   bash container_guard.sh --force --stdout
#
# Conventions: BOA monitor sibling (cf. cron_guard.sh). No systemd.

export HOME=/root
export SHELL=/bin/bash
export PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:/usr/libexec

_pthDat="/var/log/boa/container_guard"
_STAMP="${_pthDat}/.last_run"
_STATE="${_pthDat}/state"
_SEEN="${_pthDat}/reported"
_FOUND="${_pthDat}/found"
_MAILED="${_pthDat}/.mailed"
_UNREAD="${_pthDat}/.unread"
_CONT_STATE="${_pthDat}/containers"
_HEALED="${_pthDat}/healed"
_HEAL_PEND="${_pthDat}/heal.pending"
_MY_SEEN="${_pthDat}/.mysql_start"
_MY_PID="/run/mysqld/mysqld.pid"
_SWEEP="${_pthDat}/sweep"
_SWEPT="${_pthDat}/swept"
_NOTED="${_pthDat}/noted"
_READY_STAMP="/var/tmp/fpm/mysql.ready"
_pthOml="/var/log/boa/container_guard.incident.log"
_VK_CLI="/usr/bin/valkey-cli"
_VK_SOCK="/run/valkey/valkey.sock"
_VK_PASS="/root/.valkey.pass.txt"
# checks that make a report of each kind, and the longest gap in seconds
# between two checks that grow the same thrown-away row
_ROW=3
_ROW_REBUILT=6
_ROW_GAP=3600
# sites a run writes to the log and the mail lists, the rest counted
_MAX_SITES=50
# Heals a check opens at most: of containers with no modules, of the sweep,
# and of a database start's writes, taken by account in turn; the rest wait
# for the next check (a start's writes in heal.carry). The seconds all of a
# run's waits for a pass under way may take (only the time spent waiting
# counts), and the names the sweep looks at in a flag folder.
_MAX_HEAL_E=50
_MAX_SWEEP=50
_MAX_HEAL_R=500
_HEAL_CARRY="${_pthDat}/heal.carry"
_WAIT_BUDGET=30
_WAITED_US=0
_MAX_WIN_NAMES=50000
# Each account's turn: the order of the accounts within a round moves on
# each minute, so with more accounts than a cap, the same ones never come
# first in every run. Reads tab-separated lines whose field c is the account
# and prints each with its account's place in this minute's order first.
_TURN_AWK='
{ l[NR] = $0; a[NR] = $c; if (!($c in r)) r[$c] = n++ }
END { for (i = 1; i <= NR; i++) printf "%d\t%s\n", (r[a[i]] + off) % n, l[i] }'
# The notes' relay: the names it looks at in a folder each time, the notes
# at names of no site there it says each time (the rest the next time), and
# the note entries its done file keeps.
_MAX_NOTE_NAMES=50000
_MAX_NOTE_OTHER=1000
_MAX_NOTE_ACCT=50
_MAX_NOTED=20000

_FORCE=NO
_STDOUT=NO
for _arg in "$@"; do
  case "${_arg}" in
    --force)  _FORCE=YES ;;
    --stdout) _STDOUT=YES ;;
    -h|--help) echo "Usage: container_guard.sh [--force] [--stdout]"; exit 0 ;;
    *) echo "Unknown argument: ${_arg}" >&2; exit 2 ;;
  esac
done

_say() { [[ "${_STDOUT}" = "YES" ]] && echo "$@"; }

_check_root() {
  if [[ "$(id -u)" -eq 0 ]]; then
    # shellcheck disable=SC1091
    [[ -e "/root/.barracuda.cnf" ]] && source /root/.barracuda.cnf
    chmod a+w /dev/null
  else
    echo "ERROR: This script should be run as a root user"
    exit 1
  fi
}
_check_root

# Run only on a fully installed system (same guard the sibling monitors use).
_rnp_installed() {
  local _n="/etc/boa/control/reset_no_new_password.pid"
  local _o="/var/log/boa/reset_no_new_password.pid"
  [[ -e "${_n}" ]] && return 0
  [[ -e "${_o}" ]] || return 1
  mkdir -p /etc/boa/control 2> /dev/null
  chmod 0755 /etc/boa /etc/boa/control 2> /dev/null
  { cp "${_o}" "${_n}.$$" && chmod 0644 "${_n}.$$" \
    && mv -f "${_n}.$$" "${_n}"; } 2> /dev/null || rm -f "${_n}.$$" 2> /dev/null
  return 0
}
_rnp_installed || exit 0

# Opt-out: fully off when the operator says so (unset means ON).
[[ "${_USE_CONTAINER_GUARD}" = "NO" ]] && exit 0

# A replication standby and a finalized PX0 proxy serve no site.
[[ -e "/root/.standby.cnf" ]] && exit 0
[[ -e "/root/.proxy.cnf" ]] && exit 0

# Major system transition in flight: stand down.
for _rt in excalibur daedalus chimaera beowulf; do
  [[ -e "/root/.run-to-${_rt}.cnf" ]] && exit 0
done

[[ -x "${_VK_CLI}" ]] || exit 0

###
### Atomic lock/unlock to prevent TOCTOU race
###
_manage_single_lock() {
  _SELF_NAME="${_SELF_NAME:-$(basename "$0")}"
  for _L in "/opt/local/bin/lock.inc" "/opt/local/lib/lock.inc"; do
    # shellcheck disable=SC1090 # one of the two fixed lock.inc paths
    [[ -r "${_L}" ]] && . "${_L}" && break
  done
  if [[ -n "${_SINGLE_INSTANCE_LIB_VER:-}" ]] && command -v _single_instance_lock >/dev/null 2>&1; then
    _single_instance_lock
  else
    _SCRIPT=$(basename "$0")
    _CNT=$(pgrep -u root -U root -fc "(^|(^| )[^ ]*bash )[^ ]*/${_SCRIPT//./\\.}( |$)")
    if (( _CNT > 2 )); then
      echo "Too many ${_SCRIPT} running $(date) (count=${_CNT})" >> /var/log/boa/too.many.log
      exit 0
    fi
  fi
}
_manage_single_lock

mkdir -p "${_pthDat}"
chmod 0700 "${_pthDat}"

# The database answers: any reply counts, a refusal included, as BOA's
# database watchdog reads it.
_mysql_answers() {
  case "$(timeout 5 mysqladmin -u root --connect-timeout=2 ping 2>&1)" in
    *"is alive"*|*"denied"*|*"Too many connections"*|*"max_user_connections"*) return 0 ;;
  esac
  return 1
}

# The time (epoch, milliseconds) the server started at pid file time $1 was
# ready: its "ready for connections" line in the error log, written then or
# later, or else the pid file's own time, which comes tens of ms before it.
_mysql_ready() {
  local _pid="$1" _log _ts _t=""
  _log="$(timeout 5 mysql -NBe 'SELECT @@GLOBAL.log_error' 2> /dev/null)"
  [[ "${_log}" = /* ]] || _log="/var/log/mysql/error.log"
  if [[ -r "${_log}" ]] && [[ ! -L "${_log}" ]]; then
    while read -r _ts _; do
      _ts="$(date -d "${_ts}" +%s.%3N 2> /dev/null)"
      [[ "${_ts}" =~ ^[0-9]+\.[0-9]+$ ]] || continue
      if awk -v a="${_ts}" -v b="${_pid}" 'BEGIN { exit !(a + 0 >= b - 1) }'; then
        _t="${_ts}"
      fi
    done < <(tail -n 20000 "${_log}" 2> /dev/null | grep -F 'ready for connections' | tail -n 3)
  fi
  echo "${_t:-${_pid}}"
}

# The ready times of the starts after the one at pid file time $1 and before
# the one at $2, when two starts came within one check: every "ready for
# connections" line from two seconds after the first to a second before the
# second.
_mysql_readies() {
  local _a="$1" _b="$2" _log _ts
  [[ "${_a}" =~ ^[0-9]+$ ]] && [[ "${_b}" =~ ^[0-9]+$ ]] || return 0
  _log="$(timeout 5 mysql -NBe 'SELECT @@GLOBAL.log_error' 2> /dev/null)"
  [[ "${_log}" = /* ]] || _log="/var/log/mysql/error.log"
  [[ -r "${_log}" ]] && [[ ! -L "${_log}" ]] || return 0
  while read -r _ts _; do
    _ts="$(date -d "${_ts}" +%s.%3N 2> /dev/null)"
    [[ "${_ts}" =~ ^[0-9]+\.[0-9]+$ ]] || continue
    if awk -v t="${_ts}" -v a="${_a}" -v b="${_b}" 'BEGIN { exit !(t + 0 >= a + 2 && t + 0 < b - 1) }'; then
      echo "${_ts}"
    fi
  done < <(tail -n 20000 "${_log}" 2> /dev/null | grep -F 'ready for connections' | tail -n 10)
}

# Stamps the ready moment $1 (epoch) for the sites' PHP
# (global-container-d8.php), unless the stamp already says this start or a
# later one: BOA's mysql init script writes it when the server answers, and a
# start it did not make (a package's own script, a server started by hand)
# is stamped here, later, with the time the server was ready, so a request
# still running then that began before it opens its site's window as it
# ends. Root's own file in root's sticky /var/tmp/fpm, its time the moment,
# made under a new name and renamed over the old one. Anything else at the
# name (a folder or a link made while there was none) is moved aside and
# removed first, as php.sh does at the sites' Valkey folder: the rename
# replaces a file, never a folder, and never writes into one (mv -T).
_stamp_ready() {
  local _at="$1" _m _t _o _try
  [[ "${_at}" =~ ^[0-9]+(\.[0-9]+)?$ ]] || return 1
  [[ -d /var/tmp/fpm ]] && [[ ! -L /var/tmp/fpm ]] \
    && [[ "$(stat -c %u /var/tmp/fpm 2> /dev/null)" = "0" ]] || return 1
  for _try in 1 2 3; do
    _m="$(stat -c '%u %Y' "${_READY_STAMP}" 2> /dev/null)"
    if [[ -f "${_READY_STAMP}" ]] && [[ ! -L "${_READY_STAMP}" ]] && [[ "${_m%% *}" = "0" ]] \
      && [[ "${_m##* }" =~ ^[0-9]+$ ]] && (( ${_m##* } >= ${_at%%.*} )); then
      return 0
    fi
    if [[ -L "${_READY_STAMP}" ]] || { [[ -e "${_READY_STAMP}" ]] \
      && { [[ ! -f "${_READY_STAMP}" ]] || [[ "${_m%% *}" != "0" ]]; }; }; then
      _o="$(mktemp -d /var/tmp/fpm/.mysql.ready.old.XXXXXXXXXX 2> /dev/null)" || return 1
      mv -T -- "${_READY_STAMP}" "${_o}/mysql.ready" 2> /dev/null
      rm -rf --one-file-system -- "${_o}"
      _say "STAMP moved aside what was at ${_READY_STAMP}"
    fi
    _t="$(mktemp /var/tmp/fpm/.mysql.ready.XXXXXXXXXX 2> /dev/null)" || return 1
    if echo "${_at}" > "${_t}" && chmod 0644 "${_t}" && touch -d "@${_at}" "${_t}" \
      && mv -fT -- "${_t}" "${_READY_STAMP}" 2> /dev/null; then
      _say "STAMP ready=${_at}"
      return 0
    fi
    rm -f -- "${_t}"
  done
  return 1
}

# A database start the checks have not yet seen: its pid file's time, kept
# once the check after it has run. The first check of all only records it.
_myStart=""
_myPid="$(stat -c %Y "${_MY_PID}" 2> /dev/null)"
if [[ "${_myPid}" =~ ^[0-9]+$ ]]; then
  if [[ ! -s "${_MY_SEEN}" ]]; then
    echo "${_myPid}" > "${_MY_SEEN}"
  elif [[ "$(cat "${_MY_SEEN}" 2> /dev/null)" != "${_myPid}" ]]; then
    _myStart="${_myPid}"
  fi
fi
# Its check runs once the server answers and ten seconds have passed since it
# was ready, so every entry those seconds wrote is there to read: a check
# started sooner waits for them, so the heal does not slip to the next minute.
# A start BOA's mysql init script did not stamp is stamped for the sites' PHP
# before that wait, so a request ending meanwhile reads it. A start before
# it that no check saw (two starts within one check) is taken too.
_myReady=""
_myEarlier=""
if [[ -n "${_myStart}" ]] && _mysql_answers; then
  _myReady="$(_mysql_ready "${_myStart}")"
  _myWait="$(awk -v r="${_myReady}" -v n="$(date +%s.%N)" 'BEGIN {
    w = r + 11 - n; if (w <= 0) print 0; else if (w <= 12) printf "%d", w + 1; else print "x" }')"
  if [[ "${_myWait}" =~ ^[0-9]+$ ]]; then
    _stamp_ready "${_myReady}"
    _myEarlier="$(_mysql_readies "$(cat "${_MY_SEEN}" 2> /dev/null)" "${_myStart}")"
    (( _myWait > 0 )) && sleep "${_myWait}"
  else
    _myReady=""
  fi
fi

# Each start is kept for its sweep (below). The cron-only pools
# (<account>.c<ver>, 540 s), which serve BOA's own scheduled cron calls
# alone, are left out of the sweep's wait (_pool_limit): their workers are
# ended here instead, once, so no run of theirs that began before the start
# writes after the sweep, and every site keeps the visitor pools' wait. The
# next scheduled call runs the cron again.
if [[ -n "${_myReady}" ]]; then
  touch "${_SWEEP}"
  chmod 0600 "${_SWEEP}" 2> /dev/null
  for _r in ${_myEarlier} ${_myReady}; do
    grep -qxF "${_r}" "${_SWEEP}" || echo "${_r}" >> "${_SWEEP}"
  done
  # owner-any: the cron pools' workers run as every account's web identity
  if pkill -TERM -f '^php-fpm: pool [a-z0-9][a-z0-9_-]*\.c[0-9]+[[:space:]]*$' 2> /dev/null; then
    _say "CRON POOLS ended at the database start"
  fi
fi

# Every ten minutes, unless --force or a database start is due: the reads
# must be minutes apart, and each one scans the whole cache. minute.sh starts
# us on the first pass of each minute, and the half minute keeps a start a
# second early or late from moving the run by a minute. While a start's
# sweep is kept, the checks between run the sweep alone.
_LIGHT=NO
if [[ "${_FORCE}" != "YES" ]] && [[ -z "${_myReady}" ]] && [[ -e "${_STAMP}" ]] \
  && [[ -z "$(find "${_STAMP}" -mmin +9.5 2> /dev/null)" ]]; then
  [[ -s "${_SWEEP}" ]] || exit 0
  _LIGHT=YES
fi
[[ "${_LIGHT}" = "YES" ]] || touch "${_STAMP}"

renice 19 -p $$ &> /dev/null
command -v ionice > /dev/null 2>&1 && ionice -c3 -p $$ &> /dev/null

###
### Load + normalize _INCIDENT_REPORT
###
###   OFF  == Total silence, no email alerts
###   ALL  == Very noisy, good for debugging
###   MINI == Only the most important alerts (default)
###   CRIT == Only critical if _lvl=ALERT
###
_normalize_incident_report() {
  : "${_INCIDENT_REPORT:=MINI}"
  _INCIDENT_REPORT="${_INCIDENT_REPORT^^}"
  _INCIDENT_REPORT="${_INCIDENT_REPORT//[^A-Z]/}"
  case "${_INCIDENT_REPORT}" in
    NO)   _INCIDENT_REPORT="OFF"  ;;
    YES)  _INCIDENT_REPORT="MINI" ;;
    OFF|ALL|MINI|CRIT) : ;;
    *)    _INCIDENT_REPORT="MINI" ;;
  esac
}
_normalize_incident_report
_IR0="${_INCIDENT_REPORT}"

# How the alert goes out now: "off" (no address, the level keeps it out, or
# a box lock.inc never mails from), "held" (a fresh boot, a BOA pass or the
# ratelimit holds it back) or "send". Asked only when there is something to
# send, since a "send" answer takes the ratelimit slot. The mail goes once a
# day, so a held try and the mail that follows it are the same alert: the
# subject carries no count of held tries.
_mail_way() {
  local _rlKey="${1:-container-guard}"
  _MAIL_WAY=send
  if [[ -z "${_MY_EMAIL}" ]]; then
    _MAIL_WAY=off
    return
  fi
  # A site paying a container build on every request is heard at the
  # default level (MINI); this watchdog has no ALERT tier of its own.
  case "${_INCIDENT_REPORT}" in
    OFF|CRIT) _MAIL_WAY=off; return ;;
  esac
  # The grace check also fails for good on a box without csf or without the
  # Master's alias: no alert ever goes out there.
  if command -v _check_uptime_grace_period >/dev/null 2>&1 \
    && ! _check_uptime_grace_period >/dev/null; then
    if [[ ! -x "/usr/sbin/csf" ]] \
      || [[ ! -e "/var/aegir/.drush/hm.alias.drushrc.php" ]]; then
      _MAIL_WAY=off
    else
      _MAIL_WAY=held
    fi
    return
  fi
  if command -v _incident_email_ratelimit >/dev/null 2>&1; then
    if ! _incident_email_ratelimit "${_rlKey}"; then
      _MAIL_WAY=held
      return
    fi
  fi
}

# Valkey over its socket, or the default port when the box has no socket
# (a box whose Valkey listens on another address is not read); the password
# through the environment, never on the command line.
_VK=("${_VK_CLI}")
if [[ -S "${_VK_SOCK}" ]]; then
  _VK=("${_VK_CLI}" -s "${_VK_SOCK}")
fi
# The sites' databases: 8, and where each account has a Valkey login of its
# own (valkeyacct), each account's database.
_VK_DBS="8"
if [[ -e "/data/conf/valkey/acct/armed" ]] && [[ -r "/root/.valkey.acct/logins" ]]; then
  _VK_DBS="8 $(awk '$2 ~ /^[1-9][0-9]*$/ { print $2 }' /root/.valkey.acct/logins | sort -nu | tr '\n' ' ')"
fi
if [[ -r "${_VK_PASS}" ]]; then
  REDISCLI_AUTH="$(head -n 1 "${_VK_PASS}" 2> /dev/null | tr -d '\r\n')"
  export REDISCLI_AUTH
fi

_KEYS="${_pthDat}/.keys"
_CMDS="${_pthDat}/.cmds"
_REPL="${_pthDat}/.replies"
_NAMES="${_pthDat}/.names"
_CONT="${_pthDat}/.cont"
_ENT="${_pthDat}/.ent"
_cleanup() {
  rm -f "${_KEYS}" "${_CMDS}" "${_REPL}" "${_NAMES}" "${_STATE}.new" "${_SEEN}.new" "${_FOUND}.new" \
    "${_KEYS}.db" "${_REPL}.db" "${_CONT}" "${_CONT}.new" "${_CONT}.read" "${_ENT}" "${_ENT}.k" \
    "${_ENT}.r" "${_CONT_STATE}.new" "${_HEALED}.new" "${_pthDat}/.cand" \
    "${_pthDat}/.cand.raw" "${_HEAL_CARRY}.new" "${_SWEEP}.new" "${_SWEPT}.new" "${_NOTED}.new"
  [[ -z "${_RELAY_PID}" ]] || touch "${_RELAY_STOP}" 2> /dev/null
}
trap _cleanup EXIT

###
### The heal: containers with no modules, and the sites a database start caught
###

# Root's read of a flag folder the way the sites' requests read it
# (global-if-valkey.inc), never following a link and never waiting on a
# pipe: each file is opened first (O_NOFOLLOW, O_NONBLOCK) and judged by what
# it turned out to be: a regular file, small, of an owner that counts there
# (root, or in an account's own folder one of the users its owners file
# lists, the account's name first). "scan <folder> <names>": "<scope> <id>"
# for each window open there, of the first <names> names the folder lists
# ("full - <names>" when it lists more). "state <folder> <scope>": the window
# open, the one
# closed, and the recovering marker's id, state and age in seconds, "-" for
# each one missing.
#
# "notes <done file> <names> <others> <per account> <folder>...": the notes
# written in each folder within the last day that the done file does not
# list by their entry (folder, scope, inode, size and time to the
# microsecond). A note at the name of a site of the folder (any site of the
# box in the shared folder, the account's own in an account's), as nginx
# names the site (vhosts), is read: "ok <folder> <scope> <entry> <reason>
# <site> <start> <id> <account>" when it has the one shape a request writes
# (WindowMarker::note() in global-container-d8.php), names the site its
# file is for, and was written by root or by a user of an account that
# serves the site ("<account>" or "<account>.<anything>", as its pools run;
# in an account's own folder that account, or a user its owners file
# lists); "seen ..." when the done file lists its window in that folder at
# that scope; else "bad <folder> <scope> <entry> <why>". At most <per
# account> notes of one account are relayed a call ("held <folder> -
# <account> <count>" for the rest, left for the next call). A note at any
# other name is never read ("bad ... vhost"), at most <others> a folder
# ("more <folder> - <count>" for the rest), of the first <names> names the
# folder lists ("full <folder> - <names>" when it lists more). So nothing a
# folder holds can hide the notes of the folder's own sites, or grow the
# work past those bounds.
#
# The sites (vhosts): the first name of each server_name line in
# /data/disk/<account>/config/server_master/nginx/vhost.d, without www.,
# the name nginx gives the site's requests. The account writes them, so
# each folder on that path is entered as the folder it was found to be,
# never a link, and its files are read as above: at most 20000 entries a
# folder, 1 MB a file, 32 MB and 20000 names an account, 200000 names in
# all.
_WIN_PL='
use strict;
use Fcntl qw(O_RDONLY O_NOFOLLOW O_NONBLOCK S_ISREG S_ISDIR);
use Digest::MD5 qw(md5_hex);
use Time::HiRes ();
my ($mode, $d, $sc) = @ARGV;
my $acct = "";
my %ok = (0 => 1);
sub rd {
  my ($p, $max) = @_;
  my $f;
  sysopen($f, $p, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or return;
  my @s = stat($f);
  unless (@s && S_ISREG($s[2]) && $s[7] <= $max) { close($f); return; }
  my $b = "";
  sysread($f, $b, $max);
  close($f);
  return ($s[4], $s[9], $b);
}
sub owners {
  my ($dir) = @_;
  $acct = ($dir =~ m{/valkey\.([^/]+)\z}) ? $1 : "";
  %ok = (0 => 1);
  return if $acct eq "";
  my ($u, $m, $b) = rd("$dir/owners", 4096);
  return unless defined $u && $u == 0;
  my @t = split(" ", $b);
  return unless @t && shift(@t) eq $acct;
  for (@t) { $ok{$_ + 0} = 1 if /\A[0-9]{1,10}\z/; }
}
owners($d) unless $mode eq "notes";
# Enters folder $n of the current one: a folder, never a link, and the one
# found there (device and inode), whatever was renamed meanwhile.
sub into {
  my ($n) = @_;
  my @l = lstat($n);
  return 0 unless @l && S_ISDIR($l[2]) && chdir($n);
  my @s = stat(".");
  return (@s && $s[0] == $l[0] && $s[1] == $l[1]) ? 1 : 0;
}
my %pw;
sub of_acct {
  my ($u, $a) = @_;
  $pw{$u} = (getpwuid($u))[0] unless exists $pw{$u};
  my $un = $pw{$u};
  return defined $un && ($un eq $a || index($un, "$a.") == 0);
}
sub win {
  my ($p, $max) = @_;
  my ($u, $m, $b) = rd($p, $max);
  return unless defined $u;
  return if $acct ne "" && !$ok{$u};
  return unless $b =~ /\A([0-9]{9,11}\.[0-9]{6}-[0-9a-f]{32})(?: (deciding|selective|full|failed))?\s*\z/;
  return ($1, defined $2 ? $2 : "", time() - $m);
}
if ($mode eq "scan" && defined $sc && $sc =~ /\A[0-9]{1,7}\z/) {
  opendir(my $dh, $d) or exit 1;
  my ($k, @w) = (0);
  while (defined(my $n = readdir($dh))) {
    if (++$k > $sc) { print "full - $sc\n"; last; }
    push @w, $1 if $n =~ /\Awin\.([0-9a-f]{32})\.open\z/;
  }
  closedir($dh);
  for my $s (sort @w) {
    my ($id, $st) = win("$d/win.$s.open", 64);
    print "$s $id\n" if defined $id && $st eq "";
  }
}
elsif ($mode eq "state" && defined $sc && $sc =~ /\A[0-9a-f]{32}\z/) {
  my ($o, $os) = win("$d/win.$sc.open", 64);
  my ($c, $cs) = win("$d/win.$sc.closed", 64);
  my ($r, $rs, $ra) = win("$d/win.$sc.recovering", 128);
  $o = "-" unless defined $o && $os eq "";
  $c = "-" unless defined $c && $cs eq "";
  print join(" ", $o, $c, (defined $r && $rs ne "") ? ($r, $rs, $ra) : ("-", "-", "-")), "\n";
}
elsif ($mode eq "notes") {
  my ($nf, $ncap, $ocap, $acap, @dirs) = @ARGV[1 .. $#ARGV];
  exit 1 unless defined $acap && $ncap =~ /\A[0-9]{1,7}\z/ && $ocap =~ /\A[0-9]{1,7}\z/
    && $acap =~ /\A[0-9]{1,7}\z/;
  my %done;
  if (open(my $nh, "<", $nf)) {
    while (my $l = <$nh>) {
      my ($k) = split(" ", $l);
      $done{$k} = 1 if defined $k;
    }
    close($nh);
  }
  my (%by, %of);
  my $tot = 0;
  if (opendir(my $dd, "/data/disk")) {
    my @acs = sort grep { /\A[A-Za-z0-9_-][A-Za-z0-9._-]*\z/ } readdir($dd);
    closedir($dd);
    for my $a (@acs) {
      last if $tot >= 200000;
      next unless chdir("/data/disk") && into($a) && into("config") && into("server_master")
        && into("nginx") && into("vhost.d");
      my $vh;
      next unless opendir($vh, ".");
      my ($k, $sz, $nn) = (0, 0, 0);
      while (defined(my $n = readdir($vh))) {
        last if ++$k > 20000 || $sz > 33554432 || $nn >= 20000 || $tot >= 200000;
        next if $n =~ /\A\./;
        my ($u, $m, $b) = rd($n, 1048576);
        next unless defined $b;
        $sz += length($b);
        while ($b =~ /^[ \t]*server_name[ \t]+([^\s;]+)/mg) {
          last if $nn >= 20000 || $tot >= 200000;
          my $s = $1;
          $s =~ s/\Awww\.//;
          next unless $s =~ /\A[A-Za-z0-9._-]{1,253}\z/;
          my $h = md5_hex($s);
          next if $by{$h}{$s}{$a};
          $by{$h}{$s}{$a} = 1;
          $of{$a}{$h} = 1;
          $nn++;
          $tot++;
        }
      }
      closedir($vh);
    }
    chdir("/");
  }
  my $now = Time::HiRes::time();
  my %cnt;
  for my $dir (@dirs) {
    next unless $dir =~ m{\A/var/tmp/fpm/valkey(?:\.([A-Za-z0-9._-]+))?\z};
    my $fa = defined $1 ? $1 : "";
    owners($dir);
    my %el = map { $_ => 1 } ($fa eq "" ? keys %by : keys %{$of{$fa} || {}});
    my (%held, %st, @cand);
    for my $s (keys %el) {
      my @l = Time::HiRes::lstat("$dir/win.$s.note");
      next unless @l && $l[9] <= $now + 60 && $now - $l[9] <= 86400;
      $st{$s} = [@l];
      push @cand, sprintf("%018.6f %s", $l[9], $s);
    }
    # oldest note first: notes rewritten at every check never keep the
    # other sites of the account past its cap
    for my $c (sort @cand) {
      my $s = substr($c, 19);
      my @l = @{$st{$s}};
      my $e = sprintf("note:%s:%s:%d.%d.%.6f", $dir, $s, $l[1], $l[7], $l[9]);
      next if $done{$e};
      my ($u, $m, $b) = rd("$dir/win.$s.note", 512);
      if (!defined $u) { print "bad $dir $s $e type\n"; next; }
      if ($fa ne "" && !$ok{$u} && !of_acct($u, $fa)) { print "bad $dir $s $e owner\n"; next; }
      unless ($b =~ /\A(nomodules|dbstart) ([A-Za-z0-9._-]{1,253}) ([0-9]{9,11}\.[0-9]{6}) ([0-9]{9,11}\.[0-9]{6}-[0-9a-f]{32})\n\z/) {
        print "bad $dir $s $e shape\n";
        next;
      }
      my ($r, $site, $st, $id) = ($1, $2, $3, $4);
      if (md5_hex($site) ne $s || !$by{$s}{$site}) { print "bad $dir $s $e site\n"; next; }
      my @sa = sort keys %{$by{$s}{$site}};
      @sa = grep { $_ eq $fa } @sa if $fa ne "";
      if (!@sa) { print "bad $dir $s $e vhost\n"; next; }
      if ($fa eq "" && $u != 0) {
        @sa = grep { of_acct($u, $_) } @sa;
        if (!@sa) { print "bad $dir $s $e owner\n"; next; }
      }
      if ($done{"win:$dir:$s:$id"}) { print "seen $dir $s $e\n"; next; }
      if (++$cnt{$sa[0]} > $acap) { $held{$sa[0]}++; next; }
      print "ok $dir $s $e $r $site $st $id $sa[0]\n";
    }
    print "held $dir - $_ $held{$_}\n" for sort keys %held;
    opendir(my $dh, $dir) or next;
    my ($x, $o, $more) = (0, 0, 0);
    while (defined(my $n = readdir($dh))) {
      if (++$x > $ncap) { print "full $dir - $ncap\n"; last; }
      next unless $n =~ /\Awin\.([0-9a-f]{32})\.note\z/;
      my $s = $1;
      next if $el{$s};
      my @l = Time::HiRes::lstat("$dir/$n");
      next unless @l && $l[9] <= $now + 60 && $now - $l[9] <= 86400;
      my $e = sprintf("note:%s:%s:%d.%d.%.6f", $dir, $s, $l[1], $l[7], $l[9]);
      next if $done{$e};
      if ($o >= $ocap) { $more++; next; }
      $o++;
      print "bad $dir $s $e vhost\n";
    }
    closedir($dh);
    print "more $dir - $more\n" if $more;
  }
}
'

# The flag folder of a cache database's sites, as their requests choose it
# (global-if-valkey.inc): the account's own where each account has a login,
# the shared one where none has. Sets _FD_DIR, and _FD_ACCT to the account
# whose own database it is. 1: no site's request reads this database
# (database 8 on a box with logins, an account's database on one without).
# 2: the folder is not root's own directory inside root's sticky
# /var/tmp/fpm, so the sites' requests use the fallback folder, where no
# request can clear a window: no heal is possible there.
_flag_dir() {
  local _db="$1" _sub="valkey"
  _FD_DIR=""
  _FD_ACCT=""
  if [[ -e "/data/conf/valkey/acct/armed" ]]; then
    [[ "${_db}" != "8" ]] || return 1
    _FD_ACCT="$(awk -v d="${_db}" '$2 == d && $1 ~ /^[A-Za-z0-9._-]+$/ { print $1; exit }' \
      /root/.valkey.acct/logins 2> /dev/null)"
    [[ -n "${_FD_ACCT}" ]] || return 1
    _sub="valkey.${_FD_ACCT}"
  elif [[ "${_db}" != "8" ]]; then
    return 1
  fi
  _FD_DIR="/var/tmp/fpm/${_sub}"
  if [[ -d /var/tmp/fpm ]] && [[ ! -L /var/tmp/fpm ]] \
    && [[ "$(stat -c '%u %A' /var/tmp/fpm 2> /dev/null)" =~ ^0\ d........[tT]$ ]] \
    && [[ -d "${_FD_DIR}" ]] && [[ ! -L "${_FD_DIR}" ]] \
    && [[ "$(stat -c %u "${_FD_DIR}" 2> /dev/null)" = "0" ]]; then
    return 0
  fi
  return 2
}

# The time now in microseconds, for the wait budget: bash's EPOCHREALTIME,
# else the whole second.
_us_now() {
  _US="${EPOCHREALTIME//[!0-9]/}"
  [[ "${_US}" =~ ^[0-9]{16,}$ ]] || _US=$(( $(date +%s) * 1000000 ))
}

# Opens a window of the site's scope in its flag folder, or joins the one
# pending, the way a request does (global-if-valkey.inc, and
# WindowMarker::openSite in global-container-d8.php). A site window's pass
# always clears the site's own prefix, so a pending window whose pass has
# not begun (deciding, failed, or its marker silent for 20 s, longer than
# its 15 s lease and the seconds a renewal takes to rewrite it, when the next
# request scans again from the start) is joined; one whose pass is under
# way is waited for, and the site's next window opened after it. All of a
# run's waits share _WAIT_BUDGET seconds: a marker that stays fresh past
# them, or whose time is in the future (its owner can set it), counts as
# silent, and its window is joined. A new window is a new id in
# win.<scope>.open and
# in .selective, each written to a new file of a random name and renamed
# over the name (mv -T: a link there is replaced, never followed; a folder
# there makes it fail). Only in a flag folder in /var/tmp/fpm: no request can
# clear a window anywhere else. Sets _WIN_ID, and _WIN_HOW to opened or
# joined.
_open_window() {
  local _scope="$1" _dir="$2" _id _k _t _o _c _r _rs _ra _t0="" _w
  _WIN_ID=""
  _WIN_HOW=""
  [[ "${_scope}" =~ ^[0-9a-f]{32}$ ]] || return 1
  [[ "${_dir}" =~ ^/var/tmp/fpm/valkey(\.[A-Za-z0-9._-]+)?$ ]] || return 1
  [[ -d "${_dir}" ]] && [[ ! -L "${_dir}" ]] || return 1
  while :; do
    _o=""
    read -r _o _c _r _rs _ra < <(perl -e "${_WIN_PL}" state "${_dir}" "${_scope}" 2> /dev/null)
    _w=0
    if [[ -n "${_t0}" ]]; then
      _us_now
      _w=$(( _US - _t0 ))
    fi
    if [[ -z "${_o}" ]] || [[ "${_o}" = "-" ]] || [[ "${_o}" = "${_c}" ]]; then
      _WAITED_US=$(( _WAITED_US + _w ))
      break
    fi
    if [[ "${_r}" != "${_o}" ]] || [[ "${_rs}" = "deciding" ]] || [[ "${_rs}" = "failed" ]] \
      || ! [[ "${_ra}" =~ ^[0-9]+$ ]] || (( _ra > 20 )) \
      || (( _WAITED_US + _w >= _WAIT_BUDGET * 1000000 )); then
      _WAITED_US=$(( _WAITED_US + _w ))
      _WIN_ID="${_o}"
      _WIN_HOW="joined"
      return 0
    fi
    if [[ -z "${_t0}" ]]; then
      _us_now
      _t0="${_US}"
    fi
    sleep 0.2
  done
  [[ -n "${_o}" ]] || return 1
  _id="$(date +%s.%6N)-$(head -c 32 /dev/urandom | md5sum | cut -c1-32)"
  [[ "${_id}" =~ ^[0-9]{9,11}\.[0-9]{6}-[0-9a-f]{32}$ ]] || return 1
  for _k in open selective; do
    _t="${_dir}/win.${_scope}.${_k}.$(head -c 32 /dev/urandom | md5sum | cut -c1-32)"
    if ! ( umask 022; set -o noclobber; printf '%s\n' "${_id}" > "${_t}" ) 2> /dev/null \
      || ! mv -fT -- "${_t}" "${_dir}/win.${_scope}.${_k}" 2> /dev/null; then
      rm -f -- "${_t}" 2> /dev/null
      return 1
    fi
  done
  _WIN_ID="${_id}"
  _WIN_HOW="opened"
  return 0
}

# Relays the notes the sites' requests left beside their windows (the reader
# above) to the system log and the incident log, each window's once: a note
# names the site, why its request opened the window and when it started.
# The shared folder and each account's own are read, whether or not accounts
# have logins now (a request keeps the folder it chose as it began). Every
# other note found at a note's name is said once in the incident log and
# relayed nowhere, at most twenty named each time, the rest counted; a
# folder that lists more names than are looked at is said once a day. At
# most _MAX_NOTE_ACCT notes of one account are relayed each time, the oldest
# first, the rest the next time (said once a day), so no account delays
# another's and no site rewriting its note keeps the account's others. A note
# is read once (the done file lists each one read, and each window relayed
# in its folder at its scope), a note older than a day not at all; the done
# file keeps two days, and of the notes' entries and of the windows each
# the newest _MAX_NOTED.
_relay_notes() {
  local _d _k _sc _e _f4 _f5 _f6 _f7 _f8 _own _t _line _why _now _today _nb=0 _nbMore=0 _more=NO
  local _dirs=()
  [[ -d /var/tmp/fpm ]] && [[ ! -L /var/tmp/fpm ]] \
    && [[ "$(stat -c '%u %A' /var/tmp/fpm 2> /dev/null)" =~ ^0\ d........[tT]$ ]] || return 0
  for _d in /var/tmp/fpm/valkey /var/tmp/fpm/valkey.*; do
    [[ "${_d}" =~ ^/var/tmp/fpm/valkey(\.[A-Za-z0-9._-]+)?$ ]] \
      && [[ -d "${_d}" ]] && [[ ! -L "${_d}" ]] && [[ -O "${_d}" ]] && _dirs+=("${_d}")
  done
  [[ "${#_dirs[@]}" -gt 0 ]] || return 0
  touch "${_NOTED}"
  chmod 0600 "${_NOTED}" 2> /dev/null
  _now="$(date +%s)"
  _today="$(date +%F)"
  while read -r _k _d _sc _e _f4 _f5 _f6 _f7 _f8; do
    [[ "${_d}" =~ ^/var/tmp/fpm/valkey(\.([A-Za-z0-9._-]+))?$ ]] || continue
    _own="${BASH_REMATCH[2]}"
    if [[ "${_k}" = "more" ]]; then
      _more=YES
      continue
    elif [[ "${_k}" = "held" ]]; then
      [[ "${_e}" =~ ^[A-Za-z0-9._-]+$ ]] && [[ "${_f4}" =~ ^[0-9]+$ ]] || continue
      if ! grep -qxF -- "held:${_e}:${_today}" <(awk '{ print $1 }' "${_NOTED}"); then
        echo "held:${_e}:${_today} ${_now}" >> "${_NOTED}"
        echo "$(date) NOTES HELD: account ${_e} left more than ${_MAX_NOTE_ACCT} notes to relay at once; the rest are relayed at the next checks, ${_MAX_NOTE_ACCT} each time" >> "${_pthOml}"
      fi
      _say "NOTE held ${_f4} of account ${_e} for the next time"
      continue
    elif [[ "${_k}" = "full" ]]; then
      if ! grep -qxF -- "full:${_d}:${_today}" <(awk '{ print $1 }' "${_NOTED}"); then
        echo "full:${_d}:${_today} ${_now}" >> "${_NOTED}"
        echo "$(date) NOTE NOT READ: ${_d} lists more than ${_MAX_NOTE_NAMES} names; only the notes of its own sites and those among its first ${_MAX_NOTE_NAMES} names are read" >> "${_pthOml}"
      fi
      continue
    fi
    [[ "${_sc}" =~ ^[0-9a-f]{32}$ ]] && [[ "${_e}" = "note:${_d}:${_sc}:"* ]] || continue
    if [[ "${_k}" = "seen" ]]; then
      echo "${_e} ${_now}" >> "${_NOTED}"
      continue
    elif [[ "${_k}" = "ok" ]] && [[ "${_f8}" =~ ^[A-Za-z0-9._-]+$ ]]; then
      _t="$(date -d "@${_f6%%.*}" '+%F %T' 2> /dev/null)"
      case "${_f4}" in
        nomodules) _line="a request started at ${_t} compiled a service container with no modules, which was not saved" ;;
        *) _line="a request started at ${_t} ran across a database start" ;;
      esac
      _line="${_f5} (account ${_f8}): ${_line}; as it ended, its site's outage window ${_f7} was open in ${_d}, so the site's next request clears its cache"
      logger -t boa-container -p user.warning -- "${_line}" 2> /dev/null
      echo "$(date) NOTE: ${_line}" >> "${_pthOml}"
      printf 'win:%s:%s:%s %s\n%s %s\n' "${_d}" "${_sc}" "${_f7}" "${_now}" "${_e}" "${_now}" >> "${_NOTED}"
      _say "NOTE ${_line}"
      continue
    elif [[ "${_k}" != "bad" ]]; then
      continue
    fi
    echo "${_e} ${_now}" >> "${_NOTED}"
    if (( _nb >= 20 )); then
      _nbMore=$(( _nbMore + 1 ))
      continue
    fi
    case "${_f4}" in
      type) _why="it is not a regular file of at most 512 bytes" ;;
      owner) _why="it was not written by root or a user of the site's account" ;;
      shape) _why="it is not one line of a reason, a site, a start time and a window id" ;;
      site) _why="the site it names is not the one its file is for" ;;
      *) _why="its name is no site's that nginx serves on this box${_own:+ in account ${_own}}" ;;
    esac
    echo "$(date) NOTE NOT RELAYED: the note in ${_d} for scope ${_sc}: ${_why}" >> "${_pthOml}"
    _say "NOTE NOT RELAYED ${_d} ${_sc}: ${_why}"
    _nb=$(( _nb + 1 ))
  done < <(perl -e "${_WIN_PL}" notes "${_NOTED}" "${_MAX_NOTE_NAMES}" "${_MAX_NOTE_OTHER}" \
    "${_MAX_NOTE_ACCT}" "${_dirs[@]}" 2> /dev/null)
  (( _nbMore == 0 )) || echo "$(date) NOTE NOT RELAYED: ${_nbMore} more notes, not named" >> "${_pthOml}"
  [[ "${_more}" = "NO" ]] || _say "NOTE more notes: left for the next time"
  awk -v k="$(( _now - 172800 ))" -v m="${_MAX_NOTED}" '
    NR == FNR { if ($2 >= k) { if ($1 ~ /^note:/) n++; else if ($1 ~ /^win:/) w++ } next }
    $2 >= k {
      if ($1 ~ /^note:/ && ++c <= n - m) next
      if ($1 ~ /^win:/ && ++v <= w - m) next
      print
    }' "${_NOTED}" "${_NOTED}" > "${_NOTED}.new" \
    && mv -f "${_NOTED}.new" "${_NOTED}"
  chmod 0600 "${_NOTED}" 2> /dev/null
}

# While a run lasts (a database start's check, a sweep waiting for its due
# time, a long check), a child relays the notes every 20 s, so a note a
# request leaves then waits for no run's end: the next minute's run exits on
# the lock this one holds. The run's own relays come before the child starts
# and after it stopped, never with it.
_RELAY_PID=""
_RELAY_STOP="${_pthDat}/.relay.stop"
_relay_keep() {
  rm -f "${_RELAY_STOP}"
  (
    trap - EXIT
    while :; do
      for _i in {1..20}; do
        [[ ! -e "${_RELAY_STOP}" ]] && kill -0 "$$" 2> /dev/null || exit 0
        sleep 1
      done
      _relay_notes
    done
  ) &
  _RELAY_PID=$!
}
_relay_end() {
  [[ -n "${_RELAY_PID}" ]] || return 0
  touch "${_RELAY_STOP}"
  wait "${_RELAY_PID}" 2> /dev/null
  _RELAY_PID=""
  rm -f "${_RELAY_STOP}"
}

# The vhost names of every account, for a key that names no site: the
# prefix starts with md5 of the name without www.
_names_build() {
  local _v _n _a
  for _v in /data/disk/*/config/server_master/nginx/vhost.d/*; do
    [[ -f "${_v}" ]] || continue
    _n="${_v##*/}"
    [[ "${_n}" =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || continue
    _a="${_v#/data/disk/}"
    printf '%s %s %s\n' "$(printf '%s' "${_n#www.}" | md5sum | cut -c1-32)" "${_n}" "${_a%%/*}"
  done > "${_NAMES}" 2> /dev/null
}

# The longest request the pools of account $1 allow, in seconds, or of every
# pool when $1 is empty: the largest request_terminate_timeout (else
# max_execution_time) its pools of any PHP version set, at most an hour; 0
# when none says one. The cron-only pools do not count: their workers are
# ended at the start (above).
_pool_limit() {
  local _f _v _max=0
  for _f in /opt/php*/etc/pool.d/*.conf; do
    [[ -f "${_f}" ]] || continue
    [[ -z "$1" ]] || [[ "${_f##*/}" == "$1".* ]] || continue
    [[ "${_f##*/}" =~ \.c[0-9]+\.conf$ ]] && continue
    _v="$(LC_ALL=C awk '
      function secs(v,   n, u) {
        gsub(/[ \t";]/, "", v)
        if (v !~ /^[0-9]+[smhd]?$/) return 0
        n = v + 0
        u = substr(v, length(v))
        if (u == "m") n *= 60
        else if (u == "h") n *= 3600
        else if (u == "d") n *= 86400
        return n
      }
      /^[ \t]*request_terminate_timeout[ \t]*=/ { sub(/^[^=]*=/, ""); r = secs($0) }
      /^[ \t]*php_(admin_)?value\[max_execution_time\][ \t]*=/ { sub(/^[^=]*=/, ""); m = secs($0) }
      END { if (r > 0) print r; else print m + 0 }' "${_f}" 2> /dev/null)"
    [[ "${_v}" =~ ^[0-9]+$ ]] && (( _v > _max )) && _max="${_v}"
  done
  (( _max <= 3600 )) || _max=3600
  echo "${_max}"
}

# The vhost names of every account, read once a run into _nmS (site) and
# _nmA (account) by prefix.
_NM_LOADED=""
_names_load() {
  local _h _n _x
  [[ -z "${_NM_LOADED}" ]] || return 0
  _NM_LOADED=1
  [[ -s "${_NAMES}" ]] || _names_build
  declare -gA _nmS=() _nmA=()
  while read -r _h _n _x; do
    [[ -n "${_nmS["${_h}"]}" ]] && continue
    _nmS["${_h}"]="${_n}"
    _nmA["${_h}"]="${_x}"
  done < <(cat "${_NAMES}" 2> /dev/null)
}

# One pass of the sweep (_sweep_run, below): clears each site due now, and
# sets _next to the time the first site not yet due will be. The flag
# folders are the ones the sites' requests read (_flag_dir), root's own
# directories only, read as those requests read them (_WIN_PL), at most
# _MAX_WIN_NAMES names a folder. A site's window counts for a start when it
# was opened from a second before the start was ready to the site's due
# time: a window opened later came after every request of the start had
# ended, the sweep's own for that start among them. A window of the sweep
# for an earlier start may count for a later one, since it hides any window
# opened before it; each site is still swept once per start. The sites due
# are taken by account in turn (each account's first, then each one's
# second, ...), at most _MAX_SWEEP a run; the rest wait for the next run,
# counted by account in _sweepLeft. Picking a site due starts no process:
# what was swept and the sites' names are read once.
_sweep_pass() {
  local _r _rs _d _scope _id _ws _a _s _t _due _seq _x
  local -a _cands=()
  local -A _swept=() _per=()
  _now2="$(date +%s)"
  _next=""
  _sweepLeft=()
  while read -r _r _d _scope _x; do
    [[ -n "${_scope}" ]] && _swept["${_r} ${_d} ${_scope}"]=1
  done < "${_SWEPT}"
  _names_load
  while read -r _r; do
    [[ "${_r}" =~ ^[0-9]+(\.[0-9]+)?$ ]] || continue
    _rs="${_r%%.*}"
    for _d in /var/tmp/fpm/valkey /var/tmp/fpm/valkey.*; do
      [[ -d "${_d}" ]] && [[ ! -L "${_d}" ]] && [[ "$(stat -c %u "${_d}" 2> /dev/null)" = "0" ]] || continue
      while read -r _scope _id _x; do
        if [[ "${_scope}" = "full" ]]; then
          _sweepFull["${_d}"]=1
          continue
        fi
        [[ "${_scope}" =~ ^[0-9a-f]{32}$ ]] || continue
        [[ "${_id}" =~ ^([0-9]{9,11})\.[0-9]{6}-[0-9a-f]{32}$ ]] || continue
        _ws="${BASH_REMATCH[1]}"
        (( _ws >= _rs - 1 )) || continue
        [[ -z "${_swept["${_r} ${_d} ${_scope}"]}" ]] || continue
        _s="${_nmS["${_scope}"]}"
        _a="${_nmA["${_scope}"]}"
        if [[ "${_d##*/}" == valkey.* ]]; then
          [[ "${_a}" = "${_d##*/valkey.}" ]] || _s=""
          _a="${_d##*/valkey.}"
        fi
        _s="${_s:-unknown}"
        _a="${_a:-unknown}"
        if [[ -z "${_lims["${_a}"]}" ]]; then
          _t=0
          [[ "${_a}" = "unknown" ]] || _t="$(_pool_limit "${_a}")"
          (( _t > 0 && _t <= _tmax )) || _t="${_tmax}"
          _lims["${_a}"]="${_t}"
        fi
        _t="${_lims["${_a}"]}"
        _due=$(( _rs + _t + 10 ))
        (( _ws < _due )) || continue
        if (( _now2 < _due )); then
          if [[ -z "${_next}" ]] || (( _due < _next )); then
            _next="${_due}"
          fi
          continue
        fi
        _per["${_a}"]=$(( ${_per["${_a}"]:-0} + 1 ))
        if (( _per["${_a}"] > _MAX_SWEEP )); then
          _sweepLeft["${_a}"]=$(( ${_sweepLeft["${_a}"]:-0} + 1 ))
          _sweepMore=1
          continue
        fi
        _cands+=("$(printf '%06d\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s' "${_per["${_a}"]}" "${_a}" \
          "${_r}" "${_d}" "${_scope}" "${_id}" "${_ws}" "${_s}" "${_t}")")
      done < <(perl -e "${_WIN_PL}" scan "${_d}" "${_MAX_WIN_NAMES}" 2> /dev/null)
    done
  done < "${_SWEEP}"
  (( ${#_cands[@]} > 0 )) || return 0
  while IFS=$'\t' read -r _seq _a _r _d _scope _id _ws _s _t; do
    _rs="${_r%%.*}"
    if (( _nSweep >= _MAX_SWEEP )); then
      _sweepLeft["${_a}"]=$(( ${_sweepLeft["${_a}"]:-0} + 1 ))
      _sweepMore=1
      continue
    fi
    _nSweep=$(( _nSweep + 1 ))
    if _open_window "${_scope}" "${_d}"; then
      printf '%s %s %s %s %s\n' "${_r}" "${_d}" "${_scope}" "${_now2}" \
        "$([[ "${_WIN_HOW}" = "opened" ]] && echo "${_WIN_ID}" || echo -)" >> "${_SWEPT}"
      _say "SWEEP prefix=${_scope}_ site=${_s} account=${_a} window=${_id} ${_WIN_HOW}=${_WIN_ID} folder=${_d}"
      _healLines+=("$(date) HEAL: ${_s} (account ${_a}, cache prefix ${_scope}_) had its outage window opened at $(date -d "@${_ws}" '+%F %T' 2> /dev/null), after the database start at $(date -d "@${_rs}" '+%F %T' 2> /dev/null): cleared once more, now that every request running at that start has ended (its pools allow ${_t} s)")
      _healItems+=("  ${_s} (account ${_a}): cleared once more after the database start at $(date -d "@${_rs}" '+%F %T' 2> /dev/null)")
    else
      printf '%s %s %s %s -\n' "${_r}" "${_d}" "${_scope}" "${_now2}" >> "${_SWEPT}"
      _say "SWEEP failed prefix=${_scope}_ site=${_s} folder=${_d}"
      _healLines+=("$(date) HEAL: ${_s} (account ${_a}, cache prefix ${_scope}_) was due to be cleared once more after the database start at $(date -d "@${_rs}" '+%F %T' 2> /dev/null), but its outage window could not be opened in ${_d}")
      _healItems+=("  ${_s} (account ${_a}): due to be cleared once more after the database start, but its outage window could not be opened")
    fi
  done < <(printf '%s\n' "${_cands[@]}" | LC_ALL=C awk -F'\t' -v c=2 -v off="$(( _now2 / 60 ))" "${_TURN_AWK}" \
    | LC_ALL=C sort -s -t$'\t' -k2,2n -k1,1n | cut -f2-)
}

# The sweep. After a database start, once every request that was running
# when it began has ended, each site whose window was opened since the start
# is cleared once more: such a window was opened by a request that ran across
# the start, as it ended (global-container-d8.php), by a request that
# refused a container with no modules, or by a heal of this check, and
# requests that read the site's bad entries before that window was recovered
# may have written entries built from them after it. A site's time is the
# start plus the longest request its account's pools allow (all pools' for a
# site of no known account) plus ten seconds; each site is cleared once per
# start, and a start is kept until the time of its slowest pools has passed
# (and while sites due were left for the next run). With "wait", a site due
# before 50 seconds into the run is waited for, so the run ends before the
# next minute's starts.
_sweep_run() {
  local _now2 _next _tmax _r _rs _nSweep=0 _sweepMore="" _a _d _today
  local -A _lims=() _sweepLeft=() _sweepFull=()
  [[ -s "${_SWEEP}" ]] || return 0
  touch "${_SWEPT}"
  chmod 0600 "${_SWEPT}" 2> /dev/null
  _tmax="$(_pool_limit "")"
  (( _tmax > 0 )) || _tmax=180
  _sweep_pass
  if [[ "$1" = "wait" ]] && [[ -n "${_next}" ]] && (( _next - _now2 <= 50 - SECONDS )); then
    _say "SWEEP waits $(( _next - _now2 ))s"
    (( _next > _now2 )) && sleep "$(( _next - _now2 ))"
    _sweep_pass
  fi
  [[ -z "${_sweepMore}" ]] || _say "SWEEP more sites due: left for the next run"
  for _a in "${!_sweepLeft[@]}"; do
    _healLines+=("$(date) HEAL: ${_sweepLeft["${_a}"]} more sites of account ${_a} are due to be cleared once more after a database start: left for the next run (at most ${_MAX_SWEEP} a run, taken by account in turn)")
  done
  # a folder that lists more names than the sweep looks at, once a day
  _today="$(date +%F)"
  touch "${_pthDat}/sweep.full"
  for _d in "${!_sweepFull[@]}"; do
    grep -qxF "${_today} ${_d}" "${_pthDat}/sweep.full" && continue
    echo "${_today} ${_d}" >> "${_pthDat}/sweep.full"
    echo "$(date) INFO: ${_d} lists more than ${_MAX_WIN_NAMES} names; the sweep looked only at the first ${_MAX_WIN_NAMES}" >> "${_pthOml}"
  done
  grep "^${_today} " "${_pthDat}/sweep.full" > "${_pthDat}/sweep.full.new" 2> /dev/null
  mv -f "${_pthDat}/sweep.full.new" "${_pthDat}/sweep.full"
  chmod 0600 "${_pthDat}/sweep.full" 2> /dev/null
  : > "${_SWEEP}.new"
  while read -r _r; do
    [[ "${_r}" =~ ^[0-9]+(\.[0-9]+)?$ ]] || continue
    _rs="${_r%%.*}"
    if { (( _now2 < _rs + _tmax + 10 )) || [[ -n "${_sweepMore}" ]]; } && (( _now2 - _rs < 86400 )); then
      echo "${_r}" >> "${_SWEEP}.new"
    fi
  done < "${_SWEEP}"
  mv -f "${_SWEEP}.new" "${_SWEEP}"
  chmod 0600 "${_SWEEP}" 2> /dev/null
  awk -v k="$(( _now2 - 86400 ))" '$4 >= k' "${_SWEPT}" > "${_SWEPT}.new" \
    && mv -f "${_SWEPT}.new" "${_SWEPT}"
}

_heal_mail_body() {
  echo "BOA cleared the Drupal cache of these sites of ${_hName} in Valkey, so"
  echo "each one's next request compiles its service container again:"
  echo
  cat "${_HEAL_PEND}"
  echo
  echo "Why: a Drupal 8+ request whose kernel read its module list while the"
  echo "database did not answer (a database restart, the first seconds after a"
  echo "boot) compiles a service container with no modules, and when the"
  echo "database answers again before that compile ends, the container is saved."
  echo "Every later request of the site loads it and fails (500, or 404 on every"
  echo "page), and what those requests cache under it keeps the site failing even"
  echo "after a full container replaces it. BOA's settings no longer save such a"
  echo "container; this check heals one saved anyway, and after each database"
  echo "start it also clears the sites whose container or entity types were"
  echo "written within ten seconds of the database being ready (a healthy site"
  echo "only rebuilds its caches). Once every request that was running at that"
  echo "start has ended, each site whose outage window was opened since the start"
  echo "is cleared once more: a request that read what was cached before that"
  echo "window was recovered may have written what it built from it after."
  echo
  echo "Nothing else was changed: no service was restarted and no other site's"
  echo "cache was touched. A site listed as found again within an hour of its"
  echo "heal was not healed again: look at its database and its own code. Each"
  echo "site's line is also in ${_pthOml}."
}

# The heal's lines and its mail: every heal not mailed yet, at the MINI and
# ALL levels, held back by a fresh boot, a BOA pass or the cooldown, and
# tried again at the next check. The level is the one this run started with:
# the grace check turns it off for the rest of a run it holds.
_heal_finish() {
  local _l _nHeal
  touch "${_HEALED}" "${_HEAL_PEND}"
  chmod 0600 "${_HEALED}" "${_HEAL_PEND}" 2> /dev/null
  for _l in "${_healLines[@]}"; do
    echo "${_l}" >> "${_pthOml}"
  done
  if [[ "${#_healItems[@]}" -gt 0 ]]; then
    printf '%s\n' "${_healItems[@]}" >> "${_HEAL_PEND}"
    tail -n 200 "${_HEAL_PEND}" > "${_HEAL_PEND}.new" && mv -f "${_HEAL_PEND}.new" "${_HEAL_PEND}"
  fi
  awk -v k="$(( $(date +%s) - 86400 ))" '$3 >= k' "${_HEALED}" > "${_HEALED}.new" \
    && mv -f "${_HEALED}.new" "${_HEALED}"
  _healMailed="NO"
  if [[ -s "${_HEAL_PEND}" ]]; then
    _INCIDENT_REPORT="${_IR0}"
    _mail_way container-heal
    case "${_MAIL_WAY}" in
      held)
        _healMailed="HELD"
        ;;
      off)
        : > "${_HEAL_PEND}"
        ;;
      send)
        _hName="$(tr -d '\n' 2> /dev/null < /etc/hostname)"
        [[ -n "${_hName}" ]] || _hName="$(hostname -f 2> /dev/null)"
        _nHeal="$(wc -l < "${_HEAL_PEND}")"
        echo "Sending Incident Report Email on $(date)" >> "${_pthOml}"
        if _heal_mail_body | s-nail -s "Incident Report: Drupal site cache healed on ${_nHeal} site(s) on ${_hName} at $(date)" ${_MY_EMAIL}; then
          _healMailed="YES"
          : > "${_HEAL_PEND}"
        else
          _healMailed="FAILED"
          echo "$(date) INFO: the heal alert mail failed; the next check tries again" >> "${_pthOml}"
        fi
        ;;
    esac
  fi
}

# Every run relays the notes the sites' requests left, and those they leave
# while it runs.
_relay_notes
_relay_keep

# Between the full checks a kept sweep runs alone.
_healLines=()
_healItems=()
if [[ "${_LIGHT}" = "YES" ]]; then
  _sweep_run wait
  _heal_finish
  _relay_end
  _relay_notes
  [[ "${#_healLines[@]}" -eq 0 ]] || echo >> "${_pthOml}"
  _say "DONE sweep healed=${#_healLines[@]} healmail=${_healMailed}"
  exit 0
fi

# A database start whose check could not read Valkey is checked again each
# minute (a read can fail for a moment, as the server starts or is busy),
# and seen all the same once it was ready ten minutes ago, so a box this
# check cannot read runs a check every ten minutes after that, as before the
# start path: its writes cannot be read, so they get no heal (its sweep is
# kept). Sites kept from its first check for a heal are named, once.
_start_seen_unread() {
  local _n
  [[ -n "${_myReady}" ]] || return 0
  awk -v r="${_myReady}" -v n="$(date +%s)" 'BEGIN { exit !(n - r < 600) }' && return 0
  echo "${_myStart}" > "${_MY_SEEN}"
  if [[ -s "${_HEAL_CARRY}" ]]; then
    _n=$(( $(wc -l < "${_HEAL_CARRY}") - 1 ))
    (( _n > 0 )) && echo "$(date) HEAL: ${_n} sites kept for a heal after the database start are not healed: Valkey could not be read" >> "${_pthOml}"
  fi
  rm -f "${_HEAL_CARRY}"
}

# A scan or read Valkey did not answer leaves the state as it was: a missing
# answer is no evidence. It is said once a day in the incident log, so a box
# the check cannot read never looks like a box with nothing to report.
_unread() {
  local _today
  _say "NOREAD $1"
  _today="$(date +%F)"
  if [[ "$(cat "${_UNREAD}" 2> /dev/null)" != "${_today}" ]]; then
    echo "${_today}" > "${_UNREAD}"
    echo "$(date) INFO: container_guard could not read Valkey ($1); no site was judged" >> "${_pthOml}"
  fi
  _start_seen_unread
  exit 0
}

# The keys read, in one order for the reads and the judgement: a container
# (C) or a bin's stamp (S), each under a prefix of letters, digits and
# underscores only, as the Redis module writes them (the pattern also meets
# other bins' entries whose id holds ":container:"). A key holding a single
# quote or a backslash is left out: it is sent single-quoted, which escapes
# nothing (container keys carry PHP-serialized paths, so double quotes are
# common and need no escape). Octal escapes only: the box's awk is mawk.
_KEYS_AWK='
function kind(k,   i) {
  i = index(k, ":container:")
  if (i < 2 || substr(k, 1, i - 1) !~ /^[A-Za-z0-9_]+$/) return ""
  if (index(k, "\047") || index(k, "\\")) return ""
  if (substr(k, i) == ":container:_redis_last_delete_all") return "S"
  if (substr(k, i, 29) == ":container:service_container:") return "C"
  return ""
}'

# One read per key, sent down one connection: HGET created for a container,
# GET for a stamp. In CSV each reply is one line whatever it holds (a value
# with a newline is escaped, a missing key is NULL, an error reads ERROR,...),
# cut to 80 characters, since no timestamp is longer, so the reply file and
# the judgement stay small whatever a key holds. Reads that fail come back as
# fewer lines (a lost connection writes to stderr and still exits 0) or as
# errors from the server itself (no password, loading, no free client):
# either way nothing is judged. A WRONGTYPE error belongs to one key and only
# that key is left out. Each database's keys and replies are added to the
# run's, in one order, and each container's database, key and time to the
# list the heal below reads.
: > "${_KEYS}"
: > "${_REPL}"
: > "${_CONT}"
for _vkDb in ${_VK_DBS}; do
  if ! timeout 300 "${_VK[@]}" -n "${_vkDb}" --scan --pattern '*:container:*' --count 1000 > "${_KEYS}.db" 2> /dev/null; then
    _unread "the scan failed"
  fi
  LC_ALL=C awk "${_KEYS_AWK}"'
    { t = kind($0) }
    t == "C" { print "HGET \047" $0 "\047 created" }
    t == "S" { print "GET \047" $0 "\047" }' "${_KEYS}.db" > "${_CMDS}"
  if [[ -s "${_CMDS}" ]]; then
    timeout 300 "${_VK[@]}" -n "${_vkDb}" --csv 2> /dev/null < "${_CMDS}" | cut -c1-80 > "${_REPL}.db"
    _rd=("${PIPESTATUS[@]}")
    if [[ "${_rd[0]}" -ne 0 ]] || [[ "${_rd[1]}" -ne 0 ]]; then
      _unread "the reads ended with status ${_rd[0]}"
    fi
    _nRepl=$(( $(wc -l < "${_REPL}.db") ))
    _nCmds=$(( $(wc -l < "${_CMDS}") ))
    if [[ "${_nRepl}" -ne "${_nCmds}" ]]; then
      _unread "${_nRepl} replies to ${_nCmds} reads"
    fi
    if grep '^ERROR,' "${_REPL}.db" | grep -qv '^ERROR,"WRONGTYPE '; then
      _unread "the server answered $(grep '^ERROR,' "${_REPL}.db" | grep -v '^ERROR,"WRONGTYPE ' | head -n 1 | tr -cd '[:print:]' | cut -c1-60)"
    fi
    cat "${_REPL}.db" >> "${_REPL}"
    LC_ALL=C awk -v db="${_vkDb}" -v rf="${_REPL}.db" "${_KEYS_AWK}"'
      { t = kind($0) }
      t == "" { next }
      { if ((getline v < rf) <= 0) v = "" }
      t == "C" && index($0, "\t") == 0 && v ~ /^"[0-9]+(\.[0-9]+)?"$/ { print db "\t" $0 "\t" substr(v, 2, length(v) - 2) }' \
      "${_KEYS}.db" >> "${_CONT}"
  fi
  cat "${_KEYS}.db" >> "${_KEYS}"
done

_names_build

_NOW="$(date +%s)"
touch "${_STATE}" "${_SEEN}" "${_FOUND}"
chmod 0600 "${_STATE}" "${_SEEN}" "${_FOUND}" 2> /dev/null

# The judgement, per prefix with a stamp: the newest container time (C), the
# stamp (S), and from the last check its C and S, the thrown-away row (n),
# the rebuilt row (m), when the watch began (f, 0 for none) and when n last
# grew (lg). A check where both moved grows n when S is the newer and m when
# C is, and keeps the other row: a check can land inside one request, between
# its wipe and its rebuild or between a rebuild and the next wipe, and a
# site fixed since shows C the newer once. S the newer with nothing moved
# keeps n (nobody visited) and ends m; C the newer with nothing moved ends
# both. n ends when it has not grown for _ROW_GAP seconds. A prefix is
# thrown away while n is at _ROW and S the newer, and rebuilt at a check
# that grows m to _ROW_REBUILT or past it. State lines: S prefix C S n first
# last site account m. Report lines: R (thrown away), B (rebuilt) or W
# (watched) prefix rows first site account.
_out="$(LC_ALL=C awk -v now="${_NOW}" -v row="${_ROW}" -v rowb="${_ROW_REBUILT}" \
  -v gap="${_ROW_GAP}" -v nf="${_NAMES}" -v sf="${_STATE}" -v rf="${_REPL}" "${_KEYS_AWK}"'
function num(v) {
  if (v !~ /^"[0-9]+(\.[0-9]+)?"$/) return ""
  return substr(v, 2, length(v) - 2)
}
BEGIN {
  while ((getline l < nf) > 0) {
    split(l, w, " ")
    if (w[1] != "" && !(w[1] in nm)) { nm[w[1]] = w[2]; na[w[1]] = w[3] }
  }
  close(nf)
  while ((getline l < sf) > 0) {
    split(l, w, " ")
    if (w[1] == "") continue
    pc[w[1]] = w[2]; ps[w[1]] = w[3]; pn[w[1]] = w[4]; pf[w[1]] = w[5]; pl[w[1]] = w[6]; pm[w[1]] = w[9]
  }
  close(sf)
}
{
  t = kind($0)
  if (t == "") next
  if ((getline v < rf) <= 0) v = ""
  v = num(v)
  k = $0
  p = substr(k, 1, index(k, ":container:") - 1)
  if (t == "S") { if (v != "") st[p] = v; next }
  if (v == "") next
  if (!(p in cc) || v + 0 > cc[p] + 0) {
    cc[p] = v
    s = ""; a = ""
    if (match(k, /\/sites\/[A-Za-z0-9][A-Za-z0-9._-]*\/services\.yml/)) s = substr(k, RSTART + 7, RLENGTH - 20)
    if (s == "default" || s == "all") s = ""
    if (s == "" && match(k, /[:.]sites\/[A-Za-z0-9][A-Za-z0-9._-]*:/)) s = substr(k, RSTART + 7, RLENGTH - 8)
    if (s == "default" || s == "all") s = ""
    if (match(k, /\/data\/disk\/[A-Za-z0-9._-]+\//)) a = substr(k, RSTART + 11, RLENGTH - 12)
    site[p] = s; acct[p] = a
  }
}
END {
  for (p in cc) {
    if (!(p in st)) continue
    s = site[p]; a = acct[p]
    h = substr(p, 1, 32)
    if (s == "" && (h in nm)) s = nm[h]
    if (a == "" && (h in na)) a = na[h]
    if (s == "") s = "-"
    if (a == "") a = "-"
    c = cc[p]; d = st[p]
    x = (d + 0 > c + 0)
    had = (p in pc)
    moved = (had && pc[p] != c && ps[p] != d)
    if (had) { n = pn[p] + 0; m = pm[p] + 0; f = pf[p] + 0; lg = pl[p] + 0 }
    else { n = 0; m = 0; f = 0; lg = 0 }
    if (n > 0 && now - lg > gap) { n = 0; if (m == 0) f = 0 }
    if (moved) {
      if (x) { n++; lg = now }
      else m++
    }
    else if (x) m = 0
    else { n = 0; m = 0 }
    if (n == 0 && m == 0 && !x) f = 0
    else if (f == 0) f = now
    printf "S %s %s %s %d %.0f %.0f %s %s %d\n", p, c, d, n, f, lg, s, a, m
    if (x && n >= row) printf "R %s %d %.0f %s %s\n", p, n, f, s, a
    else if (moved && !x && m >= rowb) printf "B %s %d %.0f %s %s\n", p, m, f, s, a
    else if (f > 0) printf "W %s %d/%d %.0f %s %s\n", p, n, m, f, s, a
  }
}' "${_KEYS}")"
_awkRc=$?
if [[ "${_awkRc}" -ne 0 ]]; then
  _say "READERFAIL rc=${_awkRc}"
  _start_seen_unread
  exit 0
fi

grep '^S ' <<< "${_out}" | cut -d' ' -f2- > "${_STATE}.new"
mv -f "${_STATE}.new" "${_STATE}"
chmod 0600 "${_STATE}" 2> /dev/null

_today="$(date +%F)"
_nNow=0
_newLines=()
_more=0
while read -r _t _p _n _f _s _a; do
  [[ -n "${_p}" ]] || continue
  _since="$(date -d "@${_f}" '+%F %H:%M' 2> /dev/null)"
  case "${_t}" in
    W)
      _say "WATCH prefix=${_p} site=${_s} account=${_a} rows=${_n}"
      continue
      ;;
    R)
      _say "FAULTY prefix=${_p} site=${_s} account=${_a} kind=thrown-away row=${_n} since=${_since}"
      _what="wrote Drupal's service container and threw it away again at ${_n} checks since ${_since:-unknown}: its own code invalidates the container while it serves requests, so each request pays for a full container build"
      _item="  ${_s} (account ${_a}): since ${_since:-unknown}, thrown away after it was written at ${_n} checks"
      ;;
    B)
      _say "FAULTY prefix=${_p} site=${_s} account=${_a} kind=rebuilt row=${_n} since=${_since}"
      _what="threw Drupal's service container away and compiled it again at ${_n} checks since ${_since:-unknown}, with no quiet check between them: something rebuilds the container while the site serves requests (its own code on every request, or all caches cleared again and again from its admin pages), so requests pay for full container builds"
      _item="  ${_s} (account ${_a}): since ${_since:-unknown}, rebuilt at ${_n} checks with no quiet check between them"
      ;;
    *) continue ;;
  esac
  _nNow=$(( _nNow + 1 ))
  # the day's list for the mail: each site once, as first found that day
  if ! grep -q "^${_today}"$'\t'"${_p}"$'\t' "${_FOUND}"; then
    printf '%s\t%s\t%s\n' "${_today}" "${_p}" "${_item}" >> "${_FOUND}"
  fi
  # one log line a day per site; a site past the cap is named by a later check
  grep -qxF "${_today} ${_p}" "${_SEEN}" && continue
  if [[ "${#_newLines[@]}" -lt "${_MAX_SITES}" ]]; then
    echo "${_today} ${_p}" >> "${_SEEN}"
    _newLines+=("$(date) CONTAINER: ${_s} (account ${_a}, cache prefix ${_p}) ${_what}")
  else
    _more=$(( _more + 1 ))
  fi
done <<< "$(grep '^[RBW] ' <<< "${_out}" | sort -k5,5 -k2,2)"

for _l in "${_newLines[@]}"; do
  echo "${_l}" >> "${_pthOml}"
done
if [[ "${_more}" -gt 0 ]]; then
  echo "$(date) CONTAINER: and ${_more} more sites found by this check, not listed one by one (at most ${_MAX_SITES} a check)" >> "${_pthOml}"
fi

# keep a week of daily records
_keep="$(date -d '7 days ago' +%F 2> /dev/null)"
if [[ -n "${_keep}" ]] && [[ -s "${_SEEN}" ]]; then
  awk -v k="${_keep}" '$1 >= k' "${_SEEN}" > "${_SEEN}.new" \
    && mv -f "${_SEEN}.new" "${_SEEN}"
fi
if [[ -n "${_keep}" ]] && [[ -s "${_FOUND}" ]]; then
  awk -F'\t' -v k="${_keep}" '$1 >= k' "${_FOUND}" > "${_FOUND}.new" \
    && mv -f "${_FOUND}.new" "${_FOUND}"
fi

# The mail's list: every site found today so far and every site found since
# the last mail that went out (a "-" line marks each one), each once by its
# name and account (a migrated site can be found under its old and new
# prefixes); a site with no name is kept apart by its prefix.
_found=()
while IFS= read -r _l; do
  _found+=("${_l}")
done < <(awk -F'\t' -v d="${_today}" '
FNR == NR { if ($2 == "-") last = FNR; next }
$2 == "-" { next }
FNR > last || $1 == d {
  k = $3; sub(/:.*/, "", k)
  if (k ~ /^  - \(/) k = k " " $2
  if (!(k in s)) { s[k] = 1; print $3 }
}' "${_FOUND}" "${_FOUND}" 2> /dev/null)
_nFound=${#_found[@]}
_moreMail=0
if [[ "${_nFound}" -gt "${_MAX_SITES}" ]]; then
  _moreMail=$(( _nFound - _MAX_SITES ))
  _found=("${_found[@]:0:${_MAX_SITES}}")
fi

_mail_body() {
  echo "Drupal's service container is compiled again and again on these sites of"
  echo "${_hName}, request after request. Each such request pays for a full"
  echo "container build: on one observed store about 0.9 seconds a request, for"
  echo "days, with nothing else showing it."
  echo
  printf '%s\n' "${_found[@]}"
  [[ "${_moreMail}" -gt 0 ]] && echo "  and ${_moreMail} more, not listed here"
  echo
  echo "How it was seen: BOA keeps each Drupal 8+ site's compiled container in"
  echo "Valkey, and the Redis module stamps the container cache each time a"
  echo "site throws its container away. At the checks counted, about ten minutes"
  echo "apart, the site's container and that stamp had both been written again"
  echo "since the check before. \"Thrown away\": the stamp was the newer, so the"
  echo "site's code calls the kernel's invalidateContainer() while it serves"
  echo "requests and the next request compiles the container again. \"Rebuilt\":"
  echo "the container was the newer at six checks with no quiet check between"
  echo "them, so the container is thrown away and compiled again inside the site's"
  echo "requests: by its code on every request, or by someone clearing all caches"
  echo "from its admin pages again and again. A cache rebuild (drush cr, Flush all"
  echo "caches), a Verify, a Migrate or a Valkey restart, done once, never looks"
  echo "like this, and none of them fixes it. A site found since the last mail is"
  echo "listed here too, with the time it was first counted."
  echo
  echo "What to look for in the site's code: calls of invalidateContainer(),"
  echo "rebuildContainer() or drupal_flush_all_caches() that ordinary requests"
  echo "reach, most often in an event subscriber (kernel.request, kernel.terminate)"
  echo "of a custom module or of a local patch to a contributed one; and code that"
  echo "runs while the container is compiled (getSubscribedEvents(), a service"
  echo "provider) and reads another service, which fails there and can send a"
  echo "module down such a path."
  echo
  echo "This is a report only: BOA changed nothing on these sites. Each site's"
  echo "line is also in ${_pthOml}."
}

# The mail: once a day at most, the list above. A held one is tried again
# at the next check; a failed one waits for the next day and leaves its
# sites listed for it.
_mailed="NO"
if [[ "${_nFound}" -gt 0 ]] && [[ "$(cat "${_MAILED}" 2> /dev/null)" != "${_today}" ]]; then
  _mail_way
  case "${_MAIL_WAY}" in
    held)
      _mailed="HELD"
      if [[ "${#_newLines[@]}" -gt 0 ]]; then
        echo "$(date) INFO: alert for ${_nFound} site(s) held back (a fresh boot, a BOA pass or the cooldown); the next check tries again" >> "${_pthOml}"
      fi
      ;;
    off)
      echo "${_today}" > "${_MAILED}"
      printf '%s\t-\tSENT\n' "${_today}" >> "${_FOUND}"
      ;;
    send)
      _hName="$(tr -d '\n' 2> /dev/null < /etc/hostname)"
      [[ -n "${_hName}" ]] || _hName="$(hostname -f 2> /dev/null)"
      echo "${_today}" > "${_MAILED}"
      echo "Sending Incident Report Email on $(date)" >> "${_pthOml}"
      if _mail_body | s-nail -s "Incident Report: Drupal container rebuilt on every request on ${_nFound} site(s) on ${_hName} at $(date)" ${_MY_EMAIL}; then
        _mailed="YES"
        printf '%s\t-\tSENT\n' "${_today}" >> "${_FOUND}"
      else
        _mailed="FAILED"
        echo "$(date) INFO: the alert mail for ${_nFound} site(s) failed; the next day's check tries again" >> "${_pthOml}"
      fi
      ;;
  esac
fi
# A PHP with phpredis, for the reader.
_reader_bin() {
  local _p
  for _p in /opt/php84/bin/php /opt/php83/bin/php /opt/php85/bin/php /opt/php86/bin/php \
    /opt/php82/bin/php /opt/php81/bin/php /opt/php74/bin/php; do
    if [[ -x "${_p}" ]] && "${_p}" -r 'exit(class_exists("Redis") ? 0 : 1);' > /dev/null 2>&1; then
      echo "${_p}"
      return 0
    fi
  done
  return 1
}

# The reader: one line in ("<db> TAB <key>"), one out ("<db> TAB <key> TAB
# <created> TAB <verdict>"): E has no modules, F has some, U was not read.
# It matches the module list's parameter in the stored definition (inflated
# when stored compressed) and never unserializes it. PHP gets the code on its
# command line and the password by the environment, as valkey-cli does: where
# AppArmor is enforced its profile opens neither this folder nor root's home.
IFS= read -r -d '' _READER <<'PHPEOF'
$pass = trim((string) getenv('REDISCLI_AUTH'));
$r = new Redis();
try {
  $ok = file_exists('/run/valkey/valkey.sock') ? $r->connect('/run/valkey/valkey.sock') : $r->connect('127.0.0.1', 6379, 2.0);
  if (!$ok || ($pass !== '' && !$r->auth($pass))) {
    exit(2);
  }
}
catch (Exception $e) {
  exit(2);
}
$cur = -1;
while (($l = fgets(STDIN)) !== FALSE) {
  $t = explode("\t", rtrim($l, "\n"), 2);
  if (count($t) !== 2 || !ctype_digit($t[0])) {
    continue;
  }
  $db = (int) $t[0];
  $key = $t[1];
  $v = 'U';
  $c = '';
  try {
    if ($db !== $cur) {
      if (!$r->select($db)) {
        exit(2);
      }
      $cur = $db;
    }
    $len = (int) $r->hStrLen($key, 'data');
    $h = ($len > 0 && $len <= 67108864) ? $r->hMGet($key, array('created', 'data', 'gz')) : $r->hMGet($key, array('created'));
    if (is_array($h)) {
      $c = preg_replace('/[^0-9.]/', '', (string) $h['created']);
      if (isset($h['data']) && is_string($h['data'])) {
        $d = !empty($h['gz']) ? @gzuncompress($h['data'], 268435456) : $h['data'];
        if (is_string($d) && preg_match('/s:17:"container\.modules";a:([0-9]+):\{/', $d, $m)) {
          $v = ($m[1] === '0') ? 'E' : 'F';
        }
      }
    }
  }
  catch (Exception $e) {
    exit(2);
  }
  echo $db, "\t", $key, "\t", $c, "\t", $v, "\n";
}
PHPEOF

# Containers the reader did not read are read again at the next check. It is
# said once a day, as a Valkey that cannot be read is: until then no site
# whose container has no modules is found among them.
_reader_short() {
  local _today
  _say "READER $1"
  _today="$(date +%F)"
  if [[ "$(cat "${_UNREAD}.php" 2> /dev/null)" != "${_today}" ]]; then
    echo "${_today}" > "${_UNREAD}.php"
    echo "$(date) INFO: container_guard could not read new containers ($1); a site whose container has no modules is not found among them until it can" >> "${_pthOml}"
  fi
}

_now="$(date +%s)"
touch "${_CONT_STATE}" "${_HEALED}" "${_HEAL_PEND}"
chmod 0600 "${_CONT_STATE}" "${_HEALED}" "${_HEAL_PEND}" 2> /dev/null

# After a database start: every site's entity types, by database, key and
# time.
: > "${_ENT}"
if [[ -n "${_myReady}" ]]; then
  for _vkDb in ${_VK_DBS}; do
    timeout 300 "${_VK[@]}" -n "${_vkDb}" --scan --pattern '*:discovery:entity_type' --count 1000 2> /dev/null \
      | LC_ALL=C grep -E '^[A-Za-z0-9_]+:discovery:entity_type$' > "${_ENT}.k"
    [[ -s "${_ENT}.k" ]] || continue
    sed "s/.*/HGET '&' created/" "${_ENT}.k" \
      | timeout 300 "${_VK[@]}" -n "${_vkDb}" --csv 2> /dev/null | cut -c1-80 > "${_ENT}.r"
    [[ "$(wc -l < "${_ENT}.k")" -eq "$(wc -l < "${_ENT}.r")" ]] || continue
    LC_ALL=C awk -v db="${_vkDb}" 'FNR == NR { k[FNR] = $0; next }
      $0 ~ /^"[0-9]+(\.[0-9]+)?"$/ { print db "\t" k[FNR] "\t" substr($0, 2, length($0) - 2) }' \
      "${_ENT}.k" "${_ENT}.r" >> "${_ENT}"
  done
fi

# The containers not read at their present time (new keys, keys written
# again), read now; one the reader did not reach is read at the next check.
# The last check's list is loaded first, never read as the first of two input
# files: an empty one would take this check's list for itself.
LC_ALL=C awk -F'\t' -v sf="${_CONT_STATE}" '
  BEGIN { while ((getline l < sf) > 0) { n = split(l, w, "\t"); if (n == 4) seen[w[1] "\t" w[2]] = w[3] } }
  !(($1 "\t" $2) in seen) || seen[$1 "\t" $2] != $3' "${_CONT}" > "${_CONT}.new"
: > "${_CONT}.read"
if [[ -s "${_CONT}.new" ]]; then
  _rBin="$(_reader_bin)"
  if [[ -n "${_rBin}" ]]; then
    cut -f1,2 "${_CONT}.new" \
      | timeout 600 "${_rBin}" -d memory_limit=1024M -d display_errors=0 -r "${_READER}" > "${_CONT}.read" 2> /dev/null
    _rRc=$?
    _rNew="$(wc -l < "${_CONT}.new" | tr -d ' ')"
    _rGot="$(wc -l < "${_CONT}.read" | tr -d ' ')"
    if [[ "${_rRc}" -ne 0 ]] || (( _rGot < _rNew )); then
      _reader_short "PHP ended with ${_rRc}, ${_rGot} of ${_rNew} read"
    fi
  else
    _reader_short "no PHP with phpredis here"
  fi
fi
# Each container of this check, with the time and verdict of its last read.
LC_ALL=C awk -F'\t' -v rf="${_CONT}.read" -v sf="${_CONT_STATE}" '
  BEGIN {
    while ((getline l < rf) > 0) { n = split(l, w, "\t"); if (n == 4) rd[w[1] "\t" w[2]] = w[3] "\t" w[4] }
    while ((getline l < sf) > 0) { n = split(l, w, "\t"); if (n == 4) old[w[1] "\t" w[2]] = w[3] "\t" w[4] }
  }
  { k = $1 "\t" $2; if (k in rd) print k "\t" rd[k]; else if (k in old) print k "\t" old[k] }' \
  "${_CONT}" > "${_CONT_STATE}.new"
mv -f "${_CONT_STATE}.new" "${_CONT_STATE}"
chmod 0600 "${_CONT_STATE}" 2> /dev/null

# The sites to heal: R, a container or entity types written from a second
# before the database was ready (its log line trails the socket by
# milliseconds) to ten seconds after, for this start and any start before it
# no check saw; E, a container there now whose last read found no modules (1
# when read at this check, 0 when it was read before). Each site once a
# check, R first. A start's writes are read at its first check; those past
# that check's cap are kept in heal.carry, each named in the incident log,
# and the next checks heal them from there (they run within the minute: the
# start is seen only when none is left; a later start reads its writes
# afresh). E stays there for the next check. Each kind's heals are taken by
# account in turn (each account's first, then each one's second, ...), at
# most _MAX_HEAL_R and _MAX_HEAL_E a check, so no account's sites hold back
# another's; the rest are counted by account in the incident log.
# A carry of an earlier start no check saw to its end (a start came before
# its sites were all healed) is healed with the new start's writes.
_carry=""
_carryOld=""
if [[ -z "${_myStart}" ]]; then
  rm -f "${_HEAL_CARRY}"
elif [[ "$(head -n 1 "${_HEAL_CARRY}" 2> /dev/null)" = "start ${_myStart}" ]]; then
  _carry=1
elif [[ -s "${_HEAL_CARRY}" ]]; then
  _carryOld=1
fi
{
  if [[ -n "${_myReady}" ]] && [[ -n "${_carry}" ]]; then
    tail -n +2 "${_HEAL_CARRY}"
  elif [[ -n "${_myReady}" ]]; then
    cat "${_CONT}" "${_ENT}" | LC_ALL=C awk -F'\t' -v rl="${_myEarlier} ${_myReady}" '
      BEGIN { n = split(rl, rs, " ") }
      { for (i = 1; i <= n; i++) if ($3 + 0 >= rs[i] - 1 && $3 + 0 <= rs[i] + 10) {
          print "R\t" $1 "\t" $2 "\t" $3 "\t1\t" rs[i]; break } }'
    [[ -z "${_carryOld}" ]] || tail -n +2 "${_HEAL_CARRY}"
  fi
  LC_ALL=C awk -F'\t' -v rf="${_CONT}.read" '
    BEGIN { while ((getline l < rf) > 0) { n = split(l, w, "\t"); if (n == 4) nw[w[1] "\t" w[2]] = 1 } }
    $4 == "E" { print "E\t" $1 "\t" $2 "\t" $3 "\t" ((($1 "\t" $2) in nw) ? 1 : 0) "\t-" }' "${_CONT_STATE}"
} > "${_pthDat}/.cand.raw"

# The names and the last heals, read once.
_names_load
declare -A _hl=() _hlf=()
while read -r _h _x _n _f; do
  [[ "${_n}" =~ ^[0-9]+$ ]] || continue
  _hl["${_h} ${_x}"]="${_n}"
  _hlf["${_h} ${_x}"]="${_f}"
done < <(cat "${_HEALED}" 2> /dev/null)

# Each candidate's site, account and flag folder, and its turn among its
# account's of its kind. A candidate the heal below passes over (a start's
# write of a site healed since, an empty container within an hour of its
# heal) takes no turn; one said again takes turn 0. Where each account has
# its own database, the site is named only when it is one of that account's:
# a key can name any prefix.
declare -A _cDone=() _cSeq=()
while IFS=$'\t' read -r _kind _db _key _at _new _rr; do
  [[ "${_kind}" = "R" ]] || [[ "${_kind}" = "E" ]] || continue
  _p="${_key%%:*}"
  [[ "${_p}" =~ ^([0-9a-f]{32})_ ]] || continue
  _scope="${BASH_REMATCH[1]}"
  [[ -z "${_cDone["${_db}:${_scope}"]}" ]] || continue
  _cDone["${_db}:${_scope}"]=1
  _flag_dir "${_db}"
  _fdRc=$?
  (( _fdRc == 1 )) && continue
  _s="${_nmS["${_scope}"]}"
  _a="${_nmA["${_scope}"]}"
  if [[ -n "${_FD_ACCT}" ]] && [[ "${_a}" != "${_FD_ACCT}" ]]; then
    _s=""
    _a="${_FD_ACCT}"
  fi
  if [[ -z "${_s}" ]] && [[ "${_key}" =~ sites/([A-Za-z0-9][A-Za-z0-9._-]*)[:/] ]]; then
    _s="${BASH_REMATCH[1]}"
    if [[ -n "${_FD_ACCT}" ]] \
      && [[ ! -f "/data/disk/${_FD_ACCT}/config/server_master/nginx/vhost.d/${_s}" ]]; then
      _s=""
    fi
  fi
  if [[ -z "${_a}" ]] && [[ "${_key}" =~ /data/disk/([A-Za-z0-9._-]+)/ ]]; then
    _a="${BASH_REMATCH[1]}"
  fi
  _s="${_s:-unknown}"
  _a="${_a:-unknown}"
  _last="${_hl["${_scope} ${_db}"]}"
  if [[ "${_kind}" = "R" ]] && [[ "${_last}" =~ ^[0-9]+$ ]] && [[ "${_rr}" =~ ^[0-9]+ ]] \
    && (( _last >= ${_rr%%.*} + 10 )); then
    continue
  fi
  _sq=""
  if [[ "${_kind}" = "E" ]] && [[ "${_last}" =~ ^[0-9]+$ ]] && (( _now - _last < 3600 )); then
    [[ "${_new}" = "1" ]] && [[ -z "${_hlf["${_scope} ${_db}"]}" ]] || continue
    _sq=0
  fi
  if [[ -z "${_sq}" ]]; then
    _cSeq["${_kind} ${_a}"]=$(( ${_cSeq["${_kind} ${_a}"]:-0} + 1 ))
    _sq="${_cSeq["${_kind} ${_a}"]}"
  fi
  printf '%s\t%06d\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "${_kind}" "${_sq}" \
    "${_db}" "${_key}" "${_at}" "${_new}" "${_rr}" "${_scope}" "${_s}" "${_a}" "${_FD_DIR}" "${_fdRc}"
done < "${_pthDat}/.cand.raw" | LC_ALL=C awk -F'\t' -v c=10 -v off="$(( $(date +%s) / 60 ))" "${_TURN_AWK}" \
  | LC_ALL=C sort -s -t$'\t' -k2,2r -k3,3n -k1,1n | cut -f2- > "${_pthDat}/.cand"

# An empty container found within an hour of its site's heal is reported
# once, when it is first read, and not healed; one still there an hour after
# the heal is healed again. So a site is healed once an hour at most, a heal
# that could not be done counting too. A start's write of a site healed
# since then (ten seconds after it was ready or later) needs no heal.
_nE=0
_nR=0
declare -A _eLeft=() _rLeft=()
: > "${_HEAL_CARRY}.new"
while IFS=$'\t' read -r _kind _seq _db _key _at _new _rr _scope _s _a _dir _fdRc; do
  _p="${_key%%:*}"
  _when="$(date -d "@${_at%%.*}" '+%F %T' 2> /dev/null)"
  _last="${_hl["${_scope} ${_db}"]}"
  if [[ "${_kind}" = "R" ]] && [[ "${_last}" =~ ^[0-9]+$ ]] && [[ "${_rr}" =~ ^[0-9]+ ]] \
    && (( _last >= ${_rr%%.*} + 10 )); then
    continue
  fi
  if [[ "${_kind}" = "E" ]] && [[ "${_last}" =~ ^[0-9]+$ ]] && (( _now - _last < 3600 )); then
    [[ "${_new}" = "1" ]] || continue
    [[ -z "${_hlf["${_scope} ${_db}"]}" ]] || continue
    _say "HEAL again prefix=${_p} site=${_s} account=${_a} written=${_when}"
    _healLines+=("$(date) HEAL: ${_s} (account ${_a}, cache prefix ${_p}) has a service container with no modules again, written ${_when}, within an hour of its heal at $(date -d "@${_last}" '+%F %T'): not healed again; its database or its own code may be at fault")
    _healItems+=("  ${_s} (account ${_a}): a container with no modules again, written ${_when}, within an hour of its heal: not healed again")
    continue
  fi
  if [[ "${_kind}" = "E" ]]; then
    if (( _nE >= _MAX_HEAL_E )); then
      _eLeft["${_a}"]=$(( ${_eLeft["${_a}"]:-0} + 1 ))
      continue
    fi
    _nE=$(( _nE + 1 ))
  else
    if (( _nR >= _MAX_HEAL_R )); then
      _rLeft["${_a}"]=$(( ${_rLeft["${_a}"]:-0} + 1 ))
      printf 'R\t%s\t%s\t%s\t1\t%s\n' "${_db}" "${_key}" "${_at}" "${_rr}" >> "${_HEAL_CARRY}.new"
      if [[ -z "${_carry}" ]]; then
        _healLines+=("$(date) HEAL: ${_s} (account ${_a}, cache prefix ${_p}) wrote its container or entity types at ${_when}, within ten seconds of the database start at $(date -d "@${_rr%%.*}" '+%F %T' 2> /dev/null): kept for the next check (at most ${_MAX_HEAL_R} such heals a check, taken by account in turn)")
      fi
      continue
    fi
    _nR=$(( _nR + 1 ))
  fi
  if [[ "${_kind}" = "E" ]]; then
    _why="had a service container with no modules, written ${_when}"
    _item="  ${_s} (account ${_a}): a container with no modules, written ${_when}: healed"
  else
    _why="wrote its container or entity types at ${_when}, within ten seconds of the database start at $(date -d "@${_rr%%.*}" '+%F %T' 2> /dev/null)"
    _item="  ${_s} (account ${_a}): cached at ${_when}, within ten seconds of the database start: healed"
  fi
  if (( _fdRc == 2 )); then
    _say "HEAL failed prefix=${_p} site=${_s} folder=${_dir} (not root's own folder)"
    _healLines+=("$(date) HEAL: ${_s} (account ${_a}, cache prefix ${_p}) ${_why}, but its flag folder ${_dir} is missing or not root's own, so no request could clear a window: not healed")
    _healItems+=("  ${_s} (account ${_a}): needed a heal, but its flag folder is missing or not root's own")
    printf '%s %s %s failed\n' "${_scope}" "${_db}" "${_now}" >> "${_HEALED}"
    continue
  fi
  if _open_window "${_scope}" "${_dir}"; then
    printf '%s %s %s\n' "${_scope}" "${_db}" "${_now}" >> "${_HEALED}"
    _hl["${_scope} ${_db}"]="${_now}"
    _say "HEAL ${_kind} prefix=${_p} site=${_s} account=${_a} written=${_when} folder=${_dir} ${_WIN_HOW}=${_WIN_ID}"
    if [[ "${_WIN_HOW}" = "joined" ]]; then
      _healLines+=("$(date) HEAL: ${_s} (account ${_a}, cache prefix ${_p}) ${_why}: the outage window pending in ${_dir} was joined, so its next request clears its cache and compiles its container again")
    else
      _healLines+=("$(date) HEAL: ${_s} (account ${_a}, cache prefix ${_p}) ${_why}: its outage window was opened in ${_dir}, so its next request clears its cache and compiles its container again")
    fi
    _healItems+=("${_item}")
  else
    _say "HEAL failed prefix=${_p} site=${_s} folder=${_dir}"
    _healLines+=("$(date) HEAL: ${_s} (account ${_a}, cache prefix ${_p}) ${_why}, but its outage window could not be opened in ${_dir}")
    _healItems+=("  ${_s} (account ${_a}): needed a heal, but its outage window could not be opened")
    printf '%s %s %s failed\n' "${_scope}" "${_db}" "${_now}" >> "${_HEALED}"
  fi
done < "${_pthDat}/.cand"
for _a in "${!_eLeft[@]}"; do
  _say "HEAL ${_eLeft["${_a}"]} more empty containers of account ${_a} left for the next check"
  _healLines+=("$(date) HEAL: ${_eLeft["${_a}"]} more sites of account ${_a} have a service container with no modules: left for the next check (at most ${_MAX_HEAL_E} such heals a check, taken by account in turn)")
done
if [[ -n "${_carry}" ]]; then
  for _a in "${!_rLeft[@]}"; do
    _healLines+=("$(date) HEAL: ${_rLeft["${_a}"]} more sites of account ${_a} kept after the database start still wait for their heal: left for the next check (at most ${_MAX_HEAL_R} such heals a check, taken by account in turn)")
  done
fi
if [[ -s "${_HEAL_CARRY}.new" ]]; then
  { echo "start ${_myStart}"; cat "${_HEAL_CARRY}.new"; } > "${_HEAL_CARRY}"
  chmod 0600 "${_HEAL_CARRY}" 2> /dev/null
elif [[ -n "${_myReady}" ]]; then
  rm -f "${_HEAL_CARRY}"
fi
rm -f "${_HEAL_CARRY}.new"

_sweep_run nowait
_heal_finish
_relay_end
_relay_notes

# The start is seen once its check has run and none of its writes is kept
# for a heal.
if [[ -n "${_myReady}" ]] && [[ ! -s "${_HEAL_CARRY}" ]]; then
  echo "${_myStart}" > "${_MY_SEEN}"
fi

if [[ "${#_newLines[@]}" -gt 0 ]] || [[ "${_more}" -gt 0 ]] || [[ "${#_healLines[@]}" -gt 0 ]]; then
  echo >> "${_pthOml}"
fi
_say "DONE faulty=${_nNow} new=${#_newLines[@]} more=${_more} mail=${_mailed} listed=${_nFound} healed=${#_healLines[@]} healmail=${_healMailed}"

exit 0
