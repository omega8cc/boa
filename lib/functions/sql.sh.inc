
# _backup_to_dragon() moved to the shared helper.sh.inc (Octopus sources helper
# but not sql). Callsites below still use it unchanged.

#
# The binary-log switch (_DB_BINARY_LOG) takes effect only when mysqld
# restarts. The pass's first my.cnf rewrite applies it (in a series upgrade
# the upgrade's own _sql_conf_update, on 8.4 outside a replication standby the
# directives sync of the root password rotation, after a step that was not
# made the one of _sql_source_fits_installed, otherwise the tuning's own
# first _sql_conf_update), before the restart check takes its my.cnf-pre-*
# copy, so that check never saw the change and a new setting reached the
# running server only at some later restart. _sql_cnf_found_copy keeps my.cnf
# as the running server read it: taken by the pass's first _sql_conf_update,
# renewed when _move_sql starts a new mysqld. _sql_binlog_switch_pending is
# true when the binary-log lines of my.cnf differ from that copy. A file of
# its own: the my.cnf-pre-* copy stays the pass's copy for rollback.
_sql_cnf_found_copy() {
  local _fnd="${_vBs}/dragon/t/my.cnf-found-${_xSrl}-${_X_VERSION}-${_NOW}"
  if [ -z "${_vBs}" ] || [ -z "${_NOW}" ] || [ ! -e "/etc/mysql/my.cnf" ]; then
    return 0
  fi
  if [ "$1" = "renew" ] || [ ! -e "${_fnd}" ]; then
    mkdir -p "${_vBs}/dragon/t"
    cp -af /etc/mysql/my.cnf "${_fnd}"
  fi
}

#
# The move_sql.sh wrapper arrives with /var/xdrago, which a fresh install does
# not have yet; fall back to the init script until it exists.
_move_sql() {
  local _mvPid _mvNow
  _mvPid=$(pgrep -x mysqld 2> /dev/null | head -n 1)
  if [ -e "/var/xdrago/move_sql.sh" ]; then
    if [ "$1" = "restart" ]; then
      _mrun "bash /var/xdrago/move_sql.sh"
    else
      _mrun "bash /var/xdrago/move_sql.sh $1"
    fi
  else
    _mrun "service mysql $1"
  fi
  # _mrun hides the command's status: a new mysqld is what shows the server
  # read the my.cnf of this moment. A refused restart, a start of a running
  # server or a failed start leaves the copy as the running server read it.
  if [ "$1" != "stop" ]; then
    _mvNow=$(pgrep -x mysqld 2> /dev/null | head -n 1)
    if [ -n "${_mvNow}" ] && [ "${_mvNow}" != "${_mvPid}" ]; then
      _sql_cnf_found_copy renew
    fi
  fi
  return 0
}

_sql_binlog_lines() {
  grep -E "^[[:space:]]*(log[-_]bin|skip[-_]log[-_]bin|disable[-_]log[-_]bin)([[:space:]=]|$)" "$1" 2>/dev/null \
    | tr -d " \t"
}

_sql_binlog_switch_pending() {
  local _fnd="${_vBs}/dragon/t/my.cnf-found-${_xSrl}-${_X_VERSION}-${_NOW}"
  if [ -z "${_vBs}" ] || [ -z "${_NOW}" ] \
    || [ ! -e "${_fnd}" ] || [ ! -e "/etc/mysql/my.cnf" ]; then
    return 1
  fi
  [ "$(_sql_binlog_lines /etc/mysql/my.cnf)" != "$(_sql_binlog_lines "${_fnd}")" ]
}

#
# A password as the debug lines show it: its length and the start of its
# sha256, so the lines before and after a rotation tell whether it changed
# while the reports, which a log run mails, never carry the value.
_sql_pass_fp() {
  local _fp
  _fp=$(printf '%s' "${1}" | sha256sum 2>/dev/null | cut -c1-8)
  printf '%s' "(${#1} chars, sha256 ${_fp:-none})"
}

_check_mysql_version() {
  _DB_V=
  _apparmor_aside
  # Prefer the SERVER binary: a partial apt transaction can leave an 8.x
  # client next to a 5.7 server, and every version-keyed my.cnf branch
  # below must follow the binary that will actually parse the file.
  # --no-defaults (must be the first option) keeps the probe from parsing
  # /etc/mysql/my.cnf -- on a half-flipped box the config is exactly what
  # the server rejects, and a probe that dies on it would silently fall
  # back to the untrustworthy client below.
  if [ -x "/usr/sbin/mysqld" ]; then
    _DB_V=$(/usr/sbin/mysqld --no-defaults -V 2>&1 \
      | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' \
      | head -1 \
      | cut -d"." -f1,2)
  fi
  if [ -z "${_DB_V}" ]; then
    _DB_V=$(mysql -V 2>&1 \
      | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' \
      | head -1 \
      | cut -d"." -f1,2)
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "DBST: via _check_mysql_version ${_DB_V}"
  fi
}

#
# True when the SQL-maintenance marker is held by a DIFFERENT live process.
# Our own marker (written with $$ by _install_with_aptitude_sql) and a
# marker whose writer has died must not suppress the recovery start in the
# bounded waits below; an EMPTY fresh marker keeps its historical "held"
# meaning (xmass and mysql_repair still write it bare), and a stale one
# (>240 min) is ignored the same way the watchdog ignores it.
_sql_maint_foreign() {
  [ -e "/run/boa_sql_maintenance.pid" ] || return 1
  [ ! -z "$(find /run/boa_sql_maintenance.pid -mmin +240 2>/dev/null)" ] && return 1
  local _mPid="$(tr -dc '0-9' 2>/dev/null < /run/boa_sql_maintenance.pid)"
  [ -z "${_mPid}" ] && return 0
  [ "${_mPid}" = "$$" ] && return 1
  kill -0 "${_mPid}" 2>/dev/null || return 1
  return 0
}

#
# The 8.x server keeps a stage file in the datadir while it converts a 5.7
# datadir: 1 started, 2 InnoDB converted and the dictionary tablespace
# created, 3 dictionary tables created, 4 dictionary ready and the user
# tables being migrated (the long part), 5 tables migrated, 6 tablespace
# metadata written; the file goes away when the conversion completes. The
# server accepts no connection and writes no pid file until then. Prints
# the stage number, nothing when no conversion is on.
_sql_dd_upgrade_stage() {
  local _f="/var/lib/mysql/mysql_dd_upgrade_info"
  [ -s "${_f}" ] || return 1
  od -An -tu4 "${_f}" 2> /dev/null | tr -dc '0-9'
}

_sql_dd_upgrade_stage_name() {
  case "$1" in
    1) echo "1 of 6, started" ;;
    2) echo "2 of 6, InnoDB converted" ;;
    3) echo "3 of 6, dictionary tables created" ;;
    4) echo "4 of 6, migrating the tables (the long part)" ;;
    5) echo "5 of 6, tables migrated, writing tablespace metadata" ;;
    6) echo "6 of 6, finishing" ;;
    *) echo "unknown" ;;
  esac
}

# Size of the dictionary tablespace in bytes, 0 when absent: the one number
# that keeps growing through the long stage of the conversion, so a change
# between two readings proves the server is working.
_sql_dd_size() {
  local _s
  _s=$(stat -c %s /var/lib/mysql/mysql.ibd 2> /dev/null)
  echo "${_s:-0}"
}

# True when a file under the datadir, or the error log, was written in the
# last five minutes: the activity test behind the stall ceiling of the waits.
_sql_datadir_active() {
  [ -n "$(find -H /var/lib/mysql -maxdepth 2 -type f -mmin -5 -print -quit 2> /dev/null)" ] && return 0
  [ -n "$(find /var/log/mysql/error.log -mmin -5 2> /dev/null)" ] && return 0
  return 1
}

# One line a minute while mysqld is alive but not yet serving. A series
# upgrade's first start converts the whole datadir, minutes to hours on a
# large one, and prints nothing while it does; operators have killed such a
# server as hung, which makes it start over. $1 seconds alive so far, $2 the
# dictionary size at the previous line.
_sql_startup_progress() {
  local _secs="$1" _prev="$2" _stg _tbl _now _mb _dmb _last _ibd _wrt
  _stg=$(_sql_dd_upgrade_stage)
  if [ -n "${_stg}" ]; then
    _tbl=$(find -H /var/lib/mysql -maxdepth 2 -name '*.frm' 2> /dev/null | wc -l)
    _now=$(_sql_dd_size)
    _mb=$(( _now / 1048576 ))
    _dmb=$(( (_now - _prev) / 1048576 ))
    if [ "${_stg}" = "5" ]; then
      # the dictionary stops growing here: the metadata goes into every
      # InnoDB tablespace, each written once, newer than the stage file
      _ibd=$(find -H /var/lib/mysql -mindepth 2 -maxdepth 2 -name '*.ibd' 2> /dev/null | wc -l)
      _wrt=$(find -H /var/lib/mysql -mindepth 2 -maxdepth 2 -name '*.ibd' -newer /var/lib/mysql/mysql_dd_upgrade_info 2> /dev/null | wc -l)
      _msg "WAIT: database down: Data dictionary upgrade, stage $(_sql_dd_upgrade_stage_name "${_stg}"): ${_tbl} tables, tablespaces written ${_wrt} of ${_ibd}, $(( _secs / 60 )) min so far."
    else
      _msg "WAIT: database down: Data dictionary upgrade, stage $(_sql_dd_upgrade_stage_name "${_stg}"): ${_tbl} tables, dictionary ${_mb} MB (+${_dmb} MB), $(( _secs / 60 )) min so far."
    fi
    _msg "WAIT: Do not stop or kill mysqld: the upgrade would start over."
  else
    _last=$(tail -n 1 /var/log/mysql/error.log 2> /dev/null | cut -c1-160)
    _msg "WAIT: database down: MySQLD is running but not serving yet (recovery or upgrade), $(( _secs / 60 )) min so far."
    [ -n "${_last}" ] && _msg "WAIT: Last log line: ${_last}"
  fi
}

# True when the error log, from line $1 on, carries the lines of an 8.x
# server that found a half-done datadir conversion, removed it and exited by
# design. The waits below start a server after such an exit; on a fast box
# that run lives seconds, inside the start helper's own wait, so no sample
# ever sees it alive and only its log proves it ran.
_sql_exited_by_design() {
  [ -s "/var/log/mysql/error.log" ] || return 1
  tail -n +$(( ${1:-0} + 1 )) /var/log/mysql/error.log 2> /dev/null \
    | grep -q -e "partially upgraded DD" -e "Aborting upgrade and deleting all DD tables"
}

# Runs a command that walks every table (mysqlcheck, mysql_upgrade) with a
# notice first and a status line a minute while it runs: on a large datadir
# such a walk takes minutes to tens of minutes and prints nothing, and an
# operator who sees no line for that long reaches for the kill. The server
# keeps serving meanwhile. The database the walk is on comes from the
# server's process list, its place from the sorted database list; the
# counts come from the datadir, cheap on every series. $1 = what, $* = the
# command, run through _mrun as before.
_sql_table_walk() {
  local _what="$1"
  shift
  local _cmd="$*" _pid _n=0 _tbl _ndb _cur _k _dbs
  _tbl=$(find -H /var/lib/mysql -mindepth 2 -maxdepth 2 -name '*.frm' 2> /dev/null | wc -l)
  if [ "${_tbl}" -eq 0 ]; then
    _tbl=$(find -H /var/lib/mysql -mindepth 2 -maxdepth 2 \( -name '*.ibd' -o -name '*.MYD' \) 2> /dev/null | wc -l)
  fi
  _dbs=$(mysql -u root -N -e "SHOW DATABASES" 2> /dev/null | sort)
  _ndb=$(printf '%s\n' "${_dbs}" | grep -c .)
  _msg "INFO: database up, sites served: ${_what}: ${_tbl} tables in ${_ndb} databases."
  _msg "INFO: Minutes to tens of minutes on a large datadir; a status line follows every minute."
  _mrun "${_cmd}" &
  _pid=$!
  while kill -0 "${_pid}" 2> /dev/null; do
    sleep 5
    _n=$(( _n + 1 ))
    if [ $(( _n % 12 )) -eq 0 ]; then
      [ -e "/run/boa_sql_maintenance.pid" ] && touch /run/boa_sql_maintenance.pid
      # the db column of the row running the statement: mysqlcheck selects
      # the database first and names the tables bare
      _cur=$(mysql -u root -N -e "SHOW FULL PROCESSLIST" 2> /dev/null \
        | awk -F'\t' '$8 ~ /^(CHECK|REPAIR|OPTIMIZE|ANALYZE|ALTER) TABLE/ && $4 != "NULL" {print $4; exit}')
      if [ -n "${_cur}" ]; then
        _k=$(printf '%s\n' "${_dbs}" | grep -n -x -F "${_cur}" | head -n 1 | cut -d: -f1)
        _msg "WAIT: database up, sites served: ${_what}: database ${_cur} (${_k:-?} of ${_ndb}), $(( _n / 12 )) min so far."
      else
        _msg "WAIT: database up, sites served: ${_what}: running, $(( _n / 12 )) min so far."
      fi
    fi
  done
  wait "${_pid}" 2> /dev/null
  return 0
}

# The last lines of the error log, for the diagnostics of an aborted wait.
_sql_error_log_lines() {
  local _l
  [ -s "/var/log/mysql/error.log" ] || return 0
  _msg "INFO: Last lines of /var/log/mysql/error.log:"
  tail -n 8 /var/log/mysql/error.log 2> /dev/null | cut -c1-200 | while IFS= read -r _l; do
    _msg "  ${_l}"
  done
}

_check_sql_running() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _check_sql_running"
  fi
  # Ensure MySQLD is up before proceeding. It used to be (re)started as a side
  # effect of _sql_conf_update's innodb update; now that directive sync is
  # decoupled from sizing, start it explicitly here when it is down -- e.g.
  # right after the Percona package install on a 5.7->8.0 upgrade, where
  # nothing else brings it back up.
  # Bounded three ways. ~2 min of CONSECUTIVE dead samples catches a mysqld
  # that died on its config or datadir; a live process with no socket yet is
  # normal (the first 8.x start converts the datadir, minutes to hours on a
  # big one) and resets that counter while a status line a minute shows it
  # working. A stall ceiling catches a live server that writes nothing for
  # half an hour. A total ceiling catches a flapping one: an hour, twelve
  # while a conversion is on. Up to three start attempts via the blessed
  # move_sql.sh path (a bare `service mysql start` is a no-op on a stale
  # pidfile): the first when it is found down, each further one only after
  # a server was seen running and exited -- the 8.x server that finds a
  # half-done conversion cleans it up and EXITS by design, and must be
  # started again to redo it -- never while a fresh SQL-maintenance marker
  # is held by another operation. The marker is deliberately NOT removed on
  # abort here: this generic wait cannot know who owns it (xoct/xcopy/xmass/
  # mysql_repair hold it too) and the watchdog age-reaps a stale one on its
  # own.
  [ -e "/root/.proxy.cnf" ] && return 0
  local _dead=0
  local _tot=0
  local _cap=720
  local _alive=0
  local _ran=NO
  local _starts=0
  local _idle=0
  local _ddprev=0
  local _down=0
  local _lc0=0
  while : ; do
    _IS_MYSQLD_RUNNING=$(pgrep -x mysqld)
    if [ ! -z "${_IS_MYSQLD_RUNNING}" ] && [ -e "/run/mysqld/mysqld.sock" ]; then
      return 0
    fi
    if [ ! -z "${_IS_MYSQLD_RUNNING}" ]; then
      _dead=0
      _ran=YES
      _alive=$(( _alive + 1 ))
      if [ "${_alive}" -eq 1 ]; then
        _ddprev=$(_sql_dd_size)
        _msg "INFO: database down: MySQLD is running but not serving yet; a status line follows every minute."
      elif [ $(( _alive % 12 )) -eq 0 ]; then
        _sql_startup_progress $(( _alive * 5 )) "${_ddprev}"
        _ddprev=$(_sql_dd_size)
        if _sql_datadir_active; then
          _idle=0
        else
          _idle=$(( _idle + 1 ))
        fi
        # the watchdog stands down while the marker is fresh (four hours):
        # a conversion that outlives it must keep it fresh
        [ -e "/run/boa_sql_maintenance.pid" ] && touch /run/boa_sql_maintenance.pid
      fi
    else
      _dead=$(( _dead + 1 ))
      _alive=0
      _idle=0
      if [ "${_ran}" = "NO" ] && [ "${_starts}" -gt 0 ] \
        && _sql_exited_by_design "${_lc0}"; then
        _ran=YES
      fi
      if [ "${_starts}" -lt 3 ] \
        && { [ "${_starts}" -eq 0 ] || [ "${_ran}" = "YES" ]; } \
        && ! _sql_maint_foreign; then
        _starts=$(( _starts + 1 ))
        if [ "${_ran}" = "YES" ]; then
          _msg "INFO: MySQLD ran and exited -- starting it again (attempt ${_starts} of 3)."
          _msg "INFO: An 8.x server that found a half-done data dictionary upgrade"
          _msg "INFO: cleans it up and exits by design; the next start redoes it."
          _sql_error_log_lines
        else
          _msg "INFO: MySQLD not running -- starting it..."
        fi
        _ran=NO
        _lc0=$(wc -l 2> /dev/null < /var/log/mysql/error.log)
        _lc0=${_lc0:-0}
        if [ -e "/var/xdrago/move_sql.sh" ]; then
          _mrun "bash /var/xdrago/move_sql.sh start"
        else
          _mrun "service mysql start"
        fi
      fi
      _msg "WAIT: database down: waiting for MySQLD to start (down $(( _dead * 5 ))s)..."
    fi
    _tot=$(( _tot + 1 ))
    if [ -n "$(_sql_dd_upgrade_stage)" ]; then
      _cap=8640
    fi
    if [ "${_dead}" -gt 24 ] || [ "${_idle}" -gt 30 ] || [ "${_tot}" -gt "${_cap}" ]; then
      _down=$(( _dead > 0 ? (_dead - 1) * 5 : 0 ))
      if [ "${_idle}" -gt 30 ]; then
        _msg "FATAL ERROR: MySQLD is running but wrote nothing for 30 minutes (stalled; total wait $(( (_tot - 1) * 5 ))s)."
      else
        _msg "FATAL ERROR: MySQLD did not become available (down ${_down}s, total wait $(( (_tot - 1) * 5 ))s, ${_starts} start attempt(s))."
      fi
      _msg "FATAL ERROR: Check /var/log/mysql/error.log for the reason, and on a"
      _msg "FATAL ERROR: 5.7 box the mysqld lines in /var/log/syslog (or"
      _msg "FATAL ERROR: /var/log/daemon.log) instead -- 5.7 is configured with"
      _msg "FATAL ERROR: log_syslog, 8.x with log_error. Typically a bad my.cnf"
      _msg "FATAL ERROR: directive or a datadir problem. Aborting instead of"
      _msg "FATAL ERROR: waiting forever; fix it and run the upgrade again."
      _sql_error_log_lines
      _clean_pid_exit _check_sql_running_dead
    fi
    sleep 5
  done
}

_install_local_ordered() {
  cd "${_WORK}"
  _mrun "dpkg -i ./mysql-common_*_amd64.deb"
  _mrun "dpkg -i ./mysql-community-client-plugins_*_amd64.deb"
  _mrun "dpkg -i ./libmysqlclient24_*_amd64.deb"
  _mrun "dpkg -i ./libmysqlclient-dev_*_amd64.deb"
  _mrun "dpkg -i ./mysql-community-client-core_*_amd64.deb"
  _mrun "dpkg -i ./mysql-community-client_*_amd64.deb"
  _mrun "dpkg -i ./mysql-client_*_amd64.deb"
  _mrun "dpkg -i ./mysql-community-server-core_*_amd64.deb"
  _mrun "dpkg -i ./mysql-community-server_*_amd64.deb"
  _mrun "dpkg -i ./mysql-server_*_amd64.deb"
  _mrun "apt-get -f -y install"
}

_download_pkg_by_name() {
  # $1 = package name
  local _name="$1" _file
  _file="$(awk -v P="${_name}" '
    $1=="Package:" && $2==P {f=1}
    f && $1=="Filename:" {print $2; f=0}
  ' Packages | tail -n1)"
  if [ -z "${_file}" ]; then
    _msg "MSQL: Could not locate package '${_name}' in Packages index"
  fi
  local _url="${_BASE_URL}/${_file}"
  local _base="$(basename "${_file}")"
  if [ -s "${_base}" ]; then
    return 0
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "MSQL: Downloading ${_url}"
  fi
  _mrun "wget -q ${_url} -O ${_base}"
}

_fetch_packages_index() {
  mkdir -p "${_WORK}"
  cd "${_WORK}"
  curl -fsS "${_BASE_URL}/dists/${_SUITE}/${_COMP}/binary-${_ARCH}/Packages" -o Packages
}

_download_all_mysql_debs() {
  _fetch_packages_index
  local _p
  for _p in ${_PKGS}; do
    _download_pkg_by_name "${_p}"
  done
}

_ensure_base_runtime_deps() {
  _apt_clean_update
  _mrun "${_INSTAPP} libmecab2 psmisc libnuma1"
}

_dpkg_install_mysql() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _dpkg_install_mysql"
  fi
  _WORK="/var/backups/mysql84-local"
  _BASE_URL="http://repo.mysql.com/apt/debian"
  _SUITE="trixie"
  _COMP="mysql-8.4-lts"
  _ARCH="amd64"
  _PKGS="
mysql-common
mysql-community-client-plugins
libmysqlclient24
libmysqlclient-dev
mysql-community-client-core
mysql-community-client
mysql-client
mysql-community-server-core
mysql-community-server
mysql-server
"
  _ensure_base_runtime_deps
  _download_all_mysql_debs
  _install_local_ordered
}

#
# Write the apt keyring $2 from the dev mirror's armoured key $1, only when
# what the mirror sends is a key that dearmors to a non-empty keyring: a mirror
# can answer a missing file with a page, and gpg --dearmor writes an empty
# keyring for one. On failure $2 is left in place, made empty when missing:
# the repo lines name it (signed-by), and apt reads no source list at all
# while a signed-by file is missing, where an empty one leaves only this repo
# unverified; the callers test -s, so the next pass fetches the key again.
_sql_fetch_apt_key() {
  local _src="${1}" _dst="${2}" _tmp="${2}.boa-new"
  # the major OS upgrade calls this without the callers that set _GPG
  if [ -z "${_GPG}" ]; then
    _GPG=gpg
    [ -x "/usr/bin/gpg2" ] && _GPG=gpg2
  fi
  rm -f "${_tmp}" "${_tmp}.asc"
  if curl -fsSL "${_urlDev}/${_src}" -o "${_tmp}.asc" 2> /dev/null \
    && grep -q -- '-----BEGIN PGP PUBLIC KEY BLOCK-----' "${_tmp}.asc" \
    && { ! declare -F _boa_sign_dl > /dev/null \
      || _boa_sign_dl "${_urlDev}/${_src}" "${_tmp}.asc"; } \
    && ${_GPG} --dearmor -o "${_tmp}" 2> /dev/null < "${_tmp}.asc" \
    && [ -s "${_tmp}" ]; then
    mv -f "${_tmp}" "${_dst}"
    chmod 644 "${_dst}"
    rm -f "${_tmp}.asc"
    return 0
  fi
  rm -f "${_tmp}" "${_tmp}.asc"
  if [ ! -e "${_dst}" ]; then
    : > "${_dst}"
    chmod 644 "${_dst}"
  fi
  _msg "WARN: ${_urlDev}/${_src} is not an apt key; it is fetched again on the next pass"
  return 1
}

