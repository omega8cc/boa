
export _tRee=lts
export _rLsn="BOA-5.88.900"
export _rlsE="${_rLsn}-${_tRee}"
export _bRnh="5.x-${_tRee}"
# A test, not ||: tr exits 0 on an empty /etc/hostname
_hName="$(cat /etc/hostname 2>/dev/null | tr -d '\n')"
[ -n "${_hName}" ] || _hName="$(hostname -f 2>/dev/null)"


#
# The master's own .tmp and .drush: the CLI keeps no php.ini there (its
# version's global ini applies, the temp paths come from TMPDIR), only the
# directories and the release serial's stamp.
_php_cli_local_dirs_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_cli_local_dirs_update"
  fi
  if [ ! -z "${1}" ]; then
    _DRUSH_FILE="/var/aegir/drush/${1}"
  else
    _DRUSH_FILE="/var/aegir/drush/drush.php"
  fi
  _U_HD="/var/aegir/.drush"
  _U_TP="/var/aegir/.tmp"
  if [ ! -e "${_DRUSH_FILE}" ]; then
    return 1  # Exit the function but continue the script
  fi
  if [ ! -d "${_U_TP}" ] \
    || [ ! -e "${_U_HD}/.ctrl.${_tRee}.${_xSrl}.pid" ]; then
    # aegir owns /var/aegir and can swap .tmp or .drush for a link: a link
    # there is removed, the age sweep never resolves a path through a name
    # (bare path, -execdir), and every remove and write happens inside the
    # real directory
    [ -L "${_U_TP}" ] && rm -f "${_U_TP}"
    [ -L "${_U_HD}" ] && rm -f "${_U_HD}"
    mkdir -p ${_U_TP}
    mkdir -p ${_U_HD}
    _U_REAL="$(cd -P -- /var/aegir 2> /dev/null && /bin/pwd -P)"
    # aged out only when .tmp is aegir's own (or the empty one just made):
    # a root-owned directory of the tree renamed onto the name is left alone
    ( cd -P -- "${_U_TP}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_U_REAL}/.tmp" ] || exit 0
      [ "$(stat -c %U .)" = "aegir" ] \
        || { [ "$(stat -c %u .)" = "0" ] && [ -z "$(ls -A . 2> /dev/null)" ]; } || exit 0
      touch . && chmod 02755 .
      find . -mindepth 1 -mtime +0 -execdir rm -rf {} \; &> /dev/null )
    # the stamp is created exclusively, never through a link at the name
    ( cd -P -- "${_U_HD}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_U_REAL}/.drush" ] || exit 0
      rm -f -- ./.ctrl.php* "./.ctrl.${_tRee}.${_xSrl}.pid"
      echo | dd of="./.ctrl.${_tRee}.${_xSrl}.pid" conv=excl status=none 2> /dev/null
    )
  fi
  chown -R aegir:aegir ${_U_HD}
  chown -R aegir:aegir ${_U_TP}
}

_master_reown_here() {
  perl -e "${_ACCT_REOWN_PL}" -- "${1}" "${2}" . \
    && env PATH=/usr/local/bin:/usr/bin:/bin find . -mindepth 1 \
      \( -type d -o -type f \) \
      -execdir perl -e "${_ACCT_REOWN_PL}" -- "${1}" "${2}" {} +
}
#
# The master's hostmaster tree holds directories every account can write
# (sites/all/{modules,libraries,themes} in group users, the site's files/
# in group www-data), so any name there can be a link or a hard link an
# account planted. The tree is handed to aegir as chown -R did, and files/
# given its modes (its directories 02775, its files 0664, so never
# set-ID), only inside the real directory $1, from
# the directory find walked (-execdir) and through a handle opened without
# following a link or blocking on a FIFO: a directory, or a regular file
# with a single link, never a link, a FIFO or a hard-linked file (one root
# does not own only loses its set-ID bits).
#
# $1 handed to $2 (owner[:group] names, as chown -R took them).
_master_reown_in() {
  local _u _g=-1
  _u=$(id -u -- "${2%%:*}" 2> /dev/null)
  if [[ "${2}" == *:* ]]; then
    _g=$(getent group "${2#*:}" 2> /dev/null | cut -d: -f3)
  fi
  [[ "${_u}" =~ ^[0-9]+$ && "${_g}" =~ ^(-1|[0-9]+)$ ]] || return 1
  _acct_in_real_dir "${1}" _master_reown_here "${_u}" "${_g}"
}
# A mode set through a handle on each name given (d: a directory, f: a
# regular file with a single link), as chmod(1) sets a numeric one: a
# directory keeps its set-user-ID and set-group-ID bits unless the mode has
# five digits (02775). A hard-linked regular file root does not own only
# loses those two bits, which never widens it.
_MASTER_NOFOLLOW_CHMOD_PL='use Fcntl;
my ($t, $ms) = (shift @ARGV, shift @ARGV);
my ($m, $k) = (oct($ms), length($ms) < 5 ? 06000 : 0);
for my $f (@ARGV) {
  sysopen(my $h, $f, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or next;
  my @s = stat($h);
  if ($t eq "f" && -f _ && $s[3] == 1) {
    chmod($m, $h);
  } elsif ($t eq "f" && -f _ && $s[4] != 0 && ($s[2] & 06000)) {
    chmod($s[2] & 01777, $h);
  } elsif ($t eq "d" && -d _) {
    chmod($m | ($s[2] & $k), $h);
  }
  close($h);
}'
_master_mode_all_here() {
  perl -e "${_MASTER_NOFOLLOW_CHMOD_PL}" d "${1}" . 2> /dev/null
  env PATH=/usr/local/bin:/usr/bin:/bin find . -mindepth 1 -type d \
    -execdir perl -e "${_MASTER_NOFOLLOW_CHMOD_PL}" d "${1}" {} +
  env PATH=/usr/local/bin:/usr/bin:/bin find . -mindepth 1 -type f \
    -execdir perl -e "${_MASTER_NOFOLLOW_CHMOD_PL}" f "${2}" {} +
}
# $1 and every directory below it set to $2, every regular file below it
# to $3. Files take their own mode, never the directories' set-group-ID one:
# any account can write a file there, and a setgid executable would run
# with the store's group.
_master_mode_all_in() {
  _acct_in_real_dir "${1}" _master_mode_all_here "${2}" "${3}"
}
# As _master_mode_all_in, for a files store of a master converted to its own
# web group: its private set (./private, and the subtrees nginx denies, a
# case-insensitive prefix after any files/) keeps the modes the conversion
# gave it, with no world bits. POSIX extended, read after -regextype
# posix-extended.
_MASTER_DENIED_RE='\./(civicrm/(configandlog|custom|upload|templates_c)|backup_migrate|config_)[^/]*|.*/files/(civicrm/(configandlog|custom|upload|templates_c)|backup_migrate|config_)[^/]*'
_master_mode_pub_here() {
  perl -e "${_MASTER_NOFOLLOW_CHMOD_PL}" d "${1}" . 2> /dev/null
  env PATH=/usr/local/bin:/usr/bin:/bin find . -mindepth 1 -regextype posix-extended \
    \( -path ./private -o -iregex "${_MASTER_DENIED_RE}" \) -prune -o -type d \
    -execdir perl -e "${_MASTER_NOFOLLOW_CHMOD_PL}" d "${1}" {} +
  env PATH=/usr/local/bin:/usr/bin:/bin find . -mindepth 1 -regextype posix-extended \
    \( -path ./private -o -iregex "${_MASTER_DENIED_RE}" \) -prune -o -type f \
    -execdir perl -e "${_MASTER_NOFOLLOW_CHMOD_PL}" f "${2}" {} +
}

_master_mode_pub_in() {
  _acct_in_real_dir "${1}" _master_mode_pub_here "${2}" "${3}"
}
_master_web_group() {
  # The master's own web group, wg-aegir, the way _web_group_state reads an
  # account's: "<state> <gid> wg-aegir", "none - -" when there is none. Its
  # holders are aegir and the master pool users wwwNN; anyone else holding
  # it makes it foreign. The record is /root/.aegir.web-group.txt, root's
  # own file, "wg-aegir gid=<n> phase=<A|B> ...".
  local _e _gid _u _r _rg="" _rgid="" _rph="" IFS=$' \t\n'
  _e=$(getent group wg-aegir 2> /dev/null) || { echo "none - -"; return 0; }
  _gid=$(printf '%s' "${_e}" | cut -d: -f3)
  case "${_gid}" in
    ""|*[!0-9]*) echo "none - -"; return 0 ;;
  esac
  for _u in $(getent group | awk -F: -v g="${_gid}" '$3 == g { print $4 }' | tr ',' ' ') \
    $(getent passwd | awk -F: -v g="${_gid}" '$4 == g { print $1 }'); do
    [[ "${_u}" =~ ^(aegir|www[0-9][0-9])$ ]] \
      || { echo "foreign ${_gid} wg-aegir"; return 0; }
  done
  _r="/root/.aegir.web-group.txt"
  if [ -f "${_r}" ] && [ ! -L "${_r}" ] \
    && [ "$(stat -c %u -- "${_r}" 2> /dev/null)" = "0" ]; then
    read -r _rg _rgid _rph _ < "${_r}" || :
  fi
  if [ "${_rg}" != "wg-aegir" ] || [ "${_rgid}" != "gid=${_gid}" ]; then
    echo "held ${_gid} wg-aegir"
  elif [ "${_rph}" = "phase=B" ]; then
    echo "phaseb ${_gid} wg-aegir"
  elif [ "${_rph}" = "phase=A" ]; then
    echo "converted ${_gid} wg-aegir"
  else
    echo "held ${_gid} wg-aegir"
  fi
}
# The group the hostmaster site's files/ take: the master's own web group,
# wg-aegir, once its record says the master is converted to it; www-data
# otherwise, as always.
_master_files_group() {
  case "$(_master_web_group)" in
    converted\ *|phaseb\ *) echo "wg-aegir" ;;
    *) echo "www-data" ;;
  esac
}


#
# Download and extract from core archive.
_get_core_ext() {
  if [ ! -z "${1}" ]; then
    _max_attempts=10
    _attempt_num=1
    _success=0
    while [ ${_attempt_num} -le ${_max_attempts} ]; do
      [ "${_DEBUG_MODE}" = "YES" ] && _msg "DNLD: Attempt ${_attempt_num} of ${_max_attempts}: Downloading $1..."
      if curl ${_crlGet} "https://${_USE_MIR}/core/$1" -o "$1"; then
        _success=1
        break
      else
        [ "${_DEBUG_MODE}" = "YES" ] && _msg "DNLD: Attempt ${_attempt_num} failed."
        _attempt_num=$((_attempt_num+1))
        if [ "${_attempt_num}" -le "${_max_attempts}" ]; then
          [ "${_DEBUG_MODE}" = "YES" ] && _msg "DNLD: Retrying in 9 seconds..."
          sleep 9
        fi
      fi
    done
    if [ "${_success}" -eq 1 ]; then
      if declare -F _boa_sign_dl > /dev/null; then
        _boa_sign_dl "https://${_USE_MIR}/core/$1" "$1" || return 1
      fi
      if [ ! -z "${2}" ]; then
        _extract_archive "${1}" "${2}"
      else
        _extract_archive "${1}"
      fi
    else
      _msg "OOPS: Failed to download https://${_USE_MIR}/core/$1 after ${_max_attempts} attempts"
      return 1  # Exit the function but continue the script
    fi
  fi
}

