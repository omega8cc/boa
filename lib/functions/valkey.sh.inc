
#
# Update Valkey Init.
_update_valkey_init() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _update_valkey_init"
  fi
  if ! grep -q "mkdir" /etc/init.d/valkey-server; then
    cp -af ${_locCnf}/valkey/valkey-server /etc/init.d/valkey-server
    chmod 755 /etc/init.d/valkey-server &> /dev/null
    _mrun "update-rc.d valkey-server defaults"
  fi
}
#
# Disable Redis.
_disable_redis() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _disable_redis"
  fi
  _mrun "service redis-server stop"
  killall -9 redis-server &> /dev/null
  _mrun "update-rc.d -f redis-server remove"
  mv -f /etc/init.d/redis-server /etc/init.d/redis-server-off &> /dev/null
  killall -9 redis-server &> /dev/null
  rm -f /run/redis/redis.pid
  rm -rf /var/lib/redis
  _msg "INFO: Redis server has been disabled"
}
#
# /data/conf is root's, but a run of an earlier release handed it to the
# Octopus account it upgraded, so a name there can still be a link that
# account put. Nothing below writes there through a name: every file is put
# or edited inside the real directory (_nginx_conf_put_here, nginx.sh.inc;
# _sys_conf_cp_here and _sys_conf_sed_here, system.sh.inc).
#
# Each hosted account has a Valkey login of its own (valkeyacct, armed with
# _VALKEY_ACCT_LOGINS=YES): the shared password is then root's alone.
_valkey_acct_armed() {
  [ -e "/data/conf/valkey/acct/armed" ]
}
# The account logins brought back in line after Valkey restarted or its
# config was put again from the template: the users are set live again.
_valkey_acct_resync() {
  if [ -e "/opt/local/bin/valkeyacct" ]; then
    # the pass's own sync: it may write valkey.conf, which a sync run beside
    # a pass leaves alone
    VKA_FROM_PASS=YES bash /opt/local/bin/valkeyacct sync --quiet &> /dev/null
  fi
}
# The password put as /data/conf/valkey/pass.inc, root's and 0644 (every
# site reads it), as cp -af and a chmod 0644 put it; 0600 where each account
# has its own login.
_valkey_conf_pass_inc() {
  local _pMode=644
  _valkey_acct_armed && _pMode=600
  mkdir -p /data/conf
  _acct_in_real_dir /data/conf mkdir -p ./valkey
  if ! _acct_in_real_dir /data/conf/valkey _nginx_conf_put_here \
    /root/.valkey.pass.txt pass.inc "${_pMode}"; then
    _msg "OOPS: /data/conf/valkey/pass.inc was not updated"
  fi
}
# ./$1 in the current (pinned) /data/conf or /data/conf/global, where it is
# there, put again from its template with the password written in, unless
# it holds the password already. Where each account has its own login, the
# file every account reads holds the template's placeholder instead.
_valkey_conf_pass_here() {
  [ -e "./${1}" ] || [ -L "./${1}" ] || return 0
  [ -n "${_RPASS}" ] || return 0
  if _valkey_acct_armed; then
    if _acct_read_here "${1}" | grep -qF -- "'${_RPASS}'"; then
      _sys_conf_cp_here "${_locCnf}/global/${1}" "${1}"
    fi
    return 0
  fi
  if _acct_read_here "${1}" | grep -qF -- "'${_RPASS}'"; then
    return 0
  fi
  _sys_conf_cp_here "${_locCnf}/global/${1}" "${1}" \
    && _sys_conf_sed_here "${1}" "s/isfoobared/${_RPASS}/g"
}
#
# Forced Valkey password update.
_forced_valkey_password_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _forced_valkey_password_update"
  fi
  if [ "${_VALKEY_LISTEN_MODE}" = "SOCKET" ] \
    || [ "${_VALKEY_LISTEN_MODE}" = "PORT" ] \
    || [ "${_VALKEY_LISTEN_MODE}" = "127.0.0.1" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Generating random password for local Valkey server"
    fi
    _ESC_RPASS=""
    _LEN_RPASS=0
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
      _RANDPASS_TEST=$(randpass -V 2>&1)
      if [[ "${_RANDPASS_TEST}" =~ "alnum" ]]; then
        _ESC_RPASS=$(randpass "${_PWD_CHARS}" alnum 2>&1)
      else
        _ESC_RPASS=$(shuf -zer -n64 {A..Z} {a..z} {0..9} % @ | tr -d '\0' 2>&1)
        _ESC_RPASS=$(echo -n "${_ESC_RPASS}" | tr -d "\n" 2>&1)
        _ESC_RPASS=$(_sanitize_string "${_ESC_RPASS}" 2>&1)
      fi
      _ESC_RPASS=$(echo -n "${_ESC_RPASS}" | tr -d "\n" 2>&1)
      _LEN_RPASS=$(echo ${#_ESC_RPASS} 2>&1)
    fi
    if [ -z "${_ESC_RPASS}" ] || [ "${_LEN_RPASS}" -lt 9 ]; then
      _ESC_RPASS=$(shuf -zer -n64 {A..Z} {a..z} {0..9} % @ | tr -d '\0' 2>&1)
      _ESC_RPASS=$(echo -n "${_ESC_RPASS}" | tr -d "\n" 2>&1)
      _ESC_RPASS=$(_sanitize_string "${_ESC_RPASS}" 2>&1)
    fi
  else
    ### The file is the operator's: it holds the password of that server.
    ### Without one nothing is written, here or in any file that follows it.
    _ESC_RPASS=$(cat /root/.valkey.pass.txt 2>/dev/null | tr -d '\n')
    _ESC_RPASS=$(_sanitize_string "${_ESC_RPASS}" 2>&1)
    if [ -z "${_ESC_RPASS//[[:space:]]/}" ]; then
      _ESC_RPASS=""
      if [ "${_VALKEY_REMOTE_PASS_MISSING}" != "YES" ]; then
        _VALKEY_REMOTE_PASS_MISSING=YES
        _msg "NOTE: The remote Valkey server's password is not set here: put it in /root/.valkey.pass.txt"
      fi
      return 0
    fi
    _msg "INFO: Managing password for remote Valkey server"
    [ -e "${_pthLog}/remote-valkey-passwd.log" ] \
      || touch ${_pthLog}/remote-valkey-passwd.log
  fi
  echo "${_ESC_RPASS}" > /root/.valkey.pass.txt
  chmod 0600 /root/.valkey.pass.txt
  _valkey_conf_pass_inc
  touch ${_pthLog}/sec-valkey-pass-${_xSrl}-${_X_VERSION}-${_NOW}.log
  if [ -e "/etc/valkey/valkey.conf" ]; then
    _FORCE_VALKEY_RESTART=YES
    sed -i "s/^requirepass /# requirepass /g" \
      /etc/valkey/valkey.conf &> /dev/null
    wait
    sed -i "s/^user default on.*/user default on >${_ESC_RPASS} allcommands allkeys/g" \
      /etc/valkey/valkey.conf &> /dev/null
    wait
    chown valkey:valkey /etc/valkey/valkey.conf
    chmod 0600 /etc/valkey/valkey.conf
  fi
  if [ "${_FORCE_VALKEY_RESTART}" = "YES" ]; then
    _mrun "service valkey-server restart"
    _valkey_acct_resync
  fi
}
#
# Fix Valkey mode.
_fix_valkey_mode() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_valkey_mode"
  fi
  mkdir -p /run/valkey
  chown valkey:valkey /run/valkey
  if [ "${_CUSTOM_CONFIG_VALKEY}" = "NO" ] || [ -z "${_CUSTOM_CONFIG_VALKEY}" ]; then
    _VALKEY_LISTEN_MODE=SOCKET
    if [ "${_VALKEY_LISTEN_MODE}" = "SOCKET" ]; then
      if [ -e "/data/conf/global/global-valkey.inc" ]; then
        # Socket mode. D6/D7 (redis_edge) has a dedicated redis_client_socket
        # variable -- when set, host/port are ignored -- so rename the host var
        # to it. D8+ (redis.connection) has NO 'socket' key and connects via
        # $client->connect($host, $port), so it needs host=<path> with port=0.
        # The shared value/port rewrites below satisfy both.
        _acct_in_real_dir /data/conf/global _sys_conf_sed_here global-valkey.inc \
          "s/redis_client_host/redis_client_socket/g" &> /dev/null
        wait
        _acct_in_real_dir /data/conf/global _sys_conf_sed_here global-valkey.inc \
          "s/  = '127.0.0.1';/= '\/var\/run\/valkey\/valkey.sock';/g" &> /dev/null
        wait
        _acct_in_real_dir /data/conf/global _sys_conf_sed_here global-valkey.inc \
          "s/  = '6379';/= 0;/g" &> /dev/null
        wait
      fi
      if [ -e "/data/conf/global.inc" ]; then
        _acct_in_real_dir /data/conf _sys_conf_sed_here global.inc \
          "s/redis_client_host/redis_client_socket/g" &> /dev/null
        wait
        _acct_in_real_dir /data/conf _sys_conf_sed_here global.inc \
          "s/  = '127.0.0.1';/= '\/var\/run\/valkey\/valkey.sock';/g" &> /dev/null
        wait
        _acct_in_real_dir /data/conf _sys_conf_sed_here global.inc \
          "s/  = '6379';/= 0;/g" &> /dev/null
        wait
      fi
      sed -i "s/^port 0/port 6379/g" /etc/valkey/valkey.conf &> /dev/null
      wait
      sed -i "s/^# bind 127.0.0.1/bind 127.0.0.1/g" /etc/valkey/valkey.conf &> /dev/null
      wait
      sed -i "s/^# unixsocket/unixsocket/g" /etc/valkey/valkey.conf &> /dev/null
      wait
    elif [ "${_VALKEY_LISTEN_MODE}" = "PORT" ] \
      || [ "${_VALKEY_LISTEN_MODE}" = "127.0.0.1" ]; then
      _DO_NOTHING=YES
    else
      _VALKEY_LISTEN_MODE=${_VALKEY_LISTEN_MODE//[^0-9.]/}
      if [ ! -z "${_VALKEY_LISTEN_MODE}" ]; then
        _find_correct_ip
        _LOCAL_VALKEY_PORT_TEST="${_LOC_IP}"
        if [ "${_LOCAL_VALKEY_PORT_TEST}" = "${_VALKEY_LISTEN_MODE}" ]; then
          _VALKEY_HOST=LOCAL
        else
          _VALKEY_HOST=REMOTE
        fi
        if [[ "${_VALKEY_LISTEN_MODE}" =~ (^)"10." ]] \
          || [[ "${_VALKEY_LISTEN_MODE}" =~ (^)"192.168." ]] \
          || [[ "${_VALKEY_LISTEN_MODE}" =~ (^)"172.16." ]] \
          || [[ "${_VALKEY_LISTEN_MODE}" =~ (^)"127.0." ]]; then
          if [ "${_VALKEY_HOST}" = "LOCAL" ]; then
            sed -i "s/^bind 127.0.0.1/bind ${_VALKEY_LISTEN_MODE}/g" /etc/valkey/valkey.conf &> /dev/null
            wait
            if [ -e "/data/conf/global/global-valkey.inc" ]; then
              _acct_in_real_dir /data/conf/global _sys_conf_sed_here global-valkey.inc \
                "s/'127.0.0.1'/'${_VALKEY_LISTEN_MODE}'/g" &> /dev/null
              wait
            fi
            if [ -e "/data/conf/global.inc" ]; then
              _acct_in_real_dir /data/conf _sys_conf_sed_here global.inc \
                "s/'127.0.0.1'/'${_VALKEY_LISTEN_MODE}'/g" &> /dev/null
              wait
            fi
          else
            if [ -e "/data/conf/global/global-valkey.inc" ]; then
              _acct_in_real_dir /data/conf/global _sys_conf_sed_here global-valkey.inc \
                "s/'127.0.0.1'/'${_VALKEY_LISTEN_MODE}'/g" &> /dev/null
              wait
            fi
            if [ -e "/data/conf/global.inc" ]; then
              _acct_in_real_dir /data/conf _sys_conf_sed_here global.inc \
                "s/'127.0.0.1'/'${_VALKEY_LISTEN_MODE}'/g" &> /dev/null
              wait
            fi
            _mrun "service valkey-server stop"
            killall -9 valkey-server &> /dev/null
            rm -rf /var/lib/valkey
            _mrun "update-rc.d -f valkey-server remove"
            mv -f /etc/init.d/valkey-server /etc/init.d/valkey-server-off &> /dev/null
            killall -9 valkey-server &> /dev/null
            rm -f /run/valkey/valkey.pid
            _msg "INFO: Remote Valkey IP set to ${_VALKEY_LISTEN_MODE}"
            _msg "INFO: Local Valkey instance has been disabled"
          fi
        else
          if [ -e "/data/conf/global/global-valkey.inc" ]; then
            _acct_in_real_dir /data/conf/global _sys_conf_sed_here global-valkey.inc \
              "s/'127.0.0.1'/'${_VALKEY_LISTEN_MODE}'/g" &> /dev/null
            wait
          fi
          if [ -e "/data/conf/global.inc" ]; then
            _acct_in_real_dir /data/conf _sys_conf_sed_here global.inc \
              "s/'127.0.0.1'/'${_VALKEY_LISTEN_MODE}'/g" &> /dev/null
            wait
          fi
          _mrun "service valkey-server stop"
          killall -9 valkey-server &> /dev/null
          rm -rf /var/lib/valkey
          _mrun "update-rc.d -f valkey-server remove"
          mv -f /etc/init.d/valkey-server /etc/init.d/valkey-server-off &> /dev/null
          killall -9 valkey-server &> /dev/null
          rm -f /run/valkey/valkey.pid
          _msg "INFO: Remote Valkey IP set to ${_VALKEY_LISTEN_MODE}"
          _msg "INFO: Local Valkey instance has been disabled"
        fi
      fi
    fi
  fi
}
#
# Set or update Valkey password.
_valkey_password_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _valkey_password_update"
  fi
  if [ -e "/etc/valkey/valkey.conf" ]; then
    _VALKEY_TEST=$(grep "user default on" /etc/valkey/valkey.conf 2>&1)
    if [ -z "${_VALKEY_TEST}" ] \
      || [ ! -e "${_pthLog}/sec-valkey-pass-${_xSrl}-${_X_VERSION}-${_NOW}.log" ]; then
      if [ ! -e "/root/.valkey.no.new.password.cnf" ] \
        || [ ! -e "/root/.valkey.pass.txt" ]; then
         _forced_valkey_password_update
      fi
    fi
  fi
  if [ "${_VALKEY_REMOTE_PASS_MISSING}" != "YES" ] \
    && [ -e "/root/.valkey.pass.txt" ] && [ -e "/etc/valkey/valkey.conf" ]; then
    if [ -z "${_ESC_RPASS}" ]; then
      _RPASS=$(cat /root/.valkey.pass.txt 2>/dev/null | tr -d '\n')
    else
      _RPASS="${_ESC_RPASS}"
    fi

    _valkey_conf_pass_inc

    _acct_in_real_dir /data/conf/global \
      _valkey_conf_pass_here global-if-valkey.inc &> /dev/null
    _acct_in_real_dir /data/conf/global \
      _valkey_conf_pass_here global-valkey.inc &> /dev/null
    _acct_in_real_dir /data/conf \
      _valkey_conf_pass_here global.inc &> /dev/null
    if [ -e "${_mtrInc}" ] \
      && [ ! -L "${_mtrInc}/global.inc" ] \
      && [ -e "/data/conf/global.inc" ]; then
      ln -sfn /data/conf/global.inc ${_mtrInc}/global.inc
    fi
    _fix_valkey_mode
  fi
}
#
# Try the prebuilt boa-valkey .deb for the resolved pin; fall back to sources
# on any failure. Published for Valkey major 9 only -- majors 7/8 keep the
# source path by construction (their packages are never published,
# and the gate below refuses them up front). The payload carries /usr/bin
# binaries plus the redis-* compat symlinks valkey's make install creates;
# runtime dirs, init script, config and password stay installer-managed on
# both paths. Health check is the version probe only: no service, socket or
# config exists yet at this point on a fresh box, and the binary links
# distro libs only (no /usr/local trees), so no loader sync is needed.
_install_valkey_deb() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _install_valkey_deb"
  fi
  _VALKEY_DEB_INSTALLED=NO
  if [ -z "${_VALKEY_VRN}" ]; then
    return 1
  fi
  if [ "${_VALKEY_MAJOR_RELEASE}" != "9" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Valkey major ${_VALKEY_MAJOR_RELEASE}; skipping prebuilt boa-valkey"
    fi
    return 1
  fi
  if ! _install_boa_deb "boa-valkey" "${_VALKEY_VRN}"; then
    return 1
  fi
  _VALKEY_DEB_ITD=$(/usr/bin/valkey-server -v 2>&1 \
    | tr -d "\n" \
    | tr -d "v=" \
    | cut -d" " -f2 \
    | awk '{ print $1}' 2>&1)
  if [ "${_VALKEY_DEB_ITD}" = "serer" ]; then
    _VALKEY_DEB_ITD=$(/usr/bin/valkey-server -v 2>&1 \
      | tr -d "\n" \
      | tr -d "v=" \
      | cut -d" " -f3 \
      | awk '{ print $1}' 2>&1)
  fi
  if [ -x "/usr/bin/valkey-server" ] \
    && [ -x "/usr/bin/valkey-cli" ] \
    && [ "${_VALKEY_DEB_ITD}" = "${_VALKEY_VRN}" ]; then
    _VALKEY_DEB_INSTALLED=YES
    _msg "INFO: Valkey ${_VALKEY_VRN} installed from prebuilt package"
    return 0
  fi
  dpkg --purge "boa-valkey" &> /dev/null
  _msg "NOTE: Prebuilt boa-valkey failed health check; building from sources"
  return 1
}

#
# Install Valkey from sources.
_install_valkey_src() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _install_valkey_src"
  fi
  _msg "INFO: Installing Valkey ${_VALKEY_VRN}..."
  if [ ! -e "/var/lib/valkey" ]; then
    # _mrun's own bash -c would not have the helper
    _mrun_here _sys_user_add low adduser --system --group --home /home/valkey valkey
  fi
  # Prebuilt package path (_USE_PREBUILT_PKGS): replaces only the source
  # fetch + compile; the shared tail below (init script, runtime dirs owned
  # by the valkey user, config template, password, redis disable, restart)
  # runs unchanged for both paths.
  _VALKEY_DEB_INSTALLED=NO
  if [ "${_USE_PREBUILT_PKGS}" = "YES" ]; then
    _install_valkey_deb
  fi
  if [ "${_VALKEY_DEB_INSTALLED}" = "YES" ]; then
    # Stale pre-/usr copies would shadow the deb binaries in root's PATH.
    rm -f /usr/local/bin/valkey*
  else
    cd /var/opt
    rm -rf valkey*
    _get_dev_src "valkey-${_VALKEY_VRN}.tar.gz"
    rm -f /usr/local/bin/valkey*
    rm -f /usr/bin/valkey*
    cd valkey-${_VALKEY_VRN}
    _mrun "make -j $(nproc) --quiet"
    _mrun "make --quiet PREFIX=/usr install"
  fi
  cp -af ${_locCnf}/valkey/valkey-server /etc/init.d/valkey-server
  chmod 755 /etc/init.d/valkey-server &> /dev/null
  _mrun "update-rc.d valkey-server defaults"
  mkdir -p /run/valkey
  chown -R valkey:valkey /run/valkey
  mkdir -p /var/log/valkey
  chown -R valkey:valkey /var/log/valkey
  mkdir -p /var/lib/valkey
  chown -R valkey:valkey /var/lib/valkey
  rm -f /var/lib/valkey/*
  mkdir -p /etc/valkey
  if [ -e "/etc/valkey/valkey.conf" ] && [ "${_STATUS}" = "UPGRADE" ]; then
    _if_hosted_sys
    if [ "${_CUSTOM_CONFIG_VALKEY}" = "NO" ] \
      || [ -z "${_CUSTOM_CONFIG_VALKEY}" ] \
      || [ "${_hostedSys}" = "YES" ]; then
      if [ "${_CUSTOM_CONFIG_VALKEY}" = "YES" ]; then
        _DO_NOTHING=YES
      else
        if [ "${_VALKEY_INSTALL_MISMATCH}" = "YES" ] \
          || [ ! -e "${_pthLog}/valkey-${_VALKEY_VRN}-${_xSrl}-${_X_VERSION}.log" ]; then
          cp -af ${_locCnf}/valkey/${_valkeyCnfTpl} /etc/valkey/valkey.conf
        fi
      fi
    fi
  else
    if [ ! -e "/etc/valkey/valkey.conf" ] \
      || [ "${_VALKEY_INSTALL_MISMATCH}" = "YES" ] \
      || [ ! -e "${_pthLog}/valkey-${_VALKEY_VRN}-${_xSrl}-${_X_VERSION}.log" ]; then
      cp -af ${_locCnf}/valkey/${_valkeyCnfTpl} /etc/valkey/valkey.conf
    fi
  fi
  # before any restart, the password update's included: a kept conf may
  # hold a value the new release refuses at start
  _valkey_conf_floor
  _valkey_password_update
  touch ${_pthLog}/valkey-${_VALKEY_VRN}-${_xSrl}-${_X_VERSION}.log
  _disable_redis
  _mrun "service valkey-server restart"
  _valkey_acct_resync
}

_valkey_install_upgrade() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _valkey_install_upgrade"
  fi
  # Daedalus and Excalibur build Valkey 9 only, a custom config included;
  # 7 and 8 stay for the other releases. Valkey 9 accepts and ignores the
  # config names 7 and 8 dropped, so a kept custom valkey.conf still loads
  # (_valkey_conf_floor settles the one value 9 refuses at start).
  if [ "${_CUSTOM_CONFIG_VALKEY}" = "NO" ] \
    || [ -z "${_CUSTOM_CONFIG_VALKEY}" ] \
    || [ "${_OS_CODE}" = "daedalus" ] \
    || [ "${_OS_CODE}" = "excalibur" ]; then
    if [ "${_VALKEY_MAJOR_RELEASE}" != "9" ]; then
      export _VALKEY_MAJOR_RELEASE=9
      sed -i "s/^_VALKEY_MAJOR_.*/_VALKEY_MAJOR_RELEASE=9/g" ${_barCnf}
    fi
  fi
  if [ "${_VALKEY_MAJOR_RELEASE}" = "7" ]; then
    _VALKEY_VRN=${_VALKEY_SEVEN_VRN}
    _valkeyCnfTpl="valkey7.conf"
  elif [ "${_VALKEY_MAJOR_RELEASE}" = "8" ]; then
    _VALKEY_VRN=${_VALKEY_EIGHT_VRN}
    _valkeyCnfTpl="valkey8.conf"
  elif [ "${_VALKEY_MAJOR_RELEASE}" = "9" ]; then
    _VALKEY_VRN=${_VALKEY_NINE_VRN}
    _valkeyCnfTpl="valkey9.conf"
  fi
  if [ ! -e "/var/lib/valkey" ]; then
    # _mrun's own bash -c would not have the helper
    _mrun_here _sys_user_add low adduser --system --group --home /home/valkey valkey
  fi
  mkdir -p /run/valkey
  chown -R valkey:valkey /run/valkey
  mkdir -p /var/log/valkey
  chown -R valkey:valkey /var/log/valkey
  mkdir -p /var/lib/valkey
  chown -R valkey:valkey /var/lib/valkey
  if [ "${_STATUS}" = "UPGRADE" ]; then
    _VALKEY_V_ITD=$(valkey-server -v 2>&1 \
      | tr -d "\n" \
      | tr -d "v=" \
      | cut -d" " -f2 \
      | awk '{ print $1}' 2>&1)
    if [ "${_VALKEY_V_ITD}" = "serer" ]; then
      _VALKEY_V_ITD=$(valkey-server -v 2>&1 \
        | tr -d "\n" \
        | tr -d "v=" \
        | cut -d" " -f3 \
        | awk '{ print $1}' 2>&1)
    fi
    if [ "${_VALKEY_V_ITD}" = "${_VALKEY_VRN}" ]; then
      _VALKEY_INSTALL_MISMATCH=NO
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: Installed Valkey version ${_VALKEY_V_ITD}, OK"
      fi
    else
      _VALKEY_INSTALL_MISMATCH=YES
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: Installed Valkey version ${_VALKEY_V_ITD}, upgrade required"
      fi
    fi
  else
    if [ -x "/usr/bin/valkey-server" ]; then
      _VALKEY_V_ITD=$(valkey-server -v 2>&1 \
        | tr -d "\n" \
        | tr -d "v=" \
        | cut -d" " -f2 \
        | awk '{ print $1}' 2>&1)
      if [ "${_VALKEY_V_ITD}" = "serer" ]; then
        _VALKEY_V_ITD=$(valkey-server -v 2>&1 \
          | tr -d "\n" \
          | tr -d "v=" \
          | cut -d" " -f3 \
          | awk '{ print $1}' 2>&1)
      fi
      if [ "${_VALKEY_V_ITD}" = "${_VALKEY_VRN}" ]; then
        _VALKEY_INSTALL_MISMATCH=NO
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: Installed Valkey version ${_VALKEY_V_ITD}, OK"
        fi
      else
        _VALKEY_INSTALL_MISMATCH=YES
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: Installed Valkey version ${_VALKEY_V_ITD}, rebuild required"
        fi
      fi
    fi
  fi
  _VALKEY_TEST=$(grep "user default on" /etc/valkey/valkey.conf 2>&1)
  if [ "${_VALKEY_INSTALL_MISMATCH}" = "YES" ] \
    || [ -z "${_VALKEY_TEST}" ] \
    || [ ! -d "/run/valkey" ] \
    || [ ! -x "/usr/bin/valkey-server" ] \
    || [ "${_FULL_FORCE_REINSTALL}" = "YES" ]; then
    if [ "${_VALKEY_HOST}" = "LOCAL" ] || [ -z "${_VALKEY_HOST}" ]; then
      _install_valkey_src
    fi
  fi
  _update_valkey_init
}