#
# Update for keyrings/percona.gpg. An empty keyring counts as missing: an
# earlier fetch that got a page instead of the key left one behind.
_if_sql_keyring_apt_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_sql_keyring_apt_update"
  fi

  if [ "${_DB_SERVER}" = "Percona" ]; then
    _SQL_KEYRING_UPDATE=NO
    if [ -e "/etc/apt/trusted.gpg.d/percona.gpg" ] \
      || [ ! -s "/etc/apt/keyrings/percona.gpg" ] \
      || [ -e "/etc/apt/trusted.gpg.d/percona-keyring.gpg~" ]; then
      _SQL_KEYRING_UPDATE=YES
    fi
  fi

  if [ "${_DB_SERVER}" = "Percona" ] && [ "${_SQL_KEYRING_UPDATE}" = "YES" ]; then
    if [ ! -s "/etc/apt/keyrings/percona.gpg" ]; then
      if [ ! -e "/etc/apt/keyrings" ]; then
        mkdir -m 0755 -p /etc/apt/keyrings
      fi
      if [ -e "/etc/apt/trusted.gpg.d/percona.gpg" ] \
        || [ -e "/etc/apt/trusted.gpg.d/percona-keyring.gpg~" ]; then
        rm -f /etc/apt/trusted.gpg.d/percona*
      fi
      _PERCONA_KEYS_SIG="8507EFA5"
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: Retrieving ${_PERCONA_KEYS_SIG} key..."
      fi
      apt-key del ${_PERCONA_KEYS_SIG} &> /dev/null
      if [ ! -s "/etc/apt/keyrings/percona.gpg" ]; then
        _sql_fetch_apt_key percona-key.gpg /etc/apt/keyrings/percona.gpg
      fi
      _CNT=$(pgrep -u root -U root -fc '^[^ ]*dirmngr( |$)')
      if (( _CNT > 5 )); then
        pkill -9 -u root -U root -f '^[^ ]*dirmngr( |$)'
        echo "$(date) Too many dirmngr processes killed (count=${_CNT})" >> \
          /var/log/boa/dirmngr-count.kill.log
      fi
      _CNT=$(pgrep -u root -U root -fc '^[^ ]*gpg-agent( |$)')
      if (( _CNT > 5 )); then
        pkill -9 -u root -U root -f '^[^ ]*gpg-agent( |$)'
        echo "$(date) Too many gpg-agent processes killed (count=${_CNT})" >> \
          /var/log/boa/gpg-agent-count.kill.log
      fi
    fi
    _apt_clean_update
  fi

  if [ "${_DB_SERVER}" = "MySQL" ]; then
    _SQL_KEYRING_UPDATE=NO
    if [ -e "/etc/apt/trusted.gpg.d/mysql.gpg" ] \
      || [ ! -s "/etc/apt/keyrings/mysql.gpg" ] \
      || [ -e "/etc/apt/trusted.gpg.d/mysql-keyring.gpg~" ]; then
      _SQL_KEYRING_UPDATE=YES
    fi
  fi

  if [ "${_DB_SERVER}" = "MySQL" ] && [ "${_SQL_KEYRING_UPDATE}" = "YES" ]; then
    if [ ! -s "/etc/apt/keyrings/mysql.gpg" ]; then
      if [ ! -e "/etc/apt/keyrings" ]; then
        mkdir -m 0755 -p /etc/apt/keyrings
      fi
      if [ -e "/etc/apt/trusted.gpg.d/mysql.gpg" ] \
        || [ -e "/etc/apt/trusted.gpg.d/mysql-keyring.gpg~" ]; then
        rm -f /etc/apt/trusted.gpg.d/mysql*
      fi
      _MYSQL_KEYS_SIG="B7B3B788A8D3785C"
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: Retrieving ${_MYSQL_KEYS_SIG} key..."
      fi
      apt-key del ${_MYSQL_KEYS_SIG} &> /dev/null
      if [ ! -s "/etc/apt/keyrings/mysql.gpg" ]; then
        _sql_fetch_apt_key mysql-key.gpg /etc/apt/keyrings/mysql.gpg
      fi
      _CNT=$(pgrep -u root -U root -fc '^[^ ]*dirmngr( |$)')
      if (( _CNT > 5 )); then
        pkill -9 -u root -U root -f '^[^ ]*dirmngr( |$)'
        echo "$(date) Too many dirmngr processes killed (count=${_CNT})" >> \
          /var/log/boa/dirmngr-count.kill.log
      fi
      _CNT=$(pgrep -u root -U root -fc '^[^ ]*gpg-agent( |$)')
      if (( _CNT > 5 )); then
        pkill -9 -u root -U root -f '^[^ ]*gpg-agent( |$)'
        echo "$(date) Too many gpg-agent processes killed (count=${_CNT})" >> \
          /var/log/boa/gpg-agent-count.kill.log
      fi
    fi
    _apt_clean_update
  fi

  [ ! -z "${_SQL_NEW_OS_CODE}" ] && _SQL_OS_CODE=${_SQL_NEW_OS_CODE}

  if [ "${_DB_V}" = "8.4" ] || [ "${_DB_SERIES}" = "8.4" ]; then
    if [ "${_DB_SERVER}" = "Percona" ]; then
      _DB_SRC="repo.percona.com"
      _percNodot="${_DB_SERIES//./}"
      _sqlDebVersion="ps-${_percNodot}-lts"
      _SQL_DEB_SRC_TEST_A=$(grep ${_DB_SRC} /etc/apt/sources.list.d/percona-release.list 2>&1)
      _SQL_DEB_SRC_TEST_B=$(grep ${_SQL_OS_CODE} /etc/apt/sources.list.d/percona-release.list 2>&1)
      _SQL_DEB_SRC_TEST_C=$(grep ${_sqlDebVersion} /etc/apt/sources.list.d/percona-release.list 2>&1)
      _SQL_DEB_SRC_TEST_D=$(grep ps-8x-innovation /etc/apt/sources.list.d/percona-release.list 2>&1)
    elif [ "${_DB_SERVER}" = "MySQL" ]; then
      _DB_SRC="repo.mysql.com"
      _sqlDebVersion="mysql-${_DB_SERIES}-lts"
      _SQL_DEB_SRC_TEST_A=$(grep ${_DB_SRC} /etc/apt/sources.list.d/mysql.list 2>&1)
      _SQL_DEB_SRC_TEST_B=$(grep ${_SQL_OS_CODE} /etc/apt/sources.list.d/mysql.list 2>&1)
      _SQL_DEB_SRC_TEST_C=$(grep ${_sqlDebVersion} /etc/apt/sources.list.d/mysql.list 2>&1)
    fi
    if [[ "${_SQL_DEB_SRC_TEST_A}" =~ "${_DB_SRC}" ]] \
      && [[ "${_SQL_DEB_SRC_TEST_B}" =~ "${_SQL_OS_CODE}" ]] \
      && [[ "${_SQL_DEB_SRC_TEST_C}" =~ "${_sqlDebVersion}" ]]; then
      if [ "${_DB_SERVER}" = "Percona" ]; then
        if [ -e "/etc/apt/keyrings/percona.gpg" ] \
          && [ -e "/etc/apt/preferences.d/00percona.pref" ]; then
          _SQL_DEB_SRC_UPDATE=NO
        fi
      else
        if [ -e "/etc/apt/keyrings/mysql.gpg" ]; then
          _SQL_DEB_SRC_UPDATE=NO
        fi
      fi
    else
      _SQL_DEB_SRC_UPDATE=YES
    fi
    if [[ "${_SQL_DEB_SRC_TEST_D}" =~ "ps-8x-innovation" ]]; then
      _SQL_DEB_SRC_UPDATE=YES
    fi
  elif [ "${_DB_V}" = "8.3" ] || [ "${_DB_SERIES}" = "8.3" ]; then
    if [ "${_DB_SERVER}" = "Percona" ]; then
      _DB_SRC="repo.percona.com"
      _percNodot="${_DB_SERIES//./}"
      _SQL_DEB_SRC_TEST_A=$(grep ${_DB_SRC} /etc/apt/sources.list.d/percona-release.list 2>&1)
      _SQL_DEB_SRC_TEST_B=$(grep ${_SQL_OS_CODE} /etc/apt/sources.list.d/percona-release.list 2>&1)
      _SQL_DEB_SRC_TEST_C=$(grep ps-${_percNodot} /etc/apt/sources.list.d/percona-release.list 2>&1)
      _SQL_DEB_SRC_TEST_D=$(grep ps-8x-innovation /etc/apt/sources.list.d/percona-release.list 2>&1)
    fi
    if [[ "${_SQL_DEB_SRC_TEST_A}" =~ "${_DB_SRC}" ]] \
      && [[ "${_SQL_DEB_SRC_TEST_B}" =~ "${_SQL_OS_CODE}" ]] \
      && [[ "${_SQL_DEB_SRC_TEST_D}" =~ "ps-8x-innovation" ]] \
      && [ -e "/etc/apt/keyrings/percona.gpg" ] \
      && [ -e "/etc/apt/preferences.d/00percona.pref" ]; then
      _SQL_DEB_SRC_UPDATE=NO
    else
      _SQL_DEB_SRC_UPDATE=YES
    fi
    if [[ "${_SQL_DEB_SRC_TEST_C}" =~ "ps-${_percNodot}" ]]; then
      _SQL_DEB_SRC_UPDATE=YES
    fi
  else
    if [ "${_DB_SERVER}" = "Percona" ]; then
      _DB_SRC="repo.percona.com"
      _percNodot="${_DB_SERIES//./}"
      _sqlDebVersion="ps-${_percNodot}"
      _SQL_DEB_SRC_TEST_A=$(grep ${_DB_SRC} /etc/apt/sources.list.d/percona-release.list 2>&1)
      _SQL_DEB_SRC_TEST_B=$(grep ${_SQL_OS_CODE} /etc/apt/sources.list.d/percona-release.list 2>&1)
      _SQL_DEB_SRC_TEST_C=$(grep ${_sqlDebVersion} /etc/apt/sources.list.d/percona-release.list 2>&1)
      _SQL_DEB_SRC_TEST_D=$(grep ps-8x-innovation /etc/apt/sources.list.d/percona-release.list 2>&1)
    elif [ "${_DB_SERVER}" = "MySQL" ]; then
      _DB_SRC="repo.mysql.com"
      _sqlDebVersion="mysql-${_DB_SERIES}-lts"
      _SQL_DEB_SRC_TEST_A=$(grep ${_DB_SRC} /etc/apt/sources.list.d/mysql.list 2>&1)
      _SQL_DEB_SRC_TEST_B=$(grep ${_SQL_OS_CODE} /etc/apt/sources.list.d/mysql.list 2>&1)
      _SQL_DEB_SRC_TEST_C=$(grep ${_sqlDebVersion} /etc/apt/sources.list.d/mysql.list 2>&1)
    fi
    if [[ "${_SQL_DEB_SRC_TEST_A}" =~ "${_DB_SRC}" ]] \
      && [[ "${_SQL_DEB_SRC_TEST_B}" =~ "${_SQL_OS_CODE}" ]] \
      && [[ "${_SQL_DEB_SRC_TEST_C}" =~ "${_sqlDebVersion}" ]]; then
      if [ "${_DB_SERVER}" = "Percona" ]; then
        if [ -e "/etc/apt/keyrings/percona.gpg" ] \
          && [ -e "/etc/apt/preferences.d/00percona.pref" ]; then
          _SQL_DEB_SRC_UPDATE=NO
        fi
      else
        if [ -e "/etc/apt/keyrings/mysql.gpg" ]; then
          _SQL_DEB_SRC_UPDATE=NO
        fi
      fi
    else
      _SQL_DEB_SRC_UPDATE=YES
    fi
    if [[ "${_SQL_DEB_SRC_TEST_D}" =~ "ps-8x-innovation" ]]; then
      _SQL_DEB_SRC_UPDATE=YES
    fi
  fi

  if [ "${_DB_SERVER}" = "Percona" ] && [ "${_SQL_DEB_SRC_UPDATE}" = "YES" ]; then
    rm -f /etc/apt/sources.list.d/mariadb*
    rm -f /etc/apt/sources.list.d/ourdelta*
    rm -f /etc/apt/sources.list.d/percona*
    rm -f /etc/apt/sources.list.d/mysql*
    _percList="/etc/apt/sources.list.d/percona-release.list"
    if [ "${_DB_V}" = "8.4" ] || [ "${_DB_SERIES}" = "8.4" ]; then
      _percRepo="${_DB_SRC}/ps-${_percNodot}-lts/apt"
    elif [ "${_DB_V}" = "8.3" ] || [ "${_DB_SERIES}" = "8.3" ]; then
      _percRepo="${_DB_SRC}/ps-8x-innovation/apt"
    else
      _percRepo="${_DB_SRC}/ps-${_percNodot}/apt"
    fi
    _percTools="${_DB_SRC}/tools/apt"
    _percTelem="${_DB_SRC}/telemetry/apt"
    _percPrelr="${_DB_SRC}/prel/apt"
    echo "## Percona Server APT Repository" > ${_percList}
    if [ -e "/etc/apt/keyrings/percona.gpg" ]; then
      echo "deb [signed-by=/etc/apt/keyrings/percona.gpg] http://${_percRepo} ${_SQL_OS_CODE} main" >> ${_percList}
      echo "deb-src [signed-by=/etc/apt/keyrings/percona.gpg] http://${_percRepo} ${_SQL_OS_CODE} main" >> ${_percList}
    else
      echo "deb http://${_percRepo} ${_SQL_OS_CODE} main" >> ${_percList}
      echo "deb-src http://${_percRepo} ${_SQL_OS_CODE} main" >> ${_percList}
    fi
    if [ "${_DB_V}" = "8.4" ] || [ "${_DB_SERIES}" = "8.4" ]; then
      echo " " >> ${_percList}
      echo "## Percona Telemetry APT Repository" >> ${_percList}
      if [ -e "/etc/apt/keyrings/percona.gpg" ]; then
        echo "deb [signed-by=/etc/apt/keyrings/percona.gpg] http://${_percTelem} ${_SQL_OS_CODE} main" >> ${_percList}
        echo "deb-src [signed-by=/etc/apt/keyrings/percona.gpg] http://${_percTelem} ${_SQL_OS_CODE} main" >> ${_percList}
      else
        echo "deb http://${_percTelem} ${_SQL_OS_CODE} main" >> ${_percList}
        echo "deb-src http://${_percTelem} ${_SQL_OS_CODE} main" >> ${_percList}
      fi
    elif [ "${_SQL_DEBUG_MODE}" = "YES" ]; then
      echo " " >> ${_percList}
      echo "## Percona Tools APT Repository" >> ${_percList}
      if [ -e "/etc/apt/keyrings/percona.gpg" ]; then
        echo "deb [signed-by=/etc/apt/keyrings/percona.gpg] http://${_percTools} ${_SQL_OS_CODE} main" >> ${_percList}
        echo "deb-src [signed-by=/etc/apt/keyrings/percona.gpg] http://${_percTools} ${_SQL_OS_CODE} main" >> ${_percList}
      else
        echo "deb http://${_percTools} ${_SQL_OS_CODE} main" >> ${_percList}
        echo "deb-src http://${_percTools} ${_SQL_OS_CODE} main" >> ${_percList}
      fi
      echo " " >> ${_percList}
      echo "## Percona Telemetry APT Repository" >> ${_percList}
      if [ -e "/etc/apt/keyrings/percona.gpg" ]; then
        echo "deb [signed-by=/etc/apt/keyrings/percona.gpg] http://${_percTelem} ${_SQL_OS_CODE} main" >> ${_percList}
        echo "deb-src [signed-by=/etc/apt/keyrings/percona.gpg] http://${_percTelem} ${_SQL_OS_CODE} main" >> ${_percList}
      else
        echo "deb http://${_percTelem} ${_SQL_OS_CODE} main" >> ${_percList}
        echo "deb-src http://${_percTelem} ${_SQL_OS_CODE} main" >> ${_percList}
      fi
      echo " " >> ${_percList}
      echo "## Percona Release APT Repository" >> ${_percList}
      if [ -e "/etc/apt/keyrings/percona.gpg" ]; then
        echo "deb [signed-by=/etc/apt/keyrings/percona.gpg] http://${_percPrelr} ${_SQL_OS_CODE} main" >> ${_percList}
        echo "deb-src [signed-by=/etc/apt/keyrings/percona.gpg] http://${_percPrelr} ${_SQL_OS_CODE} main" >> ${_percList}
      else
        echo "deb http://${_percPrelr} ${_SQL_OS_CODE} main" >> ${_percList}
        echo "deb-src http://${_percPrelr} ${_SQL_OS_CODE} main" >> ${_percList}
      fi
    fi
    chmod 644 ${_percList}
    echo -e 'Package: *\nPin: release o=Percona Development Team\nPin-Priority: 1001' > /etc/apt/preferences.d/00percona.pref
    _apt_clean_update
  fi

  if [ "${_DB_SERVER}" = "MySQL" ] && [ "${_SQL_DEB_SRC_UPDATE}" = "YES" ]; then
    rm -f /etc/apt/sources.list.d/mariadb*
    rm -f /etc/apt/sources.list.d/ourdelta*
    rm -f /etc/apt/sources.list.d/percona*
    rm -f /etc/apt/sources.list.d/mysql*
    _percList="/etc/apt/sources.list.d/mysql-release.list"
    if [ "${_DB_V}" = "8.4" ] || [ "${_DB_SERIES}" = "8.4" ]; then
      _percRepo="repo.mysql.com/apt/debian/"
    fi
    echo "## MySQL Server APT Repository" > ${_percList}
    if [ -e "/etc/apt/keyrings/mysql.gpg" ]; then
      echo "deb [signed-by=/etc/apt/keyrings/mysql.gpg] http://${_percRepo} ${_SQL_OS_CODE} mysql-8.4-lts mysql-tools" >> ${_percList}
      echo "deb-src [signed-by=/etc/apt/keyrings/mysql.gpg] http://${_percRepo} ${_SQL_OS_CODE} mysql-8.4-lts mysql-tools" >> ${_percList}
    else
      echo "deb http://${_percRepo} ${_SQL_OS_CODE} mysql-8.4-lts mysql-tools" >> ${_percList}
      echo "deb-src http://${_percRepo} ${_SQL_OS_CODE} mysql-8.4-lts mysql-tools" >> ${_percList}
    fi
    chmod 644 ${_percList}
    echo -e 'Package: *\nPin: release o=MySQL Development Team\nPin-Priority: 1001' > /etc/apt/preferences.d/00mysql.pref
    ### Temporary cleanup until MySQL updates gpg keys
    mv -f ${_percList} /var/backups/
    mv -f /etc/apt/preferences.d/00mysql.pref /var/backups/
    mv -f /etc/apt/keyrings/mysql.gpg /var/backups/
    _apt_clean_update
  fi
}

#
# Only supported upgrade path allowed.
_sql_strict_upgrade_path() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _sql_strict_upgrade_path"
  fi
  _SQL_UPGRADE=NO
  # Server binary first (--no-defaults so a rejected my.cnf directive cannot
  # kill the probe), client only as fallback: the staging and reinstall
  # decisions must follow the binary that owns the datadir, not a client a
  # partial apt transaction may already have advanced.
  _NOW_DB_V=
  if [ -x "/usr/sbin/mysqld" ]; then
    _NOW_DB_V=$(/usr/sbin/mysqld --no-defaults -V 2>&1 \
      | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' \
      | head -1 \
      | cut -d"." -f1,2)
  fi
  _DBS_TEST="$(which mysql)"
  if [ -z "${_NOW_DB_V}" ] && [ ! -z "${_DBS_TEST}" ]; then
    _NOW_DB_V=$(mysql -V 2>&1 \
      | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' \
      | head -1 \
      | cut -d"." -f1,2)
  fi
  if [ ! -z "${_NOW_DB_V}" ]; then
    if [[ ! "${_NOW_DB_V}" =~ (^)"${_DB_SERIES}" ]]; then
      _SQL_FORCE_REINSTALL=YES
    fi
    if [[ "${_NOW_DB_V}" =~ "available" ]]; then
      _SQL_FORCE_REINSTALL=NO
    fi
  else
    _SQL_FORCE_REINSTALL=YES
  fi
  if [ "${_FULL_FORCE_REINSTALL}" = "YES" ]; then
    _ALL_FORCE_REINSTALL=YES
  else
    _ALL_FORCE_REINSTALL=NO
  fi
  if [[ "${_NOW_DB_V}" =~ (^)"5.7" ]] \
    && [ ! -z "${_DB_SERIES}" ] \
    && [ "${_DB_SERIES}" != "5.7" ] \
    && [ "${_DB_SERIES}" != "8.0" ]; then
    # Stage 5.7 through 8.0 for THIS run only, never persisted: the durable
    # sed here destroyed the operator's 8.4 target on distros with no cnf
    # re-assertion, so an interrupted two-step could never resume its second
    # leg. With run-scoped staging a completed 8.0 leg resumes toward the
    # cnf/marker-asserted target on the next run (the launcher still honours
    # explicit percona-X.Y selectors and /root/.percona.X.Y.cnf markers).
    _DB_SERIES=8.0
    export _DB_SERIES=8.0
    export _SQL_UPGRADE=YES
    # The install messages name the version this run installs, not the
    # cnf's final target.
    _DBS_VRN="${_PERCONA_8_0_VRN}"
  fi
  if [ "${_SQL_FORCE_REINSTALL}" = "YES" ] \
    || [ "${_ALL_FORCE_REINSTALL}" = "YES" ]; then
    export _SQL_UPGRADE=YES
    export _myCnfUpdate=YES
  fi
  if [ "${_SQL_UPGRADE}" = "YES" ]; then
    mysql -u root -e "SET GLOBAL innodb_fast_shutdown = 0;" &> /dev/null
  fi
}

#
# Never downgrade the database server. A _DB_SERIES that resolves lower than
# the installed series -- a hand edit, a cnf without the line (the default is
# 5.7), or a value this installer does not know (read as 5.7) -- would make
# the run switch the Percona apt source, reinstall the server at the older
# series and hand it a datadir the newer one wrote. The installed series
# wins: keep it for this run, write it back to the cnf so the next run is
# quiet, and say so. Runs right after the cnf is read or written, before any
# apt source, client library or package decision uses it.
_sql_series_never_downgrade() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _sql_series_never_downgrade"
  fi
  local _insV=""
  # The same probe as the reinstall decision in _sql_strict_upgrade_path:
  # the server binary first (--no-defaults so a rejected my.cnf directive
  # cannot kill the probe), then the client, but only beside a datadir -- a
  # torn transaction that removed the server; a stray client alone protects
  # nothing. A configured series at or above the probed one is never touched.
  if [ -x "/usr/sbin/mysqld" ]; then
    _insV=$(/usr/sbin/mysqld --no-defaults -V 2>&1 \
      | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' \
      | head -1 \
      | cut -d"." -f1,2)
  fi
  if [ -z "${_insV}" ] && [ -d "/var/lib/mysql/mysql" ] \
    && [ ! -z "$(which mysql)" ]; then
    _insV=$(mysql -V 2>&1 \
      | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' \
      | head -1 \
      | cut -d"." -f1,2)
  fi
  case "${_insV}" in
    8.0|8.4) ;;
    *) return 0 ;;
  esac
  [ "${_DB_SERIES}" = "${_insV}" ] && return 0
  local _lowV=$(printf '%s\n%s\n' "${_DB_SERIES}" "${_insV}" | sort -V | head -1)
  [ "${_lowV}" = "${_insV}" ] && return 0
  _msg "ALRT: _DB_SERIES resolves to Percona ${_DB_SERIES}, older than the installed ${_insV}: a downgrade is never done"
  _msg "ALRT: This run keeps Percona ${_insV} and sets _DB_SERIES=${_insV} in ${_barCnf}"
  _DB_SERIES="${_insV}"
  if [ "${_insV}" = "8.4" ]; then
    _DBS_VRN="${_PERCONA_8_4_VRN}"
  else
    _DBS_VRN="${_PERCONA_8_0_VRN}"
  fi
  if [ -e "${_barCnf}" ]; then
    if grep -q "^_DB_SERIES=" "${_barCnf}"; then
      sed -i "s/^_DB_SERIES=.*/_DB_SERIES=${_insV}/g" "${_barCnf}"
    else
      echo "_DB_SERIES=${_insV}" >> "${_barCnf}"
    fi
    wait
  fi
}