#
# Generate provision backend db_passwd.
_provision_backend_dbpass_generate() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _provision_backend_dbpass_generate"
  fi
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
    if [ ! -z "${_PWD_CHARS}" ] && [ "${_PWD_CHARS}" -gt 128 ]; then
      _PWD_CHARS=128
    fi
  fi

  if [ "${_STRONG_PASSWORDS}" = "YES" ] \
    || [ "${_PWD_CHARS}" -gt 32 ]; then
    if [ "${_THIS_DB_HOST}" = "localhost" ] \
      || [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
      || [ "${_THIS_DB_HOST}" = "PROXYSQL" ] \
      || [ "${_THIS_DB_HOST}" = "FQDN" ]; then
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
    else
      ### Remote DB mode takes the root password from /root/.my.pass.txt,
      ### which barracuda writes, and refuses to run without once the
      ### Master is installed. The fixed fallback printed in the public code
      ### is never the Master's database password: without the file the
      ### password stays empty and nothing is changed for aegir_root.
      if [ -e "/root/.my.pass.txt" ]; then
        _ESC_PASS=$(cat /root/.my.pass.txt 2>/dev/null | tr -d '\n')
      else
        _ESC_PASS=""
      fi
    fi
    _isPythonTwo="$(which python2)"
    _isPythonThree="$(which python3)"
    _ESC_PASS=$(echo -n "${_ESC_PASS}" | tr -d "\n" 2>&1)
    if [ -x "${_isPythonThree}" ]; then
      _ENC_PASS=$(python3 -c "import urllib.parse; print(urllib.parse.quote('''${_ESC_PASS}'''))")
    elif [ -x "${_isPythonTwo}" ]; then
      _ENC_PASS=$(python2 -c "import urllib; print urllib.quote('''${_ESC_PASS}''')")
    fi
    _LEN_PASS=$(echo ${#_ESC_PASS} 2>&1)
  fi

  if [ -z "${_ESC_PASS}" ] || [ "${_LEN_PASS}" -lt 9 ]; then
    if [ "${_THIS_DB_HOST}" = "localhost" ] \
      || [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
      || [ "${_THIS_DB_HOST}" = "PROXYSQL" ] \
      || [ "${_THIS_DB_HOST}" = "FQDN" ]; then
      _ESC_PASS=$(shuf -zer -n64 {A..Z} {a..z} {0..9} % @ | tr -d '\0' 2>&1)
      _ESC_PASS=$(echo -n "${_ESC_PASS}" | tr -d "\n" 2>&1)
      _ESC_PASS=$(_sanitize_string "${_ESC_PASS}" 2>&1)
    else
      ### never the published fallback (see above)
      if [ -e "/root/.my.pass.txt" ]; then
        _ESC_PASS=$(cat /root/.my.pass.txt 2>/dev/null | tr -d '\n')
      else
        _ESC_PASS=""
      fi
      if [ -z "${_ESC_PASS}" ]; then
        _msg "ALRT: /root/.my.pass.txt not found or empty; remote DB mode sets no database password for aegir_root"
      fi
    fi
    _ENC_PASS="${_ESC_PASS}"
  fi

  if [ ! -z "${_ESC_PASS}" ]; then
    echo "${_ESC_PASS}" > ${_L_SYS}
    chown aegir:aegir ${_L_SYS} &> /dev/null
    chmod 0600 ${_L_SYS}
  fi

  if [ "${_THIS_DB_HOST}" = "localhost" ] \
    || [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
    || [ "${_THIS_DB_HOST}" = "PROXYSQL" ] \
    || [ "${_THIS_DB_HOST}" = "FQDN" ]; then
    if [ "${_THIS_DB_HOST}" = "FQDN" ]; then
      _THIS_DB_HOST="${_hName}"
      _SQL_CONNECT=localhost
    elif [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
      || [ "${_THIS_DB_HOST}" = "PROXYSQL" ]; then
      _SQL_CONNECT=127.0.0.1
    else
      _THIS_DB_HOST=localhost
      _SQL_CONNECT=localhost
    fi
    _AEGIR_HOST="${_hName}"
  else
    _AEGIR_HOST="${_hName}"
    ### _SQL_CONNECT="${_THIS_DB_HOST}"
    ### Master Instance will use local DB server
    _SQL_CONNECT=localhost
  fi

  if [ "${_THIS_DB_HOST}" = "${_MY_OWNIP}" ]; then
    _AEGIR_HOST="${_hName}"
    _SQL_CONNECT=localhost
  fi

  _ESC="*.*"
  if [ -e "/var/aegir/use_proxysql.txt" ]; then
    _SQL_CONNECT=127.0.0.1
    _THIS_DB_PORT=6033
  else
    _THIS_DB_PORT=3306
  fi
  ### No password (said above): aegir_root keeps its rows as they are, never
  ### an empty password. The host and port above are still set for the sync.
  if [ -z "${_ESC_PASS}" ]; then
    return 0
  fi
  mysql -u root -e "FLUSH NO_WRITE_TO_BINLOG PRIVILEGES" &> /dev/null

  if [ "${_STATUS}" = "INIT" ]; then
    [ -e "/root/.my.cluster_root_pwd.txt" ] && echo "SQL7 -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -uroot"
    if [ -e "/root/.my.proxysql_adm_pwd.txt" ]; then
      _write_proxysql_adm_cnf &> /dev/null
      mysql --defaults-extra-file=/root/.my.proxysql_adm.cnf<<PROXYSQL
DELETE FROM mysql_users WHERE username='${_ADBU}';
DELETE FROM mysql_query_rules WHERE username='${_ADBU}';
INSERT INTO mysql_users (username,password,default_hostgroup) VALUES ('${_ADBU}','${_ESC_PASS}','10');
LOAD MYSQL USERS TO RUNTIME;
SAVE MYSQL USERS FROM RUNTIME;
SAVE MYSQL USERS TO DISK;
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_ADBU}',10,1);
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_ADBU}',11,1);
LOAD MYSQL QUERY RULES TO RUNTIME;
SAVE MYSQL QUERY RULES TO DISK;
PROXYSQL
    fi
    mysql --silent -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -u root mysql<<EOFMYSQL
CREATE USER IF NOT EXISTS '${_ADBU}'@'localhost';
CREATE USER IF NOT EXISTS '${_ADBU}'@'%';
GRANT ALL ON ${_ESC} TO '${_ADBU}'@'localhost' WITH GRANT OPTION;
GRANT ALL ON ${_ESC} TO '${_ADBU}'@'%' WITH GRANT OPTION;
ALTER USER '${_ADBU}'@'localhost' IDENTIFIED BY '${_ESC_PASS}';
ALTER USER '${_ADBU}'@'%' IDENTIFIED BY '${_ESC_PASS}';
EOFMYSQL
  else
    if [ "${_THIS_DB_HOST}" = "localhost" ] \
      || [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
      || [ "${_THIS_DB_HOST}" = "PROXYSQL" ] \
      || [ "${_THIS_DB_HOST}" = "FQDN" ]; then
      [ -e "/root/.my.cluster_root_pwd.txt" ] && echo "SQL8 -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -uroot"
      if [ -e "/root/.my.proxysql_adm_pwd.txt" ]; then
        _write_proxysql_adm_cnf &> /dev/null
        mysql --defaults-extra-file=/root/.my.proxysql_adm.cnf<<PROXYSQL
DELETE FROM mysql_users WHERE username='${_ADBU}';
DELETE FROM mysql_query_rules WHERE username='${_ADBU}';
INSERT INTO mysql_users (username,password,default_hostgroup) VALUES ('${_ADBU}','${_ESC_PASS}','10');
LOAD MYSQL USERS TO RUNTIME;
SAVE MYSQL USERS FROM RUNTIME;
SAVE MYSQL USERS TO DISK;
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_ADBU}',10,1);
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_ADBU}',11,1);
LOAD MYSQL QUERY RULES TO RUNTIME;
SAVE MYSQL QUERY RULES TO DISK;
PROXYSQL
      fi
      _C_SQL="mysql --silent -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp --database=mysql -e"
      ${_C_SQL} "DROP USER '${_ADBU}'@'${_AEGIR_HOST}';" &> /dev/null
      ${_C_SQL} "DROP USER '${_ADBU}'@'${_RESOLVEIP}';" &> /dev/null
      ${_C_SQL} "DROP USER '${_ADBU}'@'localhost';" &> /dev/null
      ${_C_SQL} "DROP USER '${_ADBU}'@'127.0.0.1';" &> /dev/null
      ${_C_SQL} "DROP USER '${_ADBU}'@'%';" &> /dev/null
      mysql --silent -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -u root mysql<<EOFMYSQL
CREATE USER IF NOT EXISTS '${_ADBU}'@'localhost';
CREATE USER IF NOT EXISTS '${_ADBU}'@'%';
GRANT ALL ON ${_ESC} TO '${_ADBU}'@'localhost' WITH GRANT OPTION;
GRANT ALL ON ${_ESC} TO '${_ADBU}'@'%' WITH GRANT OPTION;
ALTER USER '${_ADBU}'@'localhost' IDENTIFIED BY '${_ESC_PASS}';
ALTER USER '${_ADBU}'@'%' IDENTIFIED BY '${_ESC_PASS}';
EOFMYSQL
    fi
  fi

  if [ "${_THIS_DB_HOST}" = "localhost" ] \
    || [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
    || [ "${_THIS_DB_HOST}" = "PROXYSQL" ] \
    || [ "${_THIS_DB_HOST}" = "FQDN" ]; then
    _EXTRA_GRANTS=NO
  else
    _LOCAL_HOST="${_hName}"
    _find_correct_ip
    _LOCAL_IP="${_LOC_IP}"
    [ -e "/root/.my.cluster_root_pwd.txt" ] && echo "SQL9 -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -uroot"
    if [ -e "/root/.my.proxysql_adm_pwd.txt" ]; then
      _write_proxysql_adm_cnf &> /dev/null
      mysql --defaults-extra-file=/root/.my.proxysql_adm.cnf<<PROXYSQL
DELETE FROM mysql_users WHERE username='${_ADBU}';
DELETE FROM mysql_query_rules WHERE username='${_ADBU}';
INSERT INTO mysql_users (username,password,default_hostgroup) VALUES ('${_ADBU}','${_ESC_PASS}','10');
LOAD MYSQL USERS TO RUNTIME;
SAVE MYSQL USERS FROM RUNTIME;
SAVE MYSQL USERS TO DISK;
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_ADBU}',10,1);
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_ADBU}',11,1);
LOAD MYSQL QUERY RULES TO RUNTIME;
SAVE MYSQL QUERY RULES TO DISK;
PROXYSQL
    fi
    mysql --silent -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -u root mysql<<EOFMYSQL
CREATE USER IF NOT EXISTS '${_ADBU}'@'localhost';
CREATE USER IF NOT EXISTS '${_ADBU}'@'%';
GRANT ALL ON ${_ESC} TO '${_ADBU}'@'localhost' WITH GRANT OPTION;
GRANT ALL ON ${_ESC} TO '${_ADBU}'@'%' WITH GRANT OPTION;
ALTER USER '${_ADBU}'@'localhost' IDENTIFIED BY '${_ESC_PASS}';
ALTER USER '${_ADBU}'@'%' IDENTIFIED BY '${_ESC_PASS}';
EOFMYSQL
  fi
  mysql -u root -e "FLUSH NO_WRITE_TO_BINLOG PRIVILEGES" &> /dev/null
}

#
# Ensure Ægir's task queue dispatcher is enabled. BOA always drives the queue
# through hosting-dispatch, so a disabled dispatcher is drift -- it is left
# behind when hosting-setup's self-test exits non-zero during a (re)install.
# Detect and re-enable it, reporting only when a correction was needed.
_ensure_hosting_dispatch_enabled() {
  local _disp_fix
  _disp_fix=$(su -s /bin/bash - aegir -c "drush8 @hostmaster ev 'if (!variable_get(\"hosting_dispatch_enabled\", FALSE)) { variable_set(\"hosting_dispatch_enabled\", TRUE); echo \"REENABLED\"; }'" 2>/dev/null)
  if [[ "${_disp_fix}" =~ REENABLED ]]; then
    _msg "INFO: hosting_dispatch_enabled was off; task queue dispatcher re-enabled"
  fi
}

#
# The server context the Master panel site keeps its databases on, as its
# hostmaster alias names it ('db_server' => '@server_<name>'): the one panel
# record and server alias a renewal of aegir_root changes. A database server
# added in the panel with an admin login named aegir_root is another
# context. Status 1 when no such name can be read.
_master_panel_db_server() {
  local _n _f=/var/aegir/.drush/hostmaster.alias.drushrc.php
  [ -f "${_f}" ] && [ ! -L "${_f}" ] || return 1
  _n=$(head -c 1048576 -- "${_f}" 2> /dev/null \
    | sed -n "s/^ *'db_server' *=> *'@\(server_[A-Za-z0-9._-]*\)',* *$/\1/p" | head -n 1)
  [[ "${_n}" =~ ^server_[A-Za-z0-9._-]+$ ]] || return 1
  printf '%s' "${_n}"
}

#
# Sync provision backend db_passwd.
_provision_backend_dbpass_sync() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _provision_backend_dbpass_sync"
  fi
  _find_correct_ip
  _USE_RESOLVEIP="${_LOC_IP}"
  _RESOLVEIP="${_LOC_IP}"
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Syncing provision backend db_passwd..."
  fi
  if [ -e "/var/aegir/use_proxysql.txt" ]; then
    _SQL_CONNECT=127.0.0.1
    _THIS_DB_PORT=6033
  else
    _THIS_DB_PORT=3306
  fi
  _ADBU=aegir_root
  _L_SYS="/var/aegir/backups/system/.${_ADBU}.pass.txt"
  ### Never trust the moved file's inherited mode -- set 0600 explicitly.
  mv -f ${_L_SYS} ${_L_SYS}-pre-${_xSrl}-${_X_VERSION}-${_NOW} &> /dev/null
  chmod 0600 ${_L_SYS}-pre-${_xSrl}-${_X_VERSION}-${_NOW} &> /dev/null
  _provision_backend_dbpass_generate
  ### No password made, nothing changed for it: the file goes back.
  if [ -z "${_ESC_PASS}" ]; then
    mv -f ${_L_SYS}-pre-${_xSrl}-${_X_VERSION}-${_NOW} ${_L_SYS} &> /dev/null
  fi
  if [ ! -z "${_ESC_PASS}" ] && [ ! -z "${_ENC_PASS}" ]; then
    local _pUpd _pSrv _pWhere _pAls
    if _pSrv=$(_master_panel_db_server); then
      _pWhere="db_user='${_ADBU}' AND nid IN (SELECT nid FROM hosting_context WHERE name='${_pSrv}')"
      _pAls="/var/aegir/.drush/${_pSrv}.alias.drushrc.php"
    else
      _msg "ALRT: the Master's hostmaster alias names no database server; every server alias and panel record of the login ${_ADBU} take the new password"
      _pWhere="db_user='${_ADBU}'"
      _pAls="/var/aegir/.drush/server_*.alias.drushrc.php"
    fi
    su -s /bin/bash - aegir -c "drush8 @hostmaster \
      sqlq \"UPDATE hosting_db_server SET db_passwd='${_ESC_PASS}' \
      WHERE ${_pWhere}\"" &> /dev/null
    _pUpd=$?
    wait
    ### MySQL and the aliases take the new password below either way; a
    ### panel that kept the old one would write it back into the alias on
    ### its next Verify of the database server.
    if [ "${_pUpd}" != "0" ]; then
      _msg "ALRT: the Master panel did not store the new ${_ADBU} database password; run this upgrade again once @hostmaster works, before any Verify of its database server"
    fi
    _SQL_CONNECT=localhost
    if [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
      || [ "${_THIS_DB_HOST}" = "PROXYSQL" ]; then
      _SQL_CONNECT=127.0.0.1
    fi
    _ESC="*.*"
    _USE_DB_USER="${_ADBU}"
    _USE_AEGIR_HOST="${_hName}"
    [ -e "/root/.my.cluster_root_pwd.txt" ] && echo "SQL10 -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -uroot"
    if [ -e "/root/.my.proxysql_adm_pwd.txt" ]; then
      _write_proxysql_adm_cnf &> /dev/null
      mysql --defaults-extra-file=/root/.my.proxysql_adm.cnf<<PROXYSQL
DELETE FROM mysql_users WHERE username='${_USE_DB_USER}';
DELETE FROM mysql_query_rules WHERE username='${_USE_DB_USER}';
INSERT INTO mysql_users (username,password,default_hostgroup) VALUES ('${_USE_DB_USER}','${_ESC_PASS}','10');
LOAD MYSQL USERS TO RUNTIME;
SAVE MYSQL USERS FROM RUNTIME;
SAVE MYSQL USERS TO DISK;
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_USE_DB_USER}',10,1);
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_USE_DB_USER}',11,1);
LOAD MYSQL QUERY RULES TO RUNTIME;
SAVE MYSQL QUERY RULES TO DISK;
PROXYSQL
    fi
    _C_SQL="mysql --silent -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp --database=mysql -e"
    ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'${_USE_AEGIR_HOST}';" &> /dev/null
    ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'${_USE_RESOLVEIP}';" &> /dev/null
    ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'localhost';" &> /dev/null
    ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'127.0.0.1';" &> /dev/null
    ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'%';" &> /dev/null
    mysql --silent -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -u root mysql<<EOFMYSQL
CREATE USER IF NOT EXISTS '${_USE_DB_USER}'@'localhost';
CREATE USER IF NOT EXISTS '${_USE_DB_USER}'@'%';
GRANT ALL ON ${_ESC} TO '${_USE_DB_USER}'@'localhost' WITH GRANT OPTION;
GRANT ALL ON ${_ESC} TO '${_USE_DB_USER}'@'%' WITH GRANT OPTION;
ALTER USER '${_USE_DB_USER}'@'localhost' IDENTIFIED BY '${_ESC_PASS}';
ALTER USER '${_USE_DB_USER}'@'%' IDENTIFIED BY '${_ESC_PASS}';
EOFMYSQL
    # shellcheck disable=SC2086
    sed -i "s/mysql:\/\/${_ADBU}:.*/mysql:\/\/${_ADBU}:${_ENC_PASS}@${_SQL_CONNECT}',/g" \
      ${_pAls} &> /dev/null
    wait
  fi
  mysql -u root -e "FLUSH NO_WRITE_TO_BINLOG PRIVILEGES" &> /dev/null
  # Only now, with its rows made for the last time and the server alias
  # holding the new password: the broker proves aegir_root by a login with
  # the password that alias holds.
  case "${_SQL_CONNECT}" in
    localhost|127.0.0.1) _dbctl_rerecord aegir_root ;;
  esac
  su -s /bin/bash - aegir -c "drush8 cc drush" &> /dev/null
  wait
  rm -rf /var/aegir/.tmp/cache
  if [ -e "/var/aegir/.drush/server_localhost.alias.drushrc.php" ]; then
    su -s /bin/bash aegir -c "drush8 @hostmaster hosting-task @server_localhost \
      verify --force" &> /dev/null
  else
    su -s /bin/bash aegir -c "drush8 @hostmaster hosting-task @server_master \
      verify --force" &> /dev/null
  fi
  wait
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Running hosting-dispatch/hosting-tasks..."
  fi
  _ensure_hosting_dispatch_enabled
  su -s /bin/bash - aegir -c "drush8 @hostmaster hosting-dispatch" &> /dev/null
  wait
  sleep 5
  su -s /bin/bash - aegir -c "drush8 @hostmaster hosting-tasks --force --fork=0 --strict=0" &> /dev/null
  wait
  sleep 5
  su -s /bin/bash - aegir -c "drush8 @hostmaster hosting-tasks --force --fork=0 --strict=0" &> /dev/null
  wait
  sleep 5
  su -s /bin/bash - aegir -c "drush8 @hostmaster hosting-tasks --force --fork=0 --strict=0" &> /dev/null
  wait
  # The sweeps above run their tasks synchronously (--fork=0), but a runner
  # forked by the regular dispatch can still be in flight. The master
  # upgrade is about to swap the live drush/provision trees under
  # /var/aegir; a task runner still executing from them dies on its next
  # lazy include without ever writing its final status - that write only
  # happens in the runner's own shutdown handler - leaving the task parked
  # at PROCESSING and the queue wedged behind it for the whole running-items
  # window. Give in-flight runners a bounded window to finish instead of
  # racing them; the dispatcher-side reaper heals whatever this misses.
  _QUIESCE_WAIT=0
  while pgrep -u aegir -f "drush.php.*hosting-task" > /dev/null 2>&1; do
    _QUIESCE_WAIT=$(( _QUIESCE_WAIT + 1 ))
    if [[ "${_QUIESCE_WAIT}" -ge 60 ]]; then
      break
    fi
    sleep 5
  done
}

#
# The value the last assignment of setting $2 in cnf $1 gives it, read as
# bash reads the file: export is tolerated, a quoted value ends at its
# closing quote, any other at the first blank or semicolon. Nothing when the
# file assigns it nowhere or cannot be read.
# A NUL byte in the file (a crash can zero-fill its tail) hides no line:
# grep reads it as text.
_master_db_broker_cnf_last() {
  local _v
  _v=$(grep -aE "^[[:space:]]*(export[[:space:]]+)?${2}=" "${1}" 2> /dev/null | tail -n 1)
  _v="${_v#*=}"
  case "${_v}" in
    \"*) _v="${_v#\"}"; _v="${_v%%\"*}" ;;
    \'*) _v="${_v#\'}"; _v="${_v%%\'*}" ;;
    *) _v="${_v%%[[:space:];]*}" ;;
  esac
  printf '%s' "${_v}"
}

#
# One call the pass makes of the database broker by itself ($@), said as one
# line of the pass: the broker's last line when that is its OK line, a NOTE
# naming the call with that line otherwise. A refusal is never an alarm and
# never the end of the pass: what the broker refuses stays as it is, nothing
# is tried again or forced, and the next pass asks anew. The line is
# repeated only as printable text of the broker's own shape, and never with
# a word the pass launchers read as an alarm in a pass's log: a row's host
# and a database's name are an account's to choose. A call that stopped
# after it changed something (scope-failed, baseline-settle-incomplete), or
# that an SQL statement failed in (sql-failed: never a policy refusal), is
# no refusal: each ALRT line of the broker's answer is relayed (printable,
# at most 20 lines of 512 characters, OOPS: said without its colon, a word
# the launchers read as an oops while the line is an alarm already) and the
# call's line is an ALRT too, so the pass is reported with errors, as a new
# account's failed switch is.
# Each login a settle revoked or dropped is named on an INFO line of its own
# (at most 20, printable, the alarm words kept out as above), so a login of
# an operator's own that loses its rights is never named in the broker's
# log alone.
_master_db_broker_call() {
  local _out _rc _last _kind="NOTE" _l _na=0 _ns=0
  _out=$(/usr/local/bin/boa-dbctl "$@" 2>&1 < /dev/null)
  _rc=$?
  _last=$(printf '%s' "${_out##*$'\n'}" | LC_ALL=C tr -cd ' -~' | cut -c1-300)
  case "${_last}" in
    "ERR 7 scope-failed "*|"ERR 7 baseline-settle-incomplete "*|"ERR 7 sql-failed "*) _kind="ALRT" ;;
  esac
  while IFS= read -r _l; do
    case "${_l}" in
      "ALRT: "*)
        [[ "${_kind}" == "ALRT" && "${_na}" -lt 20 ]] || continue
        _na=$(( _na + 1 ))
        _l=$(printf '%s' "${_l#ALRT: }" | LC_ALL=C tr -cd ' -~' | cut -c1-512)
        _msg "ALRT: database broker: ${_l//OOPS:/OOPS }"
        ;;
      "settled revoked "*|"settled dropped "*)
        [[ "${_ns}" -lt 20 ]] || continue
        _ns=$(( _ns + 1 ))
        _l=$(printf '%s' "${_l}" | LC_ALL=C tr -cd ' -~' | cut -c1-300)
        case "${_l}" in
          *ALRT*|*"FATAL ERROR"*|*OOPS:*|*"cannot open shared object file"*)
            _l="${_l#settled }"
            _l="settled ${_l%% *}: the login's name is in /var/log/boa/dbctl/dbctl.log"
            ;;
        esac
        _msg "INFO: database broker: ${_l}"
        ;;
    esac
  done <<< "${_out}"
  if [[ "${_rc}" == "0" && "${_last}" == "OK "* ]]; then
    _kind="INFO"
  elif [[ "${_last}" == "ERR "* ]]; then
    _last="$*: ${_last}"
  else
    _last="$*: no answer line, exit ${_rc}"
  fi
  case "${_last}" in
    *ALRT*|*"FATAL ERROR"*|*OOPS:*|*"cannot open shared object file"*)
      _last="$*: exit ${_rc}, its answer is in /var/log/boa/dbctl/dbctl.log"
      ;;
  esac
  _msg "${_kind}: database broker: ${_last}"
  return 0
}

