
_if_fix_solr9_mod() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_fix_solr9_mod"
  fi
  [ ! -e "/opt/solr9/server/modules/ltr.mod" ] && cp -af ${_bldPth}/aegir/conf/solr9/*  /opt/solr9/server/modules/
  chown root:root /opt/solr9/server/modules/*
  chmod 644 /opt/solr9/server/modules/*
}

_if_fix_solr9_permissions() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_fix_solr9_permissions"
  fi
  [ ! -e "/var/solr9" ] && mkdir -p /var/solr9
  [ -L "/var/solr9" ] && chown -R solr9:solr9 /mnt/*/var/solr9
  [ -L "/var/solr9" ] && chmod 750 /mnt/*/var/solr9
  [ -e "/var/solr9" ] && chown -R solr9:solr9 /var/solr9/*
  [ -e "/var/solr9" ] && chmod 750 /var/solr9
}

_if_fix_solr7_permissions() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_fix_solr7_permissions"
  fi
  [ ! -e "/var/solr7" ] && mkdir -p /var/solr7
  [ -L "/var/solr7" ] && chown -R solr7:solr7 /mnt/*/var/solr7
  [ -L "/var/solr7" ] && chmod 750 /mnt/*/var/solr7
  [ -e "/var/solr7" ] && chown -R solr7:solr7 /var/solr7/*
  [ -e "/var/solr7" ] && chmod 750 /var/solr7
}

#
# True when Solr version $1 (solr9, solr7 or jetty9) is denied on this box,
# read as autoupboa reads it when it parks the service: the box-wide Java
# deny or the version's own, as a setting or as a marker file. A pass still
# installs and upgrades a version its own deny names, but starts none that
# is denied and leaves it no boot links: autoupboa parks it again at its
# first run after the pass, and where _SKYNET_MODE=OFF stops autoupboa
# before its deny arms, a started one would run for good.
_solr_svc_denied() {
  local _dv=""
  case "${1}" in
    solr9) _dv="${_DENY_SOLR9}" ;;
    solr7) _dv="${_DENY_SOLR7}" ;;
    jetty9) _dv="${_DENY_JETTY9}" ;;
    *) return 1 ;;
  esac
  [ "${_DENY_JAVA}" = "YES" ] || [ -e "/root/.deny.java.cnf" ] \
    || [ "${_dv}" = "YES" ] || [ -e "/etc/boa/.deny.${1}.cnf" ]
}

_if_solr_nine() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_solr_nine"
  fi

  if [ -e "/var/solr9/data" ] && [ -L "/var/solr9" ]; then
      _if_fix_solr9_permissions
      _if_fix_solr9_mod
  fi

  local _R_SOLR=9
  local _N_SOLR="solr${_R_SOLR}"
  local _SOLR_VPATH="/var/${_N_SOLR}/data"
  local _SOLR_CTRL="/var/${_N_SOLR}/solr-${_SOLR_9_VRN}-version.txt"

  if [ ! -d "${_SOLR_VPATH}" ]; then
    echo " "
    _tPrmt="Do you want to install MultiCore Apache Solr ${_R_SOLR}"
    _tPrmt=$(echo -n ${_tPrmt} | fmt -su -w 2500 2>&1)
    if _prompt_yes_no "${_tPrmt}?" ; then
      true
      _msg "INFO: Installing MultiCore Apache Solr ${_R_SOLR}..."
      cd /var/opt
      rm -rf "/var/opt/solr*"
      _get_dev_arch "solr-${_SOLR_9_VRN}.tgz" "keep"
      if [ -e "/var/opt/solr-${_SOLR_9_VRN}.tgz" ] && [ -e "/var/opt/solr-${_SOLR_9_VRN}/bin/install_solr_service.sh" ]; then
        _sys_user_add low adduser --system --group --shell /bin/bash --home /var/${_N_SOLR} ${_N_SOLR} &> /dev/null
        usermod -aG users ${_N_SOLR} &> /dev/null
        cd /var/opt/solr-${_SOLR_9_VRN}/bin/
        bash ./install_solr_service.sh /var/opt/solr-${_SOLR_9_VRN}.tgz -f -n -i /opt -d /var/${_N_SOLR} -u ${_N_SOLR} -s ${_N_SOLR} -p 9099 &> /dev/null
        echo ${_SOLR_9_VRN} > ${_SOLR_CTRL}
        cd /var/opt
        _if_fix_solr9_permissions
        _if_fix_solr9_mod
        _msg "INFO: MultiCore Apache Solr ${_R_SOLR} installed"
      else
        _msg "NOTE: Failed to download solr-${_SOLR_9_VRN}.tgz -- skipping install"
      fi
    else
      _msg "INFO: MultiCore Apache Solr ${_R_SOLR} not installed"
    fi
  fi

  if [ -e "/etc/default/${_N_SOLR}.in.sh" ]; then
    if [ "${_OS_CODE}" = "excalibur" ] || [ -x "/usr/lib/jvm/java-21-openjdk-amd64/bin/java" ]; then
      _useJava=21
    else
      _useJava=17
    fi
    _SOLR9_JAVA_TEST=$(grep "BOA ${_xSrl} Path to Java ${_useJava} on ${_OS_CODE}" /etc/default/${_N_SOLR}.in.sh 2>&1)
    _SOLR9_MODULES_TEST=$(grep "analysis-extras,clustering,extraction,langid,ltr" /etc/default/${_N_SOLR}.in.sh 2>&1)
    # bin/solr stop reads STOP_PORT and STOP_KEY, never SOLR_STOP_PORT or
    # SOLR_STOP_KEY: without them it sends its stop to SOLR_PORT-1000 with
    # the stock key, which the JVM (listening on 19099 by SOLR_OPTS) never
    # hears, so every stop waits out SOLR_STOP_WAIT and ends in kill -9.
    # SOLR_STOP_WAIT stays: removed, bin/solr's default is 180 seconds.
    _SOLR9_STOP_TEST=$(grep -x "STOP_PORT=19099" /etc/default/${_N_SOLR}.in.sh 2>&1)
    if [[ "${_SOLR9_JAVA_TEST}" =~ "BOA ${_xSrl} Path to Java ${_useJava} on ${_OS_CODE}" ]] \
      && [[ "${_SOLR9_MODULES_TEST}" =~ "analysis-extras,clustering,extraction,langid,ltr" ]] \
      && [[ "${_SOLR9_STOP_TEST}" = "STOP_PORT=19099" ]] \
      && grep -q "^SOLR_STOP_WAIT=" /etc/default/${_N_SOLR}.in.sh; then
      _DO_NOTHING=YES
    else
      sed -i "s/^SOLR_STOP_PORT=.*//g; s/^SOLR_STOP_KEY=.*//g; s/^STOP_PORT=.*//g; s/^STOP_KEY=.*//g" /etc/default/${_N_SOLR}.in.sh
      wait
      sed -i "s/^SOLR_JAVA_HOME=.*//g" /etc/default/${_N_SOLR}.in.sh
      wait
      sed -i "s/^SOLR_MODULES=.*//g" /etc/default/${_N_SOLR}.in.sh
      wait
      sed -i "s/^LOG4J_FORMAT_MSG_NO_LOOKUPS=.*//g" /etc/default/${_N_SOLR}.in.sh
      wait
      sed -i "/^$/d" /etc/default/${_N_SOLR}.in.sh
      wait
      echo "LOG4J_FORMAT_MSG_NO_LOOKUPS=true" >> /etc/default/${_N_SOLR}.in.sh
      echo "STOP_PORT=19099" >> /etc/default/${_N_SOLR}.in.sh
      echo "STOP_KEY=mycustomkey9" >> /etc/default/${_N_SOLR}.in.sh
      grep -q "^SOLR_STOP_WAIT=" /etc/default/${_N_SOLR}.in.sh \
        || echo "SOLR_STOP_WAIT=\"10\"" >> /etc/default/${_N_SOLR}.in.sh
      if [ "${_OS_CODE}" = "excalibur" ] \
        || [ "${_OS_CODE}" = "daedalus" ] \
        || [ "${_OS_CODE}" = "chimaera" ]; then
        if [ "${_OS_CODE}" = "excalibur" ] || [ -x "/usr/lib/jvm/java-21-openjdk-amd64/bin/java" ]; then
          echo "SOLR_JAVA_HOME=\"/usr/lib/jvm/java-21-openjdk\" # BOA ${_xSrl} Path to Java 21 on ${_OS_CODE}" >> /etc/default/${_N_SOLR}.in.sh
        else
          echo "SOLR_JAVA_HOME=\"/usr/lib/jvm/java-17-openjdk\" # BOA ${_xSrl} Path to Java 17 on ${_OS_CODE}" >> /etc/default/${_N_SOLR}.in.sh
        fi
        echo "SOLR_MODULES=\"analysis-extras,clustering,extraction,langid,ltr\" # Auto-Enable Modules" >> /etc/default/${_N_SOLR}.in.sh
      fi
    fi
    if [ ! -e "${_SOLR_CTRL}" ]; then
      _msg "INFO: Upgrading MultiCore Apache Solr ${_R_SOLR}..."
      cd /var/opt
      rm -rf "/var/opt/solr*"
      _get_dev_arch "solr-${_SOLR_9_VRN}.tgz" "keep"
      if [ -e "/var/opt/solr-${_SOLR_9_VRN}.tgz" ] && [ -e "/var/opt/solr-${_SOLR_9_VRN}/bin/install_solr_service.sh" ]; then
        _sys_user_add low adduser --system --group --shell /bin/bash --home /var/${_N_SOLR} ${_N_SOLR} &> /dev/null
        usermod -aG users ${_N_SOLR} &> /dev/null
        cd /var/opt/solr-${_SOLR_9_VRN}/bin/
        bash ./install_solr_service.sh /var/opt/solr-${_SOLR_9_VRN}.tgz -f -n -i /opt -d /var/${_N_SOLR} -u ${_N_SOLR} -s ${_N_SOLR} -p 9099 &> /dev/null
        echo ${_SOLR_9_VRN} > ${_SOLR_CTRL}
        cd /var/opt
        _if_fix_solr9_permissions
        _if_fix_solr9_mod
        _msg "INFO: MultiCore Apache Solr ${_R_SOLR} upgrade completed"
      else
        _msg "NOTE: Failed to download solr-${_SOLR_9_VRN}.tgz -- skipping install"
      fi
    fi
  fi
  if [ "${_UP_JDK}" = "YES" ] && [ -e "/etc/init.d/${_N_SOLR}" ] \
    && ! _solr_svc_denied "${_N_SOLR}"; then
    _msg "INFO: Solr 9 restart in progress - required after java upgrade"
    _mrun "service ${_N_SOLR} restart"
    _msg "INFO: Solr 9 restart completed"
  fi
}