#
# Sets _SQL_INS_V to the installed server's series, empty when there is none:
# the probe of _sql_series_never_downgrade.
_sql_installed_series() {
  _SQL_INS_V=""
  if [ -x "/usr/sbin/mysqld" ]; then
    _SQL_INS_V=$(/usr/sbin/mysqld --no-defaults -V 2>&1 \
      | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' \
      | head -1 \
      | cut -d"." -f1,2)
  fi
  if [ -z "${_SQL_INS_V}" ] && [ -d "/var/lib/mysql/mysql" ] \
    && [ -n "$(which mysql)" ]; then
    _SQL_INS_V=$(mysql -V 2>&1 \
      | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' \
      | head -1 \
      | cut -d"." -f1,2)
  fi
}

#
# xmass keeps the binary log's days in its replication file by the only name
# 5.7 has, expire_logs_days. 8.0 takes both names, 8.4 does not start on the
# old one. On 8.0 and newer the line gets the new name and the same time in
# seconds, in its place: the standby's hold block in that file is found by
# position. A file that holds the line twice, or both names, was edited by
# hand and is left for _sql_removed_setting_holds_series to name.
_sql_xmass_binlog_expiry_rename() {
  local _dir _cnf _days _secs
  _sql_installed_series
  case "${_SQL_INS_V}" in
    ""|5.*) return 0 ;;
  esac
  while IFS= read -r _dir; do
    _cnf="${_dir}/xmass_gtid.cnf"
    [ -f "${_cnf}" ] || continue
    grep -qE '^[[:space:]]*binlog[-_]expire[-_]logs[-_]seconds' "${_cnf}" && continue
    _days=$(sed -nE 's/^[[:space:]]*expire[-_]logs[-_]days[[:space:]]*=[[:space:]]*([0-9]+)[[:space:]]*(#.*)?$/\1/p' "${_cnf}")
    [[ "${_days}" =~ ^[0-9]+$ ]] || continue
    _secs=$(( 10#${_days} * 86400 ))
    sed -i -E "s/^([[:space:]]*)expire[-_]logs[-_]days[[:space:]]*=[[:space:]]*[0-9]+([[:space:]]*(#.*)?)$/\1binlog_expire_logs_seconds   = ${_secs}\2/" "${_cnf}"
    _msg "INFO: ${_cnf}: expire_logs_days = ${_days} is now binlog_expire_logs_seconds = ${_secs}, the name Percona 8.4 takes"
  done < <(sed -nE 's#^[[:space:]]*!includedir[[:space:]]+(.*[^/[:space:]])/*[[:space:]]*$#\1#p' /etc/mysql/my.cnf 2> /dev/null)
}

#
# What each step to the next series took away, so that the new mysqld stops at
# its start on it. Written with dashes, which mysqld reads as underscores;
# name-* is a plugin's whole family, name:VALUE a value no longer taken.
# Sources: the reference manual's page "Server and Status Variables and Options
# Added, Deprecated, or Removed", for 8.0 and for 8.4, and for Percona's own
# settings the option tables of 5.7.44, 8.0.46 and 8.4.13 side by side, each
# name then tried in a file of its own. Left out: what no settings file can
# hold on the older series, and innodb_api_*, which the 8.4 page lists and
# 8.4.13 still takes.
_SQL_GONE_IN_8_0="bootstrap csv-mode date-format datetime-format des-key-file
  disable-partition-engine-check encrypt-binlog extra-max-connections extra-port
  group-replication-allow-local-disjoint-gtids-join ignore-builtin-innodb
  ignore-db-dir innodb-background-scrub-data-check-interval
  innodb-background-scrub-data-compressed innodb-background-scrub-data-interval
  innodb-background-scrub-data-uncompressed innodb-checksums
  innodb-default-encryption-key-id innodb-encrypt-tables
  innodb-encryption-rotate-key-age innodb-encryption-rotation-iops
  innodb-encryption-threads innodb-file-format innodb-file-format-check
  innodb-file-format-max innodb-immediate-scrub-data-uncompressed
  innodb-kill-idle-transaction innodb-large-prefix innodb-locks-unsafe-for-binlog
  innodb-max-bitmap-file-size innodb-max-changed-pages innodb-scrub-log
  innodb-scrub-log-speed innodb-show-verbose-locks innodb-stats-sample-pages
  innodb-support-xa innodb-track-changed-pages innodb-undo-logs
  innodb-use-global-flush-log-at-trx-commit internal-tmp-disk-storage-engine
  log-builtin-as-identified-by-password log-syslog log-syslog-facility
  log-syslog-include-pid log-syslog-tag log-warnings max-binlog-files max-tmp-tables
  metadata-locks-cache-size metadata-locks-hash-instances multi-range-count
  old-passwords partition query-cache-limit query-cache-min-res-unit
  query-cache-size query-cache-strip-comments query-cache-type
  query-cache-wlock-invalidate query-response-time-* secure-auth
  show-compatibility-56 sql-mode:NO_AUTO_CREATE_USER sync-frm temp-pool time-format
  tokudb-*"
_SQL_GONE_IN_8_4="abort-slave-event-count admin-ssl audit-log-filter-*
  authentication-fido-rp-id avoid-temporal-upgrade
  binlog-transaction-dependency-tracking character-set-client-handshake
  daemon-memcached-* default-authentication-plugin disconnect-slave-event-count
  expire-logs-days group-replication-ip-whitelist
  group-replication-recovery-complete-at innodb innodb-parallel-dblwr-encrypt
  innodb-parallel-doublewrite-path keyring-encrypted-file-data
  keyring-encrypted-file-password keyring-file-data keyring-oci-* keyring-vault-*
  language log-bin-use-v1-row-events master-info-file master-info-repository new
  no-dd-upgrade old old-style-user-limits relay-log-info-file
  relay-log-info-repository show-old-temporals skip-host-cache
  slave-rows-search-algorithms ssl transaction-write-set-extraction"

#
# Reads the settings files as mysqld does: every !includedir (its *.cnf only,
# a dot file too) and !include, no file the world can write, and the sections
# the server reads. Prints <file>, line <n>: <setting> for each one that is
# gone. Arguments: the names gone, the sections, the names BOA itself puts
# right in /etc/mysql/my.cnf, then the files. A loose- name matches nothing, as
# it stops no server; 8.4 keeps skip-new though it dropped new.
# shellcheck disable=SC2016
_SQL_GONE_PL='use strict;
  my ($gone, $read, $mended, @top) = @ARGV;
  my ($g, $r, $m) = map { my %h = map { $_ => 1 } split(" ", $_); \%h } $gone, $read, $mended;
  my %seen;
  sub is_gone {
    my ($name, $value) = @_;
    (my $n = $name) =~ tr/_/-/;
    return "" if $n eq "skip-new";
    (my $b = $n) =~ s/^(?:skip|disable|enable|maximum|minimum)-//;
    for my $x ($n, $b) {
      return $name if $g->{$x};
      my $p = $x;
      while ($p =~ s/-[^-]*$//) { return $name if $g->{"$p-*"} }
    }
    for my $w (split(/[\s,"\x27]+/, $value)) {
      return "$w in $name" if $g->{"$n:\U$w"};
    }
    return "";
  }
  sub read_file {
    my ($f) = @_;
    my @s = stat($f) or return;
    return if !-f _ || $s[2] & 02 || $seen{"$s[0]:$s[1]"}++;
    open(my $h, "<", $f) or return;
    my ($n, $in) = (0, "");
    while (my $l = <$h>) {
      $n++;
      $l =~ s/^\s+|\s+$//g;
      if ($l =~ /^!includedir\s+(.+)$/) {
        (my $d = $1) =~ s{/+$}{};
        opendir(my $o, $d) or next;
        read_file("$d/$_") for sort grep { /\.cnf$/ } readdir($o);
      } elsif ($l =~ /^!include\s+(.+)$/) {
        read_file($1);
      } elsif ($l =~ /^\[\s*([^\]]*?)\s*\]/) {
        $in = lc($1);
      } elsif ($r->{$in} && $l =~ /^([^\s=#;]+)\s*(?:=\s*(.*))?/) {
        my ($k, $v) = ($1, defined($2) ? $2 : "");
        next if $f eq "/etc/mysql/my.cnf" && $m->{$k};
        my $x = is_gone($k, $v);
        print "$f, line $n: $x\n" if $x ne "";
      }
    }
  }
  read_file($_) for @top;'

#
# A step to the next series is not made while a file mysqld reads holds a
# setting that series took away: the package starts the new server as it is
# installed, the server stops on the first such line, and the run would leave
# the box with no database. The run keeps the installed series and names the
# file and the line; _DB_SERIES in the cnf stays as it was asked for. Runs
# after _sql_series_never_downgrade, before any apt source, client library or
# package decision uses the series. _SQL_STEP_HELD tells the rest of the run
# that this gate, or one of the two below, held the step.
_SQL_STEP_HELD=NO
_sql_removed_setting_holds_series() {
  local _toV _gone _own _hits _l
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _sql_removed_setting_holds_series"
  fi
  _sql_installed_series
  case "${_SQL_INS_V}:${_DB_SERIES}" in
    5.7:8.0|5.7:8.4) _toV=8.0; _gone="${_SQL_GONE_IN_8_0}" ;;
    8.0:8.4) _toV=8.4; _gone="${_SQL_GONE_IN_8_4}" ;;
    *) return 0 ;;
  esac
  # _sql_conf_update puts these right for the new series by itself: language in
  # any my.cnf, the others only where BOA keeps the file.
  _own="language"
  if [ "${_CUSTOM_CONFIG_SQL}" != "YES" ]; then
    _own="${_own} log_syslog log_syslog_facility log_syslog_include_pid log_syslog_tag default_authentication_plugin"
  fi
  _hits=$(perl -e "${_SQL_GONE_PL}" "${_gone}" \
    "mysqld server mysql_cluster mysqld-${_toV}" "${_own}" \
    /etc/mysql/my.cnf /etc/my.cnf /root/.my.cnf 2> /dev/null)
  [ -z "${_hits}" ] && return 0
  _msg "ALRT: Percona ${_toV} no longer takes what stands below and would not start with it: this run keeps Percona ${_SQL_INS_V}"
  while IFS= read -r _l; do
    _msg "ALRT:   ${_l}"
  done <<< "${_hits}"
  _msg "ALRT: Take it out of the file, then run the upgrade to Percona ${_DB_SERIES} again"
  _SQL_STEP_HELD=YES
  _DB_SERIES="${_SQL_INS_V}"
  if [ "${_SQL_INS_V}" = "8.0" ]; then
    _DBS_VRN="${_PERCONA_8_0_VRN}"
  else
    _DBS_VRN="${_PERCONA_5_7_VRN}"
  fi
}

#
# A step to the next series is not made while a disk the server writes to has
# too little room for it. The new server's first start writes the dictionary
# anew and something into every table's file; a disk that fills up in the
# middle of that leaves a folder whose old dictionary is gone and whose new
# one was never finished, and no server opens it again. What it takes goes by
# the number of tables, not by their size: some 42 MB a thousand from 5.7 to
# 8.0, all of it together. Asked for are 2 GB and 100 MB a thousand, and of a
# disk that holds a part of it, the logs or undo, 512 MB and as much a table.
# In tmpdir the server was never seen to take more than 20 MB: 128 MB there.
# Before that step 5.7 also rebuilds, one after the other, each table that
# still holds a date in the format of 5.5: the largest one is asked for on
# top, since its copy stands beside it. Runs after
# _sql_removed_setting_holds_series, in the same manner.
_sql_short_room_holds_series() {
  local _toV _tbl _more _old=0 _oldT="" _up _ans _k _v _d _n _mnt _free _low="" _l
  local -A _ask=() _have=()
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _sql_short_room_holds_series"
  fi
  _sql_installed_series
  case "${_SQL_INS_V}:${_DB_SERIES}" in
    5.7:8.0|5.7:8.4) _toV=8.0 ;;
    8.0:8.4) _toV=8.4 ;;
    *) return 0 ;;
  esac
  _tbl=$(find -H /var/lib/mysql -mindepth 2 -maxdepth 2 \
    \( -name '*.frm' -o -name '*.ibd' -o -name '*.MYI' \) 2> /dev/null \
    | sed -E 's/\.(frm|ibd|MYI)$//' | sort -u | wc -l)
  _more=$(( _tbl * 102 ))
  # A server that does not answer may be down because of a step that was cut
  # off, and then the step is its cure: only its folder's disk is asked.
  _up=$(timeout -k 5 60 mysql -u root -N -e "SELECT 1" 2> /dev/null)
  if [ "${_up}" != "1" ]; then
    _msg "INFO: MySQL does not answer: of the disks it writes to, only that of its folder is asked for room"
  elif [ "${_SQL_INS_V}" = "5.7" ]; then
    _ans=$(timeout -k 5 600 mysql -u root -N -B -e "SET show_old_temporals = ON;
      SELECT (t.data_length + t.index_length) DIV 1024, CONCAT(t.table_schema, '.', t.table_name)
      FROM information_schema.columns c
      JOIN information_schema.tables t USING (table_schema, table_name)
      WHERE c.column_type LIKE '%5.5 binary format%' AND t.table_type = 'BASE TABLE'
      ORDER BY 1 DESC LIMIT 1" 2> /dev/null) \
      || _low="The tables with a date in the format of 5.5 could not be asked for"$'\n'
    IFS=$'\t' read -r _old _oldT <<< "${_ans}"
    [[ "${_old}" =~ ^[0-9]+$ ]] || _old=0
  fi
  # The folder itself, behind a link where there is one, and each place the
  # settings send a part of it to. Of several on one disk the most counts.
  while IFS=$'\t' read -r _k _v; do
    case "${_k}" in
      datadir) _n=$(( 2097152 + _more + _old )) ;;
      *tmpdir) _n=131072 ;;
      *) _n=$(( 524288 + _more )) ;;
    esac
    while IFS= read -r _d; do
      [ -n "${_d}" ] && [ "${_d}" != "NULL" ] || continue
      [[ "${_d}" == /* ]] || _d="/var/lib/mysql/${_d}"
      [[ "${_k}" == *_basename ]] && _d="${_d%/*}"
      read -r _free _mnt <<< "$(LC_ALL=C timeout -k 5 60 df -Pk -- "${_d}/" 2> /dev/null \
        | awk 'NR == 2 {m = $6; for (i = 7; i <= NF; i++) m = m " " $i; print $4, m}')"
      if [[ ! "${_free}" =~ ^[0-9]+$ ]]; then
        _low="${_low}${_d}: its free room could not be read"$'\n'
        continue
      fi
      _have[${_mnt}]="${_free}"
      [ "${_n}" -gt "${_ask[${_mnt}]:-0}" ] && _ask[${_mnt}]="${_n}"
    done <<< "${_v//:/$'\n'}"
  done < <(
    printf 'datadir\t%s\n' /var/lib/mysql
    [ "${_up}" = "1" ] && timeout -k 5 60 mysql -u root -N -B -e "SHOW GLOBAL VARIABLES WHERE Variable_name IN
      ('tmpdir', 'innodb_tmpdir', 'innodb_undo_directory', 'innodb_log_group_home_dir',
      'innodb_data_home_dir', 'log_bin_basename', 'relay_log_basename')" 2> /dev/null
  )
  for _mnt in "${!_ask[@]}"; do
    [ "${_have[${_mnt}]}" -ge "${_ask[${_mnt}]}" ] && continue
    _low="${_low}${_mnt}: $(( _have[${_mnt}] / 1024 )) MB free, $(( (_ask[${_mnt}] + 1023) / 1024 )) MB wanted"$'\n'
  done
  [ -z "${_low}" ] && return 0
  [ "${_old}" -gt 0 ] \
    && _low="${_low}$(( (_old + 1023) / 1024 )) MB of it for a second copy of ${_oldT}, which holds a date in the format of 5.5"$'\n'
  _msg "ALRT: The step to Percona ${_toV} converts a database of ${_tbl} tables, and a disk it writes to has too little room: this run keeps Percona ${_SQL_INS_V}"
  while IFS= read -r _l; do
    [ -n "${_l}" ] && _msg "ALRT:   ${_l}"
  done <<< "${_low}"
  _msg "ALRT: Make room there, then run the upgrade to Percona ${_DB_SERIES} again"
  _SQL_STEP_HELD=YES
  _DB_SERIES="${_SQL_INS_V}"
  if [ "${_SQL_INS_V}" = "8.0" ]; then
    _DBS_VRN="${_PERCONA_8_0_VRN}"
  else
    _DBS_VRN="${_PERCONA_5_7_VRN}"
  fi
}

#
# No step from 5.7 to 8.0 is made while a table is in an old format that this
# run will not mend: 8.0 does not start on a folder that holds one. The
# mysql_upgrade before the step rebuilds what 5.7 names by CHECK TABLE ... FOR
# UPGRADE, which writes nothing, but
# - a standing mirror is read-only, so nothing is rebuilt there: every table
#   5.7 names holds the step, and is rebuilt on the active, whose statement
#   the mirror repeats;
# - 5.7 does not name a table whose file carries its own number or a higher
#   one, as MariaDB 10 writes it, whatever it holds: a date in the format of
#   5.5 is asked for by itself, on every server.
# Runs after _sql_short_room_holds_series, in the same manner.
_sql_old_table_holds_series() {
  local _out="" _dates="" _tabs="" _bad="" _n _s _t _l _where="here" _mir=NO
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _sql_old_table_holds_series"
  fi
  _sql_installed_series
  case "${_SQL_INS_V}:${_DB_SERIES}" in
    5.7:8.0|5.7:8.4) ;;
    *) return 0 ;;
  esac
  # a package swap cut off before the new server came: there is none to ask,
  # and this run has to install one
  [ -x "/usr/sbin/mysqld" ] || return 0
  [ -e "/root/.standby.cnf" ] && _mir=YES
  if [ "$(timeout -k 5 60 mysql -u root -N -e "SELECT 1" 2> /dev/null)" != "1" ]; then
    # down because of a step cut off, and the step is its cure; a mirror is
    # asked again once this run has brought its server back
    if [ "${_mir}" = "NO" ]; then
      _msg "INFO: MySQL does not answer: tables in an old format, with which Percona 8.0 does not start, are not asked for"
      return 0
    fi
    _bad=YES
  else
    _dates=$(timeout -k 5 600 mysql -u root -N -B -e "SET show_old_temporals = ON;
      SELECT DISTINCT t.table_schema, t.table_name FROM information_schema.columns c
      JOIN information_schema.tables t USING (table_schema, table_name)
      WHERE c.column_type LIKE '%5.5 binary format%' AND t.table_type = 'BASE TABLE'" 2> /dev/null) || _bad=YES
  fi
  if [ -z "${_bad}" ] && [ "${_mir}" = "YES" ]; then
    if _out=$(mktemp /run/boa-sql-old-tables.XXXXXX); then
      _sql_table_walk "Asking for tables that Percona 8.0 needs rebuilt (mysqlcheck)" \
        "mysqlcheck -u root -A --check-upgrade --silent > ${_out} 2> /dev/null && echo 'BOA: asked' >> ${_out}"
      grep -qx 'BOA: asked' "${_out}" || _bad=YES
      # a line with the table's name, then what there is to say of it; only
      # a table with old partitions has another cure, which 5.7 names
      _tabs=$( {
        awk '/^[A-Za-z]+ *: / {
          if ($0 ~ /Table (upgrade|rebuild) required/) print t
          else if ($0 ~ /Partitioning upgrade required/) {sub(/^[A-Za-z]+ *: /, ""); print t ": " $0}
          next} {t = $0}' "${_out}"
        tr '\t' '.' <<< "${_dates}"
      } | sed '/^$/d' | sort -u)
      rm -f "${_out}"
    else
      _bad=YES
    fi
  elif [ -z "${_bad}" ]; then
    while IFS=$'\t' read -r _s _t; do
      [ -n "${_t}" ] || continue
      _l=$(timeout -k 5 600 mysql -u root -N -B \
        -e "CHECK TABLE \`${_s//\`/\`\`}\`.\`${_t//\`/\`\`}\` FOR UPGRADE" 2> /dev/null) || _bad=YES
      [[ "${_l}" =~ (upgrade|rebuild)\ required ]] || _tabs="${_tabs}${_s}.${_t}"$'\n'
    done <<< "${_dates}"
    _tabs="${_tabs%$'\n'}"
  fi
  if [ -n "${_bad}" ]; then
    _msg "ALRT: Tables in an old format, with which Percona 8.0 does not start, could not be asked for (does MySQL answer?): this run keeps Percona 5.7"
  elif [ -z "${_tabs}" ]; then
    return 0
  else
    _n=$(grep -c . <<< "${_tabs}")
    if [ "${_mir}" = "YES" ]; then
      _where="on the active server, while both run 5.7"
      _msg "ALRT: Tables in an old format: ${_n}. Percona 8.0 does not start with them, and a standing mirror cannot rebuild them: this run keeps Percona 5.7"
    else
      _msg "ALRT: Tables with a date in the format of 5.5 that Percona 5.7 does not rebuild by itself: ${_n}. Percona 8.0 does not start with them: this run keeps Percona 5.7"
    fi
    while IFS= read -r _l; do
      _msg "ALRT:   ${_l}"
    done < <(head -n 20 <<< "${_tabs}")
    [ "${_n}" -gt 20 ] && _msg "ALRT:   and $(( _n - 20 )) more"
    _msg "ALRT: Give for each of them ${_where}: ALTER TABLE <database>.<table> FORCE"
    _msg "ALRT: That makes the table anew: it takes room for a second copy, and writes to the table wait meanwhile"
  fi
  _msg "ALRT: Then run the upgrade to Percona ${_DB_SERIES} again"
  _SQL_STEP_HELD=YES
  _DB_SERIES="${_SQL_INS_V}"
  _DBS_VRN="${_PERCONA_5_7_VRN}"
}

#
# The replica of this server: _RPL_IO and _RPL_SQL, its two threads as the
# server names them, and _RPL_ERR, its own last error with the number. Status
# 1 when none is configured, 2 when the server gives no answer. 8.4 dropped
# SHOW SLAVE STATUS, and 5.7 has no other.
_sql_replica_read() {
  local _st _k _n
  _RPL_IO=""
  _RPL_SQL=""
  _RPL_ERR=""
  _st=$(mysql -u root -e "SHOW REPLICA STATUS\G" 2> /dev/null) \
    || _st=$(mysql -u root -e "SHOW SLAVE STATUS\G" 2> /dev/null) \
    || return 2
  [ -n "${_st}" ] || return 1
  _RPL_IO=$(sed -nE 's/^ *(Replica|Slave)_IO_Running: *//p' <<< "${_st}" | head -1)
  _RPL_SQL=$(sed -nE 's/^ *(Replica|Slave)_SQL_Running: *//p' <<< "${_st}" | head -1)
  for _k in SQL IO; do
    _n=$(sed -nE "s/^ *Last_${_k}_Errno: *//p" <<< "${_st}" | head -1)
    if [ -n "${_n}" ] && [ "${_n}" != "0" ]; then
      _RPL_ERR="error ${_n}: $(sed -nE "s/^ *Last_${_k}_Error: *//p" <<< "${_st}" | head -1)"
      break
    fi
  done
}

#
# A standby's replica and a step to the next series. 5.7 keeps the replica's
# position in files, 8.0 may leave it there, and 8.4 no longer reads them: it
# comes up with both threads stopped and no error anywhere, until the first
# START REPLICA, which takes the position from the GTID set. So a run that
# changes the series notes, right before the package swap, whether both
# threads ran (a receiver that is connecting does), and the same run, or the
# next one when this one is cut off, starts a replica that ran and looks until
# it does. A replica somebody had stopped before the step is never started by
# this, and a note older than a day starts nothing. Without a note the second
# half does nothing at all. The start itself is given before the walk over
# every table, which takes hours on a large server; the look at the end of the
# stage stays, for a run that is cut off and for a replica that stops
# meanwhile.
_SQL_REPLICA_NOTE="/etc/boa/control/standby-replica-before-sql-step.txt"
_sql_standby_replica_note() {
  local _was=UNREAD _at _oWas _oTo _oAt
  [ -e "/root/.standby.cnf" ] || return 0
  _at=$(date +%s)
  _sql_replica_read
  case "$?" in
    0)
      _was=STOPPED
      if [ "${_RPL_SQL}" = "Yes" ] && [[ "${_RPL_IO}" =~ ^(Yes|Connecting)$ ]]; then
        _was=RAN
      elif [ -n "${_RPL_ERR}" ]; then
        # said now: the error is gone once the new server is up
        _msg "ALRT: This standby does not replicate, and did not before this step: receiver ${_RPL_IO}, applier ${_RPL_SQL}, ${_RPL_ERR}"
      fi
      ;;
    1)
      rm -f "${_SQL_REPLICA_NOTE}"
      return 0
      ;;
    *)
      # a server that is down after a run cut off in its swap: what that run
      # noted stands, with its hour
      if [ -e "${_SQL_REPLICA_NOTE}" ]; then
        read -r _oWas _oTo _oAt < "${_SQL_REPLICA_NOTE}"
        _was="${_oWas:-UNREAD}"
        _at="${_oAt:-0}"
      fi
      ;;
  esac
  mkdir -p /etc/boa/control 2> /dev/null
  if ! { echo "${_was} ${_DB_SERIES} ${_at}" > "${_SQL_REPLICA_NOTE}.new" \
    && mv -f "${_SQL_REPLICA_NOTE}.new" "${_SQL_REPLICA_NOTE}"; } 2> /dev/null; then
    _msg "ALRT: ${_SQL_REPLICA_NOTE} could not be written: look after this step whether the standby replicates"
  fi
}
_sql_standby_replica_resume() {
  local _was _to _at _rc _i _age _left _sErr="" _sent=NO
  [ -e "${_SQL_REPLICA_NOTE}" ] || return 0
  read -r _was _to _at < "${_SQL_REPLICA_NOTE}"
  _age=-1
  [[ "${_at}" =~ ^[0-9]+$ ]] && _age=$(( $(date +%s) - _at ))
  # Promoted since, or its marker gone for a moment: nothing is done without
  # it, and the note lasts its day
  if [ ! -e "/root/.standby.cnf" ]; then
    if [ "${_age}" -lt 0 ] || [ "${_age}" -gt 86400 ]; then
      rm -f "${_SQL_REPLICA_NOTE}"
    fi
    return 0
  fi
  _sql_installed_series
  # the step was not made
  if [ "${_SQL_INS_V}" != "${_to}" ]; then
    rm -f "${_SQL_REPLICA_NOTE}"
    return 0
  fi
  if [ "${_was}" = "RAN" ] \
    && { [ "${_age}" -lt 0 ] || [ "${_age}" -gt 86400 ]; }; then
    _was=OLD
  fi
  for _i in $(seq 1 30); do
    _sql_replica_read
    _rc=$?
    [ "${_rc}" -eq 1 ] && break
    [ "${_rc}" -eq 0 ] && [ "${_RPL_IO}${_RPL_SQL}" = "YesYes" ] && break
    if [ "${_rc}" -eq 0 ] \
      && { [ "${_RPL_IO}" = "No" ] || [ "${_RPL_SQL}" = "No" ]; }; then
      [ "${_was}" = "RAN" ] || break
      if [ "${_sent}" = "NO" ]; then
        # a refused start stands in no status field
        _sErr=$(mysql -u root -e "START REPLICA" 2>&1 | grep -m1 "ERROR")
        _sent=YES
      fi
    fi
    sleep 3
  done
  # No answer in all that time: the next run looks again
  if [ "${_rc}" -eq 2 ]; then
    _msg "ALRT: Whether this standby replicates after the step to Percona ${_to} could not be read: the server does not answer root's client"
    _msg "ALRT: Look with: mysql -e 'SHOW REPLICA STATUS\\G'"
    return 0
  fi
  rm -f "${_SQL_REPLICA_NOTE}"
  _left="receiver ${_RPL_IO:-none}, applier ${_RPL_SQL:-none}"
  if [ "${_rc}" -eq 1 ]; then
    _msg "ALRT: This standby has no replica any more after the step to Percona ${_to}: it does not replicate"
    _msg "ALRT: Look with: mysql -e 'SHOW REPLICA STATUS\\G'"
  elif [ "${_was}" = "STOPPED" ]; then
    if [ "${_RPL_IO}" = "No" ] || [ "${_RPL_SQL}" = "No" ]; then
      _msg "NOTE: This standby's replica was stopped before the step to Percona ${_to} and was not started after it (${_left})"
      _msg "NOTE: To start it: mysql -e 'START REPLICA'"
    else
      _msg "NOTE: This standby's replica was stopped before the step to Percona ${_to}; the new server started it as it came up (${_left})"
    fi
  elif [ "${_RPL_IO}${_RPL_SQL}" = "YesYes" ]; then
    if [ "${_sent}" = "YES" ]; then
      _msg "INFO: This standby's replica was started again after the step to Percona ${_to} and runs"
    fi
  else
    _msg "ALRT: This standby does not replicate after the step to Percona ${_to}: ${_left}, ${_RPL_ERR:-${_sErr:-no error given}}"
    if [ "${_was}" != "RAN" ] \
      && { [ "${_RPL_IO}" = "No" ] || [ "${_RPL_SQL}" = "No" ]; }; then
      _msg "ALRT: It was not started: whether it ran before the step is not known, or the step is more than a day old"
      _msg "ALRT: To start it: mysql -e 'START REPLICA'"
    else
      _msg "ALRT: Look with: mysql -e 'SHOW REPLICA STATUS\\G'"
    fi
  fi
}