#
# The database broker on a box armed for it, once in every barracuda pass:
# the last _DB_BROKER_ARM line of /root/.barracuda.cnf says YES (anything
# else, no line included, does not arm the box). The box settles what it can
# name by itself, after the pass has made the server's own logins for the
# last time and had them recorded again, so a login the pass has just
# rotated is never read as one changed behind the broker. Not on a
# replication standby nor on a box being prepared as one. The broker's own
# checks decide; what it refuses is a NOTE and the pass goes on.
_master_db_broker_settle() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _master_db_broker_settle"
  fi
  [[ "$(_master_db_broker_cnf_last "/root/.barracuda.cnf" _DB_BROKER_ARM)" == "YES" ]] \
    || return 0
  if [[ -e "/root/.standby.cnf" || -e "/root/.standby.prep.cnf" ]]; then
    return 0
  fi
  if [[ ! -x "/usr/local/bin/boa-dbctl" ]]; then
    _msg "NOTE: database broker: not installed here, _DB_BROKER_ARM=YES arms nothing"
    return 0
  fi
  _master_db_broker_call baseline settle
  return 0
}

#
# Where the files of this box name each of the database users given, one
# line per mention:
#   db <user> <alias>         the master_db of a server alias: an instance's
#                             own backend user
#   panel <user> <site path>  the drushrc.php of a control panel: the site of
#                             a hostmaster or hm alias, in its root's
#                             hostmaster tree
#   site <user> <site path>   the drushrc.php of any other site
# Every alias in /var/aegir/.drush and each /data/disk/*/.drush is read, and
# each site path an alias names inside its own root has its drushrc.php
# read, both as _acct_read_whole_in reads them; a site path outside that
# root is no site of that root. Non-zero, the last line "unread <path>",
# when a file cannot be read whole, or an alias name or a site path inside
# the root is not a plain one: an unread file never counts as naming
# nothing. One link is passed over, since it names nothing of its own: an
# alias name, no server alias's, that is a link whose text is exactly
# hostmaster.alias.drushrc.php or that file's full path in the same .drush,
# while that file is there as a regular file. Every other link is unread.
# One text in master.sh.inc and satellite.sh.inc.
_hostmaster_db_users_named() {
  local _a _f _h _t _p _s _k _u _e=()
  for _u in "$@"; do
    _e+=( -e "${_u}" )
  done
  for _a in /var/aegir /data/disk/*; do
    [ -d "${_a}/.drush" ] || continue
    for _f in "${_a}"/.drush/*.alias.drushrc.php; do
      [ -e "${_f}" ] || [ -L "${_f}" ] || continue
      case "${_f##*/}" in
        *[!A-Za-z0-9._-]*)
          echo "unread ${_f}"
          return 1
          ;;
      esac
      # the link earlier releases left under the panel's name: what it
      # leads to is read in this loop under its own name, as a panel's
      _h="${_a}/.drush/hostmaster.alias.drushrc.php"
      if [ -L "${_f}" ] && [[ "${_f##*/}" != server_* ]] \
        && [ -f "${_h}" ] && [ ! -L "${_h}" ]; then
        _t=$(readlink -n "${_f}" 2> /dev/null; echo .)
        case "${_t%.}" in
          hostmaster.alias.drushrc.php|"${_h}") continue ;;
        esac
      fi
      if ! _t=$(_acct_read_whole_in "${_a}/.drush" "${_f##*/}"); then
        echo "unread ${_f}"
        return 1
      fi
      case "${_f##*/}" in
        server_*)
          while IFS= read -r _u; do
            echo "db ${_u} ${_f}"
          done < <(printf '%s\n' "${_t}" \
            | sed -n "s#^ *'master_db' => '[a-z]*://\([^:@']*\):.*#\1#p" \
            | grep -xF "${_e[@]}")
          ;;
      esac
      while IFS= read -r _p; do
        case "${_p}" in
          "${_a}"/*) ;;
          *) continue ;;
        esac
        case "${_p}" in
          *[!A-Za-z0-9._/-]*|*//*|*/|*/./*|*/../*|*/.|*/..)
            echo "unread ${_p}"
            return 1
            ;;
        esac
        [ -e "${_p}/drushrc.php" ] || [ -L "${_p}/drushrc.php" ] || continue
        if ! _s=$(_acct_read_whole_in "${_p}" drushrc.php); then
          echo "unread ${_p}/drushrc.php"
          return 1
        fi
        _k=site
        case "${_f##*/}" in
          hostmaster.alias.drushrc.php|hm.alias.drushrc.php)
            case "${_p}" in
              "${_a}"/aegir/distro/*/sites/?*|/var/aegir/*/sites/?*) _k=panel ;;
            esac
            ;;
        esac
        while IFS= read -r _u; do
          echo "${_k} ${_u} ${_p}"
        done < <(printf '%s\n' "${_s}" | grep -owF "${_e[@]}" | sort -u)
      done < <(printf '%s\n' "${_t}" \
        | sed -n "s/^ *'site_path' => '\([^']*\)',.*/\1/p")
    done
  done
  return 0
}
# Whose the database user $1 is: the longest of this box's account names
# (an account with .drush), or the first label of the master's uri, that it
# begins with and then a non-digit, else $2 (an account's name, or master).
# master stands for the master. One text in master.sh.inc and
# satellite.sh.inc.
_hostmaster_db_user_owner() {
  local _a _n _uri _o="${2}" _l=0
  for _a in /data/disk/*; do
    [ -d "${_a}/.drush" ] || continue
    _n="${_a##*/}"
    [[ "${1}" == "${_n}"[!0-9]* ]] && [ "${#_n}" -gt "${_l}" ] || continue
    _o="${_n}"
    _l="${#_n}"
  done
  _uri=$(sed -n "s/^ *'uri' => '\([^']*\)',.*/\1/p" \
    /var/aegir/.drush/hm.alias.drushrc.php 2> /dev/null | head -n 1)
  _n="${_uri%%.*}"
  if [ "${_n}" != "${_uri}" ] && [[ "${1}" == "${_n}"[!0-9]* ]] \
    && [ "${#_n}" -gt "${_l}" ]; then
    _o=master
  fi
  echo "${_o}"
}
# How the log names the database user $1: after its owner
# (_hostmaster_db_user_owner, $2 the default). One text in master.sh.inc
# and satellite.sh.inc.
_hostmaster_db_user_label() {
  local _o
  _o=$(_hostmaster_db_user_owner "${1}" "${2}")
  if [ "${_o}" = "master" ]; then
    echo "earlier master panel database user"
  else
    echo "${_o} earlier panel database user"
  fi
}
# Takes from the user $1, on each host row given in $2 (one per line), the
# global privileges SHOW GRANTS lists for that row, each by name, and its
# global grant option: a REVOKE ALL on *.* takes the database grants too
# (measured on Percona 8.4), and Percona 5.7 lists every global right as
# ALL PRIVILEGES, so those are named too. A database grant that goes all the
# same is granted back as it read before. Zero when no row keeps a global
# right and every row has the database grants it had. One text in
# master.sh.inc and satellite.sh.inc.
_hostmaster_db_user_global_revoke() {
  local _u="${1}" _h _g _d _p _n=0 _b=0 _a=0
  local _C=(mysql --silent --skip-column-names --raw -u root -h"${_SQL_CONNECT}"
    -P"${_THIS_DB_PORT}" --protocol=tcp --database=mysql -e)
  local _ALL57="SELECT, INSERT, UPDATE, DELETE, CREATE, DROP, RELOAD, SHUTDOWN, PROCESS, FILE, REFERENCES, INDEX, ALTER, SHOW DATABASES, SUPER, CREATE TEMPORARY TABLES, LOCK TABLES, EXECUTE, REPLICATION SLAVE, REPLICATION CLIENT, CREATE VIEW, SHOW VIEW, CREATE ROUTINE, ALTER ROUTINE, CREATE USER, EVENT, TRIGGER, CREATE TABLESPACE"
  while IFS= read -r _h; do
    case "${_h}" in
      ""|*[!A-Za-z0-9._%:-]*) return 1 ;;
    esac
    _g=$("${_C[@]}" "SHOW GRANTS FOR '${_u}'@'${_h}'" 2> /dev/null) || return 1
    _d=$(printf '%s\n' "${_g}" | grep '^GRANT .* ON .* TO ' | grep -v ' ON \*\.\* TO ')
    _b=$((_b + $(printf '%s\n' "${_d}" | grep -c .)))
    while IFS= read -r _p; do
      _p="${_p#GRANT }"
      _p="${_p%% ON \*.\* TO *}"
      [ "${_p}" = "ALL PRIVILEGES" ] && _p="${_ALL57}"
      [[ "${_p}" =~ ^[A-Z_][A-Z_\ ,]*$ ]] && [ "${_p}" != "USAGE" ] || continue
      "${_C[@]}" "REVOKE ${_p} ON *.* FROM '${_u}'@'${_h}'" &> /dev/null
    done < <(printf '%s\n' "${_g}" | grep '^GRANT .* ON \*\.\* TO ')
    "${_C[@]}" "REVOKE GRANT OPTION ON *.* FROM '${_u}'@'${_h}'" &> /dev/null
    _g=$("${_C[@]}" "SHOW GRANTS FOR '${_u}'@'${_h}'" 2> /dev/null) || return 1
    while IFS= read -r _p; do
      [ -n "${_p}" ] || continue
      printf '%s\n' "${_g}" | grep -qxF -- "${_p}" && continue
      case "${_p}" in
        *";"*) continue ;;
      esac
      "${_C[@]}" "${_p}" &> /dev/null
    done <<< "${_d}"
    _g=$("${_C[@]}" "SHOW GRANTS FOR '${_u}'@'${_h}'" 2> /dev/null) || return 1
    _a=$((_a + $(printf '%s\n' "${_g}" | grep '^GRANT .* ON .* TO ' | grep -vc ' ON \*\.\* TO ')))
    _n=$((_n + $(printf '%s\n' "${_g}" | grep ' ON \*\.\* TO ' | grep -vc '^GRANT USAGE ON ')))
  done <<< "${2}"
  [ "${_n}" = "0" ] && [ "${_a}" = "${_b}" ]
}

#
# Revoke from the panel's database user $1, at localhost and at %, every right
# but those on its own database $2 (the name as a grant writes it, _ escaped):
# the rights on all databases and the grant option an earlier release gave,
# and the rights on any other database. The own grant itself is never taken
# away, so the panel keeps its database while this runs. The global rights
# go through _hostmaster_db_user_global_revoke: each by name, never REVOKE
# ALL on *.*, which on Percona 8.4 takes every database grant with it.
_hostmaster_frontend_dbuser_trim() {
  local _h _d
  local _C=(mysql --silent --skip-column-names --raw -u root -h"${_SQL_CONNECT}"
    -P"${_THIS_DB_PORT}" --protocol=tcp --database=mysql -e)
  # held in a variable: on the right of =~ a bare $- would expand
  local _dbre='^[-A-Za-z0-9_%$\\]{1,64}$'
  [[ "${1}" =~ ^[A-Za-z0-9_]{1,32}$ ]] || return 0
  _hostmaster_db_user_global_revoke "${1}" "localhost"$'\n'"%" \
    || _msg "ALRT: panel database user ${1} keeps a global right or lost a database grant"
  for _h in localhost %; do
    while IFS= read -r _d; do
      [[ "${_d}" =~ ${_dbre} ]] || continue
      if [ "${_d}" != "${2}" ]; then
        "${_C[@]}" "REVOKE ALL ON \`${_d}\`.* FROM '${1}'@'${_h}'" &> /dev/null
      fi
      "${_C[@]}" "REVOKE GRANT OPTION ON \`${_d}\`.* FROM '${1}'@'${_h}'" &> /dev/null
    done < <("${_C[@]}" "SELECT Db FROM mysql.db WHERE User='${1}' AND Host='${_h}'" 2> /dev/null)
  done
}

# The candidates given after $1 (the pass's own: an account's name, or
# master) are users of this box's own plain server with the shape and
# prefix of an earlier panel's, none the live panel's user or an account's
# name, each with SUPER on a host row. One whose host names are not all
# plain ones is left alone. Then one that the master_db of a server alias
# or a panel's drushrc.php names stays as it is (an instance's own user, or
# a panel's that its own pass converges); one that another site's
# drushrc.php names keeps its database grants and loses its global rights
# on every row (a site that took over a leftover's name gets a row of its
# own without them); one with a database of its name, or without SUPER on
# every row, stays as it is (the files read are this box's only, and a
# server other boxes keep their databases on holds their panels' users);
# any other is dropped, the rows a read right before the drop finds, and
# only while that read still finds SUPER on every row and no database of
# its name. A read that fails leaves that user alone, and a file that
# cannot be read leaves every one. One text in master.sh.inc and
# satellite.sh.inc.
_hostmaster_db_users_settle() {
  local _own="${1}" _u _h _s _c _rows _named _ok _all _w _l _list=() _schema=" " _part=" "
  local _C=(mysql --silent --skip-column-names -u root -h"${_SQL_CONNECT}"
    -P"${_THIS_DB_PORT}" --protocol=tcp --database=mysql -e)
  shift
  for _u in "$@"; do
    _rows=$("${_C[@]}" "SELECT Host, Super_priv FROM mysql.user WHERE User='${_u}'" \
      2> /dev/null) || continue
    _c=$("${_C[@]}" "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='${_u}'" \
      2> /dev/null) || continue
    [[ "${_c}" =~ ^[0-9]+$ ]] && [ -n "${_rows}" ] || continue
    _ok=YES
    _all=YES
    while IFS=$'\t' read -r _h _s; do
      [ "${_s}" = "Y" ] || _all=NO
      case "${_h}" in
        ""|*[!A-Za-z0-9._%:-]*) _ok=NO ;;
      esac
    done <<< "${_rows}"
    [ "${_ok}" = "YES" ] || continue
    _list+=( "${_u}" )
    [ "${_c}" = "0" ] || _schema+="${_u} "
    [ "${_all}" = "YES" ] || _part+="${_u} "
  done
  [ "${#_list[@]}" -gt 0 ] || return 0
  if ! _named=$(_hostmaster_db_users_named "${_list[@]}"); then
    _w=$(printf '%s\n' "${_named}" | sed -n 's/^unread //p' | tail -n 1 \
      | tr -d '\n' | tr -c 'A-Za-z0-9._/-' '?' | cut -c1-200)
    case "${_w}" in
      /data/disk/?*) _l="${_w#/data/disk/}"; _l="account ${_l%%/*}" ;;
      *) _l="master" ;;
    esac
    if [ "${_own}" = "master" ]; then
      _msg "ALRT: earlier master panel database users kept: ${_w} (${_l}) could not be read"
    else
      _msg "ALRT: ${_own} earlier panel database users kept: ${_w} (${_l}) could not be read"
    fi
    return 0
  fi
  for _u in "${_list[@]}"; do
    printf '%s\n' "${_named}" | grep -qE "^(db|panel) ${_u} " && continue
    _l=$(_hostmaster_db_user_label "${_u}" "${_own}")
    _w=$(printf '%s\n' "${_named}" | sed -n "s#^site ${_u} ##p" | head -n 1)
    if [ -n "${_w}" ]; then
      _rows=$("${_C[@]}" "SELECT Host FROM mysql.user WHERE User='${_u}'" \
        2> /dev/null) || continue
      [ -n "${_rows}" ] || continue
      if _hostmaster_db_user_global_revoke "${_u}" "${_rows}"; then
        _msg "INFO: ${_l} ${_u} kept with its database grants only, global rights revoked (site ${_w} names it)"
      else
        _msg "ALRT: ${_l} ${_u} global rights not revoked, or a database grant lost (site ${_w} names it)"
      fi
      continue
    fi
    [[ "${_schema}${_part}" == *" ${_u} "* ]] && continue
    # the walk takes seconds, and a site created meanwhile brings a
    # database of this name and a row without SUPER: read both again
    _rows=$("${_C[@]}" "SELECT Host, Super_priv FROM mysql.user WHERE User='${_u}'" \
      2> /dev/null) || continue
    _c=$("${_C[@]}" "SELECT COUNT(*) FROM information_schema.SCHEMATA WHERE SCHEMA_NAME='${_u}'" \
      2> /dev/null) || continue
    [ "${_c}" = "0" ] && [ -n "${_rows}" ] || continue
    _all=YES
    while IFS=$'\t' read -r _h _s; do
      [ "${_s}" = "Y" ] || _all=NO
      case "${_h}" in
        ""|*[!A-Za-z0-9._%:-]*) _all=NO ;;
      esac
    done <<< "${_rows}"
    [ "${_all}" = "YES" ] || continue
    while IFS=$'\t' read -r _h _s; do
      "${_C[@]}" "DROP USER '${_u}'@'${_h}'" &> /dev/null
    done <<< "${_rows}"
    _c=$("${_C[@]}" "SELECT COUNT(*) FROM mysql.user WHERE User='${_u}'" 2> /dev/null)
    if [ "${_c}" = "0" ]; then
      _msg "INFO: ${_l} ${_u} dropped (every global right, no database, no drushrc.php names it)"
    else
      _msg "ALRT: ${_l} ${_u} could not be dropped"
    fi
  done
}
#  A master panel database user an earlier release left with every global
# right under a name no upgrade reuses: named from the master's uri before
# the host was renamed, provisioning never re-grants, re-creates or drops
# it, and it still answers to the password its old drushrc.php held. A
# candidate has the shape provisioning gives a panel database (16
# characters of the uri without dots and dashes, or 14 of them and _0 to
# _9, or 13 and _10 to _99), begins with the first label of the master's
# uri (master, as in master.<host>) and then a non-digit, is the master's
# by _hostmaster_db_user_owner, so an account named as that label and more
# keeps its own, and has SUPER on a host row; the master panel's own user
# and an account's own user (named as the account) never are.
# _hostmaster_db_users_settle leaves alone one that a server alias names
# as its master_db or a panel's drushrc.php names; takes every global
# right, and nothing else, from one that another
# site's drushrc.php names, whether or not a database of its name exists;
# leaves alone any other with a database of its name or without SUPER on
# every host row; and drops the rest. No box keeps a record of a former
# panel name for good, so an operator's own user of exactly that shape
# under that prefix is treated the same: dropped when it holds SUPER on
# every host row, nothing names it and no database of its name exists,
# stripped of its global rights when a site names it. Only on the box's
# own plain server. The files read are this box's only, so a database of
# its name keeps a user: a server other boxes keep their databases on also
# holds their panels' users, which no file here names.
_hostmaster_oldhost_dbuser_drop() {
  local _uri _b _u _rows _cand=()
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _hostmaster_oldhost_dbuser_drop"
  fi
  case "${_SQL_CONNECT}" in
    localhost|127.0.0.1) ;;
    *) return 0 ;;
  esac
  [ "${_THIS_DB_PORT}" = "3306" ] || return 0
  [ -e "/root/.my.cluster_root_pwd.txt" ] && return 0
  _uri=$(sed -n "s/^ *'uri' => '\([^']*\)',.*/\1/p" \
    /var/aegir/.drush/hm.alias.drushrc.php 2> /dev/null | head -n 1)
  _b="${_uri%%.*}"
  [ "${_b}" != "${_uri}" ] || return 0
  [[ "${_b}" =~ ^[a-z][a-z0-9]{0,14}$ ]] || return 0
  _rows=$(mysql --silent --skip-column-names -u root -h"${_SQL_CONNECT}" \
    -P"${_THIS_DB_PORT}" --protocol=tcp --database=mysql \
    -e "SELECT DISTINCT User FROM mysql.user WHERE Super_priv='Y'" 2> /dev/null) \
    || return 0
  while IFS= read -r _u; do
    [[ "${_u}" =~ ^([a-z0-9]{16}|[a-z0-9]{14}_[0-9]|[a-z0-9]{13}_[1-9][0-9])$ ]] \
      || continue
    [[ "${_u}" == "${_b}"[!0-9]* ]] || continue
    [ "$(_hostmaster_db_user_owner "${_u}" master)" = "master" ] || continue
    [ "${_u}" = "${_THIS_HM_DBUR}" ] && continue
    [ -e "/data/disk/${_u}" ] && continue
    _cand+=( "${_u}" )
  done <<< "${_rows}"
  [ "${#_cand[@]}" -gt 0 ] || return 0
  _hostmaster_db_users_settle master "${_cand[@]}"
}