_if_solr_seven() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_solr_seven"
  fi

  if [ -e "/var/solr7/data" ] && [ -L "/var/solr7" ]; then
    _if_fix_solr7_permissions
  fi

  local _R_SOLR=7
  local _N_SOLR="solr${_R_SOLR}"
  local _SOLR_VPATH="/var/${_N_SOLR}/data"
  local _SOLR_CTRL="/var/${_N_SOLR}/solr-${_SOLR_7_VRN}-version.txt"

  if [ ! -d "${_SOLR_VPATH}" ]; then
    echo " "
    _tPrmt="Do you want to install MultiCore Apache Solr ${_R_SOLR}"
    _tPrmt=$(echo -n ${_tPrmt} | fmt -su -w 2500 2>&1)
    if _prompt_yes_no "${_tPrmt}?" ; then
      true
      _msg "INFO: Installing MultiCore Apache Solr ${_R_SOLR}..."
      cd /var/opt
      rm -rf "/var/opt/solr*"
      _get_dev_arch "solr-${_SOLR_7_VRN}.tgz" "keep"
      if [ -e "/var/opt/solr-${_SOLR_7_VRN}.tgz" ] && [ -e "/var/opt/solr-${_SOLR_7_VRN}/bin/install_solr_service.sh" ]; then
        _sys_user_add low adduser --system --group --shell /bin/bash --home /var/${_N_SOLR} ${_N_SOLR} &> /dev/null
        usermod -aG users ${_N_SOLR} &> /dev/null
        cd /var/opt/solr-${_SOLR_7_VRN}/bin/
        bash ./install_solr_service.sh /var/opt/solr-${_SOLR_7_VRN}.tgz -f -n -i /opt -d /var/${_N_SOLR} -u ${_N_SOLR} -s ${_N_SOLR} -p 9077 &> /dev/null
        echo ${_SOLR_7_VRN} > ${_SOLR_CTRL}
        cd /var/opt
        _if_fix_solr7_permissions
        _msg "INFO: MultiCore Apache Solr ${_R_SOLR} installed"
      else
        _msg "NOTE: Failed to download solr-${_SOLR_7_VRN}.tgz -- skipping install"
      fi
    else
      _msg "INFO: MultiCore Apache Solr ${_R_SOLR} not installed"
    fi
  fi

  if [ -e "/etc/default/${_N_SOLR}.in.sh" ]; then
    _SOLR7_JAVA_TEST=$(grep "BOA ${_xSrl} Path to Java 11 on ${_OS_CODE}" /etc/default/${_N_SOLR}.in.sh 2>&1)
    # As for Solr 9: the stop port and key under the names bin/solr reads,
    # and SOLR_STOP_WAIT kept.
    _SOLR7_STOP_TEST=$(grep -x "STOP_PORT=19077" /etc/default/${_N_SOLR}.in.sh 2>&1)
    if [[ "${_SOLR7_JAVA_TEST}" =~ "BOA ${_xSrl} Path to Java 11 on ${_OS_CODE}" ]] \
      && [[ "${_SOLR7_STOP_TEST}" = "STOP_PORT=19077" ]] \
      && grep -q "^SOLR_STOP_WAIT=" /etc/default/${_N_SOLR}.in.sh; then
      _DO_NOTHING=YES
    else
      sed -i "s/^SOLR_STOP_PORT=.*//g; s/^SOLR_STOP_KEY=.*//g; s/^STOP_PORT=.*//g; s/^STOP_KEY=.*//g" /etc/default/${_N_SOLR}.in.sh
      wait
      sed -i "s/^SOLR_JAVA_HOME=.*//g" /etc/default/${_N_SOLR}.in.sh
      wait
      sed -i "s/^LOG4J_FORMAT_MSG_NO_LOOKUPS=.*//g" /etc/default/${_N_SOLR}.in.sh
      wait
      sed -i "/^$/d" /etc/default/${_N_SOLR}.in.sh
      wait
      echo "LOG4J_FORMAT_MSG_NO_LOOKUPS=true" >> /etc/default/${_N_SOLR}.in.sh
      echo "STOP_PORT=19077" >> /etc/default/${_N_SOLR}.in.sh
      echo "STOP_KEY=mycustomkey7" >> /etc/default/${_N_SOLR}.in.sh
      grep -q "^SOLR_STOP_WAIT=" /etc/default/${_N_SOLR}.in.sh \
        || echo "SOLR_STOP_WAIT=\"10\"" >> /etc/default/${_N_SOLR}.in.sh
      echo "SOLR_JAVA_HOME=\"/usr/lib/jvm/java-11-openjdk\" # BOA ${_xSrl} Path to Java 11 on ${_OS_CODE}" >> /etc/default/${_N_SOLR}.in.sh
    fi
    if [ ! -e "${_SOLR_CTRL}" ]; then
      _msg "INFO: Upgrading MultiCore Apache Solr ${_R_SOLR}..."
      cd /var/opt
      rm -rf "/var/opt/solr*"
      _get_dev_arch "solr-${_SOLR_7_VRN}.tgz" "keep"
      if [ -e "/var/opt/solr-${_SOLR_7_VRN}.tgz" ] && [ -e "/var/opt/solr-${_SOLR_7_VRN}/bin/install_solr_service.sh" ]; then
        _sys_user_add low adduser --system --group --shell /bin/bash --home /var/${_N_SOLR} ${_N_SOLR} &> /dev/null
        usermod -aG users ${_N_SOLR} &> /dev/null
        cd /var/opt/solr-${_SOLR_7_VRN}/bin/
        bash ./install_solr_service.sh /var/opt/solr-${_SOLR_7_VRN}.tgz -f -n -i /opt -d /var/${_N_SOLR} -u ${_N_SOLR} -s ${_N_SOLR} -p 9077 &> /dev/null
        echo ${_SOLR_7_VRN} > ${_SOLR_CTRL}
        cd /var/opt
        _if_fix_solr7_permissions
        _msg "INFO: MultiCore Apache Solr ${_R_SOLR} upgrade completed"
      else
        _msg "NOTE: Failed to download solr-${_SOLR_7_VRN}.tgz -- skipping install"
      fi
    fi
  fi
  if [ "${_UP_JDK}" = "YES" ] && [ -e "/etc/init.d/${_N_SOLR}" ] \
    && ! _solr_svc_denied "${_N_SOLR}"; then
    _msg "INFO: Solr 7 restart in progress - required after java upgrade"
    _mrun "service ${_N_SOLR} restart"
    _msg "INFO: Solr 7 restart completed"
  fi
}