#
# The start before the walk: only for a replica that the note says ran before
# this step and that stands now with no thread or one. Whether it goes on, and
# every other case, is left with the note to _sql_standby_replica_resume. A
# receiver that is connecting needs nothing.
_sql_standby_replica_start_early() {
  local _was _to _at _age _i
  [ -e "${_SQL_REPLICA_NOTE}" ] && [ -e "/root/.standby.cnf" ] || return 0
  read -r _was _to _at < "${_SQL_REPLICA_NOTE}"
  [ "${_was}" = "RAN" ] && [[ "${_at}" =~ ^[0-9]+$ ]] || return 0
  _age=$(( $(date +%s) - _at ))
  if [ "${_age}" -lt 0 ] || [ "${_age}" -gt 86400 ]; then
    return 0
  fi
  _sql_installed_series
  [ "${_SQL_INS_V}" = "${_to}" ] || return 0
  _sql_replica_read || return 0
  [ "${_RPL_IO}" = "No" ] || [ "${_RPL_SQL}" = "No" ] || return 0
  mysql -u root -e "START REPLICA" &> /dev/null
  for _i in $(seq 1 10); do
    _sql_replica_read && [ "${_RPL_IO}${_RPL_SQL}" = "YesYes" ] && break
    sleep 3
  done
  if [ "${_RPL_IO}${_RPL_SQL}" = "YesYes" ]; then
    _msg "INFO: This standby's replica was started again after the step to Percona ${_to} and runs"
  else
    _msg "NOTE: START REPLICA was given after the step to Percona ${_to}, and this standby's replica does not run yet (receiver ${_RPL_IO:-none}, applier ${_RPL_SQL:-none}): the end of this stage says so if it still does not"
  fi
}

#
# Update innodb_log_file_size.
_innodb_log_file_size_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _innodb_log_file_size_update"
  fi
  _check_mysql_version
  _sql_directives_sync
  _check_sql_running
  if [ "${_DB_V}" != "5.7" ]; then
    _msg "INFO: InnoDB redo log capacity will be set to ${_INNODB_REDO_LOG_CAPACITY_MB}..."
  else
    _msg "INFO: InnoDB log file will be set to ${_INNODB_LOG_FILE_SIZE_MB}..."
  fi
  mysql -u root -e "SET GLOBAL innodb_fast_shutdown = 0;" &> /dev/null
  _move_sql stop
  wait
  _IS_MYSQLD_RUNNING=$(pgrep -x mysqld)
  if [ -z "${_IS_MYSQLD_RUNNING}" ]; then
    mkdir -p ${_vBs}/old-sql-ib-log-${_NOW}
    sleep 1
    mv -f /var/lib/mysql/ib_logfile0 ${_vBs}/old-sql-ib-log-${_NOW}/ &> /dev/null
    mv -f /var/lib/mysql/ib_logfile1 ${_vBs}/old-sql-ib-log-${_NOW}/ &> /dev/null
    if [ "${_DB_V}" = "5.7" ] || [ "${_DB_SERIES}" = "5.7" ]; then
      if [ "${_SQL_UPGRADE}" = "NO" ]; then
        if [ -e "/root/.dev.server.cnf" ]; then
          echo "DEBUG1: _DB_SERIES is ${_DB_SERIES}"
          echo "DEBUG1: _DB_V is ${_DB_V}"
          echo "DEBUG1: _SQL_UPGRADE is ${_SQL_UPGRADE}"
          echo "DEBUG1: _INNODB_LOG_FILE_SIZE_MB is ${_INNODB_LOG_FILE_SIZE_MB}"
          echo "DEBUG1: _INNODB_REDO_LOG_CAPACITY_MB is ${_INNODB_REDO_LOG_CAPACITY_MB}"
        fi
        sed -i \
          -e "s/.*innodb_redo_log_capacity.*/#innodb_redo_log_capacity    = ${_INNODB_REDO_LOG_CAPACITY_MB}/g" \
          -e "s/.*innodb_log_file_size.*/innodb_log_file_size    = ${_INNODB_LOG_FILE_SIZE_MB}/g" \
          /etc/mysql/my.cnf &> /dev/null
        echo "innodb_log_file_size    = ${_INNODB_LOG_FILE_SIZE_MB}" > /var/log/boa/.my.innodb_log_file_size.txt
      fi
    fi
    if [ "${_DB_V}" != "5.7" ]; then
      if [ ! -z "${_DB_SERIES}" ] && [ "${_DB_SERIES}" != "5.7" ]; then
        if [ -e "/root/.dev.server.cnf" ]; then
          echo "DEBUG2: _DB_SERIES is ${_DB_SERIES}"
          echo "DEBUG2: _DB_V is ${_DB_V}"
          echo "DEBUG2: _SQL_UPGRADE is ${_SQL_UPGRADE}"
          echo "DEBUG2: _INNODB_LOG_FILE_SIZE_MB is ${_INNODB_LOG_FILE_SIZE_MB}"
          echo "DEBUG2: _INNODB_REDO_LOG_CAPACITY_MB is ${_INNODB_REDO_LOG_CAPACITY_MB}"
        fi
        sed -i \
          -e "s/.*innodb_redo_log_capacity.*/innodb_redo_log_capacity    = ${_INNODB_REDO_LOG_CAPACITY_MB}/g" \
          -e "s/.*innodb_log_file_size.*/#innodb_log_file_size    = ${_INNODB_LOG_FILE_SIZE_MB}/g" \
          /etc/mysql/my.cnf &> /dev/null
        echo "innodb_redo_log_capacity    = ${_INNODB_REDO_LOG_CAPACITY_MB}" > /var/log/boa/.my.innodb_redo_log_capacity.txt
      fi
    fi
    _move_sql start
    wait
  else
    _msg "INFO: Waiting 180s for ${_DB_SERVER} clean shutdown..."
    _move_sql stop
    wait
    sleep 180
    _IS_MYSQLD_RUNNING=$(pgrep -x mysqld)
    if [ -z "${_IS_MYSQLD_RUNNING}" ]; then
      mkdir -p ${_vBs}/old-sql-ib-log-${_NOW}
      sleep 1
      mv -f /var/lib/mysql/ib_logfile0 ${_vBs}/old-sql-ib-log-${_NOW}/ &> /dev/null
      mv -f /var/lib/mysql/ib_logfile1 ${_vBs}/old-sql-ib-log-${_NOW}/ &> /dev/null
      if [ "${_DB_V}" = "5.7" ] || [ "${_DB_SERIES}" = "5.7" ]; then
        if [ "${_SQL_UPGRADE}" = "NO" ]; then
          if [ -e "/root/.dev.server.cnf" ]; then
            echo "DEBUG3: _DB_SERIES is ${_DB_SERIES}"
            echo "DEBUG3: _DB_V is ${_DB_V}"
            echo "DEBUG3: _SQL_UPGRADE is ${_SQL_UPGRADE}"
            echo "DEBUG3: _INNODB_REDO_LOG_CAPACITY_MB is ${_INNODB_REDO_LOG_CAPACITY_MB}"
            echo "DEBUG3: _INNODB_LOG_FILE_SIZE_MB is ${_INNODB_LOG_FILE_SIZE_MB}"
          fi
          sed -i \
            -e "s/.*innodb_redo_log_capacity.*/#innodb_redo_log_capacity    = ${_INNODB_REDO_LOG_CAPACITY_MB}/g" \
            -e "s/.*innodb_log_file_size.*/innodb_log_file_size    = ${_INNODB_LOG_FILE_SIZE_MB}/g" \
            /etc/mysql/my.cnf &> /dev/null
          echo "innodb_log_file_size    = ${_INNODB_LOG_FILE_SIZE_MB}" > /var/log/boa/.my.innodb_log_file_size.txt
        fi
      fi
      if [ "${_DB_V}" != "5.7" ]; then
        if [ ! -z "${_DB_SERIES}" ] && [ "${_DB_SERIES}" != "5.7" ]; then
          if [ -e "/root/.dev.server.cnf" ]; then
            echo "DEBUG4: _DB_SERIES is ${_DB_SERIES}"
            echo "DEBUG4: _DB_V is ${_DB_V}"
            echo "DEBUG4: _SQL_UPGRADE is ${_SQL_UPGRADE}"
            echo "DEBUG4: _INNODB_REDO_LOG_CAPACITY_MB is ${_INNODB_REDO_LOG_CAPACITY_MB}"
            echo "DEBUG4: _INNODB_LOG_FILE_SIZE_MB is ${_INNODB_LOG_FILE_SIZE_MB}"
          fi
          sed -i \
            -e "s/.*innodb_redo_log_capacity.*/innodb_redo_log_capacity    = ${_INNODB_REDO_LOG_CAPACITY_MB}/g" \
            -e "s/.*innodb_log_file_size.*/#innodb_log_file_size    = ${_INNODB_LOG_FILE_SIZE_MB}/g" \
            /etc/mysql/my.cnf &> /dev/null
          echo "innodb_redo_log_capacity    = ${_INNODB_REDO_LOG_CAPACITY_MB}" > /var/log/boa/.my.innodb_redo_log_capacity.txt
        fi
      fi
      _move_sql start
      wait
    else
      if [ "${_DB_V}" != "5.7" ]; then
        _msg "WARN: ${_DB_SERVER} refused to stop, InnoDB redo log capacity size not updated"
      else
        _msg "WARN: ${_DB_SERVER} refused to stop, InnoDB log file size not updated"
      fi
      sleep 5
    fi
  fi
}

#
# With the binary log on, a site's own database login creates its stored
# functions only while log_bin_trust_function_creators is 1 (ERROR 1418 for
# one declared without DETERMINISTIC, NO SQL or READS SQL DATA, ERROR 1419
# otherwise), so a Clone, Migrate or Restore of such a site fails. Where BOA
# turns the binary log on, the trust goes with it, in my.cnf and at runtime,
# as xmass writes it on a pair. Never raised while a replica reads this box's
# binary log: a replica at 0 behind a source at 1 stops its applier on the
# first such function a site creates. While one reads it and this box reads 0
# (or its value cannot be read), or the processlist cannot be read, the trust
# is left as it is and the run says so; a 1 this box already reads (set on the
# replica first, then here) is kept in my.cnf. A reader seen once counts for
# the rest of the run: a series upgrade's own restarts cut the replica, which
# connects again only at its retry interval, after the tuning's rewrite.
_sql_binlog_trust_creators() {
  local _pl
  if ! _pl=$(mysql -u root -BNe "SHOW PROCESSLIST" 2> /dev/null) || [ -z "${_pl}" ]; then
    _msg "ALRT: could not read whether a replica reads this box's binary log:"
    _msg "ALRT: log_bin_trust_function_creators left as it is until the next run"
    return 0
  fi
  if grep -q 'Binlog Dump' <<< "${_pl}"; then
    _BINLOG_READER_SEEN=YES
  fi
  if [ "${_BINLOG_READER_SEEN}" = "YES" ] \
    && [ "$(mysql -u root -BNe "SELECT @@GLOBAL.log_bin_trust_function_creators" 2> /dev/null)" != "1" ]; then
    _msg "ALRT: a replica reads this box's binary log: log_bin_trust_function_creators left as it is,"
    _msg "ALRT: a site's stored function can fail (ERROR 1418 or 1419) until it is 1 here too:"
    _msg "ALRT: set it to 1 on the replica, then here with SET GLOBAL; the next run keeps it in my.cnf"
    return 0
  fi
  # A line of any value, commented or not, becomes the one line; with none,
  # it goes right after binlog_format, in the same section.
  local _t="/etc/mysql/my.cnf.trust.$$"
  local _re='^[[:space:]]*#?[[:space:]]*log_bin_trust_function_creators[[:space:]]*='
  if grep -qE "${_re}" /etc/mysql/my.cnf; then
    awk -v l='log_bin_trust_function_creators = 1' -v r="${_re}" \
      '$0 ~ r { if (!d) print l; d = 1; next } { print }' /etc/mysql/my.cnf > "${_t}"
  else
    awk -v l='log_bin_trust_function_creators = 1' \
      '{ print } /^[[:space:]]*binlog_format[[:space:]]*=/ && !d { print l; d = 1 }' \
      /etc/mysql/my.cnf > "${_t}"
  fi
  if [ -s "${_t}" ] && chmod 644 "${_t}" && mv -f "${_t}" /etc/mysql/my.cnf; then
    :
  else
    rm -f "${_t}"
  fi
  if ! grep -qE '^log_bin_trust_function_creators = 1$' /etc/mysql/my.cnf; then
    _msg "ALRT: log_bin_trust_function_creators = 1 could not be written to /etc/mysql/my.cnf"
  fi
  mysql -u root -e "SET GLOBAL log_bin_trust_function_creators = 1" &> /dev/null
  return 0
}