#
# Sync hostmaster frontend db_passwd.
_hostmaster_frontend_dbpass_sync() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _hostmaster_frontend_dbpass_sync"
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Syncing hostmaster frontend db_passwd..."
  fi
  if [ -e "/var/aegir/use_proxysql.txt" ]; then
    _SQL_CONNECT=127.0.0.1
    _THIS_DB_PORT=6033
  else
    _THIS_DB_PORT=3306
  fi
  _THIS_HM_SPTH=$(cat /var/aegir/.drush/hm.alias.drushrc.php \
    | grep "site_path'" \
    | cut -d: -f2 \
    | awk '{ print $3}' \
    | sed "s/[\,']//g" 2>&1)
  _THIS_HM_DBUR=$(cat ${_THIS_HM_SPTH}/drushrc.php \
    | grep "options\['db_user'\] = " \
    | cut -d: -f2 \
    | awk '{ print $3}' \
    | sed "s/[\,';]//g" 2>&1)
  _THIS_HM_DBPD=$(cat ${_THIS_HM_SPTH}/drushrc.php \
    | grep "options\['db_passwd'\] = " \
    | cut -d: -f2 \
    | awk '{ print $3}' \
    | sed "s/[\,';]//g" 2>&1)
  _THIS_HM_DBNM=$(cat ${_THIS_HM_SPTH}/drushrc.php \
    | grep "options\['db_name'\] = " \
    | cut -d: -f2 \
    | awk '{ print $3}' \
    | sed "s/[\,';]//g" 2>&1)
  if [ -e "${_THIS_HM_SPTH}" ] \
    && [ ! -z "${_THIS_HM_DBUR}" ] \
    && [ ! -z "${_THIS_HM_DBPD}" ]; then
    _SQL_CONNECT=localhost
    if [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
      || [ "${_THIS_DB_HOST}" = "PROXYSQL" ]; then
      _SQL_CONNECT=127.0.0.1
    fi
    ### The panel works in its own database only: grant just that one,
    ### escaped as provisioning writes it (a bare _ matches any character).
    ### An unreadable name keeps the old grant rather than locking the panel
    ### out mid-upgrade.
    if [[ "${_THIS_HM_DBNM}" =~ ^[A-Za-z0-9_]{1,64}$ ]]; then
      _ESC="\`${_THIS_HM_DBNM//_/\\_}\`.*"
      _GOPT=""
    else
      _ESC="*.*"
      _GOPT="WITH GRANT OPTION"
      _msg "ALRT: master hostmaster db_name not readable, its panel user keeps rights on all databases"
    fi
    _USE_DB_USER="${_THIS_HM_DBUR}"
    _USE_AEGIR_HOST="${_hName}"
    [ -e "/root/.my.cluster_root_pwd.txt" ] && echo "SQL11 -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -uroot"
    if [ -e "/root/.my.proxysql_adm_pwd.txt" ]; then
      _write_proxysql_adm_cnf &> /dev/null
      mysql --defaults-extra-file=/root/.my.proxysql_adm.cnf<<PROXYSQL
DELETE FROM mysql_users WHERE username='${_USE_DB_USER}';
DELETE FROM mysql_query_rules WHERE username='${_USE_DB_USER}';
INSERT INTO mysql_users (username,password,default_hostgroup) VALUES ('${_USE_DB_USER}','${_THIS_HM_DBPD}','10');
LOAD MYSQL USERS TO RUNTIME;
SAVE MYSQL USERS FROM RUNTIME;
SAVE MYSQL USERS TO DISK;
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_USE_DB_USER}',10,1);
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_USE_DB_USER}',11,1);
LOAD MYSQL QUERY RULES TO RUNTIME;
SAVE MYSQL QUERY RULES TO DISK;
PROXYSQL
    fi
    ### The two accounts the panel logs in with are set in place, never
    ### dropped and made again: the panel serves requests all through the
    ### pass, and between a DROP and the ALTER that gave the password back
    ### none of them could log in. Rights beyond the own database, as an
    ### earlier release gave, are revoked once the own grant is in place
    ### (not while the name is unreadable), and the accounts named after the
    ### host go last.
    _C_SQL="mysql --silent -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp --database=mysql -e"
    mysql --silent -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -u root mysql<<EOFMYSQL
CREATE USER IF NOT EXISTS '${_USE_DB_USER}'@'localhost' IDENTIFIED BY '${_THIS_HM_DBPD}';
CREATE USER IF NOT EXISTS '${_USE_DB_USER}'@'%' IDENTIFIED BY '${_THIS_HM_DBPD}';
ALTER USER '${_USE_DB_USER}'@'localhost' IDENTIFIED BY '${_THIS_HM_DBPD}';
ALTER USER '${_USE_DB_USER}'@'%' IDENTIFIED BY '${_THIS_HM_DBPD}';
GRANT ALL ON ${_ESC} TO '${_USE_DB_USER}'@'localhost' ${_GOPT};
GRANT ALL ON ${_ESC} TO '${_USE_DB_USER}'@'%' ${_GOPT};
EOFMYSQL
    if [ -z "${_GOPT}" ]; then
      _hostmaster_frontend_dbuser_trim "${_USE_DB_USER}" "${_THIS_HM_DBNM//_/\\_}"
    fi
    ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'${_USE_AEGIR_HOST}';" &> /dev/null
    ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'${_USE_RESOLVEIP}';" &> /dev/null
    ${_C_SQL} "DROP USER '${_USE_DB_USER}'@'127.0.0.1';" &> /dev/null
    _hostmaster_oldhost_dbuser_drop
    case "${_SQL_CONNECT}" in
      localhost|127.0.0.1) _dbctl_rerecord master-panel ;;
    esac
  fi
  mysql -u root -e "FLUSH NO_WRITE_TO_BINLOG PRIVILEGES" &> /dev/null
}

#
# Keep the panel core on the pinned Drupal 7 release. In BATCH mode the panel
# core comes only from make_local.tar.gz, whose drupal directory can lag the
# _SMALLCORE7_V pin: once every published tarball still carried the previous
# core after the pin had moved to the next release, so panels were rebuilt on
# the old core while the shared platform core and the box markers had moved.
# The tree's core is compared with the pinned core tarball file by file and
# replaced from it when they differ: the core's VERSION string cannot tell,
# because D7ES keeps it at the major and minor release (7.106 for 7.106.1 and
# 7.106.3 alike). A tree found equal, or replaced, is stamped with the pin, so
# the other accounts of the same run do not fetch the core again; a tree
# fetched again loses the stamp with the rest of make_local.
_master_pin_panel_core() {
  local _hv _stamp
  _mL="/opt/tmp/make_local"
  [ -e "${_mL}/drupal/includes/bootstrap.inc" ] || return 0
  [ -z "${_SMALLCORE7_V}" ] && return 0
  _stamp="${_mL}/.core-pin-checked"
  [ "$(cat "${_stamp}" 2> /dev/null)" = "${_SMALLCORE7_V}" ] && return 0
  _hv=$(grep "define('VERSION'" "${_mL}/drupal/includes/bootstrap.inc" 2>/dev/null \
    | cut -d"'" -f4)
  cd ${_mL}
  rm -rf "${_mL}/${_DRUPAL7}" "${_mL}/${_DRUPAL7}.tar.gz"
  _get_core_ext "${_DRUPAL7}.tar.gz"
  if [ ! -e "${_mL}/${_DRUPAL7}/includes/bootstrap.inc" ]; then
    rm -rf "${_mL}/${_DRUPAL7}" "${_mL}/${_DRUPAL7}.tar.gz"
    _msg "ALRT: ${_DRUPAL7}.tar.gz did not unpack, the panel keeps core ${_hv} unchecked"
    cd /opt/tmp
    return 0
  fi
  # The tarball's build-date file is the one file allowed to differ.
  if diff -rq -x .update.txt "${_mL}/drupal" "${_mL}/${_DRUPAL7}" > /dev/null 2>&1; then
    rm -rf "${_mL}/${_DRUPAL7}" "${_mL}/${_DRUPAL7}.tar.gz"
  else
    _msg "INFO: Panel core ${_hv} in make_local differs from ${_DRUPAL7}, replacing it"
    rm -rf "${_mL}/drupal"
    mv -f "${_mL}/${_DRUPAL7}" "${_mL}/drupal"
    rm -f "${_mL}/${_DRUPAL7}.tar.gz"
    find ${_mL}/drupal -type d -exec chmod 0755 {} \; &> /dev/null
    find ${_mL}/drupal -type f -exec chmod 0644 {} \; &> /dev/null
    chown -R root:root ${_mL}/drupal
    _msg "INFO: Panel core replaced with ${_DRUPAL7}"
  fi
  echo "${_SMALLCORE7_V}" > "${_stamp}"
  cd /opt/tmp
}

#
# Download for Drush Make Local build.
_master_download_for_local_build() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _master_download_for_local_build"
  fi
  _mL="/opt/tmp/make_local"
  mkdir -p ${_mL}
  if [ ! -e "${_mL}/hostmaster/hostmaster.make" ] \
    || [ ! -e "${_mL}/hosting/hosting.module" ] \
    || [ ! -e "${_mL}/drupal/modules/system/system.module" ]; then
    rm -rf ${_mL}
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Downloading hostmaster modules..."
    fi
    if [ "${_DL_MODE}" = "BATCH" ]; then
      rm -rf /opt/tmp/make_local
      cd /opt/tmp
      _get_dev_ext "make_local.tar.gz"
      if [ -e "${_mL}/hostmaster/hostmaster.make" ] \
        && [ -e "${_mL}/hosting/hosting.module" ] \
        && [ -e "${_mL}/drupal/modules/system/system.module" ]; then
        [ -e "make_local.tar.gz" ] && rm -f make_local.tar.gz
      fi
    else
      mkdir -p ${_mL}
      cd ${_mL}
      ### Drupal Core
      _get_core_ext "${_DRUPAL7}.tar.gz"
      mv -f ${_mL}/${_DRUPAL7} ${_mL}/drupal
      ### Ægir Core
        ${_gCb} 5.x-${_tRee} ${_gitHub}/hostmaster.git    &> /dev/null
        ${_gCb} 5.x-${_tRee} ${_gitHub}/hosting.git       &> /dev/null
        ${_gCb} 5.x-${_tRee} ${_gitHub}/eldir.git         &> /dev/null
      ### Ægir Golden + BOA Settings
        ${_gCb} 5.x-${_tRee} ${_gitHub}/aegir_objects.git                  &> /dev/null
        ${_gCb} 5.x-${_tRee} ${_gitHub}/hosting_civicrm.git                &> /dev/null
        ${_gCb} 5.x-${_tRee} ${_gitHub}/hosting_custom_settings.git        &> /dev/null
        ${_gCb} 5.x-${_tRee} ${_gitHub}/hosting_deploy.git                 &> /dev/null
        ${_gCb} 5.x-${_tRee} ${_gitHub}/hosting_git.git                    &> /dev/null
        ${_gCb} 5.x-${_tRee} ${_gitHub}/hosting_le.git                     &> /dev/null
        ${_gCb} 5.x-${_tRee} ${_gitHub}/hosting_remote_import.git          &> /dev/null
        ${_gCb} 5.x-${_tRee} ${_gitHub}/hosting_site_backup_manager.git    &> /dev/null
        ${_gCb} 5.x-${_tRee} ${_gitHub}/hosting_tasks_extra.git            &> /dev/null
        rm -rf */.git
      ### Ægir Drupal Contrib
      _get_dev_stc "admin_menu-7.x-3.0-rc7.tar.gz"
      _get_dev_stc "betterlogin-7.x-1.5.tar.gz"
      _get_dev_stc "ctools-7.x-1.21.tar.gz"
      _get_dev_stc "entity-7.x-1.12.tar.gz"
      _get_dev_stc "libraries-7.x-2.5.tar.gz"
      _get_dev_stc "module_filter-7.x-2.3.tar.gz"
      _get_dev_stc "openidadmin-7.x-1.0.tar.gz"
      _get_dev_stc "overlay_paths-7.x-1.3.tar.gz"
      _get_dev_stc "r4032login-7.x-1.8.tar.gz"
      _get_dev_stc "tfa_basic-7.x-1.1.tar.gz"
      _get_dev_stc "tfa-7.x-2.1.tar.gz"
      _get_dev_stc "timeago-7.x-2.3.tar.gz"
      _get_dev_stc "views_bulk_operations-7.x-3.7.tar.gz"
      _get_dev_stc "views-7.x-3.30.tar.gz"
      ### Ægir Third Party Libraries
      _get_dev_stc "qrcodejs.tar.gz"
      _get_dev_stc "timeagojs.tar.gz"
      _get_dev_stc "vuejs.tar.gz"
      ### BOA Drupal Contrib
      _get_dev_stc "environment_indicator-7.x-2.9.tar.gz"
      _get_dev_stc "features_extra-7.x-1.2.tar.gz"
      _get_dev_stc "features-7.x-2.15.tar.gz"
      _get_dev_stc "idna_convert-7.x-1.0.tar.gz"
      _get_dev_stc "revision_deletion-7.x-1.3.tar.gz"
      _get_dev_stc "strongarm-7.x-2.0.tar.gz"
      _get_dev_stc "tag1_d7es-7.x-1.4.tar.gz"
      _get_dev_stc "userprotect-7.x-1.3.tar.gz"
    fi
    find ${_mL} -type d -exec chmod 0755 {} \; &> /dev/null
    find ${_mL} -type f -exec chmod 0644 {} \; &> /dev/null
    chown -R root:root ${_mL}
  fi
  _master_pin_panel_core
}

#
# The PHP the Master's Drush launcher defaults to: the CLI binary of
# _PHP_CLI_VERSION, printed only when it is installed.
_master_drush_lnch_php() {
  local _p="/opt/php${_PHP_CLI_VERSION//./}/bin/php"
  [ -x "${_p}" ] || return 1
  printf '%s\n' "${_p}"
}
#
# The launcher's edit as one sed script, the DRUSH_PHP default $1: made on a
# fresh copy before it goes in (_hostmaster_dr_up) and on the tree in place
# (_php_cli_drush_update).
_master_drush_lnch_sed() {
  printf '%s\n%s\n%s' "1s/^#\!.*/#\!\/bin\/bash/" "/^export DRUSH_PHP=/d" \
    "1a export DRUSH_PHP=\"\${DRUSH_PHP:-${1}}\""
}