#
# Kill Solr 9 or Solr 7 and start it again. Solr's own start refuses while
# the process its pid file names still exists, and a JVM killed with -9 is
# there for a moment longer, more so on a loaded box or with a large heap.
# A start in that moment starts nothing, and Solr stays down behind a stale
# pid file until the Java monitor finds it once the pass is over. The wait
# is on the killed pids themselves: an exiting process has no command line
# left, so a search by name no longer sees it while its pid still exists.
_solr_restart() {
  # ${1} = solr9 or solr7
  local _svc="${1}" _pids _pid _left _SOLR_WAIT=0
  case "${_svc}" in solr9|solr7) ;; *) return 0 ;; esac
  # owner-any: a stale JVM of this version, whoever started it
  _pids="$(pgrep -f "^[^ ]*java[0-9]* .*${_svc}" 2> /dev/null | tr -dc '0-9\n')"
  # owner-any: a stale JVM of this version, whoever started it
  pkill -9 -f "^[^ ]*java[0-9]* .*${_svc}"
  while [[ "${_SOLR_WAIT}" -lt 30 ]]; do
    _left=NO
    for _pid in ${_pids}; do
      [ -d "/proc/${_pid}" ] && _left=YES
    done
    [ "${_left}" = "YES" ] || break
    sleep 1
    _SOLR_WAIT=$(( _SOLR_WAIT + 1 ))
  done
  _mrun "service ${_svc} start"
}