#
# Update SQL Config.
#
_sql_conf_update() {
  # Mode "directives" (called via _sql_directives_sync) normalizes only the
  # my.cnf version-compatibility directives and skips innodb sizing plus the
  # mysqld restart it triggers. Default (no arg) runs the full config.
  # A second argument names the series to write the directives for instead
  # of the installed one: a series upgrade writes the target's directives
  # BEFORE its package install, because the package's post-install step
  # starts the new server at once with whatever my.cnf holds.
  local _CONF_MODE="${1}"
  local _CONF_SERIES="${2}"
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _sql_conf_update"
  fi
  # Before the pass's first rewrite: my.cnf as the running server read it.
  _sql_cnf_found_copy
  sed -i -e "s/.*innodb_force_recovery/#innodb_force_recovery/g" \
    -e "s/.*innodb_corrupt_table_action/#innodb_corrupt_table_action/g" \
    -e "s/^thread_concurrency.*//g" /etc/mysql/my.cnf &> /dev/null
  _if_hosted_sys
  _check_mysql_version
  if [ "${_CONF_MODE}" = "directives" ] && [ -n "${_CONF_SERIES}" ]; then
    _DB_V="${_CONF_SERIES}"
    [ "${_DEBUG_MODE}" = "YES" ] && _msg "DBST: writing the directives for the ${_DB_V} series ahead of its install"
  fi
  if [ "${_CUSTOM_CONFIG_SQL}" = "NO" ] \
    || [ "${_hostedSys}" = "YES" ]; then
    if [ "${_CUSTOM_CONFIG_SQL}" = "YES" ]; then
      _DO_NOTHING=YES
    else
      # ---------------------------------------------------------------------
      # Reset first: comment out EVERY version-specific logging directive so
      # the file never carries directives from the previously installed
      # Percona version. This is what breaks 5.7 -> 8.0: log_syslog stays
      # enabled and 8.x aborts on the unknown variable.
      # Idempotent: a leading '#' is collapsed, never doubled.
      # ---------------------------------------------------------------------
      sed -i -E \
        -e "s/^#?\s*(log_syslog)/#\1/" \
        -e "s/^#?\s*(log_error)/#\1/" \
        -e "s/^#?\s*(syseventlog)/#\1/" \
        -e "s/^#?\s*(mysqlx)/#\1/" \
        -e "s/^#?\s*(authentication_policy)/#\1/" \
        -e "s/^#?\s*(default_authentication_plugin)/#\1/" \
        /etc/mysql/my.cnf &> /dev/null

      if [ "${_DB_V}" = "5.7" ]; then
        [ "${_DEBUG_MODE}" = "YES" ] && _msg "DBST: Enable Logging for Percona ${_DB_V}"
        sed -i -E \
          -e "s/^#?\s*(log_syslog)/\1/" \
          /etc/mysql/my.cnf &> /dev/null
      elif [ "${_DB_V}" = "8.0" ]; then
        [ "${_DEBUG_MODE}" = "YES" ] && _msg "DBST: Enable Logging for Percona ${_DB_V}"
        sed -i -E \
          -e "s/^#?\s*(log_error\s)/\1/" \
          -e "s/^#?\s*(log_error_verbosity)/\1/" \
          -e "s/^#?\s*(mysqlx)/\1/" \
          /etc/mysql/my.cnf &> /dev/null
      else
        [ "${_DEBUG_MODE}" = "YES" ] && _msg "DBST: Enable Logging for Percona ${_DB_V}"
        sed -i -E \
          -e "s/^#?\s*(log_error)/\1/" \
          -e "s/^#?\s*(syseventlog)/\1/" \
          -e "s/^#?\s*(mysqlx)/\1/" \
          /etc/mysql/my.cnf &> /dev/null
      fi
      if [ "${_DB_V}" = "8.4" ]; then
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "DBST: Enable legacy mysql_native_password for Percona ${_DB_V}"
        fi
        # 8.4 only: 8.0 builds the plugin in and has no such server option,
        # so mysqld would refuse to start on the unknown variable.
        sed -i -E \
          -e "s/^#?\s*mysql_native_password\s*=.*/mysql_native_password=ON/" \
          -e "s/^(\s*)#\s*(mysql_native_password.*=.*)/\1\2/" \
          /etc/mysql/my.cnf &> /dev/null
      elif [ -n "${_DB_V}" ]; then
        # A step to 8.4 that was written ahead and then not made left it on.
        sed -i -E \
          -e "s/^\s*(mysql_native_password\s*=)/#\1/" \
          /etc/mysql/my.cnf &> /dev/null
      fi
      if [ "${_DB_V}" = "8.0" ] || [ "${_DB_V}" = "8.4" ]; then
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "DBST: Advertise mysql_native_password first for Percona ${_DB_V}"
        fi
        # Loading the plugin is not enough for legacy clients: the greeting
        # advertises the default first-factor plugin, and PHP 5.6 mysqli
        # aborts on a caching_sha2 greeting BEFORE the user's own plugin is
        # consulted, so a php56-pool site loses its DB on the web while CLI
        # drush stays healthy. Advertise native; caching_sha2 users still
        # authenticate via the client auth-switch.
        # 8.0 greets with caching_sha2 as well and is not a corner case: it
        # is a first-class series and the staged middle of every 5.7 -> 8.4
        # upgrade, where a box sits for a whole run; written for 8.4 alone,
        # every php56-pool site on such a box was dark on the web while CLI
        # drush stayed healthy. authentication_policy exists since 8.0.27,
        # the only 8.0 the repositories still serve.
        sed -i -E \
          -e "s/^#?\s*authentication_policy\s*=.*/authentication_policy=mysql_native_password,,/" \
          /etc/mysql/my.cnf &> /dev/null
        if ! grep -qE "^authentication_policy" /etc/mysql/my.cnf; then
          # my.cnf predates the template line (rolling fleet) - insert it
          # under the section header, which every my.cnf carries (the 8.4
          # plugin line is not there to anchor on for 8.0)
          sed -i -E \
            "/^\[mysqld\]/a authentication_policy=mysql_native_password,," \
            /etc/mysql/my.cnf &> /dev/null
        fi
      fi
      if [ "${_DB_V}" = "8.0" ]; then
        # Measured on 8.0.46: with the policy alone the handshake still
        # greets caching_sha2 -- on 8.0 the greeting follows
        # default_authentication_plugin, which 8.4 removed (hence commented
        # out above on every series and written here only). Both name the
        # same plugin, which is what 8.0 requires of the pair.
        sed -i -E \
          -e "s/^#?\s*default_authentication_plugin\s*=.*/default_authentication_plugin=mysql_native_password/" \
          /etc/mysql/my.cnf &> /dev/null
        if ! grep -qE "^default_authentication_plugin" /etc/mysql/my.cnf; then
          sed -i -E \
            "/^\[mysqld\]/a default_authentication_plugin=mysql_native_password" \
            /etc/mysql/my.cnf &> /dev/null
        fi
      fi
      if [ "${_DB_V}" = "5.7" ]; then
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "DBST: Disable performance_schema for Percona ${_DB_V}"
        fi
        sed -i -E \
          -e "s/^#?\s*performance_schema\s*=.*/performance_schema=OFF/" \
          -e "s/^(\s*)performance_schema_.*=.*/\1#&/" \
          /etc/mysql/my.cnf &> /dev/null
      else
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "DBST: Enable performance_schema for Percona ${_DB_V}"
        fi
        # The template's former performance_schema_instrument = 'wait/%=ON'
        # enabled and timed every mutex, rwlock, sxlock and cond instrument,
        # which the server ships off: a timer on every lock taken, no memory
        # saved. Keep it commented here, after the uncomment, so boxes that
        # carry it drop it too; 8.x runs with the server's own defaults.
        # The template's sizing lines trim memory nothing reads: the four
        # long histories are allocated at start whatever their consumers
        # say, and no BOA tool or sys view reads the error summaries.
        # The template's thread_stack = 256K dates from the servers of 2010;
        # 8.4 ships 1M, and a smaller stack refuses deeply nested statements.
        # Comment that line so 8.x runs on its own default; 5.7 keeps it.
        sed -i -E \
          -e "s/^#?\s*performance_schema\s*=.*/performance_schema=ON/" \
          -e "s/^(\s*)#\s*(performance_schema_.*=.*)/\1\2/" \
          -e "s/^(\s*)(performance_schema_instrument\s*=\s*['\"]?wait\/%=ON['\"]?\s*)$/\1#\2/" \
          -e "s/^(\s*)(thread_stack\s*=\s*256K\s*)$/\1#\2/" \
          /etc/mysql/my.cnf &> /dev/null
      fi
      # Reconcile the InnoDB sizing directives with the INSTALLED binary:
      # 5.7 aborts on innodb_redo_log_capacity (an 8.0.30+ variable) and
      # 8.4 aborts on the removed innodb_log_file_size. A half-flipped box
      # (my.cnf written for a target series whose package never landed)
      # must self-heal here so mysqld can start and a retry run can reach
      # the package phase at all. Strip-only: both versions start fine on
      # their defaults; the sizing blocks below restore the tuned values.
      if [ "${_DB_V}" = "5.7" ]; then
        sed -i -E \
          -e "s/^\s*(innodb_redo_log_capacity)/#\1/" \
          /etc/mysql/my.cnf &> /dev/null
      elif [ ! -z "${_DB_V}" ] \
        && [ "${_DB_V}" != "8.0" ] && [ "${_DB_V}" != "8.3" ]; then
        # 8.4 removed innodb_log_file_size outright (8.0/8.3 still accept it
        # deprecated) -- strip it for 8.4 and anything newer. Empty _DB_V
        # (no resolvable binary) must not strip anything.
        sed -i -E \
          -e "s/^\s*(innodb_log_file_size)/#\1/" \
          /etc/mysql/my.cnf &> /dev/null
      fi
      _INNODB_LOG_FILE_SIZE=${_INNODB_LOG_FILE_SIZE//[^0-9]/}
      if [ ! -z "${_INNODB_LOG_FILE_SIZE}" ]; then
        if [ "${_INNODB_LOG_FILE_SIZE}" -ge 50 ]; then
          _INNODB_LOG_FILE_SIZE_MB="${_INNODB_LOG_FILE_SIZE}M"
          _INNODB_REDO_LOG_CAPACITY=$(( _INNODB_LOG_FILE_SIZE * 2 ))
          _INNODB_REDO_LOG_CAPACITY_MB="${_INNODB_REDO_LOG_CAPACITY}M"
          _INNODB_LOG_FILE_SIZE_TEST=$(grep "innodb_log_file_size" \
            ${_vBs}/dragon/t/my.cnf-pre-${_xSrl}-${_X_VERSION}-${_NOW} 2>&1)
          _INNODB_REDO_LOG_CAPACITY_TEST=$(grep "innodb_redo_log_capacity" \
            ${_vBs}/dragon/t/my.cnf-pre-${_xSrl}-${_X_VERSION}-${_NOW} 2>&1)
          if [[ "${_INNODB_LOG_FILE_SIZE_TEST}" =~ "= ${_INNODB_LOG_FILE_SIZE_MB}" ]] \
            && [[ "${_INNODB_REDO_LOG_CAPACITY_TEST}" =~ "= ${_INNODB_REDO_LOG_CAPACITY_MB}" ]]; then
            _INNODB_LOG_FILE_SIZE_SAME=YES
          else
            _INNODB_LOG_FILE_SIZE_SAME=NO
          fi
          if [ -e "/root/.dev.server.cnf" ]; then
            echo "DEBUG5: _INNODB_LOG_FILE_SIZE_TEST is ${_INNODB_LOG_FILE_SIZE_TEST}"
            echo "DEBUG5: _INNODB_REDO_LOG_CAPACITY_TEST is ${_INNODB_REDO_LOG_CAPACITY_TEST}"
            echo "DEBUG5: _INNODB_LOG_FILE_SIZE_MB is ${_INNODB_LOG_FILE_SIZE_MB}"
            echo "DEBUG5: _INNODB_REDO_LOG_CAPACITY_MB is ${_INNODB_REDO_LOG_CAPACITY_MB}"
            echo "DEBUG5: _INNODB_LOG_FILE_SIZE_SAME is ${_INNODB_LOG_FILE_SIZE_SAME}"
          fi
        fi
      fi
      sed -i \
        -e "s/.*slow_query_log/#slow_query_log/g" \
        -e "s/.*long_query_time/#long_query_time/g" \
        -e "s/.*slow_query_log_file/#slow_query_log_file/g" \
        /etc/mysql/my.cnf &> /dev/null
      if [ ! -e "/etc/mysql/skip-name-resolve.txt" ]; then
        sed -i "s/.*skip-name-resolve/#skip-name-resolve/g" /etc/mysql/my.cnf &> /dev/null
      fi
    fi
  fi
  mv -f /etc/mysql/my.cnf-pre* ${_vBs}/dragon/t/ &> /dev/null
  sed -i \
    -e "s/.*default-table-type/#default-table-type/g" \
    -e "s/.*language/#language/g" \
    -e "s/.*innodb_lazy_drop_table.*//g" \
    /etc/mysql/my.cnf &> /dev/null
  if [ "${_CUSTOM_CONFIG_SQL}" = "NO" ]; then
    if [ "${_DB_BINARY_LOG}" = "NO" ]; then
      # Disable binary logging
      sed -i \
        -e "s/^\s*\(log_bin\s*=.*\)/#\1/" \
        -e "s/^\s*#\s*\(skip-log-bin\)/\1/" \
        -e "s/^\s*\(max_binlog_size\s*=.*\)/#\1/" \
        -e "s/^\s*\(binlog_row_image\s*=.*\)/#\1/" \
        -e "s/^\s*\(binlog_format\s*=.*\)/#\1/" \
        -e "s/^\s*\(log_bin_trust_function_creators\s*=.*\)/#\1/" \
        /etc/mysql/my.cnf &> /dev/null
    elif [ "${_DB_BINARY_LOG}" = "YES" ]; then
      # Enable binary logging
      sed -i \
        -e "s/^\s*#\s*\(log_bin\s*=.*\)/\1/" \
        -e "s/^\s*\(skip-log-bin\)/#\1/" \
        -e "s/^\s*#\s*\(max_binlog_size\s*=.*\)/\1/" \
        -e "s/^\s*#\s*\(binlog_row_image\s*=.*\)/\1/" \
        -e "s/^\s*#\s*\(binlog_format\s*=.*\)/\1/" \
        /etc/mysql/my.cnf &> /dev/null
      # the directives sync also runs right after a series upgrade's package
      # install, mysqld down; every pass reaches the full mode with it up
      if [ "${_CONF_MODE}" != "directives" ]; then
        _sql_binlog_trust_creators
      fi
    fi
    if [ "${_CONF_MODE}" != "directives" ] \
      && { [ "${_DB_V}" = "5.7" ] || [ "${_DB_SERIES}" = "5.7" ]; }; then
      if [ -e "/root/.dev.server.cnf" ]; then
        echo "DEBUG6: _DB_SERIES is ${_DB_SERIES}"
        echo "DEBUG6: _DB_V is ${_DB_V}"
        echo "DEBUG6: _SQL_UPGRADE is ${_SQL_UPGRADE}"
        echo "DEBUG6: _INNODB_LOG_FILE_SIZE is ${_INNODB_LOG_FILE_SIZE}"
      fi
      if [ "${_SQL_UPGRADE}" = "NO" ]; then
        if [ ! -z "${_INNODB_LOG_FILE_SIZE}" ] && [ "${_INNODB_LOG_FILE_SIZE}" -ge 50 ]; then
          _INNODB_LOG_FILE_SIZE_MB="${_INNODB_LOG_FILE_SIZE}M"
          _INNODB_LOG_FILE_SIZE_TEST=$(grep "innodb_log_file_size" /etc/mysql/my.cnf 2>&1)
          _INNODB_REDO_LOG_CAPACITY=$(( _INNODB_LOG_FILE_SIZE * 2 ))
          _INNODB_REDO_LOG_CAPACITY_MB="${_INNODB_REDO_LOG_CAPACITY}M"
          if [[ ! "${_INNODB_LOG_FILE_SIZE_TEST}" =~ "= ${_INNODB_LOG_FILE_SIZE_MB}" ]]; then
            if [ "${_INNODB_LOG_FILE_SIZE_SAME}" = "YES" ]; then
              sed -i \
                -e "s/.*innodb_redo_log_capacity.*/#innodb_redo_log_capacity    = ${_INNODB_REDO_LOG_CAPACITY_MB}/g" \
                -e "s/.*innodb_log_file_size.*/innodb_log_file_size    = ${_INNODB_LOG_FILE_SIZE_MB}/g" \
                /etc/mysql/my.cnf &> /dev/null
              echo "innodb_log_file_size    = ${_INNODB_LOG_FILE_SIZE_MB}" > /var/log/boa/.my.innodb_log_file_size.txt
            else
              _innodb_log_file_size_update
            fi
          fi
        fi
      fi
    fi
    if [ "${_CONF_MODE}" != "directives" ] \
      && [ "${_DB_V}" != "5.7" ]; then
      if [ -e "/root/.dev.server.cnf" ]; then
        echo "DEBUG7: _DB_SERIES is ${_DB_SERIES}"
        echo "DEBUG7: _DB_V is ${_DB_V}"
        echo "DEBUG7: _SQL_UPGRADE is ${_SQL_UPGRADE}"
        echo "DEBUG7: _INNODB_LOG_FILE_SIZE is ${_INNODB_LOG_FILE_SIZE}"
      fi
      if [ ! -z "${_DB_SERIES}" ] && [ "${_DB_SERIES}" != "5.7" ]; then
        if [ ! -z "${_INNODB_LOG_FILE_SIZE}" ] && [ "${_INNODB_LOG_FILE_SIZE}" -ge 50 ]; then
          _INNODB_LOG_FILE_SIZE_MB="${_INNODB_LOG_FILE_SIZE}M"
          _INNODB_REDO_LOG_CAPACITY=$(( _INNODB_LOG_FILE_SIZE * 2 ))
          _INNODB_REDO_LOG_CAPACITY_MB="${_INNODB_REDO_LOG_CAPACITY}M"
          _INNODB_REDO_LOG_CAPACITY_TEST=$(grep "innodb_redo_log_capacity" /etc/mysql/my.cnf 2>&1)
          if [[ ! "${_INNODB_REDO_LOG_CAPACITY_TEST}" =~ "= ${_INNODB_REDO_LOG_CAPACITY_MB}" ]]; then
            if [ "${_INNODB_LOG_FILE_SIZE_SAME}" = "YES" ]; then
              sed -i \
                -e "s/.*innodb_redo_log_capacity.*/innodb_redo_log_capacity    = ${_INNODB_REDO_LOG_CAPACITY_MB}/g" \
                -e "s/.*innodb_log_file_size.*/#innodb_log_file_size    = ${_INNODB_LOG_FILE_SIZE_MB}/g" \
                /etc/mysql/my.cnf &> /dev/null
              echo "innodb_redo_log_capacity    = ${_INNODB_REDO_LOG_CAPACITY_MB}" > /var/log/boa/.my.innodb_redo_log_capacity.txt
            else
              _innodb_log_file_size_update
            fi
          fi
        fi
      fi
    fi
  fi
  # Written for a series that is not installed yet: _DB_V goes back to the
  # installed binary for whatever reads it next.
  if [ "${_CONF_MODE}" = "directives" ] && [ -n "${_CONF_SERIES}" ]; then
    _check_mysql_version
  fi
}

#
# Refresh only the my.cnf version-compatibility directives (logging, binlog,
# performance_schema, removed options) for the selected Percona version,
# without innodb sizing or restarting mysqld. Called before each mysqld
# (re)start in the staged 5.7->8.0->8.x upgrade so the file never carries a
# directive the target version rejects (e.g. log_syslog) -- the failure mode
# the frequent-update band-aid was meant to cover, done deterministically.
#
_sql_directives_sync() {
  _sql_conf_update directives
}

#
# Percona 8.x loads a telemetry component that writes a daily usage report
# under /usr/local/percona/telemetry/ps for Percona's telemetry agent. BOA
# keeps it off on every 8.x box, a custom my.cnf included: a file of its own
# in the dir my.cnf includes stops the component loading at the next start,
# and as the variable is read-only, a running server is switched off here by
# unloading the component; the reports it left are dropped. On 5.7, which has
# no telemetry, the file is removed: 5.7 logs "unknown variable" for it even
# in the loose- form, and the launcher reads that line in a down server's log
# as a half-flipped box. The agent package is a hard dependency of the server
# package, but ships only a systemd unit and never starts on Devuan.
#
_percona_telemetry_off() {
  local _nme="boa-percona-telemetry.cnf"
  local _urn="file://component_percona_telemetry"
  local _rDir="/usr/local/percona/telemetry/ps"
  local _body _inc _isOn _d
  _check_mysql_version
  if [ -z "${_DB_V}" ]; then
    return 0
  fi
  # The dir my.cnf actually reads; none means no file, only the unload below
  _inc=$(grep -hE '^[[:space:]]*!includedir[[:space:]]' /etc/mysql/my.cnf 2> /dev/null \
    | head -1 \
    | sed -E 's/^[[:space:]]*!includedir[[:space:]]+//; s#/[[:space:]]*$##; s/[[:space:]]*$//')
  if [ "${_DB_V}" = "5.7" ]; then
    for _d in "${_inc}" /etc/mysql/conf.d /etc/mysql/percona-server.conf.d \
      /etc/mysql/mysql.conf.d; do
      [ -n "${_d}" ] && rm -f "${_d}/${_nme}"
    done
    return 0
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _percona_telemetry_off"
  fi
  _body="# Written by BOA: Percona telemetry off (8.x)"$'\n'
  _body+="[mysqld]"$'\n'
  _body+="loose-percona_telemetry_disable = 1"
  if [ -n "${_inc}" ] && [ -d "${_inc}" ] \
    && [ "$(cat "${_inc}/${_nme}" 2> /dev/null)" != "${_body}" ]; then
    echo "${_body}" > "${_inc}/${_nme}"
    chmod 644 "${_inc}/${_nme}"
  fi
  if [ -n "$(pgrep -x mysqld)" ]; then
    _isOn=$(mysql -u root -N -e "SELECT COUNT(*) FROM mysql.component \
      WHERE component_urn='${_urn}';" 2> /dev/null)
    if [ "${_isOn}" = "1" ]; then
      mysql -u root -e "UNINSTALL COMPONENT '${_urn}';" &> /dev/null
    fi
  fi
  if [ -d "${_rDir}" ]; then
    find "${_rDir}" -maxdepth 1 -type f -name "*.json" -delete &> /dev/null
  fi
}

#
#
_check_mysqld_running() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _check_mysqld_running"
  fi
  _apparmor_aside
  # Mirrors the triply-bounded wait in _check_sql_running (kept separate by
  # design -- mirror fixes, don't unify): consecutive-dead cap for a mysqld
  # that died on config/datadir, stall ceiling for a live one that writes
  # nothing, total-time ceiling for a flapping one, a status line a minute
  # while it is alive without a socket, up to three start attempts via the
  # blessed move_sql.sh path (further ones only after a server was seen
  # running and exited) gated on no fresh foreign SQL-maintenance marker,
  # and no marker removal on abort (unowned here).
  [ -e "/root/.proxy.cnf" ] && return 0
  local _dead=0
  local _tot=0
  local _cap=720
  local _alive=0
  local _ran=NO
  local _starts=0
  local _idle=0
  local _ddprev=0
  local _down=0
  local _lc0=0
  while : ; do
    _IS_MYSQLD_RUNNING=$(pgrep -x mysqld)
    if [ ! -z "${_IS_MYSQLD_RUNNING}" ] && [ -e "/run/mysqld/mysqld.sock" ]; then
      return 0
    fi
    if [ ! -z "${_IS_MYSQLD_RUNNING}" ]; then
      _dead=0
      _ran=YES
      _alive=$(( _alive + 1 ))
      if [ "${_alive}" -eq 1 ]; then
        _ddprev=$(_sql_dd_size)
        _msg "INFO: database down: MySQLD is running but not serving yet; a status line follows every minute."
      elif [ $(( _alive % 12 )) -eq 0 ]; then
        _sql_startup_progress $(( _alive * 5 )) "${_ddprev}"
        _ddprev=$(_sql_dd_size)
        if _sql_datadir_active; then
          _idle=0
        else
          _idle=$(( _idle + 1 ))
        fi
        [ -e "/run/boa_sql_maintenance.pid" ] && touch /run/boa_sql_maintenance.pid
      fi
    else
      _dead=$(( _dead + 1 ))
      _alive=0
      _idle=0
      if [ "${_ran}" = "NO" ] && [ "${_starts}" -gt 0 ] \
        && _sql_exited_by_design "${_lc0}"; then
        _ran=YES
      fi
      if [ "${_starts}" -lt 3 ] \
        && { [ "${_starts}" -eq 0 ] || [ "${_ran}" = "YES" ]; } \
        && ! _sql_maint_foreign; then
        _starts=$(( _starts + 1 ))
        if [ "${_ran}" = "YES" ]; then
          _msg "INFO: MySQLD ran and exited -- starting it again (attempt ${_starts} of 3)."
          _sql_error_log_lines
        else
          _msg "INFO: MySQLD not running -- starting it..."
        fi
        _ran=NO
        _lc0=$(wc -l 2> /dev/null < /var/log/mysql/error.log)
        _lc0=${_lc0:-0}
        if [ -e "/var/xdrago/move_sql.sh" ]; then
          _mrun "bash /var/xdrago/move_sql.sh start"
        else
          _mrun "service mysql start"
        fi
      fi
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "WAIT: database down: waiting for MySQLD to start before _tune_sql_memory_limits (down $(( _dead * 5 ))s)..."
      fi
    fi
    _tot=$(( _tot + 1 ))
    if [ -n "$(_sql_dd_upgrade_stage)" ]; then
      _cap=8640
    fi
    if [ "${_dead}" -gt 24 ] || [ "${_idle}" -gt 30 ] || [ "${_tot}" -gt "${_cap}" ]; then
      _down=$(( _dead > 0 ? (_dead - 1) * 5 : 0 ))
      if [ "${_idle}" -gt 30 ]; then
        _msg "FATAL ERROR: MySQLD is running but wrote nothing for 30 minutes before"
        _msg "FATAL ERROR: _tune_sql_memory_limits (stalled; total wait $(( (_tot - 1) * 5 ))s)."
      else
        _msg "FATAL ERROR: MySQLD did not become available before"
        _msg "FATAL ERROR: _tune_sql_memory_limits (down ${_down}s, total wait $(( (_tot - 1) * 5 ))s, ${_starts} start attempt(s))."
      fi
      _msg "FATAL ERROR: Check /var/log/mysql/error.log, and on a 5.7 box the"
      _msg "FATAL ERROR: mysqld lines in /var/log/syslog (or /var/log/daemon.log)"
      _msg "FATAL ERROR: instead -- 5.7 is configured with log_syslog, 8.x with"
      _msg "FATAL ERROR: log_error. Fix the reported error and run the upgrade again."
      _sql_error_log_lines
      _clean_pid_exit _check_mysqld_running_dead
    fi
    sleep 5
  done
}

#
# Tune memory limits for SQL server.
_tune_sql_memory_limits() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _tune_sql_memory_limits"
  fi
  # The pool budget normally arrives from _sql_pin_overrides; when this
  # function is reached on any other path it falls back to the derived
  # value so the pool and the per-session budgets stay in lock-step.
  if [ -z "${_USE_POOL_SQL}" ]; then
    _USE_POOL_SQL="${_USE_SQL}"
  fi
  if [ -e "/root/.run-to-excalibur.cnf" ] \
    || [ -e "/root/.run-to-daedalus.cnf" ] \
    || [ -e "/root/.run-to-chimaera.cnf" ] \
    || [ -e "/root/.run-to-beowulf.cnf" ]; then
    _DO_NOTHING=YES
  else
    _DO_NOTHING=YES
    _check_mysqld_running
  fi
  if [ ! -e "${_vBs}/dragon/t/my.cnf-pre-${_xSrl}-${_X_VERSION}-${_NOW}" ]; then
    mkdir -p ${_vBs}/dragon/t/
    if [ -e "/etc/mysql/my.cnf" ]; then
      cp -af /etc/mysql/my.cnf ${_vBs}/dragon/t/my.cnf-pre-${_xSrl}-${_X_VERSION}-${_NOW}
    fi
    if [ -e "/root/.dev.server.cnf" ]; then
      echo "DEBUGX: ${_vBs}/dragon/t/my.cnf-pre-${_xSrl}-${_X_VERSION}-${_NOW} created"
    fi
  else
    if [ -e "/root/.dev.server.cnf" ]; then
      echo "DEBUGX: ${_vBs}/dragon/t/my.cnf-pre-${_xSrl}-${_X_VERSION}-${_NOW} exists"
    fi
  fi
  if [ "${_CUSTOM_CONFIG_SQL}" = "YES" ]; then
    _DO_NOTHING=YES
  else
    cp -af ${_locCnf}/var/my.cnf.txt /etc/mysql/my.cnf
  fi
  _INNODB_LOG_FILE_SIZE=$(echo "scale=0; ${_USE_SQL}/4/40*40" | bc 2>&1)
  _DB_COUNT=$(ls /var/lib/mysql/ | wc -l 2>&1)
  if [ "${_DB_COUNT}" -gt 3 ]; then
    if [ "${_INNODB_LOG_FILE_SIZE}" -gt 64 ] \
      && [ "${_INNODB_LOG_FILE_SIZE}" -le 256 ]; then
      _INNODB_LOG_FILE_SIZE=256
    elif [ "${_INNODB_LOG_FILE_SIZE}" -gt 256 ] \
      && [ "${_INNODB_LOG_FILE_SIZE}" -le 512 ]; then
      _INNODB_LOG_FILE_SIZE=512
    elif [ "${_INNODB_LOG_FILE_SIZE}" -gt 512 ] \
      && [ "${_INNODB_LOG_FILE_SIZE}" -le 1024 ]; then
      _INNODB_LOG_FILE_SIZE=1024
    elif [ "${_INNODB_LOG_FILE_SIZE}" -gt 1024 ] \
      && [ "${_INNODB_LOG_FILE_SIZE}" -le 2048 ]; then
      _INNODB_LOG_FILE_SIZE=2048
    elif [ "${_INNODB_LOG_FILE_SIZE}" -gt 2048 ]; then
      _INNODB_LOG_FILE_SIZE=2048
    fi
  fi
  if [ "${_INNODB_LOG_FILE_SIZE}" -le 64 ] \
    || [ -z "${_INNODB_LOG_FILE_SIZE}" ]; then
    _INNODB_LOG_FILE_SIZE=64
  fi
  if [ -e "/etc/mysql/my.cnf" ]; then
    sed -i "s/^innodb_buffer_pool_size.*/innodb_buffer_pool_size = ${_USE_POOL_SQL}M/g"  /etc/mysql/my.cnf &> /dev/null
  fi
  # An explicit log size pin wins over every derivation arm above. It is
  # deliberately the only way a pool pin can move the redo band: the
  # derived size keeps using the unpinned base, so a pool pin alone
  # never triggers _innodb_log_file_size_update and its mysqld restart.
  if [ -n "${_LOG_FILE_SIZE_PIN}" ]; then
    _INNODB_LOG_FILE_SIZE="${_LOG_FILE_SIZE_PIN}"
  fi
}