#
_php_cli_drush_update() {
  if [ ! -z "${1}" ]; then
    _DRUSH_FILE="${_ROOT}/drush/${1}"
  else
    _DRUSH_FILE="${_ROOT}/drush/drush.php"
  fi
  if [ ! -e "${_DRUSH_FILE}" ]; then
    return 1  # Exit the function but continue the script
  fi
  if [ "${_PHP_CLI_VERSION}" = "8.6" ] \
    && [ -x "/opt/php86/bin/php" ]; then
    sed -i "s/^#\!\/.*/#\!\/opt\/php86\/bin\/php/g" \
      ${_DRUSH_FILE} &> /dev/null
  elif [ "${_PHP_CLI_VERSION}" = "8.5" ] \
    && [ -x "/opt/php85/bin/php" ]; then
    sed -i "s/^#\!\/.*/#\!\/opt\/php85\/bin\/php/g" \
      ${_DRUSH_FILE} &> /dev/null
  elif [ "${_PHP_CLI_VERSION}" = "8.4" ] \
    && [ -x "/opt/php84/bin/php" ]; then
    sed -i "s/^#\!\/.*/#\!\/opt\/php84\/bin\/php/g" \
      ${_DRUSH_FILE} &> /dev/null
  elif [ "${_PHP_CLI_VERSION}" = "8.3" ] \
    && [ -x "/opt/php83/bin/php" ]; then
    sed -i "s/^#\!\/.*/#\!\/opt\/php83\/bin\/php/g" \
      ${_DRUSH_FILE} &> /dev/null
  else
    # A supported value whose binary is missing (a failed build) is not a
    # wrong value: say which of the two it is
    case "${_PHP_CLI_VERSION}" in
      8.3|8.4|8.5|8.6)
        _msg "FATAL ERROR: _PHP_CLI_VERSION=${_PHP_CLI_VERSION} is supported but /opt/php${_PHP_CLI_VERSION//./}/bin/php is missing"
        ;;
      *)
        _msg "FATAL ERROR: _PHP_CLI_VERSION must be set to one of supported values"
        ;;
    esac
    _msg "FATAL ERROR: Aborting AegirM installer NOW!"
    rm -f /opt/tmp/status-AegirM-FAIL
    touch /opt/tmp/status-AegirM-FAIL
    exit 1
  fi
  # The shebang pin on drush.php is bypassed whenever the drush 8 finder
  # runs: it execs drush.launcher, which re-selects PHP via `which php`.
  # The launcher also cannot run at all via its stock `env sh` shebang,
  # because /bin/sh is websh, which refuses user-area scripts. Run it
  # under bash and default its native DRUSH_PHP to the pin -- default,
  # not override: websh exports DRUSH_PHP per invocation from the
  # static/control files (cli.info + instant phpNN.info switches), and
  # that runtime choice must always win over the baked pin.
  _DRUSH_LNCH="${_ROOT}/drush/drush.launcher"
  _LNCH_PHP="$(_master_drush_lnch_php)"
  if [ -e "${_DRUSH_LNCH}" ] && [ -n "${_LNCH_PHP}" ]; then
    # One edit, put back as one file: a Drush started meanwhile finds the old
    # default or the new one, never a launcher without it. A copy
    # _hostmaster_dr_up put in already carries it, so there the same lines
    # are written again.
    sed -i "$(_master_drush_lnch_sed "${_LNCH_PHP}")" "${_DRUSH_LNCH}" &> /dev/null
  fi
}

#
_provision_backend_up() {
  if [ "${_DL_MODE}" = "BATCH" ]; then
    mkdir -p ${_ROOT}/.drush/{sys,xts,usr}
    rm -rf ${_ROOT}/.drush/drush_make
    rm -rf ${_ROOT}/.drush/sys/drush_make
    cd ${_ROOT}/.drush
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Downloading Drush and Provision extensions from ${_DL_MODE}-${_AEGIR_VERSION}..."
    fi
    rm -rf ${_ROOT}/.drush/{sys,xts,usr}
    rm -rf ${_ROOT}/.drush/{provision,drush_make}
    _get_dev_ext "backend.tar.gz"
    mv -f ${_ROOT}/.drush/backend/sys ${_ROOT}/.drush/
    mv -f ${_ROOT}/.drush/backend/xts ${_ROOT}/.drush/
    mv -f ${_ROOT}/.drush/backend/usr ${_ROOT}/.drush/
    if [ -e "${_ROOT}/.drush/sys/provision/provision.inc" ] \
      && [ -d "${_ROOT}/.drush/xts/security_review" ] \
      && [ -d "${_ROOT}/.drush/usr/registry_rebuild" ]; then
      [ -e "${_ROOT}/.drush/backend" ] && rm -rf ${_ROOT}/.drush/backend*
    fi
  elif [ "${_DL_MODE}" = "GIT" ]; then
    mkdir -p ${_ROOT}/.drush/{sys,xts,usr}
    rm -rf ${_ROOT}/.drush/drush_make
    rm -rf ${_ROOT}/.drush/sys/drush_make
    cd ${_ROOT}/.drush
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Downloading Drush and Provision extensions from ${_DL_MODE}-${_AEGIR_VERSION}..."
    fi
    rm -rf ${_ROOT}/.drush/{sys,xts,usr}
    rm -rf ${_ROOT}/.drush/{provision,drush_make}
    mkdir -p ${_ROOT}/.drush/{sys,xts,usr}
    _rD="${_ROOT}/.drush"
    ${_gCb} ${_BRANCH_PRN} ${_gitHub}/provision.git      ${_rD}/sys/provision &> /dev/null
    ${_gCb} 7.x-1.x-dev ${_gitHub}/drupalgeddon.git      ${_rD}/usr/drupalgeddon &> /dev/null
    ${_gCb} 7.x-1.x ${_gitHub}/drush_ecl.git             ${_rD}/usr/drush_ecl &> /dev/null
    ${_gCb} 7.x-1.x ${_gitHub}/security_review.git       ${_rD}/xts/security_review &> /dev/null
    ${_gCb} 7.x-2.x ${_gitHub}/provision_boost.git       ${_rD}/xts/provision_boost &> /dev/null
    ${_gCb} 7.x-2.x ${_gitHub}/registry_rebuild.git      ${_rD}/usr/registry_rebuild &> /dev/null
    ${_gCb} 7.x-1.x ${_gitHub}/safe_cache_form_clear.git ${_rD}/usr/safe_cache_form_clear &> /dev/null
    rm -rf ${_rD}/*/.git
    rm -rf ${_rD}/*/*/.git
    cd ${_rD}/usr
    _get_dev_ext "clean_missing_modules.tar.gz"
    _get_dev_ext "utf8mb4_convert-7.x-1.3.tar.gz"
  else
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Downloading Drush and Provision extensions from ${_DL_MODE}-${_AEGIR_VERSION}..."
    fi
    rm -rf ${_ROOT}/.drush/{sys,xts,usr}
    rm -rf ${_ROOT}/.drush/{provision,drush_make}
    mkdir -p ${_ROOT}/.drush/{sys,xts,usr}
    cd ${_ROOT}/.drush/sys
    _get_dev_ext "provision.tar.gz"
    cd ${_ROOT}/.drush/usr
    _get_dev_ext "clean_missing_modules.tar.gz"
    _get_dev_ext "drupalgeddon.tar.gz"
    _get_dev_ext "drush_ecl.tar.gz"
    _get_dev_ext "registry_rebuild.tar.gz"
    _get_dev_ext "safe_cache_form_clear.tar.gz"
    _get_dev_ext "utf8mb4_convert-7.x-1.3.tar.gz"
    cd ${_ROOT}/.drush/xts
    _get_dev_ext "provision_boost.tar.gz"
    _get_dev_ext "security_review.tar.gz"
  fi
}

#
_hostmaster_dr_up() {
  # Master-only helper: resolve the master home when the caller exported no
  # _ROOT (the barracuda process), and never run against an empty, missing
  # or '/' root -- the relative mv and the copy below would otherwise act on
  # root's HOME and the filesystem root.
  if [ -z "${_ROOT}" ] || [ ! -d "${_ROOT}" ]; then
    _ROOT=$(getent passwd aegir 2> /dev/null | cut -d: -f6)
    _ROOT="${_ROOT:-/var/aegir}"
  fi
  if [ -z "${_ROOT}" ] || [ ! -d "${_ROOT}" ] || [ "${_ROOT}" = "/" ]; then
    _msg "OOPS: master home '${_ROOT}' unusable; Drush not refreshed"
    return 1
  fi
  mkdir -p ${_ROOT}/backups/system
  chmod 700 ${_ROOT}/backups/system
  if ! cd ${_ROOT}; then
    _msg "OOPS: cannot enter ${_ROOT}; Drush not refreshed"
    return 1
  fi
  # Heal what the empty-_ROOT form left behind on earlier passes: a Drush
  # tree at /drush and its rotated copies under /backups/system, both
  # BOA-named and never legitimate at the filesystem root.
  [ -d "/drush" ] && [ ! -L "/drush" ] && [ -f "/drush/drush.php" ] \
    && [ -f "/drush/drush.info" ] && [ -f "/drush/includes/boa_extension_filter.inc" ] && rm -rf /drush
  [ -d "/backups/system" ] && rm -rf /backups/system/drush-pre-* &> /dev/null
  ### The fresh Drush is made in a stage beside drush/ and swapped in whole,
  ### so a Drush started meanwhile finds the old tree or the new one, never
  ### no tree, and never the stock launcher, which has no DRUSH_PHP default
  ### and runs on the first PHP on the path: the stage takes the launcher
  ### edit _php_cli_drush_update repeats later, a download its modes, and,
  ### run as root, is handed to aegir as the pass hands the tree over after.
  ### The two names swap in one rename (_SAT_SWAP_PL); where one rename
  ### cannot do it (no tree in place, or no renameat2 on the box), the tree
  ### is moved aside first and put back when the stage cannot go in. A copy
  ### or download that fails leaves the tree in place (a copy cut short can
  ### still hold a drush.php, so its own status counts too). The tree
  ### replaced goes to backups/system.
  local _drS="./drush.new.$$" _drOk=YES _drPhp _drOld="" _drKeep=""
  # a stage a stopped pass left; a live pass's is never this old
  find . -mindepth 1 -maxdepth 1 -name "drush.new.*" -mmin +60 \
    -exec rm -rf -- {} + &> /dev/null
  rm -rf -- "${_drS}"
  mkdir -m 0700 -- "${_drS}" || return 1
  if [ -f "/opt/tools/drush/8/drush/drush.php" ]; then
    cp -af /opt/tools/drush/8/drush "${_drS}/" || _drOk=NO
  else
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Downloading drush ${_DRUSH_VERSION}..."
    fi
    # the archive unpacks drush/ in the directory it is fetched to
    ( cd -- "${_drS}" && _get_dev_ext "drush-${_DRUSH_VERSION}.tar.gz" ) || _drOk=NO
    find "${_drS}/drush" -type d -exec chmod 0755 {} \; &> /dev/null
    find "${_drS}/drush" -type f -exec chmod 0644 {} \; &> /dev/null
    chmod 755 "${_drS}/drush/drush"
    chmod 755 "${_drS}/drush/drush.complete.sh"
    chmod 755 "${_drS}/drush/drush.launcher"
    chmod 755 "${_drS}/drush/drush.php"
    chmod 755 "${_drS}/drush/unish.sh"
    chmod 755 "${_drS}/drush/examples/drush.wrapper"
    chmod 755 "${_drS}/drush/examples/git-bisect.example.sh"
    chmod 755 "${_drS}/drush/examples/helloworld.script"
  fi
  if [ "${_drOk}" = "YES" ] && [ -f "${_drS}/drush/drush.php" ]; then
    if _drPhp="$(_master_drush_lnch_php)" \
      && [ -f "${_drS}/drush/drush.launcher" ]; then
      sed -i "$(_master_drush_lnch_sed "${_drPhp}")" \
        "${_drS}/drush/drush.launcher" &> /dev/null
    fi
    if [ "$(id -u)" -eq 0 ]; then
      chown -R aegir:aegir "${_drS}/drush" &> /dev/null
    fi
    if [ ! -e "./drush" ] && [ ! -L "./drush" ]; then
      mv -T -- "${_drS}/drush" ./drush &> /dev/null
    elif [ -n "${_SAT_SWAP_PL}" ] \
      && perl -e "${_SAT_SWAP_PL}" -- "${_drS}/drush" ./drush 2> /dev/null; then
      _drOld="${_drS}/drush"
    elif mv -T -- ./drush "${_drS}/old" &> /dev/null; then
      _drOld="${_drS}/old"
      if ! mv -T -- "${_drS}/drush" ./drush &> /dev/null; then
        # put back; a tree that cannot go back goes to backups/system below
        mv -T -- "${_drS}/old" ./drush &> /dev/null && _drOld=""
      fi
    fi
    if [ -n "${_drOld}" ] \
      && ! mv -f -- "${_drOld}" "${_ROOT}/backups/system/drush-pre-${_DISTRO}-${_NOW}" &> /dev/null; then
      _drKeep=YES
    fi
  fi
  # The stage goes only when it holds no tree kept nowhere else.
  if [ -n "${_drKeep}" ]; then
    _msg "NOTE: Drush tree left in ${_ROOT}/${_drS#./}, backups/system took no copy"
  else
    rm -rf -- "${_drS}"
  fi
}

#
# The two names given swapped in one rename (renameat2 with
# RENAME_EXCHANGE, its number read from perl's syscall.ph): exit 0 only
# when they were. One text wherever it is defined (satellite.sh.inc,
# master.sh.inc, which BARRACUDA.sh.txt, AegirUpgrade.sh.txt and
# AegirSetupM.sh.txt source, and BOA.sh.txt).
# shellcheck disable=SC2016
_SAT_SWAP_PL='my ($a, $b) = @ARGV; my $n = eval { require "syscall.ph"; &SYS_renameat2 }; exit 1 unless defined $n && $n =~ /^[0-9]+$/; exit(syscall($n + 0, -100, $a, -100, $b, 2) == 0 ? 0 : 1)'

#
# Upgrade Ægir Master Instance.
# The PHP the Master's Drush runs on, as an empty _PHP_CLI_VERSION resolves:
# the version /usr/bin/php points at when it is installed, else the first
# installed of 8.4, 8.5, 8.6 and 8.3, else 8.4. Prints the version and
# nothing else (its callers capture it).
_master_cli_php_resolve() {
  local _cliPhpBin _cliPhpNum _fbV
  if [ -n "${_PHP_CLI_VERSION}" ]; then
    echo "${_PHP_CLI_VERSION}"
    return 0
  fi
  _cliPhpBin=$(readlink -f /usr/bin/php 2>/dev/null)
  _cliPhpNum="${_cliPhpBin%/bin/php}"
  _cliPhpNum="${_cliPhpNum##*php}"
  if [ -n "${_cliPhpNum}" ] && [ -x "/opt/php${_cliPhpNum}/bin/php" ]; then
    echo "${_cliPhpNum:0:1}.${_cliPhpNum:1}"
    return 0
  fi
  for _fbV in 84 85 86 83; do
    if [ -x "/opt/php${_fbV}/bin/php" ]; then
      echo "${_fbV:0:1}.${_fbV:1}"
      return 0
    fi
  done
  echo "8.4"
}

# _php_cli_drush_update stops the Master upgrade when the PHP its Drush runs
# on is unsupported or has no binary (a failed build), but only after the
# crontab update and the Drush tree swap: refuse before them, with the same
# FATAL lines, so such a pass leaves the Master as it was.
_master_cli_php_check() {
  local _cV
  _cV=$(_master_cli_php_resolve)
  case "${_cV}" in
    8.3|8.4|8.5|8.6)
      [ -x "/opt/php${_cV//./}/bin/php" ] && return 0
      _msg "FATAL ERROR: _PHP_CLI_VERSION=${_cV} is supported but /opt/php${_cV//./}/bin/php is missing"
      ;;
    *)
      _msg "FATAL ERROR: _PHP_CLI_VERSION must be set to one of supported values"
      ;;
  esac
  _msg "FATAL ERROR: Ægir Master Instance not upgraded, its crontab and Drush untouched"
  _msg "FATAL ERROR: Aborting AegirM installer NOW!"
  rm -f /opt/tmp/status-AegirM-FAIL
  touch /opt/tmp/status-AegirM-FAIL
  exit 1
}

# A Drupal 7 core from before 7.93.1 declares _drupal_error_handler() with a
# required fifth argument that PHP 8 no longer passes: on PHP 8 the first
# warning throws an ArgumentCountError before includes/cache.inc is loaded,
# and Drupal's exception handler then dies on cache_get(), hiding the cause.
# The upgrade runs the old Master panel on PHP 8 before it moves it, so that
# argument is made optional ($context = NULL). Only that exact line changes;
# a missing file or a symlink is left alone. Returns 0 when it healed the
# file, 1 when there was nothing to heal, 2 when the old line is still there.
# The root-side call runs it as aegir, in aegir's own tree.
_master_heal_d7_error_handler() {
  local _bInc="${1}/includes/bootstrap.inc"
  local _oLd='function _drupal_error_handler($error_level, $message, $filename, $line, $context) {'
  if [ -z "${1}" ] || [ ! -f "${_bInc}" ] || [ -L "${_bInc}" ]; then
    return 1
  fi
  grep -qxF "${_oLd}" "${_bInc}" 2> /dev/null || return 1
  sed -i 's/^function _drupal_error_handler(\$error_level, \$message, \$filename, \$line, \$context) {$/function _drupal_error_handler($error_level, $message, $filename, $line, $context = NULL) {/' "${_bInc}" &> /dev/null
  if grep -qxF "${_oLd}" "${_bInc}" 2> /dev/null; then
    return 2
  fi
  return 0
}