#
# Kill Solr 4 (Jetty 9) and start it again. A start while the killed JVM is
# still exiting starts nothing, and the init script then reads its stale
# state file as STARTED, so Solr 4 stays down until the watchdog finds it.
# The killed JVM also leaves its war work dir in /tmp, and a second one there
# reads as a stale Jetty to the self-update run, which kills Solr 4 again.
_jetty9_restart() {
  local _JETTY_WAIT=0
  pkill -9 -f '^[^ ]*java[0-9]* .*jetty9'
  while pgrep -f '^[^ ]*java[0-9]* .*jetty9' > /dev/null 2>&1 \
    && [[ "${_JETTY_WAIT}" -lt 30 ]]; do
    sleep 1
    _JETTY_WAIT=$(( _JETTY_WAIT + 1 ))
  done
  find /tmp -mindepth 1 -maxdepth 1 -user jetty9 -exec rm -rf -- {} + 2> /dev/null
  rm -f /opt/jetty9/jetty9.state
  _mrun "service jetty9 start"
}

#
# Solr 9, Solr 7 and Solr 4 (Jetty 9) started again near the end of a system
# pass, each only while its init script is in place and it is not denied. A
# denied one also loses any boot links, whatever registered them (an install
# or upgrade earlier in the pass, or the box before the deny), so a reboot
# does not start it either.
_initd_solr_start() {
  local _svc
  for _svc in solr9 solr7 jetty9; do
    if _solr_svc_denied "${_svc}" \
      && ls /etc/rc?.d/[SK][0-9][0-9]"${_svc}" > /dev/null 2>&1; then
      _mrun "update-rc.d -f ${_svc} remove"
    fi
  done
  if [ -x "/etc/init.d/solr9" ] && [ -e "/etc/default/solr9.in.sh" ] \
    && ! _solr_svc_denied solr9; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Restarting Solr 9"
    fi
    _solr_restart solr9
  fi
  if [ -x "/etc/init.d/solr7" ] && [ -e "/etc/default/solr7.in.sh" ] \
    && ! _solr_svc_denied solr7; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Restarting Solr 7"
    fi
    _solr_restart solr7
  fi
  if [ -e "/etc/default/jetty9" ] && [ -e "/etc/init.d/jetty9" ] \
    && ! _solr_svc_denied jetty9; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Restarting Jetty 9"
    fi
    _jetty9_restart
  fi
}