_prep_for_install_db_sql() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _prep_for_install_db_sql"
  fi
  _apparmor_aside

  # Create the mysql group if it doesn't exist
  if ! getent group mysql > /dev/null; then
    groupadd mysql
  fi

  # Create the mysql user if it doesn't exist, never under a number a removed
  # account identity freed
  if ! id -u mysql > /dev/null 2>&1; then
    _sys_user_add high useradd -r -g mysql -d /var/lib/mysql -s /bin/false mysql
  fi

  # Create the directory if it doesn't exist
  [ ! -e "/var/lib/mysql" ] && mkdir -p /var/lib/mysql

  # Set ownership to mysql:mysql
  [ -e "/var/lib/mysql" ] && chown mysql:mysql /var/lib/mysql

  _SQL_SCR=APT
  if [ "${_OS_CODE}" = "excalibur" ]; then
    _SQL_OS_CODE=trixie
  elif [ "${_OS_CODE}" = "daedalus" ]; then
    _SQL_OS_CODE=bookworm
  elif [ "${_OS_CODE}" = "chimaera" ]; then
    _SQL_OS_CODE=bullseye
  elif [ "${_OS_CODE}" = "beowulf" ]; then
    _SQL_OS_CODE=buster
  else
    _SQL_OS_CODE="${_OS_CODE}"
  fi
  if [ "${_SQL_OS_CODE}" = "trixie" ]; then
    _SQL_SCR=APT
  fi
  # Server binary first (--no-defaults so a rejected my.cnf directive cannot
  # kill the probe), client only as fallback: the staging and reinstall
  # decisions must follow the binary that owns the datadir, not a client a
  # partial apt transaction may already have advanced.
  _NOW_DB_V=
  if [ -x "/usr/sbin/mysqld" ]; then
    _NOW_DB_V=$(/usr/sbin/mysqld --no-defaults -V 2>&1 \
      | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' \
      | head -1 \
      | cut -d"." -f1,2)
  fi
  _DBS_TEST="$(which mysql)"
  if [ -z "${_NOW_DB_V}" ] && [ ! -z "${_DBS_TEST}" ]; then
    _NOW_DB_V=$(mysql -V 2>&1 \
      | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' \
      | head -1 \
      | cut -d"." -f1,2)
  fi
  if [ -e "/usr/bin/php" ]; then
    _PHP_MYSQLND_TEST=$(/usr/bin/php -i | grep "with-mysqli=mysqlnd" 2>&1)
    if [ -z "${_PHP_MYSQLND_TEST}" ]; then
      _SQL_MAJOR_UP_ALLOW=NO
    else
      _SQL_MAJOR_UP_ALLOW=YES
    fi
  else
    _SQL_MAJOR_UP_ALLOW=YES
  fi
  if [ -x "/usr/bin/gpg2" ]; then
    _GPG=gpg2
  else
    _GPG=gpg
  fi
  cd /var/opt

  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Installing dirmngr..."
  fi
  for _PKG in dirmngr; do
    if ! _pkg_installed "${_PKG}"; then
      _mrun "${_INSTAPP} ${_PKG}"
    fi
  done

  _msg "INFO: Installing ${_DB_SERVER} ${_DBS_VRN} in ${_OS_DIST}/${_OS_CODE}"

  ### Update keyring and apt if needed
  _if_sql_keyring_apt_update

  ### Only supported upgrade path allowed
  _sql_strict_upgrade_path

  _check_mysql_version

  if [ "${_DB_SERIES}" = "${_DB_V}" ]; then
    if [ "${_SQL_FORCE_REINSTALL}" = "YES" ] \
      || [ "${_FULL_FORCE_REINSTALL}" = "YES" ]; then
      sed -i "s/.*innodb_force_recovery.*/innodb_force_recovery = 3/g" /etc/mysql/my.cnf &> /dev/null
    fi
  fi

  if [ "${_DB_SERIES}" = "${_DB_V}" ]; then
    if [ "${_SQL_FORCE_REINSTALL}" = "YES" ] \
      || [ "${_ALL_FORCE_REINSTALL}" = "YES" ]; then
      mkdir -p ${_vBs}/old-sql-ib-log-${_NOW}
      sleep 1
      mv -f /var/lib/mysql/ib_logfile0 ${_vBs}/old-sql-ib-log-${_NOW}/ &> /dev/null
      mv -f /var/lib/mysql/ib_logfile1 ${_vBs}/old-sql-ib-log-${_NOW}/ &> /dev/null
      mv -f /var/lib/mysql/aria_log.00000001 ${_vBs}/old-sql-ib-log-${_NOW}/ &> /dev/null
      mv -f /var/lib/mysql/aria_log_control ${_vBs}/old-sql-ib-log-${_NOW}/ &> /dev/null
      sed -i "s/.*innodb-defragment.*/innodb_force_recovery = 3/g" /etc/mysql/my.cnf &> /dev/null
      sed -i "s/^thread_concurrency.*//g" /etc/mysql/my.cnf &> /dev/null
    fi
  fi

  if [ "${_DB_SERIES}" = "5.7" ]; then
    _SQLDEB="percona-server-server-${_DB_SERIES}"
  else
    _SQLDEB="percona-server-server"
  fi

  if [ "${_DB_SERVER}" = "MySQL" ]; then
    _SQLDEB="mysql-server"
  fi

  _SQLXTR="libdbi-perl"

  if [ "${_DB_SERIES}" = "5.7" ]; then
    _SQLADD="libperconaserverclient20 libperconaserverclient20-dev"
  elif [ "${_DB_SERIES}" = "8.0" ]; then
    _SQLADD="libperconaserverclient21 libperconaserverclient21-dev"
  else
    _SQLADD="libperconaserverclient24 libperconaserverclient24-dev"
  fi

  if [ "${_OS_CODE}" = "excalibur" ] || [ "${_DB_SERIES}" = "8.4" ]; then
    _SQLADD="${_SQLADD} percona-telemetry-agent"
  fi

  if [ "${_DB_SERVER}" = "MySQL" ]; then
    _SQLADD="libmysqlclient24"
  fi

}

#
# Fetch one archived Percona .deb.gz plus its .sha256 sidecar from the BOA dev
# mirror, verify the checksum of the COMPRESSED file (the sidecar hashes the
# .gz, so the check runs before gunzip), then gunzip in place -- leaving the
# plain .deb in the current dir. Same _crlGet/_urlDev fetch + sha256sum -c
# verify idiom as _install_boa_deb, so no new curl flags reach the shared
# fetch path (the fleet still has curl older than the flags a rewrite would
# add). Returns non-zero on any fetch or integrity failure so the caller never
# installs an unverified package.
_fetch_archived_sql_deb() {
  local _debFile="${1}"
  local _debSum=""
  [[ -z "${_debFile}" ]] && return 1
  rm -f "${_debFile}" "${_debFile}.gz" "${_debFile}.gz.sha256"
  # A sidecar that is no checksum line (a mirror answers a missing .sha256
  # with a page and status 200) is no sidecar.
  if ! curl ${_crlGet} "${_urlDev}/${_debFile}.gz.sha256" -o "${_debFile}.gz.sha256" \
    || ! grep -qE '^[0-9a-f]{64}([[:space:]]|$)' "${_debFile}.gz.sha256"; then
    _msg "NOTE: Fetch of archived ${_debFile}.gz.sha256 failed"
    rm -f "${_debFile}.gz.sha256"
    return 1
  fi
  if ! curl ${_crlGet} "${_urlDev}/${_debFile}.gz" -o "${_debFile}.gz"; then
    _msg "NOTE: Fetch of archived ${_debFile}.gz failed"
    rm -f "${_debFile}.gz" "${_debFile}.gz.sha256"
    return 1
  fi
  _debSum=$(awk '{print $1}' "${_debFile}.gz.sha256" 2>/dev/null)
  if [[ -z "${_debSum}" ]] \
    || ! echo "${_debSum}  ${_debFile}.gz" | sha256sum -c - &> /dev/null; then
    _msg "NOTE: Checksum mismatch on archived ${_debFile}.gz"
    rm -f "${_debFile}.gz" "${_debFile}.gz.sha256"
    return 1
  fi
  if declare -F _boa_sign_dl > /dev/null \
    && ! _boa_sign_dl "${_urlDev}/${_debFile}.gz" "${_debFile}.gz"; then
    _msg "NOTE: archived ${_debFile}.gz is not the signed copy"
    rm -f "${_debFile}.gz" "${_debFile}.gz.sha256"
    return 1
  fi
  if ! gunzip -q "${_debFile}.gz"; then
    _msg "NOTE: Decompression of archived ${_debFile}.gz failed"
    rm -f "${_debFile}" "${_debFile}.gz" "${_debFile}.gz.sha256"
    return 1
  fi
  rm -f "${_debFile}.gz.sha256"
  return 0
}

#
# Mirror fallback for the archived Percona 5.7 package set.
#
# Percona 5.7 is EOL upstream. Its apt suite is frozen but still served, and
# the normal fresh-install path takes 5.7 straight from repo.percona.com; this
# function is insurance for the day that stops being true, not a workaround for
# a present outage. It also covers any local reason apt delivers nothing at all
# (network, DNS, keyring), because the symptom is identical either way: the apt
# attempts in _install_with_aptitude_sql return no package, _mrun swallows the
# "no installation candidate" error, and the install would otherwise wedge
# forever in the _check_sql_running WAIT loop. BOA keeps the frozen 5.7 debs on
# its own static /dev/ mirror; fetch, verify and install them from there so a
# fresh 5.7 install survives whatever kept apt from delivering. The distro-lib
# Depends (libaio1, libnuma1, libdbi-perl ...) come from the OS repos via the
# trailing apt-get install -f, so they are unaffected regardless. Idempotent:
# no-ops when the server package is already installed -- which is the normal
# case -- and leaves nothing half-fetched behind on failure so the caller's
# fail-fast fires cleanly.
_db_server_mirror_fallback_57() {
  if [[ "${_DEBUG_MODE}" = "YES" ]]; then
    _msg "PROC: _db_server_mirror_fallback_57"
  fi
  local _dbVrn="5.7.44-48-1"
  local _dbPkg=""
  local _debFile=""
  local _debSet=""
  # Dependency-safe order: common, the two client libs, client, then server.
  # A single dpkg -i of the whole set lets dpkg configure them in Depends
  # order regardless of the order they are listed here.
  local _dbPkgs="percona-server-common-5.7 libperconaserverclient20 libperconaserverclient20-dev percona-server-client-5.7 percona-server-server-5.7"
  if _pkg_installed "percona-server-server-5.7"; then
    return 0
  fi
  _msg "NOTE: Percona 5.7 apt repository did not deliver percona-server-server-5.7"
  _msg "INFO: Installing archived Percona 5.7 packages from the BOA mirror..."
  # The set Pre-Depends on mysql-common and debsums (dpkg -i cannot satisfy a
  # missing Pre-Depends and the whole chain collapses to removal on apt -f),
  # and the -dev lib needs zlib1g-dev. All three are distro packages, still
  # reachable with the Percona repo dead; the rest of the Depends chain is
  # completed by the trailing apt-get install -f. Harness-proven on a bare
  # bookworm base.
  _mrun "apt-get install ${_aptYesUnth} mysql-common debsums zlib1g-dev"
  mkdir -p /var/opt
  cd /var/opt
  for _dbPkg in ${_dbPkgs}; do
    _debFile="${_dbPkg}_${_dbVrn}.${_SQL_OS_CODE}_amd64.deb"
    if ! _fetch_archived_sql_deb "${_debFile}"; then
      _msg "NOTE: Archived Percona 5.7 mirror fetch failed for ${_dbPkg}"
      [[ -n "${_debSet}" ]] && rm -f ${_debSet}
      return 1
    fi
    _debSet="${_debSet} ${_debFile}"
  done
  # dpkg -i the whole set at once (dpkg orders configuration by Depends), then
  # apt-get install -f pulls the distro-lib Depends from the OS repos. The
  # authoritative success signal is the _pkg_installed re-check below, not the
  # dpkg exit code, so a first-pass unmet-Depends dpkg return is expected.
  dpkg -i ${_debSet} &> /dev/null
  _mrun "apt-get install -f ${_aptYesUnth}"
  rm -f ${_debSet}
  ldconfig 2> /dev/null
  if _pkg_installed "percona-server-server-5.7"; then
    _msg "INFO: Archived Percona 5.7 packages installed from the BOA mirror"
    return 0
  fi
  _msg "NOTE: Archived Percona 5.7 install from the BOA mirror did not complete"
  return 1
}

#
# The step to the series $1 ends with its packages missing and the old server
# still installed. 8.0 and 8.4 share their package names, so with the apt
# source left on the new series the next run's own full-upgrade would take
# that server in long before the database stage, on the settings of the old
# one, and it would not start. The source goes back to the installed series;
# the database stage of the run that makes the step turns it again. A server
# of the new series, or none, leaves the source as it is.
_sql_source_back_to_installed() {
  # the function that writes the source reads these two names: its own values
  # for this one call
  local _DB_SERIES _DB_V
  _sql_installed_series
  case "${_SQL_INS_V}" in
    5.7|8.0|8.4) ;;
    *) return 0 ;;
  esac
  [ "${_SQL_INS_V}" = "$1" ] && return 0
  _DB_SERIES="${_SQL_INS_V}"
  _DB_V="${_SQL_INS_V}"
  _if_sql_keyring_apt_update
  _msg "NOTE: The ${_DB_SERVER} apt source is back on ${_SQL_INS_V}, the series installed here."
}

#
# Before a run's early full-upgrade the apt source is that of the installed
# series, whatever left another one there: a run cut off between turning the
# source and the package swap, most of all. full-upgrade would take the new
# server in from it past every gate that holds the step, and long before the
# database stage also where none does. Such a run may have written my.cnf
# ahead for the new series too, on which the installed server would not start:
# it goes back with the source. Nothing is done where the source names the
# installed series alone or no server at all, or where none is installed.
_sql_source_fits_installed() {
  local _list="/etc/apt/sources.list.d/percona-release.list" _want _has
  # the sync below asks the server's binary for its version only: no step that
  # has to unload AppArmor's profiles, and this early the run has not settled
  # yet what becomes of them
  local _aaKeptInThisRun=DONE
  [ "${_DB_SERVER}" = "Percona" ] && [ -s "${_list}" ] || return 0
  _sql_installed_series
  case "${_SQL_INS_V}" in
    5.7) _want="ps-57" ;;
    8.0) _want="ps-80" ;;
    8.4) _want="ps-84-lts" ;;
    *) return 0 ;;
  esac
  _has=$(grep -E '^[[:space:]]*deb[[:space:]]' "${_list}" \
    | grep -oE 'repo\.percona\.com/ps-[0-9a-z-]+' | sort -u)
  if [ -z "${_has}" ] || [ "${_has}" = "repo.percona.com/${_want}" ]; then
    return 0
  fi
  case "${_OS_CODE}" in
    excalibur) _SQL_OS_CODE=trixie ;;
    daedalus) _SQL_OS_CODE=bookworm ;;
    chimaera) _SQL_OS_CODE=bullseye ;;
    beowulf) _SQL_OS_CODE=buster ;;
    "") return 0 ;;
    *) _SQL_OS_CODE="${_OS_CODE}" ;;
  esac
  # Percona publishes no 5.7 for trixie: a source of it would only fail
  [ "${_want}" = "ps-57" ] && [ "${_SQL_OS_CODE}" = "trixie" ] && return 0
  _sql_directives_sync
  # a file that names two series would pass for the right one and stay
  rm -f "${_list}"
  _sql_source_back_to_installed ""
}

_install_with_aptitude_sql() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _install_with_aptitude_sql"
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Installing ${_DB_SERVER}..."
  fi
  # The Percona package install stops the old mysqld and starts the new one
  # (a 5.7->8.0 major upgrade also runs the data-dictionary upgrade at that
  # start). Throughout this window mysqld is intermittently down. The
  # cron-launched mysql.sh watchdog would see it down and start a COMPETING
  # mysqld -> the two race for the datadir -> "InnoDB: Unable to lock ./ibdata1
  # error: 11", the DD upgrade aborts, and the watchdog then crash-loops
  # restarting it (observed on a fast box). Hold the SQL-maintenance marker so
  # the watchdog stands down ENTIRELY for the whole install/upgrade (not just
  # its restart branch). Cleared at function exit; /run is tmpfs and the
  # watchdog self-ignores a stale marker, so a crash can never wedge it.
  echo "$$" > /run/boa_sql_maintenance.pid
  _prep_for_install_db_sql
  # The package's post-install step starts the NEW server at once, with
  # whatever my.cnf holds. On a series change write the target's directives
  # first, so that first start -- the one that converts a 5.7 datadir, minutes
  # to hours on a big one -- parses a config its series accepts and reports to
  # the error log from its first line. Carried-over directives of the old
  # series left it logging nowhere (log_error off, stderr discarded) and
  # aborting at the very end on a directive it does not know, after all the
  # work. The running server reads nothing until the package swap stops it,
  # so this is safe before the install; the fail-closed aborts below put the
  # installed series' directives back.
  _SQL_SERIES_FLIP=NO
  if [ "${_SQL_UPGRADE}" = "YES" ] && [ -n "${_DB_SERIES}" ] \
    && [ -n "${_NOW_DB_V}" ] && [ "${_NOW_DB_V}" != "${_DB_SERIES}" ]; then
    _SQL_SERIES_FLIP=YES
    _msg "INFO: Writing the ${_DB_SERVER} ${_DB_SERIES} directives to my.cnf ahead of the package install..."
    _sql_conf_update directives "${_DB_SERIES}"
    _msg "NOTE: The package install stops the ${_NOW_DB_V} server and starts the ${_DB_SERIES} one."
    if [ "${_NOW_DB_V}" = "5.7" ]; then
      _msg "NOTE: That first start converts the data dictionary of every table, which"
      _msg "NOTE: takes minutes to hours on a large datadir. A status line follows"
      _msg "NOTE: every minute. Do not stop or kill mysqld meanwhile."
    fi
    _sql_standby_replica_note
  fi
  if [ "${_SQL_SCR}" = "APT" ]; then
    _mrun "${_INSTAPP} ${_SQLDEB}"
    _mrun "${_INSTAPP} ${_SQLADD}"
    _mrun "${_INSTAPP} ${_SQLXTR}"
    _mrun "${_INSTAPP} ${_SQLDEB}"
  elif [ "${_SQL_SCR}" = "DPKG" ]; then
    _dpkg_install_mysql
    _mrun "${_INSTAPP} ${_SQLXTR}"
  fi
  # Archived Percona 5.7 mirror fallback + loud fail-fast. Scoped to the fresh
  # 5.7/bookworm Percona apt path only: 8.x, excalibur, MySQL and the DPKG
  # branch are untouched, and an upgrade run with 5.7 already installed skips
  # both the fallback (idempotent) and the abort -- the normal case, since
  # repo.percona.com still serves the frozen 5.7 suite. Should the apt attempts
  # above ever deliver nothing (_mrun hides the "no installation candidate"
  # error), recover from BOA's own archived-deb mirror. If even that fails,
  # abort here -- before any _check_sql_running is reached -- with a clear
  # reason, rather than hang forever in the WAIT-for-MySQLD loop.
  if [[ "${_DB_SERIES}" = "5.7" ]] \
    && [[ "${_SQL_OS_CODE}" = "bookworm" ]] \
    && [[ "${_DB_SERVER}" = "Percona" ]]; then
    if ! _pkg_installed "${_SQLDEB}"; then
      _db_server_mirror_fallback_57
    fi
    if ! _pkg_installed "${_SQLDEB}"; then
      _msg "FATAL ERROR: No ${_DB_SERVER} 5.7 database server package could be installed."
      _msg "FATAL ERROR: Neither the Percona 5.7 apt repository (repo.percona.com) nor the"
      _msg "FATAL ERROR: BOA archived-deb mirror fallback delivered it. Aborting the install"
      _msg "FATAL ERROR: now instead of waiting forever for a MySQLD that can never start."
      _msg "FATAL ERROR: Check network, DNS and apt keyring access to both repo.percona.com"
      _msg "FATAL ERROR: and the BOA mirrors (${_urlDev}), then run the install again."
      _unconf=$(dpkg-query -W -f='${Package} ${Status}\n' 2>/dev/null \
        | awk '$NF=="half-configured"||$NF=="unpacked"||$NF=="half-installed"{print $1}' | tr '\n' ' ')
      if [ -n "${_unconf}" ]; then
        _msg "FATAL ERROR: dpkg also left packages unconfigured: ${_unconf}-- apt cannot install"
        _msg "FATAL ERROR: anything on this box until they are fixed: run dpkg --configure -a first."
      fi
      [ "${_SQL_SERIES_FLIP}" = "YES" ] && _sql_directives_sync
      rm -f /run/boa_sql_maintenance.pid
      _clean_pid_exit _db_server_install_5_7_unavailable
    fi
  fi
  # Fail-closed for EVERY series on the apt path: after the attempts above
  # the target server package must be fully installed AND at the target
  # series (_SQLDEB is the unversioned percona-server-server for all 8.x, so
  # the name alone would pass an 8.0->8.4 leg that delivered nothing; _mrun
  # swallows the installer's exit code by design). Abort loudly here --
  # before any _check_sql_running or my.cnf tuning -- so a died package
  # phase can never leave a half-flipped box waiting forever for a MySQLD
  # that cannot exist. Live-hit 2026-08-12: an aptfast scratch-file denial
  # killed a 5.7->8.0 leg silently and the run continued into exactly the
  # wedge this guard prevents.
  if [ "${_SQL_SCR}" = "APT" ] && [ "${_DB_SERVER}" = "Percona" ]; then
    local _SQLDEB_VRN=$(dpkg-query -W -f='${Version}' "${_SQLDEB}" 2>/dev/null)
    if ! _pkg_installed "${_SQLDEB}" \
      || [[ ! "${_SQLDEB_VRN}" =~ (^)"${_DB_SERIES}" ]]; then
      _msg "FATAL ERROR: ${_DB_SERVER} server package ${_SQLDEB} is not fully"
      _msg "FATAL ERROR: installed at the ${_DB_SERIES} series after the package"
      _msg "FATAL ERROR: install phase. Observed dpkg state:"
      _msg "FATAL ERROR: $(dpkg-query -W -f='${Package} ${Status} ${Version}\n' 'percona-server-server*' 2>/dev/null | tr '\n' ';')"
      _msg "FATAL ERROR: Aborting now, before any config tuning by this run."
      _msg "FATAL ERROR: Check the apt errors in the log, then run the upgrade again."
      if [ "${_SQL_SERIES_FLIP}" = "YES" ]; then
        _sql_directives_sync
        _sql_source_back_to_installed "${_DB_SERIES}"
      fi
      rm -f /run/boa_sql_maintenance.pid
      _clean_pid_exit _db_server_install_pkg_missing
    fi
  fi
  _apparmor_aside
  if [ "${_DB_SERVER}" = "Percona" ] \
    && [ "${_SQL_FORCE_REINSTALL}" = "YES" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Running ${_DB_SERVER} tables fix, check and upgrade..."
    fi
    _check_mysql_version
    _sql_directives_sync
    _sql_xmass_binlog_expiry_rename
    # mysql_native_password=ON (and other startup-only options) just written
    # for 8.4 take effect only on a mysqld (re)start. Restart unconditionally
    # so the plugin loads before mysqlcheck/mysql_upgrade and the root
    # credentials update connect as root -- a pgrep guard here raced the
    # package's async start and never fired. _check_sql_running first brings up
    # a down 5.7->8.0 server; the restart then re-reads my.cnf on the running
    # 8.4 server. Mirrors the unconditional restart the fresh-install path does
    # after the same sed. (8.4-only: mysql_native_password is removed in 9.0 --
    # a 9.x bump must switch to caching_sha2_password.)
    _check_sql_running
    _mrun "service mysql restart"
    _check_sql_running
    rm -f /var/lib/mysql/mysql_upgrade_info &> /dev/null
    _sql_standby_replica_start_early
    # A replication standby is read-only and refuses the repair of a damaged
    # table, yet the refused REPAIR went into its binary log as a transaction
    # its source does not have: there the walk checks and logs nothing. Its
    # replica goes on meanwhile, and without --force the walk would end at the
    # first database that the source drops before its turn.
    local _walkOpt=""
    [ -e "/root/.standby.cnf" ] && _walkOpt=" --skip-write-binlog --force"
    _sql_table_walk "Checking every table after the upgrade (mysqlcheck)" \
      "mysqlcheck -u root -A --auto-repair --silent${_walkOpt}"
    if [ "${_DB_V}" = "5.7" ]; then
      _sql_table_walk "Upgrading the system tables (mysql_upgrade)" \
        "mysql_upgrade -u root --force"
      mysql -u root -e "ALTER TABLE mysql.user DROP COLUMN default_role;" &> /dev/null
      mysql -u root -e "ALTER TABLE mysql.user DROP COLUMN is_role;" &> /dev/null
      mysql -u root -e "ALTER TABLE mysql.user DROP COLUMN max_statement_time;" &> /dev/null
      _sql_table_walk "Upgrading the system tables again (mysql_upgrade)" \
        "mysql_upgrade -u root --force"
    fi
  fi
  usermod -aG users mysql
  # Upgrade window over: the new server is up and DD-upgraded, so re-arm the
  # mysql.sh watchdog.
  rm -f /run/boa_sql_maintenance.pid
}