# One value ($2, as root or uri) of a drushrc alias file ($1), as var_export
# writes it: '  'key' => 'value','.
_master_alias_value() {
  sed -n "s/^ *'${2}' => '\(.*\)',\$/\1/p" "${1}" 2> /dev/null | head -n 1
}

# A Master panel alias whose root holds no copy of the panel (a migrate that
# failed and whose rollback could not save it back) is put back on the root
# the panel's vhost serves, through the platform alias of that root. Every
# @hostmaster command fails while the alias names a root with no site: the
# panel verify, the migrate's own validate, the database password store.
# Returns 0 when the alias is good or was healed, 1 when it stays broken.
_master_hm_alias_heal() {
  local _hmAls="/var/aegir/.drush/hostmaster.alias.drushrc.php"
  local _hmRoot _hmUri _hmVhost _hmVroot _hmPlat _hmPname
  [ -e "${_hmAls}" ] || return 0
  _hmRoot=$(_master_alias_value "${_hmAls}" root)
  _hmRoot="${_hmRoot%/}"
  _hmUri=$(_master_alias_value "${_hmAls}" uri)
  [[ "${_hmUri}" =~ ^[A-Za-z0-9.-]+$ ]] || return 0
  if [ -n "${_hmRoot}" ] && [ -e "${_hmRoot}/sites/${_hmUri}/settings.php" ]; then
    return 0
  fi
  _hmVhost="/var/aegir/config/server_master/nginx/vhost.d/${_hmUri}"
  _hmVroot=$(awk '$1 == "root" { sub(/;$/, "", $2); print $2; exit }' "${_hmVhost}" 2> /dev/null)
  _hmVroot="${_hmVroot%/}"
  if [ -z "${_hmVroot}" ] || [ ! -e "${_hmVroot}/sites/${_hmUri}/settings.php" ]; then
    _msg "ALRT: the Master panel alias names ${_hmRoot:-no root}, which holds no copy of the panel, and its vhost names no root that does"
    return 1
  fi
  _hmPlat=$(grep -l -F "'root' => '${_hmVroot}'," /var/aegir/.drush/platform_*.alias.drushrc.php 2> /dev/null | head -n 1)
  _hmPname=$(basename "${_hmPlat}" .alias.drushrc.php 2> /dev/null)
  if [[ ! "${_hmPname}" =~ ^platform_[A-Za-z0-9_]+$ ]]; then
    _msg "ALRT: the Master panel alias names ${_hmRoot:-no root}, which holds no copy of the panel, and no platform alias names ${_hmVroot}"
    return 1
  fi
  su -s /bin/bash - aegir -c "drush8 --root= --uri= provision-save @hostmaster --platform=@${_hmPname}" &> /dev/null
  _hmRoot=$(_master_alias_value "${_hmAls}" root)
  _hmRoot="${_hmRoot%/}"
  if [ "${_hmRoot}" = "${_hmVroot}" ]; then
    _msg "INFO: Master panel alias put back on ${_hmVroot}, the root its vhost serves"
    return 0
  fi
  _msg "ALRT: the Master panel alias could not be put back on ${_hmVroot}; it names ${_hmRoot:-no root}"
  return 1
}

_aegir_master_upgrade() {
  # Reached from the barracuda process, which exports no _ROOT: every
  # ${_ROOT}/... below then resolves against the filesystem root, and
  # _hostmaster_dr_up copied a full Drush tree to /drush and rotated the old
  # one into /backups/system on every pass (found 2026-09-02). The master
  # home is the aegir account's home, /var/aegir on every BOA box.
  if [ -z "${_ROOT}" ] || [ ! -d "${_ROOT}" ]; then
    _ROOT=$(getent passwd aegir 2> /dev/null | cut -d: -f6)
    _ROOT="${_ROOT:-/var/aegir}"
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _aegir_master_upgrade"
  fi
  if _prompt_yes_no "Do you want to upgrade Ægir Master Instance?" ; then
    true
    _msg "INFO: Running Ægir Master Instance upgrade"
    if [ -x "/usr/bin/mysql_upgrade" ]; then
      _check_mysql_version
      if [ "${_DB_V}" = "5.7" ]; then
        _mrun "mysql_upgrade -u root --force"
      fi
    fi
    if [ -e "/var/aegir/use_proxysql.txt" ]; then
      _SQL_CONNECT=127.0.0.1
      _THIS_DB_PORT=6033
    else
      _THIS_DB_PORT=3306
    fi
    rm -f /opt/tmp/testecho*
    usermod -aG users aegir
    _sudoers_safe_append /etc/sudoers \
      "aegir ALL=NOPASSWD: /etc/init.d/nginx reload" "aegir ALL=NOPASSWD"
    _sudoers_nginx_reload_only
    _SCRIPTS=(fix-drupal-platform-permissions fix-drupal-site-permissions fix-drupal-platform-ownership fix-drupal-site-ownership fix-drupal-site-symlinks lock-local-drush-permissions)
    for SCRIPT in ${_SCRIPTS[@]}; do
      _sudoers_safe_append /etc/sudoers.d/${SCRIPT} \
        "aegir ALL=NOPASSWD: /usr/local/bin/${SCRIPT}.sh"
    done

    _hostmaster_dr_up

    if [ ! -d "/var/aegir/.drush/sys/provision/http" ] \
      || [ ! -d "/var/aegir/drush/includes" ]; then
      rm -rf /var/aegir/.drush/{sys,xts,usr}
      rm -rf /var/aegir/.drush/{provision,drush_make}
      mkdir -p /var/aegir/.drush/{sys,xts,usr}
      ${_gCb} ${_BRANCH_PRN} ${_gitHub}/provision.git /var/aegir/.drush/sys/provision &> /dev/null
    fi
    ### Before the first read of the panel's root: one that is gone would be
    ### made anew below as an empty skeleton.
    _master_hm_alias_heal
    _THIS_HM_ROOT=$(cat /var/aegir/.drush/hm.alias.drushrc.php \
      | grep "root'" \
      | cut -d: -f2 \
      | awk '{ print $3}' \
      | sed "s/[\,']//g" 2>&1)
    _THIS_HM_SITE=$(cat /var/aegir/.drush/hm.alias.drushrc.php \
      | grep "site_path'" \
      | cut -d: -f2 \
      | awk '{ print $3}' \
      | sed "s/[\,']//g" 2>&1)
    ### Every @hostmaster call from here on runs the old panel, on PHP 8.
    su -s /bin/bash aegir -c "$(declare -f _master_heal_d7_error_handler); _master_heal_d7_error_handler $(printf '%q' "${_THIS_HM_ROOT}")"
    case $? in
      0) _msg "INFO: Old Master panel core: error handler made safe for PHP 8" ;;
      2) _msg "ALRT: Old Master panel core keeps an error handler PHP 8 cannot call" ;;
    esac
    mkdir -p ${_THIS_HM_ROOT}/sites/all/{modules,themes,libraries}
    _master_reown_in "${_THIS_HM_ROOT}/sites/all" aegir:aegir
    # a CLI php.ini an earlier release left (+i) would refuse the chown;
    # the ltd worker removes it
    _U_HD="/var/aegir/.drush"
    if [ -f "${_U_HD}/php.ini" ] && [ ! -L "${_U_HD}/php.ini" ]; then
      chattr -i ${_U_HD}/php.ini
    fi
    mkdir -p /var/aegir/backups/system
    chmod 700 /var/aegir/backups/system
    chown -R aegir:aegir /var/aegir/.drush
    chown -R aegir:aegir /var/aegir/backups
    chown -R aegir:aegir /var/aegir/clients
    chown -R aegir:aegir /var/aegir/config
    chown -R aegir:aegir /var/aegir/drush
    # every account can write sites/all/* (group users) and the site's
    # files/ (group www-data) of this tree: walked as _master_reown_in and
    # _master_mode_all_in walk, never handing over or widening a link or a
    # file another account hard-linked there; a file there never keeps a
    # set-ID bit, nor a single-link one an execute bit. Once the master is
    # converted to its own web group, files/ take that group (wg-aegir) and
    # keep their private set's modes.
    _master_reown_in "${_THIS_HM_ROOT}" aegir
    _MWG_FILES=$(_master_files_group)
    _master_reown_in "${_THIS_HM_SITE}/files" "aegir:${_MWG_FILES}"
    if [ "${_MWG_FILES}" = "wg-aegir" ]; then
      _master_mode_pub_in "${_THIS_HM_SITE}/files" 02775 0664
    else
      _master_mode_all_in "${_THIS_HM_SITE}/files" 02775 0664
    fi

    # Never serialize an empty PHP version: the drush shebang update just
    # below hard-exits on an unresolved value, and the appends further down
    # shadow the template's shipped default, so an empty value here would
    # reach the su'd child as-is and break its version branch table
    if [ -z "${_PHP_CLI_VERSION}" ]; then
      _PHP_CLI_VERSION=$(_master_cli_php_resolve)
    fi
    if [ -z "${_PHP_FPM_VERSION}" ]; then
      _PHP_FPM_VERSION="${_PHP_CLI_VERSION}"
    fi

    _DRUSH_FILES="drush.php drush"
    for _df in ${_DRUSH_FILES}; do
      _php_cli_drush_update "${_df}"
    done

    export _xSrl=588900ltsT01
    export _X_VERSION="${_X_VERSION}"

    # Refuse to hand off provably broken values: an empty front domain or
    # mirror here means a guaranteed child fatal much later, with far
    # worse diagnostics than failing loudly now
    for _hndVar in _THIS_FRONT _USE_MIR; do
      if [ -z "${!_hndVar}" ]; then
        _msg "FATAL ERROR: ${_hndVar} is empty, AegirUpgrade hand-off aborted"
        _msg "FATAL ERROR: Aborting Barracuda installer NOW!"
        rm -f /opt/tmp/status-Barracuda-FAIL
        touch /opt/tmp/status-Barracuda-FAIL
        _clean_pid_exit _aegir_master_upgrade_b
      fi
    done

    # Build the per-spawn child include on a private same-dir temp copy
    # and swap it in place 0600 aegir-owned: AegirUpgrade sources ONLY
    # this file and the values must never be half-written nor readable
    # by other local users; the shared barracuda.sh.cnf stays root's own
    # load path and no longer carries these appends
    _hndIncB="${_filIncB}.AegirUpgrade"
    _tmpIncB="${_vBs}/.${_hndIncB}.tmp"
    rm -f ${_tmpIncB}
    cp -af ${_vBs}/${_filIncB} ${_tmpIncB}
    chown aegir:aegir ${_tmpIncB} &> /dev/null
    chmod 0600 ${_tmpIncB}

    echo "_AEGIR_VERSION=\"${_AEGIR_VERSION}\""         >> ${_tmpIncB}
    echo "_AEGIR_XTS_VRN=\"${_tRee}\""                  >> ${_tmpIncB}
    echo "_BOA_REPO_GIT_URL=\"${_BOA_REPO_GIT_URL}\""   >> ${_tmpIncB}
    echo "_BOA_REPO_NAME=\"${_BOA_REPO_NAME}\""         >> ${_tmpIncB}
    echo "_BRANCH_BOA=\"${_BRANCH_BOA}\""               >> ${_tmpIncB}
    echo "_BRANCH_PRN=\"${_BRANCH_PRN}\""               >> ${_tmpIncB}
    echo "_DEBUG_MODE=\"${_DEBUG_MODE}\""               >> ${_tmpIncB}
    echo "_DL_MODE=\"${_DL_MODE}\""                     >> ${_tmpIncB}
    echo "_DOMAIN=\"${_THIS_FRONT}\""                   >> ${_tmpIncB}
    echo "_DRUPAL7=\"${_DRUPAL7}\""                     >> ${_tmpIncB}
    echo "_DRUSH_VERSION=\"${_DRUSH_VERSION}\""         >> ${_tmpIncB}
    echo "_NOW=\"${_NOW}\""                             >> ${_tmpIncB}
    echo "_PHP_CLI_VERSION=\"${_PHP_CLI_VERSION}\""     >> ${_tmpIncB}
    echo "_PHP_FPM_VERSION=\"${_PHP_FPM_VERSION}\""     >> ${_tmpIncB}
    echo "_SMALLCORE7_V=\"${_SMALLCORE7_V}\""           >> ${_tmpIncB}
    echo "_STRONG_PASSWORDS=\"${_STRONG_PASSWORDS}\""   >> ${_tmpIncB}
    echo "_THIS_DB_HOST=\"${_THIS_DB_HOST}\""           >> ${_tmpIncB}
    echo "_USE_MIR=\"${_USE_MIR}\""                     >> ${_tmpIncB}
    echo "_xSrl=\"${_xSrl}\""                           >> ${_tmpIncB}
    echo "_X_VERSION=\"${_X_VERSION}\""                 >> ${_tmpIncB}
    # The seal must stay the LAST line: the child asserts it after
    # sourcing, so any truncated append sequence is detected, not used
    echo "_HANDOFF_SEAL=\"AegirUpgrade\""               >> ${_tmpIncB}

    mv -f ${_tmpIncB} ${_vBs}/${_hndIncB}

    mysql -u root -e "FLUSH NO_WRITE_TO_BINLOG HOSTS" &> /dev/null
    _RST=$(syncpass fix aegir 2>&1)
    _find_correct_ip
    _USE_RESOLVEIP="${_LOC_IP}"
    _RESOLVEIP="${_LOC_IP}"
    _provision_backend_dbpass_sync
    _hostmaster_frontend_dbpass_sync
    _master_download_for_local_build

    ### Make sure that required web services are up and running
    _mrun "webserver up"

    ###
    AegirUpgrade="${_bldPth}/aegir/scripts/AegirUpgrade.sh.txt"
    # Same state dir AegirSetupM signals in: root owns the state root, aegir
    # owns its own dir. Stale markers from an earlier run are purged first, so
    # an old FAIL cannot veto a clean run and an old OK cannot vouch for a run
    # that died before stamping (the satellite twin does this in its
    # pre-cleanup; the master had no purge at all).
    mkdir -p /opt/tmp/state/aegir &> /dev/null
    chown root:root /opt/tmp/state &> /dev/null
    chmod 0755 /opt/tmp/state &> /dev/null
    chown aegir:aegir /opt/tmp/state/aegir &> /dev/null
    chmod 0700 /opt/tmp/state/aegir &> /dev/null
    rm -f /opt/tmp/state/aegir/status-AegirUpgrade-FAIL \
      /opt/tmp/state/aegir/status-AegirUpgrade-OK \
      /opt/tmp/state/aegir/status-AegirUpgrade-KEPT \
      /opt/tmp/status-AegirUpgrade-FAIL &> /dev/null
    ### The panel's web front is held while it moves by the global include set
    ### (global-main.inc): deploy it before the Master's own migrate, so the
    ### first upgrade that brings it holds the Master too. Deployed again below.
    _global_inc_conf_update
    _boa_sign_hand aegir
    su -s /bin/bash - aegir -c "/bin/bash ${AegirUpgrade} aegir"
    wait
    _boa_sign_hand_back aegir
    ###

    if [ -e "/opt/tmp/state/aegir/status-AegirUpgrade-FAIL" ] \
      || [ ! -e "/opt/tmp/state/aegir/status-AegirUpgrade-OK" ]; then
      _msg "FATAL ERROR: AegirUpgrade installer failed"
      _msg "FATAL ERROR: Aborting Barracuda installer NOW!"
      rm -f /opt/tmp/status-Barracuda-FAIL
      touch /opt/tmp/status-Barracuda-FAIL
      _clean_pid_exit _aegir_master_upgrade_a
    else
      # Consumed once; kept only on failure for post-mortem reading
      rm -f ${_vBs}/${_hndIncB}
      _hostmaster_frontend_dbpass_sync
    fi
    if [ ! -L "${_mtrInc}/global.inc" ] && [ -e "${_mtrInc}/global.inc" ]; then
      mv -f ${_mtrInc}/global.inc \
        ${_mtrInc}/global.inc-pre-${_xSrl}-${_X_VERSION}-${_NOW} &> /dev/null
    fi
    ### Deploy the full global include set (per-core chain + dispatcher);
    ### the dispatcher alone would be inert without the chain.
    _global_inc_conf_update
    if [ -e "${_mtrInc}" ] && [ ! -L "${_mtrInc}/global.inc" ] \
      && [ -e "/data/conf/global.inc" ]; then
      ln -sfn /data/conf/global.inc ${_mtrInc}/global.inc
    fi
    if [ -e "/etc/init.d/valkey-server" ]; then
      _valkey_password_update
    fi
    _force_advanced_nginx_config
    cd /var/aegir
    if [ -d "${_mtrNgx}/conf.d" ]; then
      if [ ! -d "${_mtrNgx}/pre.d" ]; then
        cd ${_mtrNgx}
        cp -a conf.d pre.d
      else
        rm -rf ${_mtrNgx}/conf.d
      fi
      if [ -e "${_mtrNgx}/pre.d/custom_nginx.conf" ]; then
        rm -f ${_mtrNgx}/pre.d/custom_nginx.conf
      fi
    fi
    find /var/aegir/host_master/*/profiles/* -type d -exec chmod 0755 {} \; &> /dev/null
    find /var/aegir/host_master/*/profiles/* -type f -exec chmod 0644 {} \; &> /dev/null
    find /var/aegir/*/profiles/* -type d -exec chmod 0755 {} \; &> /dev/null
    find /var/aegir/*/profiles/* -type f -exec chmod 0644 {} \; &> /dev/null
    chown -R aegir:aegir /var/aegir/.drush &> /dev/null
    chown -R aegir:aegir /var/aegir/.tmp &> /dev/null
    find /var/aegir/.drush -type d -exec chmod 0755 {} \; &> /dev/null
    find /var/aegir/.drush -type f -exec chmod 0644 {} \; &> /dev/null
    chmod 0440 /var/aegir/.drush/*.php &> /dev/null
    chmod 0711 /var/aegir/.drush &> /dev/null
    if [ -e "/opt/tmp/state/aegir/status-AegirUpgrade-KEPT" ]; then
      _msg "INFO: Ægir Master Instance not upgraded, the panel stays where it was"
    else
      _msg "INFO: Ægir Master Instance upgrade completed"
    fi
  else
    _msg "INFO: Ægir Master Instance not upgraded this time"
  fi
  rm -f /var/aegir/*install.sh.txt
}

#
# Update php-cli in the cron entry.
_php_cli_cron_update() {
  local _mCron
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_cli_cron_update"
  fi
  # Key the target name on the ROLE, not on runner.sh's artifact: on a
  # standby the dispatch must stay parked across an Aegir master upgrade
  # (a live crontab minted beside the parked copy re-armed it), while on
  # every other box -- including a CI box mid-upgrade, whose "fail toward
  # enabled" contract needs the dispatch LIVE for its verify tasks -- the
  # live name wins and a leftover parked copy is cleared; runner.sh's own
  # grace logic re-parks an idle CI box afterwards.
  if [ -e "/root/.standby.cnf" ]; then
    _mCron="/var/spool/cron/crontabs/.aegir"
    rm -f /var/spool/cron/crontabs/aegir
  else
    _mCron="/var/spool/cron/crontabs/aegir"
    rm -f /var/spool/cron/crontabs/.aegir
  fi
  rm -f "${_mCron}"
  if [ ! -e "${_mCron}" ]; then
    #_DRUSH_HOSTING_TASKS_CMD="/usr/bin/drush @hostmaster hosting-tasks --force;"
    _DRUSH_HOSTING_DISPATCH_CMD="/usr/bin/env php /var/aegir/drush/drush.php @hostmaster hosting-dispatch"
    echo -e \
    "\nSHELL=/bin/sh\nPATH=/opt/php84/bin:/usr/bin\n\n*/1 * * * * \
    ${_DRUSH_HOSTING_DISPATCH_CMD}" \
    | fmt -su -w 2500 \
    | tee -a "${_mCron}" >/dev/null 2>&1
  fi
  if [ -e "${_mCron}" ]; then
    if [ "${_PHP_CLI_VERSION}" = "8.6" ] && [ -x "/opt/php86/bin/php" ]; then
      sed -i "s/^PATH=.*/PATH=\/opt\/php86\/bin:\/sbin:\/bin:\/usr\/sbin:\/usr\/bin/g" \
        "${_mCron}" &> /dev/null
    elif [ "${_PHP_CLI_VERSION}" = "8.5" ] && [ -x "/opt/php85/bin/php" ]; then
      sed -i "s/^PATH=.*/PATH=\/opt\/php85\/bin:\/sbin:\/bin:\/usr\/sbin:\/usr\/bin/g" \
        "${_mCron}" &> /dev/null
    elif [ "${_PHP_CLI_VERSION}" = "8.4" ] && [ -x "/opt/php84/bin/php" ]; then
      sed -i "s/^PATH=.*/PATH=\/opt\/php84\/bin:\/sbin:\/bin:\/usr\/sbin:\/usr\/bin/g" \
        "${_mCron}" &> /dev/null
    elif [ "${_PHP_CLI_VERSION}" = "8.3" ] && [ -x "/opt/php83/bin/php" ]; then
      sed -i "s/^PATH=.*/PATH=\/opt\/php83\/bin:\/sbin:\/bin:\/usr\/sbin:\/usr\/bin/g" \
        "${_mCron}" &> /dev/null
    fi
    chown aegir:crontab "${_mCron}" &> /dev/null
    chmod 600 "${_mCron}"
  fi
}