_if_solr_four() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_solr_four"
  fi

  local _R_SOLR=4
  local _R_JETTY=9
  local _JETTY_CTRL="/opt/jetty9/jetty-ctrl-${_JETTY_9_VRN}-${_SOLR_4_VRN}-version.txt"
  local _SOLR_CTRL="/opt/jetty9/solr-${_SOLR_4_VRN}-version.txt"

  if [ -e "/opt/jetty9/start.d/http.ini" ]; then
    local _PORT_CTRL="/opt/jetty9/start.d/.fixed.http.ini.txt"
  else
    local _PORT_CTRL="${_JETTY_CTRL}"
  fi

  if [ ! -d "/opt/solr4" ]; then
    echo " "
    _tPrmt="Do you want to install MultiCore Apache Solr ${_R_SOLR}"
    _tPrmt="${_tPrmt} with Jetty ${_R_JETTY}"
    _tPrmt=$(echo -n ${_tPrmt} | fmt -su -w 2500 2>&1)
    if _prompt_yes_no "${_tPrmt}?" ; then
      true
      _msg "INFO: Installing MultiCore Apache Solr ${_R_SOLR} with Jetty ${_R_JETTY}..."
      cd /var/opt
      rm -rf jetty-distribution-*
      rm -rf /opt/solr4
      rm -rf /opt/jetty9
      rm -f /etc/jetty.conf
      _get_dev_arch "jetty-distribution-${_JETTY_9_VRN}.tar.gz"
      mv /var/opt/jetty-distribution-${_JETTY_9_VRN} /opt/jetty9
      echo ${_JETTY_9_VRN} > ${_JETTY_CTRL}
      _get_dev_arch "solr-${_SOLR_4_VRN}.tgz" "keep"
      cp -af /var/opt/solr-${_SOLR_4_VRN}/dist/solr-${_SOLR_4_VRN}.war \
        /opt/jetty9/webapps/solr.war
      mv -f /var/opt/solr-${_SOLR_4_VRN}/example/multicore \
        /opt/solr4 &> /dev/null
      mkdir -p /opt/solr4/core{0,1,2,3,4,5,6,7,8,9}/conf
      mkdir -p /opt/solr4/core{0,1,2,3,4,5,6,7,8,9}/data
      mkdir -p /var/log/jetty9
      if [ ! -e "/opt/tika9" ]; then
        cd /var/opt
        rm -rf apachesolr_attachments*
        _get_dev_contrib "apachesolr_attachments-7.x-1.x-dev.tar.gz"
        cd /var/opt/solr-${_SOLR_4_VRN}/example/solr/collection1/conf/
        patch -p0 &> /dev/null < \
          /var/opt/apachesolr_attachments/solrconfig.tika.patch
        ln -sfn /opt/jetty9/lib /opt/tika9
        ln -sfn /opt/jetty9/lib /opt/tika
        cd /opt/tika9
        rm -f tika-app*
        _TIKA_V="1.8 1.9 1.10 1.11 1.12 1.13 1.20"
        for e in ${_TIKA_V}; do
          wget ${_wgetGet} ${_urlDev}/tika-app-${e}.jar
          ### A mirror without the jar answers with a page: keep jars only
          [ "$(head -c 2 tika-app-${e}.jar 2> /dev/null)" = "PK" ] || rm -f tika-app-${e}.jar
          if declare -F _boa_sign_dl > /dev/null; then
            _boa_sign_dl "${_urlDev}/tika-app-${e}.jar" "tika-app-${e}.jar"
          fi
        done
      fi
      for _Dir in `find /opt/solr4/core{0,1,2,3,4,5,6,7,8,9}/ \
        -maxdepth 1 -mindepth 1 -type d | grep conf`; do
        if [[ "${_Dir}" =~ "/opt/solr4/core" ]]; then
          rm -rf ${_Dir}/*
        fi
        cp -af /var/opt/solr-${_SOLR_4_VRN}/example/solr/collection1/conf/* \
          ${_Dir}/ &> /dev/null
      done
      _sys_user_add low adduser --system --group --home /opt/solr4 jetty9 &> /dev/null
      if [ ! -e "/opt/solr4/search_api_solr-7.x-1.17.log" ]; then
        cd /var/opt
        rm -rf search_api_solr*
        _get_dev_contrib "search_api_solr-7.x-1.17.tar.gz"
        for _Dir in `find /opt/solr4/core{0,1,2,3,4,5,6,7,8,9}/ \
          -maxdepth 1 -mindepth 1 -type d | grep conf`; do
          cp -af /var/opt/search_api_solr/solr-conf/4.x/* ${_Dir}/ &> /dev/null
        done
        sed -i "s/8983/8099/g" \
          /opt/solr4/core{0,1,2,3,4,5,6,7,8,9}/conf/solrcore.properties &> /dev/null
        touch /opt/solr4/search_api_solr-7.x-1.17.log
      fi
      cd /var/opt
      _get_dev_arch "slf4j-${_SLF4J_VRN}.tar.gz"
      _slf4jPth="/var/opt/slf4j-${_SLF4J_VRN}"
      rm -rf /opt/jetty9/lib/ext/*
      cp -af ${_slf4jPth}/jcl-over-slf4j*.jar /opt/jetty9/lib/ext/
      cp -af ${_slf4jPth}/jul-to-slf4j*.jar   /opt/jetty9/lib/ext/
      cp -af ${_slf4jPth}/slf4j-api*.jar      /opt/jetty9/lib/ext/
      cp -af ${_slf4jPth}/slf4j-log4j12*.jar  /opt/jetty9/lib/ext/
      _get_dev_arch "log4j-${_LOGJ4_VRN}.tar.gz"
      cp -af /var/opt/log4j-${_LOGJ4_VRN}/*.jar /opt/jetty9/lib/ext/
      rm -f /opt/jetty9/lib/ext/*sources.jar
      chown -R jetty9:jetty9 /opt/solr4
      chown -R jetty9:jetty9 /opt/jetty9
      chown -R jetty9:jetty9 /var/log/jetty9
      echo "JAVA=/usr/bin/java11 # BOA ${_xSrl} Path to Java 11 on ${_OS_CODE}" > /etc/default/jetty9
      echo "JAVA_HOME=/usr/lib/jvm/java-11-openjdk # BOA ${_xSrl} Path to Java 11 on ${_OS_CODE}" >> /etc/default/jetty9
      echo "NO_START=0 # Start on boot" >> /etc/default/jetty9
      echo "JETTY_HOST=127.0.0.1 # Listen on localhost" >> /etc/default/jetty9
      echo "JETTY_PORT=8099 # Run on this port" >> /etc/default/jetty9
      echo "JETTY_USER=jetty9 # Run as this user" >> /etc/default/jetty9
      echo "JETTY_HOME=/opt/jetty9 # Home directory" >> /etc/default/jetty9
      echo "JETTY_LOGS=/var/log/jetty9 # Logs directory" >> /etc/default/jetty9
      echo "JETTY_RUN=/run # Run directory" >> /etc/default/jetty9
      echo "JETTY_PID=\$JETTY_RUN/jetty9.pid # Pid file" >> /etc/default/jetty9
      echo "JAVA_OPTIONS=\"-Xms64m -Xmx128m -Djava.awt.headless=true \
        -Dsolr.solr.home=/opt/solr4 \$JAVA_OPTIONS\" \
        # Options" | fmt -su -w 2500 >> /etc/default/jetty9
      if [ -e "/opt/jetty9/start.d/http.ini" ]; then
        sed -i "s/8080/8099/g" /opt/jetty9/start.d/http.ini &> /dev/null
        touch /opt/jetty9/start.d/.fixed.http.ini.txt &> /dev/null
      fi
      if [ -e "/opt/jetty9/start.ini" ]; then
        sed -i "s/8080/8099/g" /opt/jetty9/start.ini &> /dev/null
        touch /opt/jetty9/.fixed.start.ini.txt &> /dev/null
      fi
      sed -i "s/8080/8099/g" /opt/jetty9/bin/jetty.sh &> /dev/null
      if [ ! -e "/etc/init.d/jetty9" ] || [ -L "/etc/init.d/jetty9" ]; then
        if [ -e "${_locCnf}/solr4/jetty9" ]; then
          rm -f /etc/init.d/jetty9
          cp -af ${_locCnf}/solr4/jetty9 /etc/init.d/jetty9
        else
          ln -sfn /opt/jetty9/bin/jetty.sh /etc/init.d/jetty9 &> /dev/null
        fi
        chmod 755 /etc/init.d/jetty9 &> /dev/null
        if ! _solr_svc_denied jetty9; then
          _mrun "update-rc.d jetty9 defaults"
          _mrun "service jetty9 start"
        fi
      fi
      echo ${_SOLR_4_VRN} > ${_SOLR_CTRL}
      _msg "INFO: MultiCore Apache Solr ${_R_SOLR} with Jetty ${_R_JETTY} installed"
    else
      _msg "INFO: MultiCore Apache Solr ${_R_SOLR} with Jetty ${_R_JETTY} not installed"
    fi
  fi

  if [ "${_UP_JDK}" = "YES" ] && [ -e "/etc/init.d/jetty9" ] \
    && ! _solr_svc_denied jetty9; then
    _msg "INFO: Jetty 9 restart in progress - required after java upgrade"
    _jetty9_restart
    _msg "INFO: Jetty 9 restart completed"
  fi

  if [ -e "/opt/jetty9/VERSION.txt" ]; then
    _JETTY9_JAVA_TEST=$(grep "BOA ${_xSrl} Path to Java 11 on ${_OS_CODE}" /etc/default/jetty9 2>&1)
    if [[ ! "${_JETTY9_JAVA_TEST}" =~ "BOA ${_xSrl} Path to Java 11 on ${_OS_CODE}" ]]; then
      echo "JAVA=/usr/bin/java11 # BOA ${_xSrl} Path to Java 11 on ${_OS_CODE}" > /etc/default/jetty9
      echo "JAVA_HOME=/usr/lib/jvm/java-11-openjdk # BOA ${_xSrl} Path to Java 11 on ${_OS_CODE}" >> /etc/default/jetty9
      echo "NO_START=0 # Start on boot" >> /etc/default/jetty9
      echo "JETTY_HOST=127.0.0.1 # Listen on localhost" >> /etc/default/jetty9
      echo "JETTY_PORT=8099 # Run on this port" >> /etc/default/jetty9
      echo "JETTY_USER=jetty9 # Run as this user" >> /etc/default/jetty9
      echo "JETTY_HOME=/opt/jetty9 # Home directory" >> /etc/default/jetty9
      echo "JETTY_LOGS=/var/log/jetty9 # Logs directory" >> /etc/default/jetty9
      echo "JETTY_RUN=/run # Run directory" >> /etc/default/jetty9
      echo "JETTY_PID=\$JETTY_RUN/jetty9.pid # Pid file" >> /etc/default/jetty9
      echo "JAVA_OPTIONS=\"-Xms64m -Xmx128m \
        -Djava.awt.headless=true \
        -Dsolr.solr.home=/opt/solr4 \$JAVA_OPTIONS\" \
        # Options" | fmt -su -w 2500 >> /etc/default/jetty9
    fi
    ### A denied Solr 4 that autoupboa parked stays parked: its init script
    ### and boot links are not put back. It keeps a parked copy, which xmass
    ### restore-solr puts back: one an older nightly prune removed is written
    ### there again from the template.
    if { [ ! -e "/etc/init.d/jetty9" ] || [ -L "/etc/init.d/jetty9" ]; } \
      && ! _solr_svc_denied jetty9; then
      if [ -e "${_locCnf}/solr4/jetty9" ]; then
        rm -f /etc/init.d/jetty9
        cp -af ${_locCnf}/solr4/jetty9 /etc/init.d/jetty9
      else
        ln -sfn /opt/jetty9/bin/jetty.sh /etc/init.d/jetty9 &> /dev/null
      fi
      chmod 755 /etc/init.d/jetty9 &> /dev/null
      _mrun "update-rc.d jetty9 defaults"
    elif [ ! -e "/etc/init.d/jetty9" ] && [ ! -e "/var/backups/jetty9.initd" ] \
      && [ -e "${_locCnf}/solr4/jetty9" ]; then
      cp -af ${_locCnf}/solr4/jetty9 /var/backups/jetty9.initd
      chmod 755 /var/backups/jetty9.initd &> /dev/null
    fi
    if [ ! -e "${_PORT_CTRL}" ] \
      || [ ! -e "/opt/jetty9/lib/ext/slf4j-api-${_SLF4J_VRN}.jar" ] \
      || [ ! -e "/opt/jetty9/.fixed.start.ini.txt" ] \
      || [ ! -e "/opt/jetty9/lib/tika-app-1.8.jar" ] \
      || [ ! -e "/opt/jetty9/lib/ext/log4j-1.2.17.jar" ] \
      || [ ! -e "${_JETTY_CTRL}" ] \
      || [ ! -e "${_SOLR_CTRL}" ]; then
      _msg "INFO: Upgrading MultiCore Apache Solr ${_R_SOLR} with Jetty ${_R_JETTY}..."
      cd /var/opt
      rm -rf jetty-distribution-*
      pkill -9 -f '^[^ ]*java[0-9]* .*jetty9'
      mv -f /opt/jetty9 ${_vBs}/jetty9-${_xSrl}-${_X_VERSION}-${_NOW}
      _get_dev_arch "jetty-distribution-${_JETTY_9_VRN}.tar.gz"
      mv /var/opt/jetty-distribution-${_JETTY_9_VRN} /opt/jetty9
      echo ${_JETTY_9_VRN} > ${_JETTY_CTRL}
      if [ -e "/opt/jetty9/start.d/http.ini" ]; then
        sed -i "s/8080/8099/g" /opt/jetty9/start.d/http.ini &> /dev/null
        touch /opt/jetty9/start.d/.fixed.http.ini.txt &> /dev/null
      fi
      if [ -e "/opt/jetty9/start.ini" ]; then
        sed -i "s/8080/8099/g" /opt/jetty9/start.ini &> /dev/null
        touch /opt/jetty9/.fixed.start.ini.txt &> /dev/null
      fi
      sed -i "s/8080/8099/g" /opt/jetty9/bin/jetty.sh &> /dev/null
      _get_dev_arch "solr-${_SOLR_4_VRN}.tgz" "keep"
      cp -af /var/opt/solr-${_SOLR_4_VRN}/dist/solr-${_SOLR_4_VRN}.war \
        /opt/jetty9/webapps/solr.war
      rm -rf /opt/jetty9/solr
      cd /opt/jetty9/lib/
      rm -f tika-app*
      _TIKA_V="1.8 1.9 1.10 1.11 1.12 1.13 1.20"
      for e in ${_TIKA_V}; do
        wget ${_wgetGet} ${_urlDev}/tika-app-${e}.jar
        [ "$(head -c 2 tika-app-${e}.jar 2> /dev/null)" = "PK" ] || rm -f tika-app-${e}.jar
        if declare -F _boa_sign_dl > /dev/null; then
          _boa_sign_dl "${_urlDev}/tika-app-${e}.jar" "tika-app-${e}.jar"
        fi
      done
      cd /var/opt
      _get_dev_arch "slf4j-${_SLF4J_VRN}.tar.gz"
      _slf4jPth="/var/opt/slf4j-${_SLF4J_VRN}"
      rm -rf /opt/jetty9/lib/ext/*
      cp -af ${_slf4jPth}/jcl-over-slf4j*.jar /opt/jetty9/lib/ext/
      cp -af ${_slf4jPth}/jul-to-slf4j*.jar   /opt/jetty9/lib/ext/
      cp -af ${_slf4jPth}/slf4j-api*.jar      /opt/jetty9/lib/ext/
      cp -af ${_slf4jPth}/slf4j-log4j12*.jar  /opt/jetty9/lib/ext/
      _get_dev_arch "log4j-${_LOGJ4_VRN}.tar.gz"
      cp -af /var/opt/log4j-${_LOGJ4_VRN}/*.jar /opt/jetty9/lib/ext/
      rm -f /opt/jetty9/lib/ext/*sources.jar
      chown -R jetty9:jetty9 /opt/jetty9
      _solr_svc_denied jetty9 || _mrun "service jetty9 start"
      echo ${_SOLR_4_VRN} > ${_SOLR_CTRL}
      _msg "INFO: MultiCore Apache Solr ${_R_SOLR} with Jetty ${_R_JETTY} upgrade completed"
    fi
  fi
}

_if_install_upgrade_solr() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_install_upgrade_solr"
  fi
  _if_to_do_fix
  _if_hosted_sys

  if [ "${_OS_CODE}" != "excalibur" ]; then
    if [[ "${_XTRAS_LIST}" =~ "SR4" ]] \
      || [ -e "/opt/solr4/solr.xml" ] \
      || [ "${_hostedSys}" = "YES" ]; then
      if [ -e "/usr/bin/java11" ]; then
        _if_solr_four
      fi
    fi
    if [[ "${_XTRAS_LIST}" =~ "SR7" ]] \
      || [ -e "/var/solr7/logs/solr.log" ] \
      || [ "${_hostedSys}" = "YES" ]; then
      if [ -e "/usr/bin/java11" ]; then
        _if_solr_seven
      fi
    fi
  fi
  if [[ "${_XTRAS_LIST}" =~ "SR9" ]] \
    || [ ! -e "/var/solr9/logs/solr.log" ] \
    || [ "${_hostedSys}" = "YES" ]; then
    if [ -e "/usr/bin/java17" ] \
      || [ -e "/usr/bin/java21" ]; then
      _if_solr_nine
    fi
  fi
}