#
# Forced MySQL root password update.
_forced_mysql_root_password_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _forced_mysql_root_password_update"
  fi
  mkdir -p ${_vBs}/dragon/config/archive &> /dev/null
  mv -f /root/.my.cnf-pre-* ${_vBs}/dragon/config/archive/ &> /dev/null
  mv -f /root/.my.pass.txt-pre-* ${_vBs}/dragon/config/archive/ &> /dev/null
  touch /root/.my.pass.txt
  chmod 0600 /root/.my.pass.txt &> /dev/null
  _ESC_PASS=""
  _LEN_PASS=0
  _ESC="*.*"
  if [ "${_STRONG_PASSWORDS}" = "YES" ]; then
    _PWD_CHARS=64
  elif [ "${_STRONG_PASSWORDS}" = "NO" ]; then
    _PWD_CHARS=32
  else
    _STRONG_PASSWORDS=${_STRONG_PASSWORDS//[^0-9]/}
    if [ ! -z "${_STRONG_PASSWORDS}" ] \
      && [ "${_STRONG_PASSWORDS}" -gt 32 ]; then
      _PWD_CHARS="${_STRONG_PASSWORDS}"
    else
      _PWD_CHARS=32
    fi
    if [ ! -z "${_PWD_CHARS}" ] \
      && [ "${_PWD_CHARS}" -gt 128 ]; then
      _PWD_CHARS=128
    fi
  fi
  if [ "${_STRONG_PASSWORDS}" = "YES" ] \
    || [ "${_PWD_CHARS}" -gt 32 ]; then
    if [ -e "/root/.my.cluster_root_pwd.txt" ]; then
      _ESC_PASS="$(openssl rand -base64 64 | tr -d '\n')"
    else
      _RANDPASS_TEST=$(randpass -V 2>&1)
      if [[ "${_RANDPASS_TEST}" =~ "alnum" ]]; then
        _ESC_PASS=$(randpass "${_PWD_CHARS}" alnum 2>&1)
      else
        _ESC_PASS=$(shuf -zer -n64 {A..Z} {a..z} {0..9} % @ | tr -d '\0' 2>&1)
        _ESC_PASS=$(echo -n "${_ESC_PASS}" | tr -d "\n" 2>&1)
        _ESC_PASS=$(_sanitize_string "${_ESC_PASS}" 2>&1)
      fi
    fi
    _ESC_PASS=$(echo -n "${_ESC_PASS}" | tr -d "\n" 2>&1)
    _LEN_PASS=$(echo ${#_ESC_PASS} 2>&1)
  fi
  if [ -z "${_ESC_PASS}" ] || [ "${_LEN_PASS}" -lt 9 ]; then
    _ESC_PASS=$(shuf -zer -n64 {A..Z} {a..z} {0..9} % @ | tr -d '\0' 2>&1)
    _ESC_PASS=$(echo -n "${_ESC_PASS}" | tr -d "\n" 2>&1)
    _ESC_PASS=$(_sanitize_string "${_ESC_PASS}" 2>&1)
  fi
  if [ -e "/root/.my.cluster_root_pwd.txt" ]; then
    _ROOT_SQL_PASWD=$(cat /root/.my.cluster_root_pwd.txt 2>&1)
    _ROOT_SQL_PASWD=$(echo -n ${_ROOT_SQL_PASWD} | tr -d "\n" 2>&1)
    _ESC_PASS="${_ROOT_SQL_PASWD}"
  fi
  _check_mysql_version
  _sql_directives_sync
  _check_sql_running
  if [ ! -z "${_DB_V}" ] && [ ! -z "${_ESC_PASS}" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "DBEF: ${_DB_SERVER} _ESC_PASS $(_sql_pass_fp "${_ESC_PASS}")"
      mysql -u root -e "SHOW GRANTS FOR 'root'@'localhost';"
      if [ "${_SQL_DEBUG_MODE}" = "YES" ]; then
        mysql -u root -e "SHOW GRANTS FOR 'root'@'127.0.0.1';"
        mysql -u root -e "SHOW GRANTS FOR 'root'@'::1';"
        if [ "${_DB_V}" = "5.7" ]; then
          mysql -u root -e "SELECT host,user,authentication_string FROM mysql.user;"
        fi
      fi
    fi
    _backup_to_dragon /root/.my.cnf
    _backup_to_dragon /root/.my.pass.txt
    mysql -u root -e "CREATE USER IF NOT EXISTS 'root'@'localhost';"
    mysql -u root -e "GRANT ALL ON ${_ESC} TO 'root'@'localhost' WITH GRANT OPTION;"
    if [ "${_DB_V}" = "5.7" ]; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "DBST: WITH mysql_native_password BY for Percona ${_DB_V}"
      fi
      mysql -u root -e "ALTER USER 'root'@'localhost' IDENTIFIED WITH mysql_native_password BY '${_ESC_PASS}';"
    else
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "DBST: WITH caching_sha2_password BY for Percona ${_DB_V}"
      fi
      mysql -u root -e "ALTER USER 'root'@'localhost' IDENTIFIED WITH caching_sha2_password BY '${_ESC_PASS}';"
    fi
    ### Only groups with real consumers; separators must be empty lines --
    ### a single-space line breaks the mydumper/myloader defaults-file parser.
    echo "[client]" > /root/.my.cnf
    echo "user=root" >> /root/.my.cnf
    echo "password=${_ESC_PASS}" >> /root/.my.cnf
    echo "" >> /root/.my.cnf
    echo "[mysql]" >> /root/.my.cnf
    echo "user=root" >> /root/.my.cnf
    echo "password=${_ESC_PASS}" >> /root/.my.cnf
    echo "" >> /root/.my.cnf
    echo "[mysqldump]" >> /root/.my.cnf
    echo "user=root" >> /root/.my.cnf
    echo "password=${_ESC_PASS}" >> /root/.my.cnf
    echo "" >> /root/.my.cnf
    echo "[mydumper]" >> /root/.my.cnf
    echo "user=root" >> /root/.my.cnf
    echo "password=${_ESC_PASS}" >> /root/.my.cnf
    echo "" >> /root/.my.cnf
    echo "[myloader]" >> /root/.my.cnf
    echo "user=root" >> /root/.my.cnf
    echo "password=${_ESC_PASS}" >> /root/.my.cnf
    echo "" >> /root/.my.cnf
    chmod 0600 /root/.my.cnf
    echo "db=mysql" > /root/.mytop
    chmod 0600 /root/.mytop
    echo "${_ESC_PASS}" > /root/.my.pass.txt
    mysql -u root -e "CREATE USER IF NOT EXISTS 'root'@'127.0.0.1';"
    mysql -u root -e "CREATE USER IF NOT EXISTS 'root'@'::1';"
    mysql -u root -e "CREATE USER IF NOT EXISTS 'root'@'${_MY_OWNIP}';"
    mysql -u root -e "GRANT ALL ON ${_ESC} TO 'root'@'127.0.0.1' WITH GRANT OPTION;"
    mysql -u root -e "GRANT ALL ON ${_ESC} TO 'root'@'::1' WITH GRANT OPTION;"
    mysql -u root -e "GRANT ALL ON ${_ESC} TO 'root'@'${_MY_OWNIP}' WITH GRANT OPTION;"
    if [ "${_DB_V}" = "5.7" ]; then
      mysql -u root -e "ALTER USER 'root'@'127.0.0.1' IDENTIFIED WITH mysql_native_password BY '${_ESC_PASS}';"
      mysql -u root -e "ALTER USER 'root'@'::1' IDENTIFIED WITH mysql_native_password BY '${_ESC_PASS}';"
      mysql -u root -e "ALTER USER 'root'@'${_MY_OWNIP}' IDENTIFIED WITH mysql_native_password BY '${_ESC_PASS}';"
    else
      mysql -u root -e "ALTER USER 'root'@'127.0.0.1' IDENTIFIED WITH caching_sha2_password BY '${_ESC_PASS}';"
      mysql -u root -e "ALTER USER 'root'@'::1' IDENTIFIED WITH caching_sha2_password BY '${_ESC_PASS}';"
      mysql -u root -e "ALTER USER 'root'@'${_MY_OWNIP}' IDENTIFIED WITH caching_sha2_password BY '${_ESC_PASS}';"
    fi
    mysql -u root -e "FLUSH NO_WRITE_TO_BINLOG PRIVILEGES" &> /dev/null
    mysql -u root -e "FLUSH NO_WRITE_TO_BINLOG HOSTS" &> /dev/null
    _dbctl_rerecord root
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "DAFT: ${_DB_SERVER} _ESC_PASS $(_sql_pass_fp "${_ESC_PASS}")"
      mysql -u root -e "SHOW GRANTS FOR 'root'@'localhost';"
      if [ "${_SQL_DEBUG_MODE}" = "YES" ]; then
        mysql -u root -e "SHOW GRANTS FOR 'root'@'127.0.0.1';"
        mysql -u root -e "SHOW GRANTS FOR 'root'@'::1';"
        if [ "${_DB_V}" = "5.7" ]; then
          mysql -u root -e "SELECT host,user,authentication_string FROM mysql.user;"
        fi
      fi
    fi
    echo " "
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      if [ "${_STRONG_PASSWORDS}" = "YES" ]; then
        _msg "INFO: New secure random password for ${_DB_SERVER} generated"
      else
        _msg "INFO: New random password for ${_DB_SERVER} generated"
      fi
    fi
  else
    _msg "CRIT: _ESC_PASS empty or not generated, ignored, no changes"
  fi
}

_db_server_apt_cleanup() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _db_server_apt_cleanup"
  fi
  [ -e "/etc/apt/sources.list.d/percona-original-release.list.bak" ] && rm -f /etc/apt/sources.list.d/percona-original-release.list.bak
  [ -e "/etc/apt/sources.list.d/percona-original-release.list" ] && rm -f /etc/apt/sources.list.d/percona-original-release.list
  [ -e "/etc/apt/sources.list.d/percona-prel-release.list.bak" ] && rm -f /etc/apt/sources.list.d/percona-prel-release.list.bak
  [ -e "/etc/apt/sources.list.d/percona-prel-release.list" ] && rm -f /etc/apt/sources.list.d/percona-prel-release.list
  [ -e "/etc/apt/sources.list.d/percona-release.list.bak" ] && rm -f /etc/apt/sources.list.d/percona-release.list.bak
  _apt_clean_update
}

#
# BOA's own MySQL init script and the allocator it starts mysqld with
# (_SQL_MALLOC). The install and an 8.x upgrade lay the script; without this
# refresh a box keeps the copy of its last install or upgrade. It is laid
# where it is already BOA's own or the server is 8.x, as the upgrade lays
# it; a 5.7 server still started by the package's own script (mysqld_safe)
# keeps that script, and _SQL_MALLOC does not apply there. Nothing here
# restarts mysqld: the allocator applies at its next start.
_sql_initd_check() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _sql_initd_check"
  fi
  local _tpl="${_locCnf}/var/mysql"
  local _ini="/etc/init.d/mysql"
  local _lib="/usr/lib/x86_64-linux-gnu/libjemalloc.so.2"
  local _want _srv _own=NO _pid _run _said
  [ -e "${_tpl}" ] && [ -x "/usr/sbin/mysqld" ] && [ -e "${_ini}" ] || return 0
  case "${_SQL_MALLOC}" in
    jemalloc) _want=jemalloc ;;
    glibc|"") _want=glibc ;;
    *)
      _msg "NOTE: Ignoring invalid _SQL_MALLOC=${_SQL_MALLOC}, glibc stays"
      _want=glibc
      ;;
  esac
  _srv=$(/usr/sbin/mysqld --no-defaults -V 2>&1 \
    | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' \
    | head -1 \
    | cut -d"." -f1,2)
  if grep -q "Start and stop Percona MySQL server" "${_ini}" 2> /dev/null \
    || [[ -n "${_srv}" && "${_srv}" != "5.7" ]]; then
    _own=YES
  fi
  if [ "${_own}" = "YES" ] && ! cmp -s "${_tpl}" "${_ini}"; then
    # a restart may be reading the old script right now: replace by rename
    cp -af "${_tpl}" "${_ini}.new" \
      && chmod 755 "${_ini}.new" \
      && mv -f "${_ini}.new" "${_ini}"
    if cmp -s "${_tpl}" "${_ini}"; then
      _msg "INFO: MySQL init script updated, it applies at the next mysqld start"
    else
      rm -f "${_ini}.new"
      if grep -q pick_malloc "${_ini}" 2> /dev/null; then
        _msg "NOTE: MySQL init script could not be updated, the old one stays"
      else
        _msg "NOTE: MySQL init script could not be updated: the old one stays, and _SQL_MALLOC does not apply"
        _own=OLD
      fi
    fi
  fi
  # Only BOA's own script reads the setting: on a 5.7 server still started by
  # the package's script, mysqld_safe would preload a library installed here.
  if [ "${_own}" = "YES" ] && [ "${_want}" = "jemalloc" ] && [ ! -r "${_lib}" ]; then
    _msg "INFO: Installing libjemalloc2 for _SQL_MALLOC=jemalloc..."
    _mrun "${_INSTAPP} libjemalloc2"
    if [ ! -r "${_lib}" ]; then
      _msg "NOTE: ${_lib} is still missing after the libjemalloc2 install, mysqld keeps glibc"
      _want=glibc
    fi
  fi
  _said="/var/log/boa/.sql_malloc_${_want}_not_applied.log"
  _pid=$(pgrep -x mysqld | head -n 1)
  [ -n "${_pid}" ] || return 0
  if grep -q libjemalloc "/proc/${_pid}/maps" 2> /dev/null; then
    _run=jemalloc
  else
    _run=glibc
  fi
  # Percona 5.7's mysqld_safe preloads libjemalloc.so.2 by itself whenever
  # the library is there, so such a server can run on jemalloc either way.
  # Nothing here can make the setting apply, so it is said once a value.
  if [ "${_own}" = "NO" ]; then
    if [ "${_run}" != "${_want}" ] && [ ! -e "${_said}" ]; then
      _msg "NOTE: mysqld runs on ${_run}: the package's own init script starts this 5.7 server through mysqld_safe, and _SQL_MALLOC=${_want} does not apply"
      touch "${_said}" 2> /dev/null
    fi
  elif [ "${_own}" = "YES" ] && [ "${_run}" != "${_want}" ]; then
    _msg "NOTE: mysqld runs on ${_run}; ${_want} (_SQL_MALLOC) applies at its next restart"
  fi
}