#
# Add allow-snail group if not exists.
_add_allow_snail_if_not_exists() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _add_allow_snail_if_not_exists"
  fi
  _SNAIL_EXISTS=$(getent group allow-snail 2>&1)
  if [[ ! "${_SNAIL_EXISTS}" =~ "allow-snail" ]]; then
    addgroup --system allow-snail &> /dev/null
  fi
}

#
# Unlock sendmail for allow-snail group
_unlock_sendmail_for_snail() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _unlock_sendmail_for_snail"
  fi
  _add_allow_snail_if_not_exists
  chown root /usr/sbin/sendmail &> /dev/null
  chgrp allow-snail /usr/sbin/sendmail &> /dev/null
}

#
# The install is done: move its recorded command to where autoinit keeps one,
# so no tool reads it as the command of an unfinished install any more.
_install_record_done() {
  local _rec="/root/.boa.install.command.cnf"
  [ -e "/var/aegir/.drush/hm.alias.drushrc.php" ] || return 0
  [ -e "${_rec}" ] || return 0
  [ -d "/var/backups" ] || mkdir -p /var/backups
  mv -f "${_rec}" /var/backups/
}

_aegir_master_install_upgrade() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _aegir_master_install_upgrade"
  fi

  if [ "${_STATUS}" = "INIT" ]; then

  ###--------------------###
    if [ ! -e "/run/mysqld/mysqld.pid" ] \
      || [ ! -e "/run/mysqld/mysqld.sock" ]; then
      _msg "ALRT! ${_DB_SERVER} server not running properly!"
      _msg "EXIT: We can't proceed and will exit now"
      _msg "HINT: Please check for more information two log files:"
      _msg "INFO:   ${_LOG_INFO}"
      _msg "ERRR:   ${_LOG_ERRR}"
      _msg "HINT: (re)start ${_DB_SERVER} server, then run the installer again"
      ### In remote DB mode the file is the operator's, never made here: it
      ### stays. In the local modes the next run makes another.
      if [ "${_THIS_DB_HOST}" = "localhost" ] \
        || [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
        || [ "${_THIS_DB_HOST}" = "PROXYSQL" ] \
        || [ "${_THIS_DB_HOST}" = "FQDN" ]; then
        [ -e "/root/.my.pass.txt" ] && rm -f /root/.my.pass.txt
      elif [ -e "/root/.my.pass.txt" ]; then
        _msg "INFO: /root/.my.pass.txt stays, REMOTE DB SERVER MODE needs it"
      fi
      _msg "Bye"
      mkdir -p /var/aegir
      _clean_pid_exit _aegir_master_install_upgrade_a
    fi

  ###--------------------###
    _msg "INFO: Installing Ægir Master Instance..."
    _sys_user_add low adduser --system --group --home /var/aegir aegir &> /dev/null
    usermod -aG www-data aegir
    usermod -aG users aegir
    _sudoers_safe_append /etc/sudoers \
      "aegir ALL=NOPASSWD: /etc/init.d/nginx reload" "aegir ALL=NOPASSWD"
    _sudoers_nginx_reload_only

    _unlock_sendmail_for_snail
    if getent group allow-snail >/dev/null 2>&1 && \
      ! id -nG "aegir" 2>/dev/null | tr ' ' '\n' | grep -qxF "allow-snail"; then
      usermod -aG allow-snail aegir
    fi
    chmod 755 /usr/sbin/sendmail &> /dev/null

    ln -sfn /var/aegir/config/nginx.conf /etc/nginx/conf.d/aegir.conf &> /dev/null
    _nginx_conf_update

    if [ "${_THIS_DB_HOST}" = "localhost" ] \
      || [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
      || [ "${_THIS_DB_HOST}" = "PROXYSQL" ] \
      || [ "${_THIS_DB_HOST}" = "FQDN" ]; then
      if [ "${_THIS_DB_HOST}" = "FQDN" ]; then
        _THIS_DB_HOST="${_hName}"
        _SQL_CONNECT=localhost
      elif [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
        || [ "${_THIS_DB_HOST}" = "PROXYSQL" ]; then
        _SQL_CONNECT=127.0.0.1
      else
        _THIS_DB_HOST=localhost
        _SQL_CONNECT=localhost
      fi
      _AEGIR_HOST="${_hName}"
    else
      _AEGIR_HOST="${_hName}"
      ### _SQL_CONNECT="${_THIS_DB_HOST}"
      ### Master Instance will use local DB server
      _SQL_CONNECT=localhost
    fi
    if [ "${_THIS_DB_HOST}" = "${_MY_OWNIP}" ]; then
      _AEGIR_HOST="${_hName}"
      _SQL_CONNECT=localhost
    fi

    _find_correct_ip
    _RESOLVEIP="${_LOC_IP}"
    if [ -z "${_RESOLVEIP}" ]; then
      _msg "FATAL ERROR: DNS looks broken for server ${_AEGIR_HOST}"
      _clean_pid_exit _aegir_master_install_upgrade_b
    else
      _AEGIR_HOST_IP="${_RESOLVEIP}"
    fi

    if [ "${_VMFAMILY}" != "AWS" ]; then
      _MYSQLTEST=$(mysql --silent -u root -h${_AEGIR_HOST_IP} -uINVALIDLOGIN -pINVALIDPASS 2>&1 >/dev/null | cat)
      if [ -z `echo ${_MYSQLTEST} | grep -q "ERROR \(2003\|1130\)"` ]; then
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: ${_DB_SERVER} is listening on ${_AEGIR_HOST_IP}."
        fi
      else
        _msg "FATAL ERROR: ${_DB_SERVER} is not configured to listen on ${_AEGIR_HOST_IP}"
        _clean_pid_exit _aegir_master_install_upgrade_c
      fi
    fi

    _AEGIR_DB_USER=aegir_root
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
      if [ ! -z "${_PWD_CHARS}" ] && [ "${_PWD_CHARS}" -gt 128 ]; then
        _PWD_CHARS=128
      fi
    fi

    if [ "${_STRONG_PASSWORDS}" = "YES" ] || [ "${_PWD_CHARS}" -gt 32 ]; then
      if [ "${_THIS_DB_HOST}" = "localhost" ] \
        || [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
        || [ "${_THIS_DB_HOST}" = "PROXYSQL" ] \
        || [ "${_THIS_DB_HOST}" = "FQDN" ]; then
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
      else
        ### never the published fallback (as in the upgrade's generate)
        if [ -e "/root/.my.pass.txt" ]; then
          _ESC_PASS=$(cat /root/.my.pass.txt 2>/dev/null | tr -d '\n')
        else
          _ESC_PASS=""
        fi
      fi
      _ESC_PASS=$(echo -n "${_ESC_PASS}" | tr -d "\n" 2>&1)
      _LEN_PASS=$(echo ${#_ESC_PASS} 2>&1)
    fi

    if [ -z "${_ESC_PASS}" ] || [ "${_LEN_PASS}" -lt 9 ]; then
      if [ "${_THIS_DB_HOST}" = "localhost" ] \
        || [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
        || [ "${_THIS_DB_HOST}" = "PROXYSQL" ] \
        || [ "${_THIS_DB_HOST}" = "FQDN" ]; then
        _ESC_PASS=$(shuf -zer -n64 {A..Z} {a..z} {0..9} % @ | tr -d '\0' 2>&1)
        _ESC_PASS=$(echo -n "${_ESC_PASS}" | tr -d "\n" 2>&1)
        _ESC_PASS=$(_sanitize_string "${_ESC_PASS}" 2>&1)
      else
        if [ -e "/root/.my.pass.txt" ]; then
          _ESC_PASS=$(cat /root/.my.pass.txt 2>/dev/null | tr -d '\n')
        else
          _ESC_PASS=""
        fi
        if [ -z "${_ESC_PASS}" ]; then
          _msg "ALRT: /root/.my.pass.txt not found or empty; remote DB mode sets no database password for aegir_root"
        fi
      fi
    fi

    ### No password (said above): stop before aegir_root is made, never with
    ### an empty one; the hand-off below would refuse it anyway.
    if [ -z "${_ESC_PASS}" ]; then
      _msg "FATAL ERROR: no aegir_root database password, Ægir Master install aborted"
      _msg "FATAL ERROR: Aborting Barracuda installer NOW!"
      rm -f /opt/tmp/status-Barracuda-FAIL
      touch /opt/tmp/status-Barracuda-FAIL
      _clean_pid_exit _aegir_master_install_upgrade_i
    fi

    _ESC="*.*"
    [ -e "/root/.my.cluster_root_pwd.txt" ] && echo "SQL12 -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -uroot"
    if [ -e "/root/.my.proxysql_adm_pwd.txt" ]; then
      _write_proxysql_adm_cnf &> /dev/null
      mysql --defaults-extra-file=/root/.my.proxysql_adm.cnf<<PROXYSQL
DELETE FROM mysql_users WHERE username='${_AEGIR_DB_USER}';
DELETE FROM mysql_query_rules WHERE username='${_AEGIR_DB_USER}';
INSERT INTO mysql_users (username,password,default_hostgroup) VALUES ('${_AEGIR_DB_USER}','${_ESC_PASS}','10');
LOAD MYSQL USERS TO RUNTIME;
SAVE MYSQL USERS FROM RUNTIME;
SAVE MYSQL USERS TO DISK;
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_AEGIR_DB_USER}',10,1);
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_AEGIR_DB_USER}',11,1);
LOAD MYSQL QUERY RULES TO RUNTIME;
SAVE MYSQL QUERY RULES TO DISK;
PROXYSQL
    fi
    mysql --silent -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -u root mysql<<EOFMYSQL
CREATE USER IF NOT EXISTS '${_AEGIR_DB_USER}'@'localhost';
CREATE USER IF NOT EXISTS '${_AEGIR_DB_USER}'@'%';
GRANT ALL ON ${_ESC} TO '${_AEGIR_DB_USER}'@'localhost' WITH GRANT OPTION;
GRANT ALL ON ${_ESC} TO '${_AEGIR_DB_USER}'@'%' WITH GRANT OPTION;
ALTER USER '${_AEGIR_DB_USER}'@'localhost' IDENTIFIED BY '${_ESC_PASS}';
ALTER USER '${_AEGIR_DB_USER}'@'%' IDENTIFIED BY '${_ESC_PASS}';
EOFMYSQL

    if [ "${_THIS_DB_HOST}" = "localhost" ] \
      || [ "${_THIS_DB_HOST}" = "127.0.0.1" ] \
      || [ "${_THIS_DB_HOST}" = "PROXYSQL" ] \
      || [ "${_THIS_DB_HOST}" = "FQDN" ]; then
      _EXTRA_GRANTS=NO
    else
      _LOCAL_HOST="${_hName}"
      _find_correct_ip
      _LOCAL_IP="${_LOC_IP}"
      [ -e "/root/.my.cluster_root_pwd.txt" ] && echo "SQL13 -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -uroot"
      if [ -e "/root/.my.proxysql_adm_pwd.txt" ]; then
        _write_proxysql_adm_cnf &> /dev/null
        mysql --defaults-extra-file=/root/.my.proxysql_adm.cnf<<PROXYSQL
DELETE FROM mysql_users WHERE username='${_AEGIR_DB_USER}';
DELETE FROM mysql_query_rules WHERE username='${_AEGIR_DB_USER}';
INSERT INTO mysql_users (username,password,default_hostgroup) VALUES ('${_AEGIR_DB_USER}','${_ESC_PASS}','10');
LOAD MYSQL USERS TO RUNTIME;
SAVE MYSQL USERS FROM RUNTIME;
SAVE MYSQL USERS TO DISK;
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_AEGIR_DB_USER}',10,1);
INSERT INTO mysql_query_rules (username,destination_hostgroup,active) VALUES ('${_AEGIR_DB_USER}',11,1);
LOAD MYSQL QUERY RULES TO RUNTIME;
SAVE MYSQL QUERY RULES TO DISK;
PROXYSQL
      fi
      mysql --silent -u root -h${_SQL_CONNECT} -P${_THIS_DB_PORT} --protocol=tcp -u root mysql<<EOFMYSQL
CREATE USER IF NOT EXISTS '${_AEGIR_DB_USER}'@'localhost';
CREATE USER IF NOT EXISTS '${_AEGIR_DB_USER}'@'%';
GRANT ALL ON ${_ESC} TO '${_AEGIR_DB_USER}'@'localhost' WITH GRANT OPTION;
GRANT ALL ON ${_ESC} TO '${_AEGIR_DB_USER}'@'%' WITH GRANT OPTION;
ALTER USER '${_AEGIR_DB_USER}'@'localhost' IDENTIFIED BY '${_ESC_PASS}';
ALTER USER '${_AEGIR_DB_USER}'@'%' IDENTIFIED BY '${_ESC_PASS}';
EOFMYSQL
    fi

    export _xSrl=588900ltsT01
    export _X_VERSION="${_X_VERSION}"

    # Never serialize an empty PHP version: these appends shadow the
    # template's shipped default, so an empty value here would reach the
    # su'd child as-is and break its version branch table
    if [ -z "${_PHP_CLI_VERSION}" ]; then
      _cliPhpBin=$(readlink -f /usr/bin/php 2>/dev/null)
      _cliPhpNum="${_cliPhpBin%/bin/php}"
      _cliPhpNum="${_cliPhpNum##*php}"
      if [ -n "${_cliPhpNum}" ] && [ -x "/opt/php${_cliPhpNum}/bin/php" ]; then
        _PHP_CLI_VERSION="${_cliPhpNum:0:1}.${_cliPhpNum:1}"
      else
        for _fbV in 84 85 86 83; do
          if [ -x "/opt/php${_fbV}/bin/php" ]; then
            _PHP_CLI_VERSION="${_fbV:0:1}.${_fbV:1}"
            break
          fi
        done
      fi
      if [ -z "${_PHP_CLI_VERSION}" ]; then
        _PHP_CLI_VERSION=8.4
      fi
    fi
    if [ -z "${_PHP_FPM_VERSION}" ]; then
      _PHP_FPM_VERSION="${_PHP_CLI_VERSION}"
    fi

    # Refuse to hand off provably broken values: each of these fatals the
    # child (aegir_host/db_user/db_pass args, the distro path, the mirror
    # fetches) and none is a legitimate empty state on the INIT path
    for _hndVar in _AEGIR_HOST _AEGIR_DB_USER _ESC_PASS \
      _AEGIR_VERSION _USE_MIR; do
      if [ -z "${!_hndVar}" ]; then
        _msg "FATAL ERROR: ${_hndVar} is empty, AegirSetupM hand-off aborted"
        _msg "FATAL ERROR: Aborting Barracuda installer NOW!"
        rm -f /opt/tmp/status-Barracuda-FAIL
        touch /opt/tmp/status-Barracuda-FAIL
        _clean_pid_exit _aegir_master_install_upgrade_h
      fi
    done

    # Build the per-spawn child include on a private same-dir temp copy
    # and swap it in place 0600 aegir-owned: the Ægir DB password lands in
    # this file, so it must never be half-written nor readable by other
    # local users; AegirSetupM sources ONLY this file and the shared
    # barracuda.sh.cnf stays root's own load path
    _hndIncB="${_filIncB}.AegirSetupM"
    _tmpIncB="${_vBs}/.${_hndIncB}.tmp"
    rm -f ${_tmpIncB}
    cp -af ${_vBs}/${_filIncB} ${_tmpIncB}
    chown aegir:aegir ${_tmpIncB} &> /dev/null
    chmod 0600 ${_tmpIncB}

    echo "_AEGIR_DB_USER=\"${_AEGIR_DB_USER}\""         >> ${_tmpIncB}
    echo "_AEGIR_HOST=\"${_AEGIR_HOST}\""               >> ${_tmpIncB}
    echo "_AEGIR_VERSION=\"${_AEGIR_VERSION}\""         >> ${_tmpIncB}
    echo "_AEGIR_XTS_VRN=\"${_tRee}\""                  >> ${_tmpIncB}
    echo "_BOA_REPO_GIT_URL=\"${_BOA_REPO_GIT_URL}\""   >> ${_tmpIncB}
    echo "_BOA_REPO_NAME=\"${_BOA_REPO_NAME}\""         >> ${_tmpIncB}
    echo "_BRANCH_BOA=\"${_BRANCH_BOA}\""               >> ${_tmpIncB}
    echo "_BRANCH_PRN=\"${_BRANCH_PRN}\""               >> ${_tmpIncB}
    echo "_DEBUG_MODE=\"${_DEBUG_MODE}\""               >> ${_tmpIncB}
    echo "_DL_MODE=\"${_DL_MODE}\""                     >> ${_tmpIncB}
    echo "_DOMAIN=\"${_THIS_FRONT}\""                   >> ${_tmpIncB}
    echo "_DRUSH_VERSION=\"${_DRUSH_VERSION}\""         >> ${_tmpIncB}
    echo "_ESC_PASS=\"${_ESC_PASS}\""                   >> ${_tmpIncB}
    echo "_LOCAL_NETWORK_IP=\"${_LOCAL_NETWORK_IP}\""   >> ${_tmpIncB}
    echo "_MY_OWNIP=\"${_MY_OWNIP}\""                   >> ${_tmpIncB}
    echo "_NOW=\"${_NOW}\""                             >> ${_tmpIncB}
    echo "_PHP_CLI_VERSION=\"${_PHP_CLI_VERSION}\""     >> ${_tmpIncB}
    echo "_PHP_FPM_VERSION=\"${_PHP_FPM_VERSION}\""     >> ${_tmpIncB}
    echo "_STRONG_PASSWORDS=\"${_STRONG_PASSWORDS}\""   >> ${_tmpIncB}
    echo "_THIS_DB_HOST=\"${_THIS_DB_HOST}\""           >> ${_tmpIncB}
    echo "_USE_MIR=\"${_USE_MIR}\""                     >> ${_tmpIncB}
    echo "_xSrl=\"${_xSrl}\""                           >> ${_tmpIncB}
    echo "_X_VERSION=\"${_X_VERSION}\""                 >> ${_tmpIncB}
    # The seal must stay the LAST line: the child asserts it after
    # sourcing, so any truncated append sequence is detected, not used
    echo "_HANDOFF_SEAL=\"AegirSetupM\""                >> ${_tmpIncB}

    mv -f ${_tmpIncB} ${_vBs}/${_hndIncB}

    ###  Download Drupal core and modules
    _master_download_for_local_build

    ### Make sure that required web services are up and running
    _mrun "webserver up"

    ###
    AegirSetupM="${_bldPth}/aegir/scripts/AegirSetupM.sh.txt"
    mkdir -p /opt/tmp/state/aegir &> /dev/null
    chown root:root /opt/tmp/state &> /dev/null
    chmod 0755 /opt/tmp/state &> /dev/null
    chown aegir:aegir /opt/tmp/state/aegir &> /dev/null
    chmod 0700 /opt/tmp/state/aegir &> /dev/null
    # Per-run purge, the master-side mirror of _satellite_pre_cleanup: a FAIL
    # left by an earlier attempt would veto every later run, a stale OK would
    # vouch for a child killed before it could stamp.
    rm -f /opt/tmp/state/aegir/status-AegirSetupM-FAIL \
      /opt/tmp/state/aegir/status-AegirSetupM-OK &> /dev/null
    ###

    touch /var/log/boa/aegir_install.log
    chown aegir:aegir /var/log/boa/aegir_install.log
    # 0600 (not the default 0644): the install log captures the Ægir
    # one-time-login URL — readable by any local user during the URL's
    # TTL would let a tenant race the admin to redeem it as Hostmaster.
    chmod 0600 /var/log/boa/aegir_install.log

    _boa_sign_hand aegir
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      su -s /bin/bash - aegir -c "/bin/bash ${AegirSetupM} ${_THIS_FRONT} \
        --http_service_type='nginx' \
        --aegir_db_host='${_THIS_DB_HOST}' \
        --client_email='${_MY_EMAIL}' -y -d" \
      2>&1 | tee /var/log/boa/aegir_install.log
    else
      su -s /bin/bash - aegir -c "/bin/bash ${AegirSetupM} ${_THIS_FRONT} \
        --http_service_type='nginx' \
        --aegir_db_host='${_THIS_DB_HOST}' \
        --client_email='${_MY_EMAIL}' -y" \
      >/var/log/boa/aegir_install.log 2>&1
    fi
    wait
    _boa_sign_hand_back aegir

    _php_cli_local_dirs_update

    if [ -e "/opt/tmp/state/aegir/status-AegirSetupM-FAIL" ] \
      || [ ! -e "/opt/tmp/state/aegir/status-AegirSetupM-OK" ]; then
      _msg "FATAL ERROR: AegirSetupM installer failed"
      _msg "FATAL ERROR: Aborting Barracuda installer NOW!"
      _msg "HINT: Please check /var/log/boa/aegir_install.log"
      _msg "HINT: for more information on errors occured"
      rm -f /opt/tmp/status-Barracuda-FAIL
      touch /opt/tmp/status-Barracuda-FAIL
      _clean_pid_exit _aegir_master_install_upgrade_d
    fi
    # Consumed once and it carries the Ægir DB password; kept only on
    # failure (the exit above) for post-mortem reading
    rm -f ${_vBs}/${_hndIncB}
    if [ -e "/var/aegir/.drush/hm.alias.drushrc.php" ]; then
      _THIS_HM_ROOT=$(cat /var/aegir/.drush/hm.alias.drushrc.php \
        | grep "root'" \
        | cut -d: -f2 \
        | awk '{ print $3}' \
        | sed "s/[\,']//g" 2>&1)
      if [ -e "${_THIS_HM_ROOT}/sites/all" ] \
        && [ ! -e "${_THIS_HM_ROOT}/sites/all/libraries" ]; then
        mkdir -p \
          ${_THIS_HM_ROOT}/sites/all/{modules,themes,libraries} &> /dev/null
      fi
    fi
    su -s /bin/bash - aegir -c "drush8 cc drush" &> /dev/null
    wait
    rm -rf /var/aegir/.tmp/cache
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Running hosting-dispatch/hosting-tasks..."
    fi
    _ensure_hosting_dispatch_enabled
    su -s /bin/bash - aegir -c "drush8 @hostmaster hosting-dispatch" &> /dev/null
    wait
    sleep 5
    su -s /bin/bash - aegir -c "drush8 @hostmaster hosting-tasks --force --fork=0 --strict=0" &> /dev/null
    wait
    sleep 5
    su -s /bin/bash - aegir -c "drush8 @hostmaster hosting-tasks --force --fork=0 --strict=0" &> /dev/null
    wait
    sleep 5
    su -s /bin/bash - aegir -c "drush8 @hostmaster hosting-tasks --force --fork=0 --strict=0" &> /dev/null
    wait
    if [ -e "/var/aegir/.drush/hm.alias.drushrc.php" ]; then
      _THIS_HM_ROOT=$(cat /var/aegir/.drush/hm.alias.drushrc.php \
        | grep "root'" \
        | cut -d: -f2 \
        | awk '{ print $3}' \
        | sed "s/[\,']//g" 2>&1)
      if [ -e "${_THIS_HM_ROOT}/sites/all" ] \
        && [ ! -e "${_THIS_HM_ROOT}/sites/all/libraries" ]; then
        mkdir -p \
          ${_THIS_HM_ROOT}/sites/all/{modules,themes,libraries} &> /dev/null
      fi
    fi
    _master_reown_in "${_THIS_HM_ROOT}/sites/all" aegir:aegir &> /dev/null

  ###--------------------###
    if [ -e "${_mtrInc}/nginx_vhost_common.conf" ]; then
      _DO_NOTHING=YES
      [ -e "/root/.force.reinstall.cnf" ] && rm -f /root/.force.reinstall.cnf
      _install_record_done
    else
      _msg "FATAL ERROR: Something went wrong, Ægir Master Instance not installed!"
      _msg "HINT: Please check /var/log/boa/aegir_install.log for details, and then"
      _msg "HINT: run the same install command again to complete installation."
      _msg "HINT: You can also enforce installation with empty control file:"
      _msg "      touch /root/.force.reinstall.cnf -- and then try again."
      _clean_pid_exit _aegir_master_install_upgrade_e
    fi

  ###--------------------###
    if [ ! -L "${_mtrInc}/global.inc" ] && [ -e "${_mtrInc}/global.inc" ]; then
      mv -f ${_mtrInc}/global.inc \
        ${_mtrInc}/global.inc-pre-${_xSrl}-${_X_VERSION}-${_NOW} &> /dev/null
    fi
    ### Deploy the full global include set (per-core chain + dispatcher);
    ### the dispatcher alone would be inert without the chain.
    _global_inc_conf_update
    if [ -e "${_mtrInc}" ] \
      && [ ! -L "${_mtrInc}/global.inc" ] \
      && [ -e "/data/conf/global.inc" ]; then
      ln -sfn /data/conf/global.inc ${_mtrInc}/global.inc
    fi
    if [ -e "/etc/init.d/valkey-server" ]; then
      _valkey_password_update
    fi
    _force_advanced_nginx_config
    chmod 0711 ${_mtrInc} &> /dev/null
    chmod 0711 /var/aegir/config &> /dev/null
    find /var/aegir/host_master/*/profiles/* -type d -exec chmod 0755 {} \; &> /dev/null
    find /var/aegir/host_master/*/profiles/* -type f -exec chmod 0644 {} \; &> /dev/null
    find /var/aegir/*/profiles/* -type d -exec chmod 0755 {} \; &> /dev/null
    find /var/aegir/*/profiles/* -type f -exec chmod 0644 {} \; &> /dev/null
    chown -R aegir:aegir /var/aegir/.drush &> /dev/null
    find /var/aegir/.drush -type d -exec chmod 0755 {} \; &> /dev/null
    find /var/aegir/.drush -type f -exec chmod 0644 {} \; &> /dev/null
    chmod 0440 /var/aegir/.drush/*.php &> /dev/null
    chmod 0711 /var/aegir/.drush &> /dev/null
    cd /var/aegir
    rm -f /etc/nginx/sites-available/default
    rm -f /etc/nginx/sites-enabled/default
    rm -f /etc/nginx/modules-enabled/*
    if [ -e "${_locCnf}/nginx/nginx.conf" ]; then
      mv -f /etc/nginx/nginx.conf /etc/nginx/nginx.conf-old &> /dev/null
      cp -af ${_locCnf}/nginx/nginx.conf /etc/nginx/nginx.conf
      mkdir -p /etc/nginx/main.d
    fi
    _mrun "service nginx reload"
    _msg "INFO: Ægir Master Instance installed"
  else
    if [ "${_tRee}" = "lts" ]; then
      _SERIES_TEST=$(cat /var/log/barracuda_log.txt 2>&1)
      if [[ "${_SERIES_TEST}" =~ "Barracuda ${_rLsn}-pro" ]]; then
        _msg "ERROR: Your system has been already upgraded to ${_rLsn}-pro"
        _msg "You can not downgrade back to previous/older/lts BOA version"
        _msg "Please use 'barracuda up-pro system' to upgrade this server"
        _msg "Display all supported commands with: barracuda help"
        _msg "Bye"
        _clean_pid_exit _aegir_master_install_upgrade_f
      fi
    fi
    echo " "
    if [ -e "/root/.debug-barracuda-installer.cnf" ] \
      || [ -e "/root/.skip-aegir-master-upgrade.cnf" ]; then
      _SYSTEM_UP_ONLY=YES
    fi
    _if_to_do_fix
    if [ "${_DO_FIX}" = "YES" ]; then
      _msg "INFO: Ægir Master Instance upgrade skipped!"
      echo " "
      _msg "NOTE! You must reboot the server and run barracuda upgrade"
      _msg "NOTE! again to complete all system upgrades and upgrade also"
      _msg "NOTE! Ægir Master Instance."
      echo " "
    elif [ "${_SYSTEM_UP_ONLY}" = "YES" ]; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: Ægir Master Instance upgrade skipped"
      fi
    elif [ -e "/root/.standby.cnf" ]; then
      # The standby steer guarantees only the FLAVOR (_outP=system); the
      # _SYSTEM_UP_ONLY probe above keys on two master artefacts and fails
      # OPEN when either is missing, which on a damaged standby would run
      # the master upgrade -- drush updb plus DROP USER/GRANT churn --
      # against the replicated hostmaster DB. The role marker wins.
      _msg "NOTE: replication standby -- Ægir Master Instance upgrade refused"
    else
      if [ ! -e "/run/mysqld/mysqld.pid" ] \
        || [ ! -e "/run/mysqld/mysqld.sock" ]; then
        _msg "ALRT! ${_DB_SERVER} server not running properly!"
        _msg "EXIT: We can't proceed and will exit now"
        _msg "HINT: Please check for more information two log files:"
        _msg "INFO:   ${_LOG_INFO}"
        _msg "ERRR:   ${_LOG_ERRR}"
        _msg "HINT: (re)start ${_DB_SERVER} server, then run the installer again"
        _msg "Bye"
        _clean_pid_exit _aegir_master_install_upgrade_g
      fi
      _master_cli_php_check
      _php_cli_cron_update
      _aegir_master_upgrade
      _php_cli_cron_update
    fi
  fi
}

_if_upgrade_only_aegir_master() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_upgrade_only_aegir_master"
  fi
  if [ "${_STATUS}" = "UPGRADE" ]; then
    if [ "${_AEGIR_UPGRADE_ONLY}" = "YES" ] \
      && [ "${_SYSTEM_UP_ONLY}" = "NO" ]; then
      _master_cli_php_check
      _php_cli_cron_update
      _aegir_master_upgrade
      _php_cli_cron_update
      sleep 8
      _mrun "service nginx reload"
      _finale
      exit 0
    fi
  fi
}

_aegir_master_display_login_link() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _aegir_master_display_login_link"
  fi
  if [ "${_STATUS}" = "INIT" ]; then
    if [ "${_EASY_SETUP}" != "LOCAL" ] && [ -x "/usr/sbin/apticron" ]; then
      _mrun "bash /usr/sbin/apticron"
    fi
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _DO_NOTHING=YES
    else
      _AEGIR_LOGIN_URL=$(tail --lines=11 /var/log/boa/aegir_install.log | grep --text "^http:" 2>&1)
      if [ ! -z "${_AEGIR_LOGIN_URL}" ]; then
        echo " "
        _msg "INFO: Congratulations, Ægir Master have been installed successfully!"
#         _msg "NOTE! Please wait 3 min before visiting Ægir at:"
#         echo " "
#         _msg "LINK: ${_AEGIR_LOGIN_URL}"
#         echo " "
#         _msg "NOTE! The initial one-time login link will no longer work."
#         sleep 3
#         _msg "To access your Barracuda Ægir control panel after the procedure is finished..."
#         _msg "...please generate a new link by running the following command:"
#         sleep 3
#         echo " "
#         echo "  su -s /bin/bash aegir -c \"drush @hm uli\""
#         echo " "
        sleep 3
      else
        _msg "ALRT! Something went wrong"
        _msg "ALRT! Please check the install log for details:"
        _msg "ALRT! /var/log/boa/aegir_install.log"
      fi
    fi
  fi
  if [ ! -e "${_pthLog}/cron_aegir_off.pid" ]; then
    touch ${_pthLog}/cron_aegir_off.pid
  fi
}