_db_server_install() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _db_server_install"
  fi
  _db_server_apt_cleanup
  _SQL_SCR=APT
  if [ "${_OS_CODE}" = "excalibur" ]; then
    _SQL_OS_CODE=trixie
  elif [ "${_OS_CODE}" = "daedalus" ]; then
    _SQL_OS_CODE=bookworm
  elif [ "${_OS_CODE}" = "chimaera" ]; then
    _SQL_OS_CODE=bullseye
  elif [ "${_OS_CODE}" = "beowulf" ]; then
    _SQL_OS_CODE=buster
  else
    _SQL_OS_CODE="${_OS_CODE}"
  fi
  if [ "${_SQL_OS_CODE}" = "trixie" ]; then
    _SQL_SCR=APT
  fi
  _THIS_DB_PORT=3306
  if [ -x "/usr/bin/gpg2" ]; then
    _GPG=gpg2
  else
    _GPG=gpg
  fi
  if [ "${_STATUS}" = "INIT" ]; then
    _db_server_apt_cleanup
    _install_with_aptitude_sql
    _db_server_apt_cleanup
    [ -e "/etc/mysql/my.cnf" ] && mv -f /etc/mysql/my.cnf /var/backups/package.my.cnf
    cp -af ${_locCnf}/var/my.cnf.txt /etc/mysql/my.cnf
    if [ "${_DB_SERIES}" = "8.4" ]; then
      # Enable legacy mysql_native_password for Percona 8.4
      sed -i -E \
        -e "s/^#?\s*mysql_native_password\s*=.*/mysql_native_password=ON/" \
        -e "s/^(\s*)#\s*(mysql_native_password.*=.*)/\1\2/" \
        /etc/mysql/my.cnf &> /dev/null
    fi
    # ---------------------------------------------------------------------
    # Reset first: comment out EVERY version-specific logging directive so
    # the file never carries directives from the previously installed
    # Percona version. This is what breaks 5.7 -> 8.0: log_syslog stays
    # enabled and 8.x aborts on the unknown variable.
    # Idempotent: a leading '#' is collapsed, never doubled.
    # ---------------------------------------------------------------------
    sed -i -E \
      -e "s/^#?\s*(log_syslog)/#\1/" \
      -e "s/^#?\s*(log_error)/#\1/" \
      -e "s/^#?\s*(syseventlog)/#\1/" \
      -e "s/^#?\s*(mysqlx)/#\1/" \
      /etc/mysql/my.cnf &> /dev/null

    if [ "${_DB_SERIES}" = "5.7" ]; then
      [ "${_DEBUG_MODE}" = "YES" ] && _msg "DBST: Enable Logging for Percona ${_DB_SERIES}"
      sed -i -E \
        -e "s/^#?\s*(log_syslog)/\1/" \
        /etc/mysql/my.cnf &> /dev/null
    elif [ "${_DB_SERIES}" = "8.0" ]; then
      [ "${_DEBUG_MODE}" = "YES" ] && _msg "DBST: Enable Logging for Percona ${_DB_SERIES}"
      sed -i -E \
        -e "s/^#?\s*(log_error\s)/\1/" \
        -e "s/^#?\s*(log_error_verbosity)/\1/" \
        -e "s/^#?\s*(mysqlx)/\1/" \
        /etc/mysql/my.cnf &> /dev/null
    else
      [ "${_DEBUG_MODE}" = "YES" ] && _msg "DBST: Enable Logging for Percona ${_DB_SERIES}"
      sed -i -E \
        -e "s/^#?\s*(log_error)/\1/" \
        -e "s/^#?\s*(syseventlog)/\1/" \
        -e "s/^#?\s*(mysqlx)/\1/" \
        /etc/mysql/my.cnf &> /dev/null
    fi
    cp -af ${_locCnf}/var/mysql /etc/init.d/mysql
    chmod 755 /etc/init.d/mysql
    _mrun "update-rc.d mysql defaults"
    _mrun "service mysql restart"
  else
    ###
    ### Update keyring and apt if needed
    _if_sql_keyring_apt_update
    ###
    ### Only supported upgrade path allowed
    _sql_strict_upgrade_path
    ###
    if [ "${_SQL_UPGRADE}" = "YES" ]; then
      _msg "INFO: Running ${_DB_SERVER} upgrade..."
      _msg "WAIT: This may take a while, please wait..."
      if [ "${_DB_SERIES}" != "5.7" ]; then
        bash -c 'echo -e "#!/bin/bash\ntrue" > /bin/systemctl'
        chmod +x /bin/systemctl
        [ -e "${_locCnf}/var/mysql" ] && cp -af ${_locCnf}/var/mysql /etc/init.d/mysql
        chmod 755 /etc/init.d/mysql
        _mrun "update-rc.d mysql defaults"
      fi
      _sql_conf_update
      if [ ! -e "/root/.proxy.cnf" ]; then
        _check_mysql_version
        if [ "${_DB_V}" = "5.7" ]; then
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "INFO: Running ${_DB_SERVER} system tables check..."
          fi
          rm -f /var/lib/mysql/mysql_upgrade_info &> /dev/null
          if [ -x "/usr/bin/mysql_upgrade" ]; then
            _sql_table_walk "Checking every table before the upgrade (mysql_upgrade)" \
              "mysql_upgrade -u root --force"
          fi
        fi
      fi
      _mrun "apt-get autoclean -y"
      _apt_clean_update
      if [ -e "/etc/mysql/my.cnf" ]; then
        sed -i "s/.*default-table-type/#default-table-type/g" /etc/mysql/my.cnf &> /dev/null
        sed -i "s/.*language/#language/g" /etc/mysql/my.cnf &> /dev/null
      fi
      rm -f /var/lib/mysql/debian-*.flag &> /dev/null
      rm -f /var/lib/mysql/mysql_upgrade_info &> /dev/null
      _db_server_apt_cleanup
      _install_with_aptitude_sql
      _db_server_apt_cleanup
      if [ -e "/etc/mysql/my.cnf" ]; then
        sed -i "s/.*innodb_lazy_drop_table.*//g" /etc/mysql/my.cnf &> /dev/null
      fi
      if [ -e "/etc/mysql/my.cnf" ]; then
        sed -i "s/.*default-table-type/#default-table-type/g" /etc/mysql/my.cnf &> /dev/null
        sed -i "s/.*language/#language/g" /etc/mysql/my.cnf &> /dev/null
      fi
      _CUSTOM_CONFIG_SQL=NO
      sleep 8
      _check_mysql_version
      _sql_directives_sync
      _check_sql_running
      if [ "${_DB_V}" = "5.7" ]; then
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: Running ${_DB_SERVER} system tables (1) upgrade..."
        fi
        rm -f /var/lib/mysql/mysql_upgrade_info &> /dev/null
        if [ -x "/usr/bin/mysql_upgrade" ]; then
          _sql_table_walk "Upgrading the system tables (mysql_upgrade)" \
            "mysql_upgrade -u root --force"
          _sql_table_walk "Upgrading the system tables again (mysql_upgrade)" \
            "mysql_upgrade -u root --force"
        fi
      fi
      _tune_memory_limits
      _myCnf="/etc/mysql/my.cnf"
      _preCnf="${_vBs}/dragon/t/my.cnf-pre-${_xSrl}-${_X_VERSION}-${_NOW}"
      if [ -f "${_myCnf}" ]; then
        _myCnfUpdate=NO
        _myTopReinstall=NO
        _myRstrd=NO
        if [ ! -f "${_preCnf}" ]; then
          mkdir -p ${_vBs}/dragon/t/
          cp -af ${_myCnf} ${_preCnf}
        fi
        # diff shows a change only when one of its lines matches no -I
        # pattern, so tuned-knob and comment lines alone never restart:
        # mysqld never reads a comment line, so a template edit that only
        # adds, drops or rewords one must not restart every box's server,
        # and performance_schema sizing and thread_stack, like the knobs,
        # wait for the next natural restart.
        _diffMyTest=$(diff -w -B \
          -I "^[[:space:]]*[#;]" \
          -I "^[[:space:]]*performance_schema_" \
          -I "^[[:space:]]*thread_stack" \
          -I userstat \
          -I innodb_buffer_pool_size \
          -I innodb_buffer_pool_instances \
          -I innodb_page_cleaners \
          -I tmp_table_size \
          -I max_heap_table_size \
          -I myisam_sort_buffer_size \
          -I key_buffer_size \
          -I max_connect_errors ${_myCnf} ${_preCnf} 2>&1)
        if [ -z "${_diffMyTest}" ]; then
          _myCnfUpdate=NO
          _myTopReinstall=NO
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "INFO: ${_DB_SERVER} diff0 empty"
          fi
        else
          _myCnfUpdate=YES
          _myTopReinstall=YES
          # _diffMyTest=$(echo -n ${_diffMyTest} | fmt -su -w 2500)
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "INFO: ${_DB_SERVER} diff1 ${_diffMyTest}"
          fi
        fi
        if [[ "${_diffMyTest}" =~ "No such file or directory" ]]; then
          _myCnfUpdate=NO
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "INFO: ${_DB_SERVER} diff3 ${_diffMyTest}"
          fi
        fi
        # The binary-log switch, applied before the copy compared above.
        if [ "${_myCnfUpdate}" = "NO" ] && _sql_binlog_switch_pending; then
          _myCnfUpdate=YES
          _msg "INFO: ${_DB_SERVER} binary log switched in this run, restart due"
        fi
      fi
      if [ ! -e "/root/.run-to-excalibur.cnf" ] \
        && [ ! -e "/root/.run-to-daedalus.cnf" ] \
        && [ ! -e "/root/.run-to-chimaera.cnf" ] \
        && [ ! -e "/root/.run-to-beowulf.cnf" ]; then
        if [ "${_myCnfUpdate}" = "NO" ]; then
          _myUptime=$(mysqladmin -u root version | grep -i uptime 2>&1)
          _myUptime=$(echo -n ${_myUptime} | fmt -su -w 2500 2>&1)
          _msg "INFO: ${_DB_SERVER} ${_myUptime}"
        fi
        if [ "${_myCnfUpdate}" = "YES" ]; then
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "INFO: Restarting ${_DB_SERVER} server..."
          fi
          _move_sql restart
          wait
          _msg "INFO: ${_DB_SERVER} server restart completed"
          _myRstrd=YES
        fi
        _check_mysql_version
        _sql_directives_sync
        _check_sql_running
        if [ "${_DB_V}" = "5.7" ] || [ "${_DB_SERIES}" = "5.7" ]; then
          # Replication standby: mysql.* is replicated content, and the heal
          # below is binlogged DDL (CREATE USER / mysqlcheck / ALTER) that
          # would mint errant own-UUID GTIDs on the replica -- the flush-hosts
          # class. Empty probe = heal skipped; the active runs the same heal
          # and replication carries it. The SET GLOBAL tuning below stays.
          if [ -e "/root/.standby.cnf" ]; then
            _CHECK_EXISTS=""
          else
            _CHECK_EXISTS=$(mysql -u root -e "SELECT EXISTS(SELECT 1 FROM mysql.user WHERE user = 'drandom_2test')" | grep "0" 2>&1)
          fi
          if [[ "${_CHECK_EXISTS}" =~ "0" ]]; then
            _CHECK_REPAIR=$(mysql -u root -e "CREATE USER IF NOT EXISTS 'drandom_2test'@'localhost';" 2>&1)
            if [ "${_DEBUG_MODE}" = "YES" ]; then
              echo _CHECK_REPAIR 1 ${_CHECK_REPAIR}
            fi
            if [[ "${_CHECK_REPAIR}" =~ "corrupted" ]]; then
              mysqlcheck -u root -A --auto-repair --silent
              mysql_upgrade -u root --force
              mysql -u root -e "ALTER TABLE mysql.user DROP COLUMN default_role;"
              mysql -u root -e "ALTER TABLE mysql.user DROP COLUMN is_role;"
              mysql -u root -e "ALTER TABLE mysql.user DROP COLUMN max_statement_time;"
              mysql_upgrade -u root --force
            fi
            _CHECK_REPAIR=$(mysql -u root -e "CREATE USER IF NOT EXISTS 'drandom_2test'@'localhost';" 2>&1)
            if [ "${_DEBUG_MODE}" = "YES" ]; then
              echo _CHECK_REPAIR 2 ${_CHECK_REPAIR}
            fi
          fi
          mysql -u root -e "SET GLOBAL innodb_flush_log_at_trx_commit=2;" &> /dev/null
          mysql -u root -e "SET GLOBAL innodb_flush_log_at_timeout=1;" &> /dev/null
          mysql -u root -e "SET GLOBAL innodb_stats_on_metadata=0;" &> /dev/null
          rm -f /etc/mysql/conf.d/mysqldump.cnf
        fi
      fi
      [ -e "/bin/systemctl" ] && rm /bin/systemctl
      if [ -x "/usr/sbin/csf" ] && [ -e "/etc/csf/csf.deny" ]; then
        _mrun "csf -e"
        _mrun "service lfd start"
        ### Linux kernel TCP SACK CVEs mitigation
        ### CVE-2019-11477 SACK Panic
        ### CVE-2019-11478 SACK Slowness
        ### CVE-2019-11479 Excess Resource Consumption Due to Low MSS Values
        if [ -x "/usr/sbin/csf" ] && [ -e "/etc/csf/csf.deny" ]; then
          ### Persist the rules via csfpost.sh so csf -r cannot flush them;
          ### the appended lines use POSIX redirects only (csfpost.sh runs
          ### under sh). Gated on -x so the fresh-install csfpost.sh seeding
          ### block in BOA.sh.txt (gated on ! -x) is never preempted.
          if [ -x "/etc/csf/csfpost.sh" ] \
            && ! grep -q "BOA-SACK-MITIGATION" /etc/csf/csfpost.sh; then
            echo "### BOA-SACK-MITIGATION begin (CVE-2019-11477/78/79) do not edit" >> /etc/csf/csfpost.sh
            echo "sysctl net.ipv4.tcp_mtu_probing=0 >/dev/null 2>&1" >> /etc/csf/csfpost.sh
            echo "iptables -C INPUT -p tcp -m tcpmss --mss 1:500 -j DROP >/dev/null 2>&1 || iptables -A INPUT -p tcp -m tcpmss --mss 1:500 -j DROP" >> /etc/csf/csfpost.sh
            echo "ip6tables -C INPUT -p tcp -m tcpmss --mss 1:500 -j DROP >/dev/null 2>&1 || ip6tables -A INPUT -p tcp -m tcpmss --mss 1:500 -j DROP" >> /etc/csf/csfpost.sh
            echo "### BOA-SACK-MITIGATION end" >> /etc/csf/csfpost.sh
          fi
          _SACK_TEST=$(ip6tables --list | grep tcpmss)
          if [[ ! "${_SACK_TEST}" =~ "tcpmss" ]]; then
            sysctl net.ipv4.tcp_mtu_probing=0 &> /dev/null
            iptables -A INPUT -p tcp -m tcpmss --mss 1:500 -j DROP &> /dev/null
            ip6tables -A INPUT -p tcp -m tcpmss --mss 1:500 -j DROP &> /dev/null
            [ -e "/etc/csf/csfpost.d/synproxy.sh" ] && synproxy_reassert -p "443 80" --no-quic -q &> /dev/null
          fi
        fi
      fi
    fi
    # After the last restart of this stage, in every pass: the one that made
    # the step may have been cut off.
    _sql_standby_replica_resume
  fi
}

_init_sql_root_credentials() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _init_sql_root_credentials"
  fi
  ### In remote DB mode the file is the operator's to create: it holds the
  ### database server's root password. Nothing is written without it, not
  ### even an empty file, which the next run would take for that password.
  local _remoteDb=YES
  if [ "${_THIS_DB_HOST}" = "localhost" ] \
    || [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
    || [ "${_THIS_DB_HOST}" = "PROXYSQL" ] \
    || [ "${_THIS_DB_HOST}" = "FQDN" ]; then
    _remoteDb=NO
  fi
  if [ ! -e "/root/.my.pass.txt" ] && [ "${_remoteDb}" = "NO" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Generating random password for ${_DB_SERVER}"
    fi
    touch /root/.my.pass.txt
    chmod 0600 /root/.my.pass.txt &> /dev/null
    _ESC_PASS=""
    _LEN_PASS=0
    if [ "${_STRONG_PASSWORDS}" = "YES" ]; then
      _PWD_CHARS=64
    elif [ "${_STRONG_PASSWORDS}" = "NO" ]; then
      _PWD_CHARS=32
    else
      _STRONG_PASSWORDS=${_STRONG_PASSWORDS//[^0-9]/}
      if [ ! -z "${_STRONG_PASSWORDS}" ] \
        && [ "${_STRONG_PASSWORDS}" -gt 32 ]; then
        _PWD_CHARS="${_STRONG_PASSWORDS}"
      else
        _PWD_CHARS=32
      fi
      if [ ! -z "${_PWD_CHARS}" ] \
        && [ "${_PWD_CHARS}" -gt 128 ]; then
        _PWD_CHARS=128
      fi
    fi
    if [ "${_STRONG_PASSWORDS}" = "YES" ] \
      || [ "${_PWD_CHARS}" -gt 32 ]; then
      if [ -e "/root/.my.cluster_root_pwd.txt" ]; then
        _ESC_PASS="$(openssl rand -base64 64 | tr -d '\n')"
      else
        _RANDPASS_TEST=$(randpass -V 2>&1)
        if [[ "${_RANDPASS_TEST}" =~ "alnum" ]]; then
          _ESC_PASS=$(randpass "${_PWD_CHARS}" alnum 2>&1)
        else
          _ESC_PASS=$(shuf -zer -n64 {A..Z} {a..z} {0..9} % @ | tr -d '\0' 2>&1)
          _ESC_PASS=$(echo -n "${_ESC_PASS}" | tr -d "\n" 2>&1)
          _ESC_PASS=$(_sanitize_string "${_ESC_PASS}" 2>&1)
        fi
      fi
      _ESC_PASS=$(echo -n "${_ESC_PASS}" | tr -d "\n" 2>&1)
      _LEN_PASS=$(echo ${#_ESC_PASS} 2>&1)
    fi
    if [ -z "${_ESC_PASS}" ] || [ "${_LEN_PASS}" -lt 9 ]; then
      _ESC_PASS=$(shuf -zer -n64 {A..Z} {a..z} {0..9} % @ | tr -d '\0' 2>&1)
      _ESC_PASS=$(echo -n "${_ESC_PASS}" | tr -d "\n" 2>&1)
      _ESC_PASS=$(_sanitize_string "${_ESC_PASS}" 2>&1)
    fi
    echo "${_ESC_PASS}" > /root/.my.pass.txt
  fi
  ### A blank file holds no password either: a new remote DB install stops
  ### here the same way and the file is left as it is. Never an upgrade.
  local _passBlank=NO
  if [ -e "/root/.my.pass.txt" ] && [ "${_remoteDb}" = "YES" ] \
    && [ "${_STATUS}" = "INIT" ] \
    && [ -z "$(tr -d '[:space:]' 2> /dev/null < /root/.my.pass.txt)" ]; then
    _passBlank=YES
  fi
  if [ -e "/root/.my.pass.txt" ] && [ "${_passBlank}" = "NO" ]; then
    if [ "${_STATUS}" = "INIT" ]; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: New ${_DB_SERVER} root password in /root/.my.pass.txt"
      fi
    fi
  else
    _msg "EXIT on error due to not found file with your ${_DB_SERVER} root password"
    cat <<EOF

    It appears that you don't have required file with your root sql password.
    Create this file first and run this script again:

    echo "your_working_SQL_ROOT_password" > /root/.my.pass.txt
    chmod 0600 /root/.my.pass.txt

EOF
    if [ "${_remoteDb}" = "YES" ]; then
      cat <<EOF
    In REMOTE DB SERVER MODE (_THIS_DB_HOST=${_THIS_DB_HOST}) the file must
    hold the root password of that database server before the first run.

EOF
    fi
    if [ "${_passBlank}" = "YES" ]; then
      cat <<EOF
    The file is there, but it is empty. It has been left as it is.

EOF
    fi
    ### boa refuses the same install command once its packages are in, unless
    ### this control file is there; the Master's install removes it.
    if [ "${_remoteDb}" = "YES" ] && [ "${_STATUS}" = "INIT" ]; then
      cat <<EOF
    An install started with 'boa in-...' needs also this empty control file
    before the same command is run again, or boa will refuse to run it:

    touch /root/.force.reinstall.cnf

    It is removed once the Ægir Master Instance is installed.

EOF
    fi
    _msg "EXIT on error due to not found file with your ${_DB_SERVER} root password"
    _clean_pid_exit _init_sql_root_credentials_a
  fi
}

### xmass holds root's password rotation on a move's source from init to the
### cutover's end: a rotation there replicates to the standby, whose own pair
### stays, and every root client there is refused until the pair travels. The
### hold counts only while the move's state still stands; one left by a state
### file removed by hand, or by a move that has ended, is cleared.
_sql_root_rotation_move_held() {
  local _h="/root/.xmass.rotation.hold.cnf" _p
  [ -e "${_h}" ] || return 1
  _p=$(grep -m1 '^_XMASS_PHASE=' /data/conf/xmass_state.cnf 2> /dev/null \
    | cut -d= -f2- | tr -cd 'a-z-')
  case "${_p}" in
    init|syncing|cutover|rename-failed)
      _msg "INFO: MySQL root password kept as it is: this box is a move's source (${_h})"
      return 0
    ;;
  esac
  rm -f "${_h}"
  _msg "INFO: Stale ${_h} removed (no move stands here)"
  return 1
}

_sql_root_credentials_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _sql_root_credentials_update"
  fi
  if [ ! -e "/root/.my.cnf" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: ${_DB_SERVER} final setup"
    fi
    #
    # Let's just do what mysql_secure_installation does,
    # so we can do it non-interactively:
    # - remove anonymous users
    # - remove remote root
    # - remove test database
    # - remove privileges on test database
    # - set auto-generated root password
    # - reload privileges table
    #
    if [ ! -e "/root/.my.pass.txt" ]; then
      _init_sql_root_credentials
    fi
    if [ -e "/root/.my.pass.txt" ]; then
      _check_mysql_version
      _sql_directives_sync
      _check_sql_running
      if [ -z "${_ESC_PASS}" ]; then
        _PXSWD=$(cat /root/.my.pass.txt 2>&1)
      else
        _PXSWD="${_ESC_PASS}"
      fi
      _PASWD=$(echo -n ${_PXSWD} | tr -d "\n" 2>&1)
      _ESC="*.*"
      if [ -z "${_PASWD}" ]; then
        _msg "CRIT: PASWD for ${_DB_SERVER} is empty!"
      elif [ -z "${_DB_V}" ]; then
        _msg "CRIT: _DB_V for ${_DB_SERVER} is empty!"
      else
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "DBEF: ${_DB_SERVER} PASWD $(_sql_pass_fp "${_PASWD}")"
          mysql -u root -e "SHOW GRANTS FOR 'root'@'localhost';"
          if [ "${_SQL_DEBUG_MODE}" = "YES" ]; then
            mysql -u root -e "SHOW GRANTS FOR 'root'@'127.0.0.1';"
            mysql -u root -e "SHOW GRANTS FOR 'root'@'::1';"
            if [ "${_DB_V}" = "5.7" ]; then
              mysql -u root -e "SELECT host,user,authentication_string FROM mysql.user;"
            fi
          fi
        fi
        mysql -u root -e "CREATE USER IF NOT EXISTS 'root'@'localhost';"
        mysql -u root -e "GRANT ALL ON ${_ESC} TO 'root'@'localhost' WITH GRANT OPTION;"
        if [ "${_DB_V}" = "5.7" ]; then
          mysql -u root -e "ALTER USER 'root'@'localhost' IDENTIFIED WITH mysql_native_password BY '${_PASWD}';"
        else
          mysql -u root -e "ALTER USER 'root'@'localhost' IDENTIFIED WITH caching_sha2_password BY '${_PASWD}';"
        fi
        ### Only groups with real consumers; separators must be empty lines --
        ### a single-space line breaks the mydumper/myloader defaults-file parser.
        echo "[client]" > /root/.my.cnf
        echo "user=root" >> /root/.my.cnf
        echo "password=${_PASWD}" >> /root/.my.cnf
        echo "" >> /root/.my.cnf
        echo "[mysql]" >> /root/.my.cnf
        echo "user=root" >> /root/.my.cnf
        echo "password=${_PASWD}" >> /root/.my.cnf
        echo "" >> /root/.my.cnf
        echo "[mysqldump]" >> /root/.my.cnf
        echo "user=root" >> /root/.my.cnf
        echo "password=${_PASWD}" >> /root/.my.cnf
        echo "" >> /root/.my.cnf
        echo "[mydumper]" >> /root/.my.cnf
        echo "user=root" >> /root/.my.cnf
        echo "password=${_PASWD}" >> /root/.my.cnf
        echo "" >> /root/.my.cnf
        echo "[myloader]" >> /root/.my.cnf
        echo "user=root" >> /root/.my.cnf
        echo "password=${_PASWD}" >> /root/.my.cnf
        echo "" >> /root/.my.cnf
        chmod 0600 /root/.my.cnf
        echo "db=mysql" > /root/.mytop
        chmod 0600 /root/.mytop
        mysql -u root -e "CREATE USER IF NOT EXISTS 'root'@'127.0.0.1';"
        mysql -u root -e "CREATE USER IF NOT EXISTS 'root'@'::1';"
        mysql -u root -e "CREATE USER IF NOT EXISTS 'root'@'${_MY_OWNIP}';"
        mysql -u root -e "GRANT ALL ON ${_ESC} TO 'root'@'127.0.0.1' WITH GRANT OPTION;"
        mysql -u root -e "GRANT ALL ON ${_ESC} TO 'root'@'::1' WITH GRANT OPTION;"
        mysql -u root -e "GRANT ALL ON ${_ESC} TO 'root'@'${_MY_OWNIP}' WITH GRANT OPTION;"
        if [ "${_DB_V}" = "5.7" ]; then
          mysql -u root -e "ALTER USER 'root'@'127.0.0.1' IDENTIFIED WITH mysql_native_password BY '${_PASWD}';"
          mysql -u root -e "ALTER USER 'root'@'::1' IDENTIFIED WITH mysql_native_password BY '${_PASWD}';"
          mysql -u root -e "ALTER USER 'root'@'${_MY_OWNIP}' IDENTIFIED WITH mysql_native_password BY '${_PASWD}';"
        else
          mysql -u root -e "ALTER USER 'root'@'127.0.0.1' IDENTIFIED WITH caching_sha2_password BY '${_PASWD}';"
          mysql -u root -e "ALTER USER 'root'@'::1' IDENTIFIED WITH caching_sha2_password BY '${_PASWD}';"
          mysql -u root -e "ALTER USER 'root'@'${_MY_OWNIP}' IDENTIFIED WITH caching_sha2_password BY '${_PASWD}';"
        fi
        mysql -u root -e "FLUSH NO_WRITE_TO_BINLOG PRIVILEGES" &> /dev/null
        mysql -u root -e "FLUSH NO_WRITE_TO_BINLOG HOSTS" &> /dev/null
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "DAFT: ${_DB_SERVER} PASWD $(_sql_pass_fp "${_PASWD}")"
          mysql -u root -e "SHOW GRANTS FOR 'root'@'localhost';"
          if [ "${_SQL_DEBUG_MODE}" = "YES" ]; then
            mysql -u root -e "SHOW GRANTS FOR 'root'@'127.0.0.1';"
            mysql -u root -e "SHOW GRANTS FOR 'root'@'::1';"
            if [ "${_DB_V}" = "5.7" ]; then
              mysql -u root -e "SELECT host,user,authentication_string FROM mysql.user;"
            fi
          fi
        fi
        if [ "${_THIS_DB_HOST}" = "localhost" ] \
          || [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
          || [ "${_THIS_DB_HOST}" = "PROXYSQL" ]; then
          echo "skip-name-resolve" > /etc/mysql/skip-name-resolve.txt
        else
          sed -i "s/.*skip-name-resolve/#skip-name-resolve/g" /etc/mysql/my.cnf &> /dev/null
        fi
        mysql -u root -e "FLUSH NO_WRITE_TO_BINLOG PRIVILEGES" &> /dev/null
        mysql -u root -e "FLUSH NO_WRITE_TO_BINLOG HOSTS" &> /dev/null
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: Restarting ${_DB_SERVER} server..."
        fi
        _move_sql restart
        wait
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: ${_DB_SERVER} setup completed"
          _msg "INFO: You can now log in as root by typing just 'mysql'"
        fi
      fi
    fi
  else
    if [ "${_THIS_DB_HOST}" = "localhost" ] \
      || [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
      || [ "${_THIS_DB_HOST}" = "PROXYSQL" ] \
      || [ "${_THIS_DB_HOST}" = "FQDN" ]; then
      if [ ! -e "/root/.mysql.no.new.password.cnf" ] \
        && [ ! -e "/root/.standby.cnf" ]; then
        ### A replication standby must never mint its own root password. The
        ### rotation issues CREATE USER / GRANT / ALTER USER (13 binlogged ACL
        ### statements), so on a replica it mints errant own-UUID GTIDs AND
        ### diverges mysql.user -- including a 'root'@'<this box IP>' row the
        ### active does not have. Worse, mysql.* replicates unfiltered, so the
        ### active's own rotation lands on top while the replica's local
        ### /root/.my.cnf still holds the string it just minted: every
        ### root-credentialed tool on the mirror, xmass included, then fails
        ### to authenticate. The active owns the password; replication carries
        ### it; promotion resumes normal rotation.
        if _sql_root_rotation_move_held; then
          :
        elif [ -e "/root/.mysql.yes.new.password.cnf" ] \
          || [ -e "/root/.my.cluster_root_pwd.txt" ]; then
          _forced_mysql_root_password_update
        fi
      fi
    fi
  fi
}
