#
# Fix php.ini files to remove ionCube
_fix_php_ini_ioncube() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_ini_ioncube $1"
  fi
  if [ -e "${_THIS_FILE}" ]; then
    if [ "${_PHP_IONCUBE}" = "NO" ]; then
      _IONCUBE_INI_TEST=$(grep "ioncube_loader" ${_THIS_FILE} 2>&1)
      if [[ "${_IONCUBE_INI_TEST}" =~ "ioncube_loader" ]]; then
        sed -i "s/.*ioncube_loader.*//g" ${_THIS_FILE} &> /dev/null
        wait
      fi
    elif [ "${_PHP_IONCUBE}" = "YES" ]; then
      # A template carries its loader line commented while ionCube ships no
      # loader for that PHP; it is enabled once the loader is there.
      local _ionSo
      _ionSo=$(sed -n 's/^;zend_extension="\(\/usr\/local\/ioncube\/ioncube_loader_lin_[0-9.]*\.so\)"[[:space:]]*$/\1/p' \
        ${_THIS_FILE} 2> /dev/null | head -n 1)
      if [ -n "${_ionSo}" ] && [ -e "${_ionSo}" ]; then
        sed -i "s/^;\(zend_extension=\"\/usr\/local\/ioncube\/ioncube_loader_lin_[0-9.]*\.so\"\)/\1/" \
          ${_THIS_FILE} &> /dev/null
        wait
      fi
    fi
  fi
}

#
# Fix php.ini files to remove jsmin.so
_remove_php_ini_jsmin() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _remove_php_ini_jsmin $1"
  fi
  if [ -e "${_THIS_FILE}" ]; then
    _JSMIN_INI_TEST=$(grep "^extension=jsmin.so" ${_THIS_FILE} 2>&1)
    if [[ "${_JSMIN_INI_TEST}" =~ "extension=jsmin.so" ]]; then
      sed -i "s/.*jsmin.*//g" ${_THIS_FILE} &> /dev/null
      wait
    fi
  fi
}

#
# Fix php.ini files to remove suhosin.so
_remove_php_ini_suhosin() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _remove_php_ini_suhosin $1"
  fi
  if [ -e "${_THIS_FILE}" ]; then
    _SUHOSIN_INI_TEST=$(grep "^extension=suhosin.so" ${_THIS_FILE} 2>&1)
    if [[ "${_SUHOSIN_INI_TEST}" =~ "extension=suhosin.so" ]]; then
      sed -i "s/.*suhosin.*//g" ${_THIS_FILE} &> /dev/null
      wait
    fi
  fi
}

#
# Fix php.ini files to add mailparse.so
_fix_php_ini_mailparse() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_ini_mailparse $1"
  fi
  if [ -e "${_THIS_FILE}" ]; then
    _MAILPARSE_INI_TEST=$(grep "^extension=mailparse.so" ${_THIS_FILE} 2>&1)
    if [[ "${_MAILPARSE_INI_TEST}" =~ "extension=mailparse.so" ]]; then
      _DO_NOTHING=YES
    else
      echo "extension=mailparse.so" >> ${_THIS_FILE}
    fi
  fi
}

#
# Fix php.ini files to add yaml.so
_fix_php_ini_yaml() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_ini_yaml $1"
  fi
  if [ -e "${_THIS_FILE}" ]; then
    _YAML_INI_TEST=$(grep "^extension=yaml.so" ${_THIS_FILE} 2>&1)
    if [[ "${_YAML_INI_TEST}" =~ "extension=yaml.so" ]]; then
      _DO_NOTHING=YES
    else
      echo "extension=yaml.so" >> ${_THIS_FILE}
    fi
  fi
}

#
# Fix php.ini files to add jsmin.so
_add_php_ini_jsmin() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _add_php_ini_jsmin $1"
  fi
  if [ -e "${_THIS_FILE}" ]; then
    _JSMIN_INI_TEST=$(grep "^extension=jsmin.so" ${_THIS_FILE} 2>&1)
    if [[ "${_JSMIN_INI_TEST}" =~ "extension=jsmin.so" ]]; then
      _DO_NOTHING=YES
    else
      echo "extension=jsmin.so" >> ${_THIS_FILE}
    fi
  fi
}

#
# Fix php.ini files to add twig.so
_fix_php_ini_twig() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_ini_twig $1"
  fi
  if [ -e "${_THIS_FILE}" ]; then
    _TWIG_INI_TEST=$(grep "^extension=twig.so" ${_THIS_FILE} 2>&1)
    if [[ "${_TWIG_INI_TEST}" =~ "extension=twig.so" ]]; then
      _DO_NOTHING=YES
    else
      echo "extension=twig.so" >> ${_THIS_FILE}
    fi
  fi
}

#
# Fix php.ini files to add redis.so
_fix_php_ini_redis() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_ini_redis $1"
  fi
  if [ -e "${_THIS_FILE}" ]; then
    _REDIS_INI_TEST=$(grep "^extension=redis.so" ${_THIS_FILE} 2>&1)
    if [[ "${_REDIS_INI_TEST}" =~ "extension=redis.so" ]]; then
      _DO_NOTHING=YES
    else
      echo "extension=redis.so" >> ${_THIS_FILE}
    fi
  fi
}

#
# Fix php.ini files to add mcrypt.so
_fix_php_ini_mcrypt() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_ini_mcrypt $1"
  fi
  if [ -e "${_THIS_FILE}" ]; then
    _MCRYPT_INI_TEST=$(grep "^extension=mcrypt.so" ${_THIS_FILE} 2>&1)
    if [[ "${_MCRYPT_INI_TEST}" =~ "extension=mcrypt.so" ]]; then
      _DO_NOTHING=YES
    else
      echo "extension=mcrypt.so" >> ${_THIS_FILE}
    fi
  fi
}

#
# Fix php.ini files to add imagick.so
_fix_php_ini_imagick() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_ini_imagick $1"
  fi
  if [ -e "${_THIS_FILE}" ]; then
    _MCRYPT_INI_TEST=$(grep "^extension=imagick.so" ${_THIS_FILE} 2>&1)
    if [[ "${_MCRYPT_INI_TEST}" =~ "extension=imagick.so" ]]; then
      _DO_NOTHING=YES
    else
      echo "extension=imagick.so" >> ${_THIS_FILE}
    fi
  fi
}

#
# Fix php.ini files to remove mcrypt.so
_remove_php_ini_mcrypt() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _remove_php_ini_mcrypt $1"
  fi
  if [ -e "${_THIS_FILE}" ]; then
    _JSMIN_INI_TEST=$(grep "^extension=mcrypt.so" ${_THIS_FILE} 2>&1)
    if [[ "${_JSMIN_INI_TEST}" =~ "extension=mcrypt.so" ]]; then
      sed -i "s/.*mcrypt.*//g" ${_THIS_FILE} &> /dev/null
      wait
    fi
  fi
}

#
# Fix php.ini files to add apcu.so
_fix_php_ini_apcu() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_ini_apcu $1"
  fi
  if [ -e "${_THIS_FILE}" ]; then
    _APCU_INI_TEST=$(grep "^apc.serializer" ${_THIS_FILE} 2>&1)
    if [[ "${_APCU_INI_TEST}" =~ "apc.serializer" ]]; then
      _DO_NOTHING=YES
    else
      echo " "                  >> ${_THIS_FILE}
      echo "; APCu"             >> ${_THIS_FILE}
      echo "extension=apcu.so"  >> ${_THIS_FILE}
      echo "apc.serializer=igbinary" >> ${_THIS_FILE}
      echo "apc.gc_ttl=300"     >> ${_THIS_FILE}
      echo "apc.shm_segments=1" >> ${_THIS_FILE}
      echo "apc.shm_size=256M"  >> ${_THIS_FILE}
      echo "apc.slam_defense=0" >> ${_THIS_FILE}
      echo "apc.ttl=3600"       >> ${_THIS_FILE}
      echo ";"                  >> ${_THIS_FILE}
    fi
  fi
}

#
# Fix php.ini files to add igbinary.so
_fix_php_ini_igbinary() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_ini_igbinary $1"
  fi
  if [ -e "${_THIS_FILE}" ]; then
    _IGBINARY_INI_TEST=$(grep "^extension=igbinary.so" ${_THIS_FILE} 2>&1)
    if [[ "${_IGBINARY_INI_TEST}" =~ "extension=igbinary.so" ]]; then
      _DO_NOTHING=YES
    else
      echo "extension=igbinary.so" >> ${_THIS_FILE}
    fi
  fi
}

#
# Fix php.ini file to add newrelic.ini
_fix_php_ini_newrelic() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_ini_newrelic $1"
  fi
  _NR_TPL="${_locCnf}/php/newrelic.ini"
  if [ -e "${_THIS_FILE}" ]; then
    _NEWRELIC_INI_TEST_A=$(grep "^extension=newrelic.so" ${_THIS_FILE} 2>&1)
    if [[ "${_NEWRELIC_INI_TEST_A}" =~ "extension=newrelic.so" ]]; then
      _DO_NOTHING=YES
    else
      cat ${_NR_TPL} >> ${_THIS_FILE}
    fi
    _NEWRELIC_INI_TEST_B=$(grep "newrelic.framework.drupal.modules" ${_THIS_FILE} 2>&1)
    if [[ "${_NEWRELIC_INI_TEST_B}" =~ "newrelic.framework.drupal.modules" ]]; then
      _DO_NOTHING=YES
    else
      echo "newrelic.framework.drupal.modules = 1" >> ${_THIS_FILE}
    fi
    # no server-wide licence: pools enable New Relic per instance
    sed -i "s/REPLACE_WITH_REAL_KEY//g" ${_THIS_FILE} &> /dev/null
    wait
    sed -i "s/license_key=//g" ${_THIS_FILE} &> /dev/null
    wait
  fi
}

#
# Fix all php.ini files to add newrelic.ini
_fix_php_ini_newrelic_all() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_ini_newrelic_all $1"
  fi
  if [ -e "/etc/newrelic/newrelic.cfg" ]; then
    if [ -z "${_NEWRELIC_KEY}" ]; then
      _NEWRELIC_KEY=$(grep license_key /etc/newrelic/newrelic.cfg 2>/dev/null | tr -d '\n')
    fi
    _PHP_V="86 85 84 83 82 81 80 74 73 72"
    for e in ${_PHP_V}; do
      # no ini line for an agent build that does not exist (8.6 for now)
      if [ "${e}" = "86" ] \
        && [ ! -e "/opt/php86/lib/php/extensions/no-debug-non-zts-${_PHP86_API}/newrelic.so" ]; then
        continue
      fi
      _THIS_FILE=/opt/php${e}/etc/php${e}.ini
      _fix_php_ini_newrelic ${e}
      _THIS_FILE=/opt/php${e}/lib/php.ini
      _fix_php_ini_newrelic ${e}
    done
  fi
}

#
# True when PHP $1's FPM ini loads New Relic (its extension line).
_php_newrelic_in_ini() {
  [ -f "/opt/php$1/etc/php$1.ini" ] \
    && grep -q "^extension=newrelic\.so[[:space:]]*$" "/opt/php$1/etc/php$1.ini"
}

#
# The pool templates keep New Relic off with newrelic.* lines, and an ini that
# loads New Relic enables it for every pool. A PHP whose ini does not load it
# has no such settings: each line fails in every new worker, and the master
# logs each failure, so there the lines go from every pool. Where it does, a
# pool left without them (the ltd worker removes them while its version does
# not load New Relic) gets the off lines back before this pass reloads FPM;
# the ltd worker then sets an account's own key. Runs after the ini fixes,
# which decide what each version loads.
_php_pool_newrelic_fix() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_pool_newrelic_fix"
  fi
  local e _pf
  for e in 86 85 84 83 82 81 80 74 73 72 71 70 56; do
    for _pf in /opt/php${e}/etc/pool.d/*.conf; do
      [ -f "${_pf}" ] && [ ! -L "${_pf}" ] || continue
      if ! _php_newrelic_in_ini "${e}"; then
        sed -i "/^php_admin_value\[newrelic\./d" "${_pf}" &> /dev/null
        wait
      elif ! grep -q "^php_admin_value\[newrelic.enabled\]" "${_pf}"; then
        sed -i "/^php_admin_value\[newrelic\./d" "${_pf}" &> /dev/null
        wait
        echo "php_admin_value[newrelic.license] = \"\"" >> "${_pf}"
        echo "php_admin_value[newrelic.enabled] = \"false\"" >> "${_pf}"
      fi
    done
  done
}

#
# Every Verify, Migrate, Clone or Delete of a site rewrites its platform's
# sites/sites.php and the site's settings.php, and PHP-FPM re-checks a
# cached script only every opcache.revalidate_freq seconds: a request in
# that window reads the old copies, so a new alias falls through to
# sites/default and Drupal answers with its installer, then refuses the
# name as an untrusted host. Those files stay out of the opcache (a compile
# costs a fraction of a millisecond); a double star crosses directories,
# so one line covers a platform at any depth.
#
# Grav's saved file lists (cache/compiled/<type>/filelist-*.php) stay out
# too. A list carries the checksum Grav judges its compiled settings and
# translations by, and Grav trusts it unchecked for two seconds after the
# file's own time. opcache.restrict_api refuses a hosted site the call that
# drops a rewritten file from the opcache, so after a change the old list,
# under the new file's time, kept vouching for the old compiled settings,
# also still cached: most requests got those for up to a minute. Read from
# disk, the new list refuses them. The compiled files themselves stay in
# the opcache.
_fix_php_opcache_blacklist_file() {
  local _f="/opt/etc/fpm/opcache-blacklist.txt" _want
  _want="/data/disk/**/sites/sites.php"$'\n'"/data/disk/**/sites/*/settings.php"
  _want="${_want}"$'\n'"/var/aegir/**/sites/sites.php"$'\n'"/var/aegir/**/sites/*/settings.php"
  _want="${_want}"$'\n'"/data/disk/**/cache/compiled/*/filelist-*.php"
  mkdir -p /opt/etc/fpm
  if [ "$(cat "${_f}" 2> /dev/null)" != "${_want}" ]; then
    printf '%s\n' "${_want}" > "${_f}.new" \
      && chmod 644 "${_f}.new" \
      && mv -f "${_f}.new" "${_f}"
  fi
}

#
# Fix FMP php.ini file to add opcache configuration
_fix_php_ini_opcache() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_ini_opcache ${1}"
  fi
  if [ -e "${_THIS_FILE}" ]; then
    if grep -q "Zend OPcache" -- "${_THIS_FILE}"; then
      _DO_NOTHING=YES
    else
      {
        echo
        echo "; Zend OPcache"
        if [ "${1}" -lt 85 ]; then
          echo "zend_extension=\"${_OPCACHE_SO}\""
        fi
        echo "opcache.enable=1"
        echo "opcache.memory_consumption=181"
        echo "opcache.revalidate_freq=60"
        echo "opcache.dups_fix=1"
        echo "opcache.file_update_protection=8"
        echo "opcache.huge_code_pages=0"
        case "${1}" in
          80|74|73|72|71|70|56)
            echo "opcache.interned_strings_buffer=32"
            ;;
          81|82|83|84|85|86)
            echo "opcache.interned_strings_buffer=128"
            ;;
          *)
            echo "opcache.interned_strings_buffer=128"
            if [ "${_DEBUG_MODE}" = "YES" ]; then
              _msg "WARN: Unknown PHP version '${1}', using default buffer=128"
            fi
            ;;
        esac
        echo "opcache.jit=disable"
        echo "opcache.lockfile_path=/var/tmp/fpm"
        echo "opcache.max_accelerated_files=200000"
        echo "opcache.restrict_api=/var/www"
        echo "opcache.revalidate_path=1"
        echo "opcache.save_comments=1"
        echo "opcache.use_cwd=1"
        echo "opcache.validate_permission=1"
        echo "opcache.validate_root=1"
        echo "opcache.validate_timestamps=1"
        echo ";"
      } >> "${_THIS_FILE}"
    fi
    # Its own guard: an ini that already carries the block skips the one
    # above. A blacklist the operator named is left as it is.
    if grep -q "Zend OPcache" -- "${_THIS_FILE}" \
      && ! grep -q "^opcache.blacklist_filename" -- "${_THIS_FILE}"; then
      echo "opcache.blacklist_filename=/opt/etc/fpm/opcache-blacklist.txt" >> "${_THIS_FILE}"
    fi
  fi
}

#
# Fix all FMP php.ini files to add Zend OPcache
_fix_php_ini_opcache_all() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_ini_opcache_all"
  fi
  _fix_php_opcache_blacklist_file
  _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
  if [ "${_DB_SERIES}" = "5.7" ]; then
    _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
  fi
  for e in ${_PHP_V}; do
    _P_API=
    case "${e}" in
      86) _P_API="${_PHP86_API}" ;;
      85) _P_API="${_PHP85_API}" ;;
      84) _P_API="${_PHP84_API}" ;;
      83) _P_API="${_PHP83_API}" ;;
      82) _P_API="${_PHP82_API}" ;;
      81) _P_API="${_PHP81_API}" ;;
      80) _P_API="${_PHP80_API}" ;;
      74) _P_API="${_PHP74_API}" ;;
      73) _P_API="${_PHP73_API}" ;;
      72) _P_API="${_PHP72_API}" ;;
      71) _P_API="${_PHP71_API}" ;;
      70) _P_API="${_PHP70_API}" ;;
      56) _P_API="${_PHP56_API}" ;;
      *)  _msg "WARN: Unknown PHP API version for PHP ${e}"
      ;;
    esac
    _THIS_FILE=/opt/php${e}/etc/php${e}.ini
    _OPCACHE_LP="/opt/php${e}/lib/php/extensions/no-debug-non-zts"
    _OPCACHE_SO="${_OPCACHE_LP}-${_P_API}/opcache.so"
    _fix_php_ini_opcache ${e}
  done
}

#
# Fix php.ini file to add php_tet.so
_fix_php_ini_tet() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_ini_tet $1"
  fi
  if [ -e "${_THIS_FILE}" ]; then
    _TET_INI_TEST=$(grep "^extension=php_tet.so" ${_THIS_FILE} 2>&1)
    if [[ "${_TET_INI_TEST}" =~ "extension=php_tet.so" ]]; then
      _DO_NOTHING=YES
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "PROC: php_tet.so already present in ${_THIS_FILE}"
      fi
    else
      echo "extension=php_tet.so" >> ${_THIS_FILE}
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "PROC: Just added php_tet.so to ${_THIS_FILE}"
      fi
    fi
  fi
}

#
# One NOTE line per pass for each thing PHP 8.6 is left without.
_php86_note_once() {
  case " ${_PHP86_EXT_NOTED} " in
    *" $1 "*) return 0 ;;
  esac
  _PHP86_EXT_NOTED="${_PHP86_EXT_NOTED} $1"
  _msg "NOTE: $2"
}

#
# PHP 8.6 is the newest version, and some extensions do not build against
# it yet: their extension= line is commented out, or every PHP start logs a
# load warning. Each pass copies the ini again and runs the fixers first, so
# an extension that builds later is loaded again with no step of its own.
# One that builds but does not load is left out the same way.
_php_ini_drop_unbuilt_ext() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_ini_drop_unbuilt_ext ${_THIS_FILE}"
  fi
  local _dir _so _out _bad _try _cut
  [ -e "${_THIS_FILE}" ] || return 0
  _dir=$(sed -n 's/^extension_dir *= *"\([^"]*\)".*/\1/p' "${_THIS_FILE}" | head -n 1)
  # no extension dir at all is the case where every shared module was left
  # out (make install creates it only for one): every line goes then
  [ -n "${_dir}" ] || return 0
  for _so in $(sed -n 's/^extension=\([a-z0-9_]*\)\.so[[:space:]]*$/\1/p' "${_THIS_FILE}"); do
    if [ ! -e "${_dir%/}/${_so}.so" ]; then
      sed -i "s/^extension=${_so}\.so[[:space:]]*$/;extension=${_so}.so/" "${_THIS_FILE}"
    fi
  done
  [ -x "/opt/php86/bin/php" ] || return 0
  # PHP names each module it could not load; its own words (paths, linker
  # errors) stay out of the log. A module whose dependency is left out is
  # reported on the next try, hence the loop. Every symbol is bound at load
  # (LD_BIND_NOW): a module that needs a name this PHP removed loads lazily
  # and kills the worker at its first call, so here it fails and is left out.
  for _try in 1 2 3; do
    _out=$(LD_BIND_NOW=1 /opt/php86/bin/php -c "${_THIS_FILE}" -d log_errors=0 \
      -d error_log=/dev/null -d display_errors=1 \
      -d display_startup_errors=1 -r '' 2>&1)
    _bad=$(echo "${_out}" | sed -n \
      -e "s/.*Unable to load dynamic library '\([a-z0-9_]*\)\(\.so\)\{0,1\}'.*/\1/p" \
      -e "s/.*Invalid library (maybe not a PHP library) '\([a-z0-9_]*\)\(\.so\)\{0,1\}'.*/\1/p" \
      -e 's/.*Cannot load module "\([a-z0-9_]*\)".*/\1/p' \
      -e 's/.*PHP Startup: \([a-z0-9_]*\): Unable to initialize module.*/\1/p' \
      | sort -u)
    _cut=NO
    for _so in ${_bad}; do
      if grep -q "^extension=${_so}\.so[[:space:]]*$" "${_THIS_FILE}"; then
        sed -i "s/^extension=${_so}\.so[[:space:]]*$/;extension=${_so}.so/" "${_THIS_FILE}"
        _php86_note_once "load-${_so}" \
          "${_so} does not load in PHP ${_PHP86_VRN}, not enabled for it"
        _cut=YES
      fi
    done
    [ "${_cut}" = "YES" ] || break
  done
}

#
# Fix all php.ini files to add php_tet.so
_fix_php_ini_tet_all() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_ini_tet_all"
  fi
  if [ "${_PHP_TET}" = "YES" ] || [[ "${_XTRAS_LIST}" =~ "TET" ]]; then
    _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
    for e in ${_PHP_V}; do
      _P_API=
      case "${e}" in
        86) _P_API="${_PHP86_API}" ;;
        85) _P_API="${_PHP85_API}" ;;
        84) _P_API="${_PHP84_API}" ;;
        83) _P_API="${_PHP83_API}" ;;
        82) _P_API="${_PHP82_API}" ;;
        81) _P_API="${_PHP81_API}" ;;
        80) _P_API="${_PHP80_API}" ;;
        74) _P_API="${_PHP74_API}" ;;
        73) _P_API="${_PHP73_API}" ;;
        72) _P_API="${_PHP72_API}" ;;
        71) _P_API="${_PHP71_API}" ;;
        70) _P_API="${_PHP70_API}" ;;
        56) _P_API="${_PHP56_API}" ;;
        *)  _msg "WARN: Unknown PHP API version for PHP ${e}"
        ;;
      esac
      _TET_BASE="/opt/php${e}/lib/php/extensions/no-debug-non-zts"
      _TET_SO="${_TET_BASE}-${_P_API}/php_tet.so"
      # only an installed version: /var/opt is emptied every pass, so a
      # fetch for a version that is not there repeats on every pass
      if [ ! -e "${_TET_SO}" ] && [ -e "${_TET_BASE}-${_P_API}" ]; then
        # TET 6.0 binds PHP 8.1 to 8.5, 5.3 binds 7.3, 7.4 and 8.0, 5.2 the
        # older ones; a version none of them binds gets one NOTE per pass
        case "${e}" in
          86|85|84|83|82|81) _TET_VRN="6.0-Linux-x64-Perl-PHP-Python-Ruby" ;;
          80|74|73) _TET_VRN="5.3-Linux-x64-Perl-PHP-Python-Ruby" ;;
          *) _TET_VRN="5.2-Linux-x86_64-Perl-PHP-Python-Ruby" ;;
        esac
        if [ ! -e "/var/opt/TET-${_TET_VRN}/bind/php" ]; then
          mkdir -p  /var/opt
          cd /var/opt
          _get_dev_src "TET-${_TET_VRN}.tar.gz"
        fi
        if [ -e "/var/opt/TET-${_TET_VRN}/bind/php/php-${e}0-nts" ]; then
          cd /var/opt/TET-${_TET_VRN}/bind/php/php-${e}0-nts/
          cp -a php_tet.so ${_TET_SO}
        elif [ "${e}" = 86 ]; then
          _php86_note_once tet \
            "TET ${_TET_VRN%%-*} has no PHP 8.6 binding, not enabled for PHP ${_PHP86_VRN}"
        else
          _php86_note_once "tet-${e}" \
            "TET ${_TET_VRN%%-*} has no PHP ${e:0:1}.${e:1} binding, not enabled for it"
        fi
      fi
      if [ -e "${_TET_SO}" ]; then
        _THIS_FILE=/opt/php${e}/etc/php${e}.ini
        _fix_php_ini_tet ${e}
        _THIS_FILE=/opt/php${e}/lib/php.ini
        _fix_php_ini_tet ${e}
      fi
    done
  fi
}

#
# Fix php.ini file to add geos.so
_fix_php_ini_geos() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_ini_geos $1"
  fi
  if [ -e "${_THIS_FILE}" ]; then
    _GEOS_INI_TEST=$(grep "^extension=geos.so" ${_THIS_FILE} 2>&1)
    if [[ "${_GEOS_INI_TEST}" =~ "extension=geos.so" ]]; then
      _DO_NOTHING=YES
    else
      echo "extension=geos.so" >> ${_THIS_FILE}
    fi
  fi
}

#
# Fix all php.ini files to add geos.so
_fix_php_ini_geos_all() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_ini_geos_all"
  fi
  _PHP_G="70 71 72 73 74 80 81 82 83 84 85 86"
  for e in ${_PHP_G}; do
    _THIS_FILE=/opt/php${e}/etc/php${e}.ini
    _fix_php_ini_geos ${e}
    _THIS_FILE=/opt/php${e}/lib/php.ini
    _fix_php_ini_geos ${e}
  done
}

#
# Fix php.ini file to add mongo.so
_fix_php_ini_mongo() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_ini_mongo $1"
  fi
  if [ -e "${_THIS_FILE}" ]; then
    _MONGO_INI_TEST=$(grep "^extension=mongo.so" ${_THIS_FILE} 2>&1)
    if [[ "${_MONGO_INI_TEST}" =~ "extension=mongo.so" ]]; then
      _DO_NOTHING=YES
    else
      echo "extension=mongo.so" >> ${_THIS_FILE}
    fi
  fi
}

#
# Fix php.ini file to add mongodb.so
_fix_php_ini_mongodb() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_ini_mongodb $1"
  fi
  if [ -e "${_THIS_FILE}" ]; then
    _MONGODB_INI_TEST=$(grep "^extension=mongodb.so" ${_THIS_FILE} 2>&1)
    if [[ "${_MONGODB_INI_TEST}" =~ "extension=mongodb.so" ]]; then
      _DO_NOTHING=YES
    else
      echo "extension=mongodb.so" >> ${_THIS_FILE}
    fi
  fi
}

#
# Fix all php.ini files to add mongo.so or mongodb.so
_fix_php_ini_mongo_all() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_php_ini_mongo_all"
  fi
  if [ "${_PHP_MONGODB}" = "YES" ] || [[ "${_XTRAS_LIST}" =~ "MNG" ]]; then
    _PHP_V="56"
    for e in ${_PHP_V}; do
      _THIS_FILE=/opt/php${e}/etc/php${e}.ini
      _fix_php_ini_mongo ${e}
      _THIS_FILE=/opt/php${e}/lib/php.ini
      _fix_php_ini_mongo ${e}
    done
    _PHP_V="72 71 70"
    for e in ${_PHP_V}; do
      _THIS_FILE=/opt/php${e}/etc/php${e}.ini
      _fix_php_ini_mongodb ${e}
      _THIS_FILE=/opt/php${e}/lib/php.ini
      _fix_php_ini_mongodb ${e}
    done
  fi
}

#
# Apply PHP CLI INI fixes.
_apply_php_cli_ini_fixes() {
  local e="${1}"

  _fix_php_ini_igbinary "${e}"
  _fix_php_ini_redis "${e}"

  if [ "${e}" -gt 71 ]; then
    _fix_php_ini_mcrypt "${e}"
  fi

  if [ "${e}" = 56 ]; then
    _fix_php_ini_mailparse "${e}"
    _fix_php_ini_twig "${e}"
  fi

  case "${e}" in
    80|81|82|83|84|85|86)
      _remove_php_ini_jsmin "${e}"
      ;;
    *)
      _add_php_ini_jsmin "${e}"
      ;;
  esac

#   case "${e}" in
#     84|85)
#       _remove_php_ini_mcrypt "${e}"
#       ;;
#   esac

  _fix_php_ini_ioncube "${e}"
  _remove_php_ini_suhosin "${e}"
  _fix_php_ini_yaml "${e}"
  _fix_php_ini_imagick "${e}"
}

#
# Apply PHP FPM INI fixes.
_apply_php_fpm_ini_fixes() {
  local e="${1}"

  if [ "${e}" -gt 56 ]; then
    _fix_php_ini_apcu "${e}"
  fi

  _fix_php_ini_igbinary "${e}"
  _fix_php_ini_redis "${e}"

  if [ "${e}" -gt 71 ]; then
    _fix_php_ini_mcrypt "${e}"
  fi

  if [ "${e}" = 56 ]; then
    _fix_php_ini_mailparse "${e}"
    _fix_php_ini_twig "${e}"
  fi

  case "${e}" in
    80|81|82|83|84|85|86)
      _remove_php_ini_jsmin "${e}"
      ;;
    *)
      _add_php_ini_jsmin "${e}"
      ;;
  esac

#   case "${e}" in
#     84|85)
#       _remove_php_ini_mcrypt "${e}"
#       ;;
#   esac

  _fix_php_ini_ioncube "${e}"
  _remove_php_ini_suhosin "${e}"
  _fix_php_ini_yaml "${e}"
  _fix_php_ini_imagick "${e}"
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

_master_web_group_conv() {
  # The master's web group and its phase, "wg-aegir A" or "wg-aegir B", once
  # the master is converted onto it; nothing otherwise: converted and phaseb
  # as _master_web_group reads them, and a wg-aegir an identity outside the
  # master has come to hold too (foreign) while root's record names its
  # current gid at phase A or B, read as root (_web_group_conv's rule for an
  # account). Every root writer of the master's group follows it, so a
  # converted master's paths keep wg-aegir until its free gives the name
  # back. $1, when given, the line _master_web_group printed (no second read).
  local _s="${1:-}" _r="/root/.aegir.web-group.txt" _rg="" _rgid="" _rph="" IFS=$' \t\n'
  [ -n "${_s}" ] || _s=$(_master_web_group)
  case "${_s%% *}" in
    converted) echo "wg-aegir A" ;;
    phaseb) echo "wg-aegir B" ;;
    foreign)
      if [ "$(id -u)" = "0" ] && [ -f "${_r}" ] && [ ! -L "${_r}" ] \
        && [ "$(stat -c %u -- "${_r}" 2> /dev/null)" = "0" ]; then
        read -r _rg _rgid _rph _ < "${_r}" || :
      fi
      if [ "${_rg}" = "wg-aegir" ] && [ "${_rgid}" = "gid=$(printf '%s' "${_s}" | cut -d' ' -f2)" ]; then
        case "${_rph}" in
          phase=A) echo "wg-aegir A" ;;
          phase=B) echo "wg-aegir B" ;;
        esac
      fi
      ;;
  esac
  return 0
}
_master_web_group_rb() {
  # "rb" when the master's record says phase B (_master_web_group phaseb,
  # or foreign while the record names wg-aegir's current gid: the
  # _master_web_group_conv rule) and carries the fourth field rb=1 (a
  # rollback of its phase B cut short), empty otherwise: the master pool
  # line group = wwwNN is then left out, whatever W says.
  local _s _rg="" _rgid="" _rph="" _rtk="" IFS=$' \t\n'
  _s=$(_master_web_group)
  case "${_s%% *}" in
    phaseb|foreign) ;;
    *) return 0 ;;
  esac
  if [ -f /root/.aegir.web-group.txt ] && [ ! -L /root/.aegir.web-group.txt ] \
    && [ "$(stat -c %u -- /root/.aegir.web-group.txt 2> /dev/null)" = "0" ]; then
    read -r _rg _rgid _rph _rtk _ < /root/.aegir.web-group.txt || :
  fi
  if [ "${_rg}" = "wg-aegir" ] && [ "${_rgid}" = "gid=$(printf '%s' "${_s}" | cut -d' ' -f2)" ] \
    && [ "${_rph}" = "phase=B" ] && [ "${_rtk}" = "rb=1" ]; then
    echo "rb"
  fi
  return 0
}

#
# Update PHP Config.
_php_conf_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_conf_update"
  fi
  if [ -z "${_THISHTIP}" ]; then
    _LOC_DOM="${_THISHOST}"
    _find_correct_ip
    _THISHTIP="${_LOC_IP}"
  fi
  if [ ! -e "/opt/etc/fpm" ] \
    || [ ! -e "/opt/etc/fpm/fpm-pool-common.conf" ]; then
    mkdir -p /opt/etc/fpm
  fi
  cp -af ${_locCnf}/php/fpm-pool-common.conf /opt/etc/fpm/fpm-pool-common.conf
  cp -af ${_locCnf}/php/fpm-pool-common-legacy.conf /opt/etc/fpm/fpm-pool-common-legacy.conf
  cp -af ${_locCnf}/php/fpm-pool-common-modern.conf /opt/etc/fpm/fpm-pool-common-modern.conf
  sed -i "s/127.0.0.1/127.0.0.1,${_THISHTIP}/g" /opt/etc/fpm/fpm-pool-commo*.conf
  wait
  # Only nginx (the sockets' owner, www-data) and root speak FastCGI to a
  # pool: with the group bits every member of www-data -- every account's
  # users and every pool's workers -- could send requests to any other
  # account's pool and to the master pools.
  sed -i "s/mode =.*/mode = 0600/g" /opt/etc/fpm/fpm-pool-commo*.conf
  wait
  # A reload keeps a running master's sockets as they were bound: the
  # live ones take the new mode here (/run is root's; a link is skipped).
  for _fpmSock in /run/*.fpm.socket; do
    if [ -S "${_fpmSock}" ] && [ ! -L "${_fpmSock}" ]; then
      chmod 0600 "${_fpmSock}"
    fi
  done
  _PHP_V="85 84 83 82 81 80 74 73 72 71 70 56"
  if [ "${_DB_SERIES}" = "5.7" ]; then
    _PHP_V="85 84 83 82 81 80 74 73 72 71 70 56"
  fi
  # 8.6 is opt-in, outside the default set: its pool user, config
  # and pool exist only on a box that has built it
  if [ -x "/opt/php86/bin/php" ]; then
    _PHP_V="86 ${_PHP_V}"
  fi
  # The master's own web group (wg-aegir): once the master is at phase B
  # (_master_web_group_conv, also while an identity outside it holds the
  # name and root's record names it at B) the master pools run in their
  # per-version group (the listing gives them wg-aegir) and have left
  # www-data. A record of B left by a phase-B rollback that was cut short
  # (rb=1) writes no line, whatever the listings say: the reload below then
  # gives the pools www-data back until the next webconvert aegir has
  # re-checked the master's shares.
  _T_MWGS=$(_master_web_group)
  _T_MWGC=$(_master_web_group_conv "${_T_MWGS}")
  _T_MWRB=$(_master_web_group_rb)
  for e in ${_PHP_V}; do
    if [ ! -e "/var/www/www${e}" ]; then
      # never under a number a removed account identity freed
      _sys_user_add low adduser --system --group --home /var/www/www${e} www${e} &> /dev/null
      # a master whose pools have left www-data keeps a new one out of it
      [ "${_T_MWGC}" = "wg-aegir B" ] || usermod -aG www-data www${e}
    fi
    if [ "${_T_MWGS%% *}" = "held" ] || [ -n "${_T_MWGC}" ]; then
      getent group wg-aegir | cut -d: -f4 | tr ',' '\n' | grep -qxF "www${e}" \
        || usermod -aG wg-aegir "www${e}" &> /dev/null
    fi
    if [ ! -e "/opt/php${e}/etc/php${e}.ini" ] \
      || [ ! -e "/opt/php${e}/etc/pool.d/www${e}.conf" ]; then
      mkdir -p /opt/php${e}/etc/pool.d
      cp -af ${_locCnf}/php/php${e}.ini /opt/php${e}/etc/php${e}.ini
    fi
    cp -af ${_locCnf}/php/fpm${e}-pool-www.conf /opt/php${e}/etc/pool.d/www${e}.conf
    if [ "${_T_MWGC}" = "wg-aegir B" ] && [ "${_T_MWRB}" != "rb" ] \
      && getent group "www${e}" > /dev/null 2>&1; then
      echo "group = www${e}" >> "/opt/php${e}/etc/pool.d/www${e}.conf"
    fi
    # the master's own Valkey login, as valkeyacct writes it: the pool put
    # again from its template keeps it, so the master's sites keep their cache
    if [ -e "/data/conf/valkey/acct/armed" ] && [ -f "/data/conf/valkey/fpm/aegir.conf" ]; then
      echo "include = /data/conf/valkey/fpm/aegir.con[f]" >> "/opt/php${e}/etc/pool.d/www${e}.conf"
    fi
    if [ ! -e "/opt/php${e}/lib/php.ini" ]; then
      mkdir -p /opt/php${e}/lib
      cp -af ${_locCnf}/php/php${e}-cli.ini /opt/php${e}/lib/php.ini
    fi
    cp -af ${_locCnf}/php/php${e}.ini /opt/php${e}/etc/php${e}.ini
    cp -af ${_locCnf}/php/php${e}-cli.ini /opt/php${e}/lib/php.ini
    cp -af ${_locCnf}/php/php${e}-fpm.conf /opt/php${e}/etc/php${e}-fpm.conf
    # Only a build installs the init script, so a fix to it never reached a
    # box until that version was rebuilt. A live one is refreshed here; a
    # parked copy is refreshed on the pass that enables it again. Put by
    # rename: a running service call keeps reading the old file.
    if [ -e "/etc/init.d/php${e}-fpm" ] \
      && [ -x "/opt/php${e}/sbin/php-fpm" ] \
      && [ -s "${_locCnf}/php/php${e}-fpm" ] \
      && ! cmp -s "${_locCnf}/php/php${e}-fpm" "/etc/init.d/php${e}-fpm"; then
      rm -f "/etc/init.d/.php${e}-fpm.new"
      cp -f "${_locCnf}/php/php${e}-fpm" "/etc/init.d/.php${e}-fpm.new" \
        && chmod 755 "/etc/init.d/.php${e}-fpm.new" \
        && mv -f "/etc/init.d/.php${e}-fpm.new" "/etc/init.d/php${e}-fpm"
      rm -f "/etc/init.d/.php${e}-fpm.new"
    fi

    _THIS_FILE="/opt/php${e}/etc/php${e}.ini"
    _apply_php_fpm_ini_fixes "${e}"

    _THIS_FILE="/opt/php${e}/lib/php.ini"
    _apply_php_cli_ini_fixes "${e}"

    if [ -e "/opt/php${e}/etc/php${e}.ini" ]; then
      sed -i "s/^zlib.output_compression.*/zlib.output_compression = Off/g"       /opt/php${e}/etc/php${e}.ini
      wait
      sed -i "s/.*zlib.output_compression_level/;zlib.output_compression_level/g" /opt/php${e}/etc/php${e}.ini
      wait
    fi
    if [ -e "/opt/php${e}/lib/php.ini" ]; then
      sed -i "s/^zlib.output_compression.*/zlib.output_compression = Off/g"       /opt/php${e}/lib/php.ini
      wait
      sed -i "s/.*zlib.output_compression_level/;zlib.output_compression_level/g" /opt/php${e}/lib/php.ini
      wait
    fi
  done
  rm -f /etc/php5/conf.d/{opcache.ini,apc.ini,imagick.ini,memcached.ini}
  rm -f /etc/php5/conf.d/{redis.ini,suhosin.ini,newrelic.ini}
  _fix_php_ini_newrelic_all
  _fix_php_ini_geos_all
  _fix_php_ini_mongo_all
  _fix_php_ini_tet_all
  _fix_php_ini_opcache_all
  if [ -x "/opt/php86/bin/php" ]; then
    _THIS_FILE=/opt/php86/etc/php86.ini
    _php_ini_drop_unbuilt_ext
    _THIS_FILE=/opt/php86/lib/php.ini
    _php_ini_drop_unbuilt_ext
  fi
  _php_pool_newrelic_fix
}

#
# True (and said once per pass) when PHP $1 is 8.6 and the extension release
# $2 is listed in _PHP86_EXT_SKIP: a pinned release not shown to build against
# the pinned PHP 8.6 is not built for it. A new pin is not listed,
# so the next pass tries it. Every other PHP version is never matched.
_php_ext_rc_skip() {
  [ "$1" = 86 ] || return 1
  case " ${_PHP86_EXT_SKIP} " in
    *" $2 "*) ;;
    *) return 1 ;;
  esac
  _php86_note_once "$2" \
    "$3 is not built for PHP ${_T_PHP_VRN:-${_PHP86_VRN}}: not shown to build against it yet"
  return 0
}

#
# The configure word that gives a PHP 8.6 extension build the names PHP 8.6
# removed (INI_STR, INI_BOOL, zval_dtor and the rest, as PHP 8.5 defined them;
# aegir/conf/php/php86-compat.h): UploadProgress and YAML releases still call
# them, and an 8.6 build of either without it loads only until one is called.
# Empty for any other version, and when the header is not in the build tree.
_php86_compat_flag() {
  local _h="${_bldPth}/aegir/conf/php/php86-compat.h"
  if [ "$1" = 86 ] && [ -f "${_h}" ]; then
    echo "CPPFLAGS='-include ${_h}'"
  fi
}

#
# The build marker suffix of the extensions built with that header: their 8.6
# builds made before it are built again once.
_php86_compat_mark() {
  if [ "$1" = 86 ]; then
    echo "-c86"
  fi
}

#
# An 8.6 build of these extensions counts only when it wrote the module: the
# success check asks only whether the .so is there, and a module left from
# before (one built without the header fails at the first call) would be taken
# for the new build and marked done. _php86_compat_ref marks the build's start;
# _php86_compat_fresh is true for any other version, and for 8.6 when the
# module is newer than that mark. A failed build keeps the module there and
# writes no marker, so a later pass builds it again.
_php86_compat_ref() {
  if [ "$1" = 86 ]; then
    touch "${_pthLog}/.php86-compat-build.ref"
  fi
}
_php86_compat_fresh() {
  [ "$1" != 86 ] || [ "$2" -nt "${_pthLog}/.php86-compat-build.ref" ]
}

#
# Check PHP Config.
_php_config_check_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_config_check_update"
  fi
  _php_conf_update
  _boa_ini_tpl_update
}

#
# Tune Web Sever configuration.
_tune_web_server_config() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _tune_web_server_config"
  fi
  # Set _PHP_FPM_WORKERS to AUTO if it is empty
  [ -z "${_PHP_FPM_WORKERS}" ] && _PHP_FPM_WORKERS=AUTO
  # If _PHP_FPM_WORKERS is not AUTO and not empty, then check if it is less than 1
  if [ "${_PHP_FPM_WORKERS}" != "AUTO" ] && [ -n "${_PHP_FPM_WORKERS}" ]; then
    if [ "${_PHP_FPM_WORKERS}" -lt 1 ] 2>/dev/null; then
      _PHP_FPM_WORKERS=AUTO
    fi
  fi
  # If _PHP_FPM_WORKERS is not AUTO, remove non-numeric characters
  [ "${_PHP_FPM_WORKERS}" != "AUTO" ] && _PHP_FPM_WORKERS=${_PHP_FPM_WORKERS//[^0-9]/}
  [ ! -z "${_L_PHP_FPM_WORKERS}" ] && _L_PHP_FPM_WORKERS=${_L_PHP_FPM_WORKERS//[^0-9]/}
  [ ! -z "${_L_PHP_FPM_WORKERS}" ] && _LIM_FPM="${_L_PHP_FPM_WORKERS}"
  if [ "${_LIM_FPM}" -lt 48 ]; then
    _if_hosted_sys
    if [ "${_hostedSys}" = "YES" ]; then
      _LIM_FPM=48
    fi
  fi
  if [ "${_PHP_FPM_WORKERS}" != "AUTO" ]; then
    _PHP_FPM_WORKERS=${_PHP_FPM_WORKERS//[^0-9]/}
    if [ ! -z "${_PHP_FPM_WORKERS}" ] && [ "${_PHP_FPM_WORKERS}" -ge 1 ]; then
      _LIM_FPM="${_PHP_FPM_WORKERS}"
    fi
  fi
  if [ "${_LIM_FPM}" -gt 100 ]; then
    _LIM_FPM=100
  fi
  _CHILD_MAX_FPM=$(( _LIM_FPM * 2 ))
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "TUNE: _PHP_FPM_WORKERS is ${_PHP_FPM_WORKERS}"
    _msg "TUNE: _L_PHP_FPM_WORKERS is ${_L_PHP_FPM_WORKERS}"
    _msg "TUNE: _LIM_FPM is ${_LIM_FPM}"
    _msg "TUNE: _CHILD_MAX_FPM is ${_CHILD_MAX_FPM}"
  fi
  _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
  if [ "${_DB_SERIES}" = "5.7" ]; then
    _PHP_V="86 85 84 83 82 81 80 74 73 72 71 70 56"
  fi
  for e in ${_PHP_V}; do
    if [ ! -z "${_CHILD_MAX_FPM}" ] && [ "${_CHILD_MAX_FPM}" -ge 8 ]; then
      sed -i "s/pm.max_children =.*/pm.max_children = ${_CHILD_MAX_FPM}/g" \
         /opt/php${e}/etc/pool.d/www${e}.conf &> /dev/null
      wait
    else
      sed -i "s/pm.max_children =.*/pm.max_children = 8/g" \
         /opt/php${e}/etc/pool.d/www${e}.conf &> /dev/null
      wait
    fi
  done

  # PHP-FPM INI
  sed -i "s/^default_socket_timeout =.*/default_socket_timeout = 180/g" /opt/php*/etc/php*.ini &> /dev/null
  wait
  sed -i "s/^max_execution_time =.*/max_execution_time = 180/g" /opt/php*/etc/php*.ini         &> /dev/null
  wait
  sed -i "s/^max_input_time =.*/max_input_time = 180/g" /opt/php*/etc/php*.ini                 &> /dev/null
  wait

  # PHP-CLI INI. max_execution_time and max_input_time are fixed at 0 and
  # -1 for the CLI SAPI whatever php.ini says, so they are not set here.
  sed -i "s/^default_socket_timeout =.*/default_socket_timeout = 3600/g" /opt/php*/lib/php.ini &> /dev/null
  wait

  # Valkey config should sync with PHP-CLI
  sed -i "s/^timeout .*/timeout 3600/g" /etc/valkey/valkey.conf                                &> /dev/null
  wait
}

#
# Install IonCube.
_if_install_php_ioncube() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_install_php_ioncube"
  fi
  ###--------------------###
  _X86_64_TEST=$(uname -m)
  if [ "${_X86_64_TEST}" = "x86_64" ]; then
    _SYSTEM_ARCH="x64"
  else
    _SYSTEM_ARCH="x32"
  fi
  if [ "${_PHP_IONCUBE}" = "YES" ] && [ "${_SYSTEM_ARCH}" = "x64" ]; then
    if [ ! -e "${_pthLog}/ioncube-update-${_IONCUBE_VRN}.log" ] \
      || [ ! -e "/usr/local/ioncube" ] \
      || [ "${_FULL_FORCE_REINSTALL}" = "YES" ]; then
      mkdir -p /usr/local/ioncube
      _msg "INFO: Installing IonCube ${_IONCUBE_VRN} for PHP..."
      cd /var/opt
      rm -rf ioncube_loaders*
      _get_dev_arch "ioncube_loaders_lin_x86-64_${_IONCUBE_VRN}.tar.gz"
      rm -f /usr/local/ioncube/*
      cp -af /var/opt/ioncube/* /usr/local/ioncube/ &> /dev/null
      touch ${_pthLog}/ioncube-update-${_IONCUBE_VRN}.log
    fi
  fi
}

#
# True when dpkg records the path, under its own name or its merged-/usr alias.
_dpkg_owns_path() {
  local _alt
  if dpkg -S "$1" &> /dev/null; then
    return 0
  fi
  case "$1" in
    /usr/*) _alt="${1#/usr}" ;;
    *) _alt="/usr$1" ;;
  esac
  dpkg -S "${_alt}" &> /dev/null
}

#
# Move aside the ImageMagick files no package owns: what the retired ImageMagick
# source build (prefix /usr) left behind when BOA went back to the distro
# packages. Imagick's configure prefers them to the distro's files:
# MagickWand-config first, then any .pc file under PKG_CONFIG_PATH, which it
# sets to /lib/pkgconfig itself, and a merged /usr makes that /usr/lib/pkgconfig.
# Imagick then links the old build, which stops loading once an OS upgrade
# removes the libraries it was built against. Its magick command also stands
# where the distro's magick alternative belongs (ImageMagick 7 distros), so
# there it gives way to that link; where the distro has no magick it stays.
# Once per run; what changes after the check, such as a magick alternative an
# OS upgrade adds later in the same run, is handled by the next run.
_magick_orphans_aside() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _magick_orphans_aside"
  fi
  if [ "${_MAGICK_ORPHANS_CHECKED}" = "YES" ]; then
    return 0
  fi
  _MAGICK_ORPHANS_CHECKED=YES
  local _f _dir
  for _f in /usr/bin/MagickWand-config /usr/local/bin/MagickWand-config; do
    if [ -e "${_f}" ] && ! _dpkg_owns_path "${_f}"; then
      mv -f "${_f}" "/var/backups/$(echo "${_f#/}" | tr '/' '-')"
      _msg "INFO: ${_f} belongs to no package, moved to /var/backups"
    fi
  done
  for _f in /usr/bin/magick /usr/bin/magick-script; do
    if { [ -e "${_f}" ] || [ -L "${_f}" ]; } \
      && [[ "$(readlink "${_f}")" != /etc/alternatives/* ]] \
      && update-alternatives --query "${_f##*/}" &> /dev/null \
      && ! _dpkg_owns_path "${_f}"; then
      mv -f "${_f}" "/var/backups/$(echo "${_f#/}" | tr '/' '-')"
      _msg "INFO: ${_f} belongs to no package, moved to /var/backups"
      update-alternatives --auto "${_f##*/}" &> /dev/null
    fi
  done
  for _dir in $(pkg-config --variable pc_path pkg-config 2>/dev/null | tr ':' ' ') /lib/pkgconfig; do
    [ -d "${_dir}" ] || continue
    for _f in "${_dir}"/ImageMagick*.pc "${_dir}"/Magick*.pc; do
      if [ -e "${_f}" ] && ! _dpkg_owns_path "${_f}"; then
        mv -f "${_f}" "/var/backups/$(echo "${_f#/}" | tr '/' '-')"
        _msg "INFO: ${_f} belongs to no package, moved to /var/backups"
      fi
    done
  done
}

#
# True when PHP $1 loads the imagick.so at $2, with no php.ini read.
_imagick_loads() {
  if [ ! -x "/opt/php$1/bin/php" ] || [ ! -e "$2" ]; then
    return 1
  fi
  "/opt/php$1/bin/php" -n -d "extension=$2" \
    -r 'exit(extension_loaded("imagick") ? 0 : 1);' &> /dev/null
}

#
# True when PHP $1 has APCu but its igbinary was built without APCu's headers,
# as on 8.6 while APCu was not built for it: igbinary then never registers its
# serializer, and apc.serializer=igbinary falls back to PHP's own unsaid.
_igbinary_lacks_apcu() {
  [ -x "/opt/php$1/bin/php" ] && [ -e "${_THIS_PHP_EXT_DIR}/apcu.so" ] \
    && [ -e "${_THIS_PHP_EXT_DIR}/igbinary.so" ] || return 1
  "/opt/php$1/bin/php" -n -d "extension=${_THIS_PHP_EXT_DIR}/igbinary.so" -i 2> /dev/null \
    | grep -q "^igbinary APCu serializer ABI => no$"
}

#
# True when PHP $1 itself runs but cannot load its imagick.so.
_imagick_broken() {
  "/opt/php$1/bin/php" -n -r 'exit(0);' &> /dev/null \
    && ! _imagick_loads "$1" "${_THIS_PHP_EXT_DIR}/imagick.so"
}

#
# True when the imagick.so links a MagickWand library no package owns: one
# built against the old source build still loads wherever that build's own
# dependencies remain, and never gets the distro's ImageMagick fixes.
_imagick_links_orphan() {
  local _lib
  _lib=$(ldd "${_THIS_PHP_EXT_DIR}/imagick.so" 2>/dev/null \
    | awk '/libMagickWand/ && $3 ~ /^\// {print $3; exit}')
  if [ -z "${_lib}" ] || [ ! -e "${_lib}" ]; then
    return 1
  fi
  ! _dpkg_owns_path "$(readlink -f "${_lib}")"
}

#
# Build Imagick for PHP $1 against the distro ImageMagick. A build PHP cannot
# load gives way to the imagick.so it replaced, and the run says so.
_php_imagick_build() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_imagick_build $1"
  fi
  local _so="${_THIS_PHP_EXT_DIR}/imagick.so"
  local _prev="/var/backups/php$1-imagick-prev.so"
  # 8.6 runs without Imagick for now: a failed try is a warning,
  # never a failed pass
  local _bad="OOPS"
  [ "$1" = 86 ] && _bad="WARN"
  if [ ! -e "${_pthLog}/libmagickwand-dev-${_IMAGICK_VRN}-rebuild.log" ]; then
    _apt_clean_update
    for _PKG in libmagickwand-dev; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done
    touch ${_pthLog}/libmagickwand-dev-${_IMAGICK_VRN}-rebuild.log
  fi
  _magick_orphans_aside
  rm -f "${_prev}"
  if [ -e "${_so}" ]; then
    cp -af "${_so}" "${_prev}"
  fi
  cd /var/opt
  rm -rf imagick*
  _get_dev_src "imagick-${_IMAGICK_VRN}.tgz"
  cd /var/opt/imagick-${_IMAGICK_VRN}
  _mrun "${_T_PHP_PTH}/phpize"
  _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
  _mrun "make -j $(nproc) --quiet"
  rm -f "${_so}"
  _mrun "make --quiet install"
  ldconfig 2> /dev/null
  if [ ! -e "${_so}" ]; then
    if [ -e "${_prev}" ]; then
      cp -af "${_prev}" "${_so}"
    fi
    _msg "WARN: Installing Imagick for PHP ${_T_PHP_VRN} failed!"
    if _imagick_broken "$1"; then
      _msg "${_bad}: Imagick for PHP ${_T_PHP_VRN} does not load"
    elif _imagick_links_orphan; then
      _msg "${_bad}: Imagick for PHP ${_T_PHP_VRN} links an ImageMagick no package owns"
    fi
  elif _imagick_loads "$1" "${_so}"; then
    touch ${_pthLog}/imagick-${_IMAGICK_VRN}-${_T_PHP_VRN}.log
    if _imagick_links_orphan; then
      _msg "${_bad}: Imagick for PHP ${_T_PHP_VRN} links an ImageMagick no package owns"
    fi
  elif [ -e "${_prev}" ] && _imagick_loads "$1" "${_prev}"; then
    cp -af "${_prev}" "${_so}"
    _msg "${_bad}: Imagick for PHP ${_T_PHP_VRN} does not load, the previous build stays"
  else
    # 8.6: a build it cannot load goes, so its ini line is left out
    if [ "$1" = 86 ]; then
      rm -f "${_so}"
    fi
    _msg "${_bad}: Imagick for PHP ${_T_PHP_VRN} does not load"
  fi
  rm -f "${_prev}"
}

#
# Install PHP extensions.
_install_php_extensions() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _install_php_extensions $1"
  fi
  ###--------------------###
  if [ "$1" = "86" ]; then
    _USE_APCU="${_PHP_APCU_EIGHT_SIX}"
  else
    _USE_APCU="${_PHP_APCU}"
  fi
  if [ "$1" != 56 ] \
    && ! _php_ext_rc_skip "$1" "apcu-${_USE_APCU}" "APCu ${_USE_APCU}"; then
    _msg "INFO: Installing APCu ${_USE_APCU} for PHP ${_T_PHP_VRN}..."
    cd /var/opt
    rm -rf apcu*
    _get_dev_src "apcu-${_USE_APCU}.tgz"
    cd /var/opt/apcu-${_USE_APCU}
    _mrun "${_T_PHP_PTH}/phpize"
    _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
    _mrun "make -j $(nproc) --quiet"
    _mrun "make --quiet install"
    ldconfig 2> /dev/null
    if [ ! -e "${_THIS_PHP_EXT_DIR}/apcu.so" ]; then
      _msg "WARN: Installing APCu for PHP ${_T_PHP_VRN} failed!"
    else
      touch ${_pthLog}/apcu-${_USE_APCU}-${_T_PHP_VRN}.log
    fi
  fi
  ###--------------------###
  if [ "$1" = "56" ]; then
    _USE_IGBINARY="${_PHP_IGBINARY_TWO}"
  elif [ "$1" = "86" ]; then
    _USE_IGBINARY="${_PHP_IGBINARY_EIGHT_SIX}"
  elif [ "$1" = "85" ]; then
    _USE_IGBINARY="${_PHP_IGBINARY_EIGHT_FIVE}"
  else
    _USE_IGBINARY="${_PHP_IGBINARY_THREE}"
  fi
  if ! _php_ext_rc_skip "$1" "igbinary-${_USE_IGBINARY}" "igbinary ${_USE_IGBINARY}"; then
    _msg "INFO: Installing igbinary ${_USE_IGBINARY} for PHP ${_T_PHP_VRN}..."
    cd /var/opt
    rm -rf igbinary*
    if [ "$1" = "85" ] || [ "$1" = "86" ]; then
      _get_dev_src "igbinary-${_USE_IGBINARY}.tar.gz"
    else
      _get_dev_src "igbinary-${_USE_IGBINARY}.tgz"
    fi
    cd /var/opt/igbinary-${_USE_IGBINARY}
    _mrun "${_T_PHP_PTH}/phpize"
    _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
    _mrun "make -j $(nproc) --quiet"
    _mrun "make --quiet install"
    ldconfig 2> /dev/null
    if [ ! -e "${_THIS_PHP_EXT_DIR}/igbinary.so" ]; then
      _msg "WARN: Installing igbinary for PHP ${_T_PHP_VRN} failed!"
    else
      touch ${_pthLog}/igbinary-${_USE_IGBINARY}-${_T_PHP_VRN}.log
    fi
  fi
  ###--------------------###
  _USE_PHPREDIS=
  _PHPREDIS_BUILD=
  if [ "$1" = "56" ]; then
    _USE_PHPREDIS="${_PHPREDIS_FOUR_VRN}"
    _PHPREDIS_BUILD="--enable-redis-igbinary --enable-redis-lzf"
  elif [ "$1" = "70" ] || [ "$1" = "71" ]; then
    _USE_PHPREDIS="${_PHPREDIS_FIVE_VRN}"
    _PHPREDIS_BUILD="--enable-redis-igbinary --enable-redis-lzf"
  elif [ "$1" = "72" ] || [ "$1" = "73" ]; then
    _USE_PHPREDIS="${_PHPREDIS_SIX_LEGACY_VRN}"
    _PHPREDIS_BUILD="--enable-redis-igbinary --enable-redis-lzf"
  elif [ "$1" = "86" ]; then
    _USE_PHPREDIS="${_PHPREDIS_EIGHT_SIX_VRN}"
    _PHPREDIS_BUILD="--enable-redis-igbinary --enable-redis-lzf"
  elif [ "$1" = "85" ]; then
    _USE_PHPREDIS="${_PHPREDIS_SIX_LATEST_VRN}"
    _PHPREDIS_BUILD="--enable-redis-igbinary --enable-redis-lzf"
  else
    _USE_PHPREDIS="${_PHPREDIS_SIX_MODERN_VRN}"
    _PHPREDIS_BUILD="--enable-redis-igbinary --enable-redis-lzf"
  fi
  if ! _php_ext_rc_skip "$1" "phpredis-${_USE_PHPREDIS}" "PhpRedis ${_USE_PHPREDIS}"; then
    _msg "INFO: Installing PhpRedis ${_USE_PHPREDIS} for PHP ${_T_PHP_VRN}..."
    ldconfig 2> /dev/null
    cd /var/opt
    rm -rf phpredis*
    _get_dev_src "phpredis-${_USE_PHPREDIS}.tar.gz"
    cd /var/opt/phpredis
    _mrun "${_T_PHP_PTH}/phpize"
    # the dev package installs the library under /usr/lib, which a split /usr
    # does not reach through /lib: test both, as a merged /usr already does;
    # a source tarball made from the git tree has liblzf/ empty (a submodule),
    # so the build then uses the system liblzf instead of the bundled copy
    if [ -e "/var/opt/phpredis/liblzf/lzf.h" ] \
      && { [ -e "/usr/lib/x86_64-linux-gnu/liblzf.so" ] || [ -e "/lib/x86_64-linux-gnu/liblzf.so" ]; }; then
      :
    elif [ -e "/usr/include/lzf.h" ] \
      && { [ -e "/usr/lib/x86_64-linux-gnu/liblzf.so" ] || [ -e "/lib/x86_64-linux-gnu/liblzf.so" ]; }; then
      _PHPREDIS_BUILD="${_PHPREDIS_BUILD} --with-liblzf=/usr"
    else
      _PHPREDIS_BUILD="--enable-redis-igbinary"
    fi
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: _PHPREDIS_BUILD is ${_PHPREDIS_BUILD}"
    fi
    _mrun "bash ./configure ${_PHPREDIS_BUILD} --with-php-config=${_T_PHP_CFG}"
    _mrun "make -j $(nproc) --quiet"
    _mrun "make --quiet install"
    ldconfig 2> /dev/null
    if [ ! -e "${_THIS_PHP_EXT_DIR}/redis.so" ]; then
      _msg "WARN: Installing PhpRedis for PHP ${_T_PHP_VRN} failed!"
    else
      touch ${_pthLog}/phpredis-update-${_USE_PHPREDIS}-${_T_PHP_VRN}.log
    fi
  fi
  ###--------------------###
  if [ "$1" -gt 71 ] \
    && ! _php_ext_rc_skip "$1" "mcrypt-${_PHP_MCRYPT}" "MCRYPT ${_PHP_MCRYPT}"; then
    _msg "INFO: Installing MCRYPT ${_PHP_MCRYPT} for PHP ${_T_PHP_VRN}..."
    cd /var/opt
    rm -rf mcrypt*
    _get_dev_src "mcrypt-${_PHP_MCRYPT}.tgz"
    cd /var/opt/mcrypt-${_PHP_MCRYPT}
    _mrun "${_T_PHP_PTH}/phpize"
    _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
    _mrun "make -j $(nproc) --quiet"
    _mrun "make --quiet install"
    ldconfig 2> /dev/null
    if [ ! -e "${_THIS_PHP_EXT_DIR}/mcrypt.so" ]; then
      _msg "WARN: Installing MCRYPT for PHP ${_T_PHP_VRN} failed!"
    else
      touch ${_pthLog}/mcrypt-${_PHP_MCRYPT}-${_T_PHP_VRN}.log
    fi
  fi
  ###--------------------###
  if [ "$1" = "56" ]; then
    _msg "INFO: Installing UploadProgress ${_UPROGRESS_LEGACY_VRN} for PHP ${_T_PHP_VRN}..."
    cd /var/opt
    rm -rf uploadprogress*
    _get_dev_src "uploadprogress-${_UPROGRESS_LEGACY_VRN}.tgz"
    cd /var/opt/uploadprogress-${_UPROGRESS_LEGACY_VRN}
    _mrun "${_T_PHP_PTH}/phpize"
    _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
    _mrun "make -j $(nproc) --quiet"
    _mrun "make --quiet install"
    ldconfig 2> /dev/null
    if [ ! -e "${_THIS_PHP_EXT_DIR}/uploadprogress.so" ]; then
      _msg "WARN: Installing UploadProgress for PHP ${_T_PHP_VRN} failed!"
    else
      touch ${_pthLog}/f_uploadprogress-${_UPROGRESS_LEGACY_VRN}-${_T_PHP_VRN}.log
    fi
  elif [ "$1" -gt 71 ]; then
    if ! _php_ext_rc_skip "$1" "uploadprogress-${_UPROGRESS_EIGHT_VRN}" "UploadProgress ${_UPROGRESS_EIGHT_VRN}"; then
      _msg "INFO: Installing UploadProgress ${_UPROGRESS_EIGHT_VRN} for PHP ${_T_PHP_VRN}..."
      cd /var/opt
      rm -rf uploadprogress*
      _get_dev_src "uploadprogress-${_UPROGRESS_EIGHT_VRN}.tgz"
      cd /var/opt/uploadprogress-${_UPROGRESS_EIGHT_VRN}
      _php86_compat_ref "$1"
      _mrun "${_T_PHP_PTH}/phpize"
      _mrun "bash ./configure $(_php86_compat_flag "$1") --with-php-config=${_T_PHP_CFG}"
      _mrun "make -j $(nproc) --quiet"
      _mrun "make --quiet install"
      ldconfig 2> /dev/null
      if [ ! -e "${_THIS_PHP_EXT_DIR}/uploadprogress.so" ] \
        || ! _php86_compat_fresh "$1" "${_THIS_PHP_EXT_DIR}/uploadprogress.so"; then
        _msg "WARN: Installing UploadProgress for PHP ${_T_PHP_VRN} failed!"
      else
        touch ${_pthLog}/f_uploadprogress-${_UPROGRESS_EIGHT_VRN}-${_T_PHP_VRN}$(_php86_compat_mark "$1").log
      fi
    fi
  else
    _msg "INFO: Installing UploadProgress ${_UPROGRESS_SEVEN_VRN} for PHP ${_T_PHP_VRN}..."
    cd /var/opt
    rm -rf uploadprogress*
    _get_dev_src "uploadprogress-${_UPROGRESS_SEVEN_VRN}.tar.gz"
    cd /var/opt/uploadprogress-${_UPROGRESS_SEVEN_VRN}
    _mrun "${_T_PHP_PTH}/phpize"
    _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
    _mrun "make -j $(nproc) --quiet"
    _mrun "make --quiet install"
    ldconfig 2> /dev/null
    if [ ! -e "${_THIS_PHP_EXT_DIR}/uploadprogress.so" ]; then
      _msg "WARN: Installing UploadProgress for PHP ${_T_PHP_VRN} failed!"
    else
      touch ${_pthLog}/f_uploadprogress-${_UPROGRESS_SEVEN_VRN}-${_T_PHP_VRN}.log
    fi
  fi
  ###--------------------###
  if [ "$1" -lt 80 ]; then
    cd /var/opt
    rm -rf pecl-jsmin*
    if [ "$1" = "56" ]; then
      _msg "INFO: Installing JSMin ${_JSMIN_PHP_LEGACY_VRN} for PHP ${_T_PHP_VRN}..."
      _get_dev_src "pecl-jsmin-${_JSMIN_PHP_LEGACY_VRN}.tar.gz"
      cd /var/opt/pecl-jsmin-${_JSMIN_PHP_LEGACY_VRN}
    else
      _msg "INFO: Installing JSMin ${_JSMIN_PHP_MODERN_VRN} for PHP ${_T_PHP_VRN}..."
      _get_dev_src "pecl-jsmin-${_JSMIN_PHP_MODERN_VRN}.tar.gz"
      cd /var/opt/pecl-jsmin-${_JSMIN_PHP_MODERN_VRN}
    fi
    _mrun "${_T_PHP_PTH}/phpize"
    _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
    _mrun "make -j $(nproc) --quiet"
    _mrun "make --quiet install"
    ldconfig 2> /dev/null
    if [ ! -e "${_THIS_PHP_EXT_DIR}/jsmin.so" ]; then
      _msg "WARN: Installing JSMin for PHP ${_T_PHP_VRN} failed!"
    else
      if [ "$1" = "56" ]; then
        touch ${_pthLog}/php-pecl-jsmin-${_JSMIN_PHP_LEGACY_VRN}-${_T_PHP_VRN}.log
      else
        touch ${_pthLog}/php-pecl-jsmin-${_JSMIN_PHP_MODERN_VRN}-${_T_PHP_VRN}.log
      fi
    fi
  fi

  ###--------------------###
  if [ "$1" = "56" ]; then
    _msg "INFO: Installing Twig C ${_TWIGC_VRN} for PHP ${_T_PHP_VRN}..."
    cd /var/opt
    rm -rf twig*
    _get_dev_src "twig-${_TWIGC_VRN}.tar.gz"
    cd /var/opt/twig-${_TWIGC_VRN}/ext/twig
    _mrun "${_T_PHP_PTH}/phpize"
    _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
    _mrun "make -j $(nproc) --quiet"
    _mrun "make --quiet install"
    ldconfig 2> /dev/null
    if [ ! -e "${_THIS_PHP_EXT_DIR}/twig.so" ]; then
      _msg "WARN: Installing Twig C for PHP ${_T_PHP_VRN} failed!"
    else
      touch ${_pthLog}/php-twig-${_TWIGC_VRN}-${_T_PHP_VRN}.log
    fi
  fi
  ###--------------------###
  if [ "$1" != 56 ] \
    && ! _php_ext_rc_skip "$1" "php-geos-${_PHP_GEOS_VRN}" "php-geos ${_PHP_GEOS_VRN}"; then
    if [ ! -e "${_THIS_PHP_EXT_DIR}/geos.so" ] \
      || [ ! -e "${_pthLog}/php-geos-${_PHP_GEOS_VRN}-${_T_PHP_VRN}.log" ]; then
      _msg "INFO: Building php-geos ${_PHP_GEOS_VRN} for PHP ${_T_PHP_VRN} from sources..."
      ###
      ### libgeos-dev is the only system dependency; dpkg status is
      ### authoritative -- a once-per-series marker could go stale and
      ### skip a genuinely missing package.
      ###
      if ! _pkg_installed "libgeos-dev"; then
        _apt_clean_update
        _mrun "${_INSTAPP} libgeos-dev"
      fi
      cd /var/opt
      rm -rf php-geos*
      _get_dev_src "php-geos-${_PHP_GEOS_VRN}.tar.gz"
      cd /var/opt/php-geos
      _mrun "${_T_PHP_PTH}/phpize"
      _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
      _mrun "make -j $(nproc) --quiet"
      _mrun "make --quiet install"
      ldconfig 2> /dev/null
      if [ ! -e "${_THIS_PHP_EXT_DIR}/geos.so" ]; then
        _msg "WARN: Installing Geos for PHP ${_T_PHP_VRN} failed!"
      else
        touch ${_pthLog}/php-geos-${_PHP_GEOS_VRN}-${_T_PHP_VRN}.log
      fi
    fi
  fi
  ###--------------------###
  if [ "${_PHP_MONGODB}" = "YES" ] || [[ "${_XTRAS_LIST}" =~ "MNG" ]]; then
    if [ "$1" = "56" ]; then
      _msg "INFO: Installing MongoDB driver ${_MONGO_VRN} for PHP ${_T_PHP_VRN}..."
      cd /var/opt
      rm -rf mongo*
      _get_dev_src "mongo-${_MONGO_VRN}.tgz"
      cd /var/opt/mongo-${_MONGO_VRN}
      _mrun "${_T_PHP_PTH}/phpize"
      _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
      _mrun "make -j $(nproc) --quiet"
      _mrun "make --quiet install"
      ldconfig 2> /dev/null
      if [ ! -e "${_THIS_PHP_EXT_DIR}/mongo.so" ]; then
        _msg "WARN: Installing MongoDB driver for PHP ${_T_PHP_VRN} failed!"
      else
        touch ${_pthLog}/php-mongo-${_MONGO_VRN}-${_T_PHP_VRN}.log
      fi
    elif ! _php_ext_rc_skip "$1" "mongodb-${_MONGODB_VRN}" "MongoDB driver ${_MONGODB_VRN}"; then
      _msg "INFO: Installing MongoDB driver ${_MONGODB_VRN} for PHP ${_T_PHP_VRN}..."
      cd /var/opt
      rm -rf mongodb*
      _get_dev_src "mongodb-${_MONGODB_VRN}.tgz"
      cd /var/opt/mongodb-${_MONGODB_VRN}
      _mrun "${_T_PHP_PTH}/phpize"
      _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
      _mrun "make -j $(nproc) --quiet"
      _mrun "make --quiet install"
      ldconfig 2> /dev/null
      if [ ! -e "${_THIS_PHP_EXT_DIR}/mongo.so" ]; then
        _msg "WARN: Installing MongoDB driver for PHP ${_T_PHP_VRN} failed!"
      else
        touch ${_pthLog}/php-mongodb-${_MONGODB_VRN}-${_T_PHP_VRN}.log
      fi
    fi
  fi
  ###--------------------###
  if ! _php_ext_rc_skip "$1" "imagick-${_IMAGICK_VRN}" "Imagick ${_IMAGICK_VRN}"; then
    _msg "INFO: Installing Imagick ${_IMAGICK_VRN} for PHP ${_T_PHP_VRN}..."
    _php_imagick_build "$1"
  fi
  ###--------------------###
  if [ "$1" = "56" ]; then
    _msg "INFO: Installing MailParse ${_MAILPARSE_VRN} for PHP ${_T_PHP_VRN}..."
    cd /var/opt
    rm -rf mailparse*
    _get_dev_src "mailparse-${_MAILPARSE_VRN}.tgz"
    cd /var/opt/mailparse-${_MAILPARSE_VRN}
    _mrun "${_T_PHP_PTH}/phpize"
    _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
    _mrun "make -j $(nproc) --quiet"
    _mrun "make --quiet install"
    ldconfig 2> /dev/null
    if [ ! -e "${_THIS_PHP_EXT_DIR}/mailparse.so" ]; then
      _msg "WARN: Installing MailParse for PHP ${_T_PHP_VRN} failed!"
    else
      touch ${_pthLog}/mailparse-${_MAILPARSE_VRN}-${_T_PHP_VRN}.log
    fi
  fi
  ###--------------------###
  if [ ! -e "${_pthLog}/f_libyaml-${_LIB_YAML_VRN}.log" ] \
    || [ -e "/usr/lib/x86_64-linux-gnu/libyaml-0.so.2.0.4" ]; then
    _msg "INFO: Installing LibYAML ${_LIB_YAML_VRN} for PHP ${_T_PHP_VRN}..."
    cd /var/opt
    rm -rf yaml*
    _get_dev_src "yaml-${_LIB_YAML_VRN}.tar.gz"
    cd /var/opt/yaml-${_LIB_YAML_VRN}
    _mrun "sh ./bootstrap"
    _mrun "bash ./configure --prefix=/usr"
    _mrun "make -j $(nproc) --quiet"
    _mrun "make --quiet install"
    ldconfig 2> /dev/null
    touch ${_pthLog}/f_libyaml-${_LIB_YAML_VRN}.log
    rm -f ${_pthLog}/yaml*.log
    rm -f ${_pthLog}/f_yaml*.log
    _X86_64_TEST=$(uname -m)
    if [ "${_X86_64_TEST}" = "x86_64" ]; then
      if [ ! -e "/usr/lib/x86_64-linux-gnu/libyaml-0.so.2.0.9" ] \
        || [ -e "/usr/lib/x86_64-linux-gnu/libyaml-0.so.2.0.4" ]; then
        [ -d "/var/backups/libyaml" ] || mkdir -p /var/backups/libyaml
        mkdir -p /usr/lib/x86_64-linux-gnu
        cp -af /usr/lib/x86_64-linux-gnu/libyaml* /var/backups/libyaml/ &> /dev/null
        if [ -e "/usr/lib/libyaml-0.so.2.0.9" ]; then
          rm -f /usr/lib/x86_64-linux-gnu/libyaml*
          rm -f /usr/lib/libyaml-0.so.2.0.4
        fi
        cp -af /usr/lib/libyaml* /usr/lib/x86_64-linux-gnu/ &> /dev/null
      fi
    fi
  fi
  if ! _php_ext_rc_skip "$1" "yaml-${_YAML_PHP_MODERN_VRN}" "YAML ${_YAML_PHP_MODERN_VRN}"; then
    cd /var/opt
    rm -rf yaml*
    if [ "$1" = "56" ]; then
      _msg "INFO: Installing YAML ${_YAML_PHP_LEGACY_VRN} for PHP ${_T_PHP_VRN}..."
      _get_dev_src "yaml-${_YAML_PHP_LEGACY_VRN}.tgz"
      cd /var/opt/yaml-${_YAML_PHP_LEGACY_VRN}
    elif [ "$1" = "70" ]; then
      _msg "INFO: Installing YAML ${_YAML_PHP_SEVENO_VRN} for PHP ${_T_PHP_VRN}..."
      _get_dev_src "yaml-${_YAML_PHP_SEVENO_VRN}.tgz"
      cd /var/opt/yaml-${_YAML_PHP_SEVENO_VRN}
    else
      _msg "INFO: Installing YAML ${_YAML_PHP_MODERN_VRN} for PHP ${_T_PHP_VRN}..."
      _get_dev_src "yaml-${_YAML_PHP_MODERN_VRN}.tgz"
      cd /var/opt/yaml-${_YAML_PHP_MODERN_VRN}
    fi
    _php86_compat_ref "$1"
    _mrun "${_T_PHP_PTH}/phpize"
    _mrun "bash ./configure $(_php86_compat_flag "$1") --with-php-config=${_T_PHP_CFG}"
    _mrun "make -j $(nproc) --quiet"
    _mrun "make --quiet install"
    ldconfig 2> /dev/null
    if [ ! -e "${_THIS_PHP_EXT_DIR}/yaml.so" ] \
      || ! _php86_compat_fresh "$1" "${_THIS_PHP_EXT_DIR}/yaml.so"; then
      _msg "WARN: Installing YAML for PHP ${_T_PHP_VRN} failed!"
    else
      if [ "$1" = "56" ]; then
        touch ${_pthLog}/f_yaml-${_YAML_PHP_LEGACY_VRN}-${_T_PHP_VRN}.log
      elif [ "$1" = "70" ]; then
        touch ${_pthLog}/f_yaml-${_YAML_PHP_SEVENO_VRN}-${_T_PHP_VRN}.log
      else
        touch ${_pthLog}/f_yaml-${_YAML_PHP_MODERN_VRN}-${_T_PHP_VRN}$(_php86_compat_mark "$1").log
      fi
    fi
  fi
}

#
# Update extensions for PHP built from sources.
_php_extensions_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_extensions_update $1"
  fi
  ###--------------------###
  if [ "$1" = "86" ]; then
    _USE_APCU="${_PHP_APCU_EIGHT_SIX}"
  else
    _USE_APCU="${_PHP_APCU}"
  fi
  if [ "$1" != 56 ] \
    && ! _php_ext_rc_skip "$1" "apcu-${_USE_APCU}" "APCu ${_USE_APCU}"; then
    if [ ! -e "${_THIS_PHP_EXT_DIR}/apcu.so" ] \
      || [ ! -e "${_pthLog}/apcu-${_USE_APCU}-${_T_PHP_VRN}.log" ]; then
      _msg "INFO: Installing APCu ${_USE_APCU} upgrade for PHP ${_T_PHP_VRN}..."
      cd /var/opt
      rm -rf apcu*
      _get_dev_src "apcu-${_USE_APCU}.tgz"
      cd /var/opt/apcu-${_USE_APCU}
      _mrun "${_T_PHP_PTH}/phpize"
      _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
      _mrun "make -j $(nproc) --quiet"
      _mrun "make --quiet install"
      ldconfig 2> /dev/null
      if [ ! -e "${_THIS_PHP_EXT_DIR}/apcu.so" ]; then
        _msg "WARN: Installing APCu for PHP ${_T_PHP_VRN} failed!"
      else
        touch ${_pthLog}/apcu-${_USE_APCU}-${_T_PHP_VRN}.log
      fi
    fi
  fi
  ###--------------------###
  if [ "$1" = "56" ]; then
    _USE_IGBINARY="${_PHP_IGBINARY_TWO}"
  elif [ "$1" = "86" ]; then
    _USE_IGBINARY="${_PHP_IGBINARY_EIGHT_SIX}"
  elif [ "$1" = "85" ]; then
    _USE_IGBINARY="${_PHP_IGBINARY_EIGHT_FIVE}"
  else
    _USE_IGBINARY="${_PHP_IGBINARY_THREE}"
  fi
  if ! _php_ext_rc_skip "$1" "igbinary-${_USE_IGBINARY}" "igbinary ${_USE_IGBINARY}" \
    && { [ ! -e "${_THIS_PHP_EXT_DIR}/igbinary.so" ] \
    || [ ! -e "${_pthLog}/igbinary-${_USE_IGBINARY}-${_T_PHP_VRN}.log" ] \
    || _igbinary_lacks_apcu "$1"; }; then
    _msg "INFO: Installing Igbinary ${_USE_IGBINARY} upgrade for PHP ${_T_PHP_VRN}..."
    cd /var/opt
    rm -rf igbinary*
    if [ "$1" = "85" ] || [ "$1" = "86" ]; then
      _get_dev_src "igbinary-${_USE_IGBINARY}.tar.gz"
    else
      _get_dev_src "igbinary-${_USE_IGBINARY}.tgz"
    fi
    cd /var/opt/igbinary-${_USE_IGBINARY}
    _mrun "${_T_PHP_PTH}/phpize"
    _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
    _mrun "make -j $(nproc) --quiet"
    _mrun "make --quiet install"
    ldconfig 2> /dev/null
    if [ ! -e "${_THIS_PHP_EXT_DIR}/igbinary.so" ]; then
      _msg "WARN: Installing Igbinary for PHP ${_T_PHP_VRN} failed!"
    else
      touch ${_pthLog}/igbinary-${_USE_IGBINARY}-${_T_PHP_VRN}.log
    fi
  fi
  ###--------------------###
  _USE_PHPREDIS=
  _PHPREDIS_BUILD=
  if [ "$1" = "56" ]; then
    _USE_PHPREDIS="${_PHPREDIS_FOUR_VRN}"
    _PHPREDIS_BUILD="--enable-redis-igbinary --enable-redis-lzf"
  elif [ "$1" = "70" ] || [ "$1" = "71" ]; then
    _USE_PHPREDIS="${_PHPREDIS_FIVE_VRN}"
    _PHPREDIS_BUILD="--enable-redis-igbinary --enable-redis-lzf"
  elif [ "$1" = "72" ] || [ "$1" = "73" ]; then
    _USE_PHPREDIS="${_PHPREDIS_SIX_LEGACY_VRN}"
    _PHPREDIS_BUILD="--enable-redis-igbinary --enable-redis-lzf"
  elif [ "$1" = "86" ]; then
    _USE_PHPREDIS="${_PHPREDIS_EIGHT_SIX_VRN}"
    _PHPREDIS_BUILD="--enable-redis-igbinary --enable-redis-lzf"
  elif [ "$1" = "85" ]; then
    _USE_PHPREDIS="${_PHPREDIS_SIX_LATEST_VRN}"
    _PHPREDIS_BUILD="--enable-redis-igbinary --enable-redis-lzf"
  else
    _USE_PHPREDIS="${_PHPREDIS_SIX_MODERN_VRN}"
    _PHPREDIS_BUILD="--enable-redis-igbinary --enable-redis-lzf"
  fi
  if ! _php_ext_rc_skip "$1" "phpredis-${_USE_PHPREDIS}" "PhpRedis ${_USE_PHPREDIS}" \
    && { [ ! -e "${_THIS_PHP_EXT_DIR}/redis.so" ] \
    || [ ! -e "${_pthLog}/phpredis-update-${_USE_PHPREDIS}-${_T_PHP_VRN}.log" ]; }; then
    _msg "INFO: Installing PhpRedis ${_USE_PHPREDIS} upgrade for PHP ${_T_PHP_VRN}..."
    ldconfig 2> /dev/null
    cd /var/opt
    rm -rf phpredis*
    _get_dev_src "phpredis-${_USE_PHPREDIS}.tar.gz"
    cd /var/opt/phpredis
    _mrun "${_T_PHP_PTH}/phpize"
    # the dev package installs the library under /usr/lib, which a split /usr
    # does not reach through /lib: test both, as a merged /usr already does;
    # a source tarball made from the git tree has liblzf/ empty (a submodule),
    # so the build then uses the system liblzf instead of the bundled copy
    if [ -e "/var/opt/phpredis/liblzf/lzf.h" ] \
      && { [ -e "/usr/lib/x86_64-linux-gnu/liblzf.so" ] || [ -e "/lib/x86_64-linux-gnu/liblzf.so" ]; }; then
      :
    elif [ -e "/usr/include/lzf.h" ] \
      && { [ -e "/usr/lib/x86_64-linux-gnu/liblzf.so" ] || [ -e "/lib/x86_64-linux-gnu/liblzf.so" ]; }; then
      _PHPREDIS_BUILD="${_PHPREDIS_BUILD} --with-liblzf=/usr"
    else
      _PHPREDIS_BUILD="--enable-redis-igbinary"
    fi
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: _PHPREDIS_BUILD is ${_PHPREDIS_BUILD}"
    fi
    _mrun "bash ./configure ${_PHPREDIS_BUILD} --with-php-config=${_T_PHP_CFG}"
    _mrun "make -j $(nproc) --quiet"
    _mrun "make --quiet install"
    ldconfig 2> /dev/null
    if [ ! -e "${_THIS_PHP_EXT_DIR}/redis.so" ]; then
      _msg "WARN: Installing PhpRedis for PHP ${_T_PHP_VRN} failed!"
    else
      touch ${_pthLog}/phpredis-update-${_USE_PHPREDIS}-${_T_PHP_VRN}.log
    fi
  fi
  ###--------------------###
  if [ "$1" -gt 71 ] \
    && ! _php_ext_rc_skip "$1" "mcrypt-${_PHP_MCRYPT}" "MCRYPT ${_PHP_MCRYPT}"; then
    if [ ! -e "${_THIS_PHP_EXT_DIR}/mcrypt.so" ] \
      || [ ! -e "${_pthLog}/mcrypt-${_PHP_MCRYPT}-${_T_PHP_VRN}.log" ]; then
      _msg "INFO: Installing MCRYPT ${_PHP_MCRYPT} upgrade for PHP ${_T_PHP_VRN}..."
      cd /var/opt
      rm -rf mcrypt*
      _get_dev_src "mcrypt-${_PHP_MCRYPT}.tgz"
      cd /var/opt/mcrypt-${_PHP_MCRYPT}
      _mrun "${_T_PHP_PTH}/phpize"
      _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
      _mrun "make -j $(nproc) --quiet"
      _mrun "make --quiet install"
      ldconfig 2> /dev/null
      if [ ! -e "${_THIS_PHP_EXT_DIR}/mcrypt.so" ]; then
        _msg "WARN: Installing MCRYPT for PHP ${_T_PHP_VRN} failed!"
      else
        touch ${_pthLog}/mcrypt-${_PHP_MCRYPT}-${_T_PHP_VRN}.log
      fi
    fi
  fi
  ###--------------------###
  if [ "$1" = "56" ]; then
    if [ ! -e "${_THIS_PHP_EXT_DIR}/uploadprogress.so" ] \
      || [ ! -e "${_pthLog}/f_uploadprogress-${_UPROGRESS_LEGACY_VRN}-${_T_PHP_VRN}.log" ]; then
      _msg "INFO: Installing UploadProgress ${_UPROGRESS_LEGACY_VRN} upgrade for PHP ${_T_PHP_VRN}..."
      cd /var/opt
      rm -rf uploadprogress*
      _get_dev_src "uploadprogress-${_UPROGRESS_LEGACY_VRN}.tgz"
      cd /var/opt/uploadprogress-${_UPROGRESS_LEGACY_VRN}
      _mrun "${_T_PHP_PTH}/phpize"
      _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
      _mrun "make -j $(nproc) --quiet"
      _mrun "make --quiet install"
      ldconfig 2> /dev/null
      if [ ! -e "${_THIS_PHP_EXT_DIR}/uploadprogress.so" ]; then
        _msg "WARN: Installing UploadProgress for PHP ${_T_PHP_VRN} failed!"
      else
        touch ${_pthLog}/f_uploadprogress-${_UPROGRESS_LEGACY_VRN}-${_T_PHP_VRN}.log
      fi
    fi
  elif [ "$1" -gt 71 ]; then
    if ! _php_ext_rc_skip "$1" "uploadprogress-${_UPROGRESS_EIGHT_VRN}" "UploadProgress ${_UPROGRESS_EIGHT_VRN}" \
      && { [ ! -e "${_THIS_PHP_EXT_DIR}/uploadprogress.so" ] \
      || [ ! -e "${_pthLog}/f_uploadprogress-${_UPROGRESS_EIGHT_VRN}-${_T_PHP_VRN}$(_php86_compat_mark "$1").log" ]; }; then
      _msg "INFO: Installing UploadProgress ${_UPROGRESS_EIGHT_VRN} upgrade for PHP ${_T_PHP_VRN}..."
      cd /var/opt
      rm -rf uploadprogress*
      _get_dev_src "uploadprogress-${_UPROGRESS_EIGHT_VRN}.tgz"
      cd /var/opt/uploadprogress-${_UPROGRESS_EIGHT_VRN}
      _php86_compat_ref "$1"
      _mrun "${_T_PHP_PTH}/phpize"
      _mrun "bash ./configure $(_php86_compat_flag "$1") --with-php-config=${_T_PHP_CFG}"
      _mrun "make -j $(nproc) --quiet"
      _mrun "make --quiet install"
      ldconfig 2> /dev/null
      if [ ! -e "${_THIS_PHP_EXT_DIR}/uploadprogress.so" ] \
        || ! _php86_compat_fresh "$1" "${_THIS_PHP_EXT_DIR}/uploadprogress.so"; then
        _msg "WARN: Installing UploadProgress for PHP ${_T_PHP_VRN} failed!"
      else
        touch ${_pthLog}/f_uploadprogress-${_UPROGRESS_EIGHT_VRN}-${_T_PHP_VRN}$(_php86_compat_mark "$1").log
      fi
    fi
  else
    if [ ! -e "${_THIS_PHP_EXT_DIR}/uploadprogress.so" ] \
      || [ ! -e "${_pthLog}/f_uploadprogress-${_UPROGRESS_SEVEN_VRN}-${_T_PHP_VRN}.log" ]; then
      _msg "INFO: Installing UploadProgress ${_UPROGRESS_SEVEN_VRN} upgrade for PHP ${_T_PHP_VRN}..."
      cd /var/opt
      rm -rf uploadprogress*
      _get_dev_src "uploadprogress-${_UPROGRESS_SEVEN_VRN}.tar.gz"
      cd /var/opt/uploadprogress-${_UPROGRESS_SEVEN_VRN}
      _mrun "${_T_PHP_PTH}/phpize"
      _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
      _mrun "make -j $(nproc) --quiet"
      _mrun "make --quiet install"
      ldconfig 2> /dev/null
      if [ ! -e "${_THIS_PHP_EXT_DIR}/uploadprogress.so" ]; then
        _msg "WARN: Installing UploadProgress for PHP ${_T_PHP_VRN} failed!"
      else
        touch ${_pthLog}/f_uploadprogress-${_UPROGRESS_SEVEN_VRN}-${_T_PHP_VRN}.log
      fi
    fi
  fi
  ###--------------------###
  if [ "$1" -lt 80 ]; then
    if [ "$1" = "56" ]; then
      if [ ! -e "${_THIS_PHP_EXT_DIR}/jsmin.so" ] \
        || [ ! -e "${_pthLog}/php-pecl-jsmin-${_JSMIN_PHP_LEGACY_VRN}-${_T_PHP_VRN}.log" ]; then
        _msg "INFO: Installing JSMin ${_JSMIN_PHP_LEGACY_VRN} upgrade for PHP ${_T_PHP_VRN}..."
        cd /var/opt
        rm -rf pecl-jsmin*
        _get_dev_src "pecl-jsmin-${_JSMIN_PHP_LEGACY_VRN}.tar.gz"
        cd /var/opt/pecl-jsmin-${_JSMIN_PHP_LEGACY_VRN}
        _mrun "${_T_PHP_PTH}/phpize"
        _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
        _mrun "make -j $(nproc) --quiet"
        _mrun "make --quiet install"
        ldconfig 2> /dev/null
        if [ ! -e "${_THIS_PHP_EXT_DIR}/jsmin.so" ]; then
          _msg "WARN: Installing JSMin for PHP ${_T_PHP_VRN} failed!"
        else
          touch ${_pthLog}/php-pecl-jsmin-${_JSMIN_PHP_LEGACY_VRN}-${_T_PHP_VRN}.log
        fi
      fi
    else
      if [ ! -e "${_THIS_PHP_EXT_DIR}/jsmin.so" ] \
        || [ ! -e "${_pthLog}/php-pecl-jsmin-${_JSMIN_PHP_MODERN_VRN}-${_T_PHP_VRN}.log" ]; then
        _msg "INFO: Installing JSMin ${_JSMIN_PHP_MODERN_VRN} upgrade for PHP ${_T_PHP_VRN}..."
        cd /var/opt
        rm -rf pecl-jsmin*
        _get_dev_src "pecl-jsmin-${_JSMIN_PHP_MODERN_VRN}.tar.gz"
        cd /var/opt/pecl-jsmin-${_JSMIN_PHP_MODERN_VRN}
        _mrun "${_T_PHP_PTH}/phpize"
        _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
        _mrun "make -j $(nproc) --quiet"
        _mrun "make --quiet install"
        ldconfig 2> /dev/null
        if [ ! -e "${_THIS_PHP_EXT_DIR}/jsmin.so" ]; then
          _msg "WARN: Installing JSMin for PHP ${_T_PHP_VRN} failed!"
        else
          touch ${_pthLog}/php-pecl-jsmin-${_JSMIN_PHP_MODERN_VRN}-${_T_PHP_VRN}.log
        fi
      fi
    fi
  fi
  ###--------------------###
  if [ "$1" = "56" ]; then
    if [ ! -e "${_THIS_PHP_EXT_DIR}/twig.so" ] \
      || [ ! -e "${_pthLog}/php-twig-${_TWIGC_VRN}-${_T_PHP_VRN}.log" ]; then
      _msg "INFO: Installing Twig C ${_TWIGC_VRN} upgrade for PHP ${_T_PHP_VRN}..."
      cd /var/opt
      rm -rf twig*
      _get_dev_src "twig-${_TWIGC_VRN}.tar.gz"
      cd /var/opt/twig-${_TWIGC_VRN}/ext/twig
      _mrun "${_T_PHP_PTH}/phpize"
      _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
      _mrun "make -j $(nproc) --quiet"
      _mrun "make --quiet install"
      ldconfig 2> /dev/null
      if [ ! -e "${_THIS_PHP_EXT_DIR}/twig.so" ]; then
        _msg "WARN: Installing Twig C for PHP ${_T_PHP_VRN} failed!"
      else
        touch ${_pthLog}/php-twig-${_TWIGC_VRN}-${_T_PHP_VRN}.log
      fi
    fi
  fi
  ###--------------------###
  if [ "$1" != 56 ] \
    && ! _php_ext_rc_skip "$1" "php-geos-${_PHP_GEOS_VRN}" "php-geos ${_PHP_GEOS_VRN}"; then
    if [ ! -e "${_THIS_PHP_EXT_DIR}/geos.so" ] \
      || [ ! -e "${_pthLog}/php-geos-${_PHP_GEOS_VRN}-${_T_PHP_VRN}.log" ]; then
      _msg "INFO: Building php-geos ${_PHP_GEOS_VRN} for PHP ${_T_PHP_VRN} from sources..."
      ###
      ### libgeos-dev is the only system dependency; dpkg status is
      ### authoritative -- a once-per-series marker could go stale and
      ### skip a genuinely missing package.
      ###
      if ! _pkg_installed "libgeos-dev"; then
        _apt_clean_update
        _mrun "${_INSTAPP} libgeos-dev"
      fi
      cd /var/opt
      rm -rf php-geos*
      _get_dev_src "php-geos-${_PHP_GEOS_VRN}.tar.gz"
      cd /var/opt/php-geos
      _mrun "${_T_PHP_PTH}/phpize"
      _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
      _mrun "make -j $(nproc) --quiet"
      _mrun "make --quiet install"
      ldconfig 2> /dev/null
      if [ ! -e "${_THIS_PHP_EXT_DIR}/geos.so" ]; then
        _msg "WARN: Installing Geos for PHP ${_T_PHP_VRN} failed!"
      else
        touch ${_pthLog}/php-geos-${_PHP_GEOS_VRN}-${_T_PHP_VRN}.log
      fi
    fi
  fi
  ###--------------------###
  if [ "$1" = "56" ] \
    && [ ! -e "${_pthLog}/php-mongo-${_MONGO_VRN}-${_T_PHP_VRN}.log" ]; then
    if [ "${_PHP_MONGODB}" = "YES" ] || [[ "${_XTRAS_LIST}" =~ "MNG" ]]; then
      _msg "INFO: Installing MongoDB ${_MONGO_VRN} PHP driver upgrade for PHP ${_T_PHP_VRN}..."
      cd /var/opt
      rm -rf mongo*
      _get_dev_src "mongo-${_MONGO_VRN}.tgz"
      cd /var/opt/mongo-${_MONGO_VRN}
      _mrun "${_T_PHP_PTH}/phpize"
      _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
      _mrun "make -j $(nproc) --quiet"
      _mrun "make --quiet install"
      ldconfig 2> /dev/null
      if [ ! -e "${_THIS_PHP_EXT_DIR}/mongo.so" ]; then
        _msg "WARN: Installing MongoDB driver for PHP ${_T_PHP_VRN} failed!"
      else
        touch ${_pthLog}/php-mongo-${_MONGO_VRN}-${_T_PHP_VRN}.log
      fi
    fi
  fi
  if [ "$1" != 56 ] \
    && [ ! -e "${_pthLog}/php-mongodb-${_MONGODB_VRN}-${_T_PHP_VRN}.log" ]; then
    if { [ "${_PHP_MONGODB}" = "YES" ] || [[ "${_XTRAS_LIST}" =~ "MNG" ]]; } \
      && ! _php_ext_rc_skip "$1" "mongodb-${_MONGODB_VRN}" "MongoDB driver ${_MONGODB_VRN}"; then
      _msg "INFO: Installing MongoDB ${_MONGO_VRN} PHP driver upgrade for PHP ${_T_PHP_VRN}..."
      cd /var/opt
      rm -rf mongodb*
      _get_dev_src "mongodb-${_MONGODB_VRN}.tgz"
      cd /var/opt/mongodb-${_MONGODB_VRN}
      _mrun "${_T_PHP_PTH}/phpize"
      _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
      _mrun "make -j $(nproc) --quiet"
      _mrun "make --quiet install"
      ldconfig 2> /dev/null
      if [ ! -e "${_THIS_PHP_EXT_DIR}/mongo.so" ]; then
        _msg "WARN: Installing MongoDB driver for PHP ${_T_PHP_VRN} failed!"
      else
        touch ${_pthLog}/php-mongodb-${_MONGODB_VRN}-${_T_PHP_VRN}.log
      fi
    fi
  fi
  ###--------------------###
  if ! _php_ext_rc_skip "$1" "imagick-${_IMAGICK_VRN}" "Imagick ${_IMAGICK_VRN}"; then
    _magick_orphans_aside
    if [ ! -e "${_THIS_PHP_EXT_DIR}/imagick.so" ] \
      || [ ! -e "${_pthLog}/imagick-${_IMAGICK_VRN}-${_T_PHP_VRN}.log" ] \
      || _imagick_broken "$1" \
      || _imagick_links_orphan; then
      _msg "INFO: Installing Imagick ${_IMAGICK_VRN} upgrade for PHP ${_T_PHP_VRN}..."
      _php_imagick_build "$1"
    fi
  fi
  ###--------------------###
  if [ "$1" = "56" ]; then
    if [ ! -e "${_THIS_PHP_EXT_DIR}/mailparse.so" ] \
      || [ ! -e "${_pthLog}/mailparse-${_MAILPARSE_VRN}-${_T_PHP_VRN}.log" ]; then
      _msg "INFO: Installing MailParse ${_MAILPARSE_VRN} upgrade for PHP ${_T_PHP_VRN}..."
      cd /var/opt
      rm -rf mailparse*
      _get_dev_src "mailparse-${_MAILPARSE_VRN}.tgz"
      cd /var/opt/mailparse-${_MAILPARSE_VRN}
      _mrun "${_T_PHP_PTH}/phpize"
      _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
      _mrun "make -j $(nproc) --quiet"
      _mrun "make --quiet install"
      ldconfig 2> /dev/null
      if [ ! -e "${_THIS_PHP_EXT_DIR}/mailparse.so" ]; then
        _msg "WARN: Installing MailParse for PHP ${_T_PHP_VRN} failed!"
      else
        touch ${_pthLog}/mailparse-${_MAILPARSE_VRN}-${_T_PHP_VRN}.log
      fi
    fi
  fi
  ###--------------------###
  if [ ! -e "${_pthLog}/f_libyaml-${_LIB_YAML_VRN}.log" ] \
    || [ -e "/usr/lib/x86_64-linux-gnu/libyaml-0.so.2.0.4" ]; then
    _msg "INFO: Installing LibYAML upgrade for PHP..."
    cd /var/opt
    rm -rf yaml*
    _get_dev_src "yaml-${_LIB_YAML_VRN}.tar.gz"
    cd /var/opt/yaml-${_LIB_YAML_VRN}
    _mrun "sh ./bootstrap"
    _mrun "bash ./configure --prefix=/usr"
    _mrun "make -j $(nproc) --quiet"
    _mrun "make --quiet install"
    ldconfig 2> /dev/null
    touch ${_pthLog}/f_libyaml-${_LIB_YAML_VRN}.log
    rm -f ${_pthLog}/yaml*.log
    rm -f ${_pthLog}/f_yaml*.log
    _X86_64_TEST=$(uname -m)
    if [ "${_X86_64_TEST}" = "x86_64" ]; then
      if [ ! -e "/usr/lib/x86_64-linux-gnu/libyaml-0.so.2.0.9" ] \
        || [ -e "/usr/lib/x86_64-linux-gnu/libyaml-0.so.2.0.4" ]; then
        [ -d "/var/backups/libyaml" ] || mkdir -p /var/backups/libyaml
        cp -af /usr/lib/x86_64-linux-gnu/libyaml* /var/backups/libyaml/ &> /dev/null
        if [ -e "/usr/lib/libyaml-0.so.2.0.9" ]; then
          rm -f /usr/lib/x86_64-linux-gnu/libyaml*
          rm -f /usr/lib/libyaml-0.so.2.0.4
        fi
        cp -af /usr/lib/libyaml* /usr/lib/x86_64-linux-gnu/
      fi
    fi
  fi
  if [ "$1" = "56" ]; then
    if [ ! -e "${_THIS_PHP_EXT_DIR}/yaml.so" ] \
      || [ ! -e "${_pthLog}/f_yaml-${_YAML_PHP_LEGACY_VRN}-${_T_PHP_VRN}.log" ]; then
      _msg "INFO: Installing YAML ${_YAML_PHP_LEGACY_VRN} upgrade for PHP ${_T_PHP_VRN}..."
      cd /var/opt
      rm -rf yaml*
      _get_dev_src "yaml-${_YAML_PHP_LEGACY_VRN}.tgz"
      cd /var/opt/yaml-${_YAML_PHP_LEGACY_VRN}
      _mrun "${_T_PHP_PTH}/phpize"
      _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
      _mrun "make -j $(nproc) --quiet"
      _mrun "make --quiet install"
      ldconfig 2> /dev/null
      if [ ! -e "${_THIS_PHP_EXT_DIR}/yaml.so" ]; then
        _msg "WARN: Installing YAML for PHP ${_T_PHP_VRN} failed!"
      else
        touch ${_pthLog}/f_yaml-${_YAML_PHP_LEGACY_VRN}-${_T_PHP_VRN}.log
      fi
    fi
  elif [ "$1" = "70" ]; then
    if [ ! -e "${_THIS_PHP_EXT_DIR}/yaml.so" ] \
      || [ ! -e "${_pthLog}/f_yaml-${_YAML_PHP_SEVENO_VRN}-${_T_PHP_VRN}.log" ]; then
      _msg "INFO: Installing YAML ${_YAML_PHP_SEVENO_VRN} upgrade for PHP ${_T_PHP_VRN}..."
      cd /var/opt
      rm -rf yaml*
      _get_dev_src "yaml-${_YAML_PHP_SEVENO_VRN}.tgz"
      cd /var/opt/yaml-${_YAML_PHP_SEVENO_VRN}
      _mrun "${_T_PHP_PTH}/phpize"
      _mrun "bash ./configure --with-php-config=${_T_PHP_CFG}"
      _mrun "make -j $(nproc) --quiet"
      _mrun "make --quiet install"
      ldconfig 2> /dev/null
      if [ ! -e "${_THIS_PHP_EXT_DIR}/yaml.so" ]; then
        _msg "WARN: Installing YAML for PHP ${_T_PHP_VRN} failed!"
      else
        touch ${_pthLog}/f_yaml-${_YAML_PHP_SEVENO_VRN}-${_T_PHP_VRN}.log
      fi
    fi
  else
    if ! _php_ext_rc_skip "$1" "yaml-${_YAML_PHP_MODERN_VRN}" "YAML ${_YAML_PHP_MODERN_VRN}" \
      && { [ ! -e "${_THIS_PHP_EXT_DIR}/yaml.so" ] \
      || [ ! -e "${_pthLog}/f_yaml-${_YAML_PHP_MODERN_VRN}-${_T_PHP_VRN}$(_php86_compat_mark "$1").log" ]; }; then
      _msg "INFO: Installing YAML ${_YAML_PHP_MODERN_VRN} upgrade for PHP ${_T_PHP_VRN}..."
      cd /var/opt
      rm -rf yaml*
      _get_dev_src "yaml-${_YAML_PHP_MODERN_VRN}.tgz"
      cd /var/opt/yaml-${_YAML_PHP_MODERN_VRN}
      _php86_compat_ref "$1"
      _mrun "${_T_PHP_PTH}/phpize"
      _mrun "bash ./configure $(_php86_compat_flag "$1") --with-php-config=${_T_PHP_CFG}"
      _mrun "make -j $(nproc) --quiet"
      _mrun "make --quiet install"
      ldconfig 2> /dev/null
      if [ ! -e "${_THIS_PHP_EXT_DIR}/yaml.so" ] \
        || ! _php86_compat_fresh "$1" "${_THIS_PHP_EXT_DIR}/yaml.so"; then
        _msg "WARN: Installing YAML for PHP ${_T_PHP_VRN} failed!"
      else
        touch ${_pthLog}/f_yaml-${_YAML_PHP_MODERN_VRN}-${_T_PHP_VRN}$(_php86_compat_mark "$1").log
      fi
    fi
  fi
}

#
# Keep the PHP $1 build that runs now aside before a prebuilt package goes
# over it. A package that fails its check is purged with every file it took
# over, bin/php and sbin/php-fpm included, and the source build that follows
# can fail silently (_mrun): the FPM reload after it would then leave that
# version down. Hard links where /var/opt shares the file system: dpkg writes
# each file new and renames it into place, and the purge only unlinks, so the
# links keep the previous build whole. etc and lib/php.ini are never in the
# package and stay out. The copy never outlives _install_php_deb; one left by
# an interrupted run goes with the next call or the source build's sweep of
# /var/opt/php*. Returns 1 when the copy could not be made.
_php_pre_deb_keep() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_pre_deb_keep $1"
  fi
  local _pre="/var/opt/php${1}-pre-deb"
  local _lnk=""
  rm -rf "${_pre}"
  if [ ! -x "/opt/php${1}/bin/php" ]; then
    return 0
  fi
  mkdir -p "${_pre}" || return 1
  if [ "$(stat -c %d "${_pre}")" = "$(stat -c %d "/opt/php${1}/bin/php")" ]; then
    _lnk="l"
  fi
  if ! cp -a${_lnk} "/opt/php${1}/." "${_pre}/"; then
    rm -rf "${_pre}"
    return 1
  fi
  rm -rf "/var/opt/php${1}-pre-deb/etc" "/var/opt/php${1}-pre-deb/lib/php.ini"
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: PHP $1 build kept aside in ${_pre} (cp -a${_lnk})"
  fi
  return 0
}

#
# Put the build _php_pre_deb_keep kept aside back into /opt/phpNN and drop
# the copy. A file in the way is replaced, never written into: a running
# FPM may still map it.
_php_pre_deb_back() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_pre_deb_back $1"
  fi
  local _pre="/var/opt/php${1}-pre-deb"
  local _lnk=""
  if [ -x "${_pre}/bin/php" ]; then
    mkdir -p "/opt/php${1}"
    if [ "$(stat -c %d "${_pre}")" = "$(stat -c %d "/opt/php${1}")" ]; then
      _lnk="l"
    fi
    cp -a${_lnk} --remove-destination "${_pre}/." "/opt/php${1}/"
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: PHP $1 build put back from ${_pre} (cp -a${_lnk})"
    fi
  fi
  rm -rf "${_pre}"
}

#
# Check if the PHP has correct SSL headers version.
_check_php_ssl_version() {
  # Debug mode: log the start of the function
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _check_php_ssl_version $1"
  fi

  # Set OpenSSL version based on the OS version
  case "${_OS_CODE}" in
    excalibur|daedalus|chimaera|beowulf|trixie|bookworm|bullseye|buster)
      _OPENSSL_USE_VRN="${_OPENSSL_EOL_VRN}"  # 1.1.1w
      if [ -e "/usr/local/ssl3/lib64/libssl.so.3" ]; then
        _OPENSSL_USE_VRN="${_OPENSSL_MODERN_VRN}"  # 3.5.10
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: Using modern OpenSSL ${_OPENSSL_USE_VRN} for PHP in ${_OS_CODE} by default"
        fi
      else
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: Using EOL OpenSSL ${_OPENSSL_USE_VRN} for PHP in ${_OS_CODE} by default"
        fi
      fi
      ;;
    stretch)
      _OPENSSL_USE_VRN="${_OPENSSL_EOL_VRN}"  # 1.1.1w
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: Using EOL OpenSSL ${_OPENSSL_USE_VRN} for PHP in ${_OS_CODE} by default"
      fi
      ;;
    *)
      _OPENSSL_USE_VRN="${_OPENSSL_LEGACY_VRN}"  # 1.0.2u
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: Using Legacy OpenSSL ${_OPENSSL_USE_VRN} for PHP in ${_OS_CODE} by default"
      fi
      ;;
  esac

  # Set OpenSSL version based on PHP version and detected OpenSSL version
  case "${1}" in
    56|70|71|72|73)
      ### OpenSSL 3, when present, as _install_php_multi_src builds them
      if [ -e "/usr/local/ssl3/lib64/libssl.so.3" ]; then
        :
      elif [ -e "/usr/local/ssl/lib/libssl.so.1.1" ]; then
        _OPENSSL_USE_VRN="${_OPENSSL_EOL_VRN}"  # 1.1.1w
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: Using EOL OpenSSL ${_OPENSSL_USE_VRN} for PHP ${1}"
        fi
      elif [ -e "/usr/local/ssl/lib/libssl.so.1.0.0" ] \
        || [ -e "/usr/local/ssl/lib/libssl.so.1.0.1" ] \
        || [ -e "/usr/local/ssl/lib/libssl.so.1.0.2" ]; then
        _OPENSSL_USE_VRN="${_OPENSSL_LEGACY_VRN}"  # 1.0.2u
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: Using Legacy OpenSSL ${_OPENSSL_LEGACY_VRN} for PHP ${1}"
        fi
      fi
      ;;
  esac

  # Check the installed PHP OpenSSL version
  _PHP_SSL_TEST=$(/opt/php$1/bin/php -i | grep "OpenSSL Header Version" 2>&1)
  _PHP_SSL_LOOK_FOR="${_OPENSSL_USE_VRN}"

  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Expected PHP OpenSSL Header Version: ${_PHP_SSL_LOOK_FOR}"
    _msg "INFO: Detected PHP OpenSSL Header Version: ${_PHP_SSL_TEST}"
  fi

  # Return true if mismatch is found, otherwise false
  if [[ ! "${_PHP_SSL_TEST}" =~ "${_PHP_SSL_LOOK_FOR}" ]]; then

    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: PHP OpenSSL version mismatch detected, rebuild required"
    fi
    return 1  # SSL version mismatch, rebuild needed
  fi

  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: PHP OpenSSL version is correct, no rebuild needed"
  fi
  return 0  # SSL version matches, no rebuild needed
}

#
# Check if the PHP has correct ICU headers version.
_check_php_icu_version() {
  # Debug mode: log the start of the function
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _check_php_icu_version $1"
  fi

  # Expected ICU comes from the single resolver (honours _ICU_FORCE_VRN), so this
  # check can never disagree with what the installer built or the intl gate
  # enabled -- that disagreement is what caused the endless rebuild loop.
  # Convert the dashed target (e.g. 73-1) to the dotted form php -i reports (73.1).
  _resolve_icu_target
  _ICE_USE_VRN="${_ICU_TARGET_VRN/[_-]/.}"
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Expecting PHP ICU ${_ICE_USE_VRN} (target ${_ICU_TARGET_VRN}) in ${_OS_CODE}"
  fi

  # Check the installed PHP ICU version
  _PHP_ICU_TEST=$(/opt/php$1/bin/php -i | grep "ICU version" 2>&1)
  _PHP_ICU_LOOK_FOR="${_ICE_USE_VRN}"

  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Expected PHP ICU Header Version: ${_PHP_ICU_LOOK_FOR}"
    _msg "INFO: Detected PHP ICU Header Version: ${_PHP_ICU_TEST}"
  fi

  # Return true if mismatch is found, otherwise false
  if [[ ! "${_PHP_ICU_TEST}" =~ "${_PHP_ICU_LOOK_FOR}" ]]; then

    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: PHP ICU version mismatch detected, rebuild required"
    fi
    return 1  # ICU version mismatch, rebuild needed
  fi

  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: PHP ICU version is correct, no rebuild needed"
  fi
  return 0  # ICU version matches, no rebuild needed
}

#
# Check that PHP 8.4 or newer has no Pdo\Sqlite::loadExtension method (see
# _install_php_multi_src); older versions never had it. A binary that does
# not run passes here: the broken-build checks own that case.
_check_php_sqlite_loadext() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _check_php_sqlite_loadext $1"
  fi
  local _lxt
  if [ "${1}" -lt 84 ]; then
    return 0
  fi
  _lxt=$("/opt/php${1}/bin/php" -r 'echo method_exists("Pdo\\Sqlite", "loadExtension") ? "loadext:on" : "loadext:off";' 2>/dev/null)
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: PHP $1 PDO SQLite extension loading probe: ${_lxt:-no answer}"
  fi
  if [[ "${_lxt}" =~ "loadext:on" ]]; then
    return 1  # the method is there, rebuild needed
  fi
  return 0
}

#
# Security fixes BOA backports to PHP releases PHP no longer fixes live in
# aegir/patches/php-sec as php-<release>-<id>.patch and are applied to that
# exact release when it is built from sources (_install_php_multi_src). The
# build records the ids it carries in /opt/phpNN/lib/boa-sec-patches, which
# the prebuilt package of that build carries too. Prints the ids this tree
# has for _PHP_VERSION, one a line, in the glob's order, which is the order
# they are applied in: a patch made on top of others needs an id that sorts
# after theirs (xlts-N after sury-N).
_php_sec_patches() {
  local _p
  for _p in "${_bldPth}/aegir/patches/php-sec/php-${_PHP_VERSION}-"*.patch; do
    [ -e "${_p}" ] || continue
    _p="${_p##*/}"
    _p="${_p#"php-${_PHP_VERSION}-"}"
    echo "${_p%.patch}"
  done
}

#
# Check that the PHP $1 build carries every security patch this tree has for
# its release (_php_sec_patches); a release without any passes.
_check_php_sec_patches() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _check_php_sec_patches $1"
  fi
  local _id
  for _id in $(_php_sec_patches); do
    if ! grep -qx -- "${_id}" "/opt/php${1}/lib/boa-sec-patches" 2> /dev/null; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: PHP $1 lacks the security patch ${_id}"
      fi
      return 1
    fi
  done
  return 0
}

#
# Install modern PHP version
#
# Install PHP /opt/phpNN from a prebuilt boa-phpNN package (_USE_PREBUILT_PKGS).
# Sets _PHP_DEB_INSTALLED=YES only on verified success. Refuses non-default
# build shapes -- the published packages are built with shipped defaults only,
# and the package filename cannot encode a custom _PHP_EXTRA_CONF or a pinned
# ICU linkage, so those boxes must keep the source path. Requires the companion
# trees PHP links against (BOA OpenSSL, cURL, ICU for 7.4+) to be present
# already: the normal install order provides them (packages or source) before
# PHP, and BOA's self-heal checks (_check_php_ssl_version, _check_php_icu_version)
# remain the runtime backstop.
_install_php_deb() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _install_php_deb $1"
  fi
  _PHP_DEB_INSTALLED=NO
  if [ -z "${_PHP_VERSION}" ] || [ -z "${1}" ]; then
    return 1
  fi
  if [ -n "${_PHP_EXTRA_CONF}" ] || [ -n "${_ICU_FORCE_VRN}" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Custom PHP build shape; skipping prebuilt boa-php${1}"
    fi
    return 1
  fi
  if [ ! -e "/usr/local/ssl3/lib64/libssl.so.3" ] \
    || [ ! -x "/usr/local/ssl/bin/openssl" ] \
    || [ ! -e "/usr/local/lib/libcurl.so.4" ]; then
    _msg "NOTE: Companion libs missing; building PHP ${_PHP_VERSION} from sources"
    return 1
  fi
  if [ "${1}" -ge 74 ] && [ ! -e "/usr/local/lib/icu/current" ]; then
    _msg "NOTE: BOA ICU missing; building PHP ${_PHP_VERSION} from sources"
    return 1
  fi
  if ! _php_pre_deb_keep "${1}"; then
    _msg "NOTE: PHP ${_PHP_VERSION} could not be kept aside; building from sources"
    return 1
  fi
  if ! _install_boa_deb "boa-php${1}" "${_PHP_VERSION}"; then
    # A failed dpkg run purges what it unpacked; a package that is not
    # published leaves the build in place.
    if [ ! -x "/opt/php${1}/bin/php" ] || [ ! -x "/opt/php${1}/sbin/php-fpm" ]; then
      _php_pre_deb_back "${1}"
    fi
    rm -rf "/var/opt/php${1}-pre-deb"
    return 1
  fi
  # dpkg unpacks the boa-phpNN payload as group root with the hardened 0750
  # mode already baked in by the builder box, and _strict_bin_permissions
  # (which converts group root to users across _BIN_PATHS) only runs at the
  # end of a barracuda pass. AegirSetupM runs inside that window as the aegir
  # user, so its _T_CLI -x probes all fail and the master install dies with
  # a "/php" fatal. Normalize to the canonical root:users shape immediately,
  # matching what a source build reaches via the hardening pass.
  for _phpDebFix in $(find /opt/php${1}/bin ! -perm -4000 ! -perm -2000 -type f 2>/dev/null); do
    chgrp users "${_phpDebFix}" &> /dev/null
    chmod 750 "${_phpDebFix}" &> /dev/null
  done
  _PHP_DEB_ITD=$(/opt/php${1}/bin/php -v 2>/dev/null \
    | grep ^PHP \
    | head -1 \
    | cut -d" " -f2 \
    | awk '{ print $1}' 2>&1)
  if [ -x "/opt/php${1}/bin/php" ] \
    && [ -x "/opt/php${1}/bin/phpize" ] \
    && [ -x "/opt/php${1}/bin/php-config" ] \
    && [ "${_PHP_DEB_ITD}" = "${_PHP_VERSION}" ]; then
    # The same compiled-in header tokens the next run's rebuild decision
    # reads (_check_php_rebuild); a payload that would immediately re-trigger
    # a forced rebuild must not pass, or a stale package built against a
    # previous OpenSSL/ICU pin reinstalls in a loop on every daily run
    # without the box ever reaching the current headers. The nginx deb
    # asserts its OpenSSL token the same way. ICU applies to 7.4+, which all
    # carry intl, so a package built without it (or against another ICU) is
    # refused too; a box with _ICU_FORCE_VRN set was already refused up front
    # as a custom build shape. An 8.4 or newer package that still carries
    # Pdo\Sqlite::loadExtension fails the same way.
    _PHP_DEB_TOKENS_OK=YES
    if ! _check_php_ssl_version "${1}"; then
      _PHP_DEB_TOKENS_OK=NO
    fi
    if [ "${1}" -ge 74 ]; then
      if ! _check_php_icu_version "${1}"; then
        _PHP_DEB_TOKENS_OK=NO
      fi
    fi
    if ! _check_php_sqlite_loadext "${1}"; then
      _PHP_DEB_TOKENS_OK=NO
    fi
    # A package built before a security patch this tree has for the release
    # (an edge cache may still serve it under the same name) is refused too:
    # the source build applies the patch.
    if ! _check_php_sec_patches "${1}"; then
      _PHP_DEB_TOKENS_OK=NO
    fi
    if [ "${_PHP_DEB_TOKENS_OK}" = "YES" ]; then
      rm -rf "/var/opt/php${1}-pre-deb"
      # A package is what its builder made: never rebuilt for AVIF, or one
      # built without it would be fetched again on every pass
      rm -f "/opt/php${1}/lib/boa-no-avif"
      _PHP_DEB_INSTALLED=YES
      _msg "INFO: PHP ${_PHP_VERSION} installed from prebuilt package"
      return 0
    fi
  fi
  # The purge removes bin/php and sbin/php-fpm with the rest of the package;
  # the previous build goes back and serves until the source build replaces it.
  dpkg --purge "boa-php${1}" &> /dev/null
  _php_pre_deb_back "${1}"
  _msg "NOTE: Prebuilt boa-php${1} failed health check; building from sources"
  return 1
}

#
# Record the security patches the build that just replaced /opt/php$1
# carries, for _check_php_sec_patches; an empty file when it carries none.
_php_sec_mark() {
  local _id
  mkdir -p "/opt/php${1}/lib"
  : > "/opt/php${1}/lib/boa-sec-patches"
  for _id in ${_PHP_SEC_DONE}; do
    echo "${_id}" >> "/opt/php${1}/lib/boa-sec-patches"
  done
}

#
# The libavif GD's AVIF needs for PHP $1: 0.8.2 or newer, and 1.0.0 or newer
# on PHP 8.6 (Daedalus has 0.11).
_php_avif_min() {
  if [ "$1" -ge 86 ]; then
    echo "1.0.0"
  else
    echo "0.8.2"
  fi
}

#
# Exit 0 when pkg-config finds that libavif, with the PKG_CONFIG_PATH
# _install_php_multi_src gives configure.
_php_avif_ready() {
  PKG_CONFIG_PATH="${_PKG_CONFIG_PATH}" \
    pkg-config --atleast-version="$(_php_avif_min "$1")" libavif 2> /dev/null
}

#
# Record whether the source build that just replaced /opt/php$1 left AVIF
# out (_PHP_NO_AVIF, set by _install_php_multi_src).
_php_avif_mark() {
  mkdir -p "/opt/php${1}/lib"
  if [ "${_PHP_NO_AVIF}" = "YES" ]; then
    : > "/opt/php${1}/lib/boa-no-avif"
  else
    rm -f "/opt/php${1}/lib/boa-no-avif"
  fi
}

_get_php_conf_extra() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _get_php_conf_extra"
  fi
  _PHP_EXTRA=""
  if [ -x "/usr/bin/freetype-config" ]; then
    _PHP_EXTRA="--with-freetype-dir=/usr"
  fi
  if [ ! -z "${_PHP_EXTRA_CONF}" ]; then
    _PHP_EXTRA="${_PHP_EXTRA} ${_PHP_EXTRA_CONF}"
  fi
}

#
# The configure of PHP 7.3 and older finds FreeType by freetype-config only,
# and current systems have just the pkg-config file. Without the program, and
# with FreeType known to pkg-config, give the source tree in the current folder
# a freetype-config of its own that asks pkg-config, and print the option that
# makes configure use it. Print nothing otherwise: named without a working
# freetype-config, FreeType stops configure.
_php_freetype_extra() {
  local _ftDir
  _ftDir="$(pwd)/boa-freetype"
  [ -x "/usr/bin/freetype-config" ] && return 0
  PKG_CONFIG_PATH="${_PKG_CONFIG_PATH}" \
    pkg-config --exists freetype2 2> /dev/null || return 0
  mkdir -p "${_ftDir}/bin"
  printf '%s\n' '#!/bin/sh' 'exec pkg-config "$@" freetype2' \
    > "${_ftDir}/bin/freetype-config"
  chmod 755 "${_ftDir}/bin/freetype-config"
  if PKG_CONFIG_PATH="${_PKG_CONFIG_PATH}" \
    "${_ftDir}/bin/freetype-config" --libs > /dev/null 2>&1; then
    echo "--with-freetype-dir=${_ftDir}"
  fi
}

#
# Build PHP /opt/phpNN from sources.
_install_php_multi_src() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _install_php_multi_src $1"
  fi
  _get_php_conf_extra
  _PHP_EXTRA=$(echo "${_PHP_EXTRA}" | sed "s/--with-curlwrappers//g" 2>&1)
  ###--------------------###
  _msg "INFO: Building PHP ${_PHP_VERSION} from sources..."
  _apt_clean_update
  for _PKG in libonig-dev; do
    if ! _pkg_installed "${_PKG}"; then
      _mrun "${_INSTAPP} ${_PKG}"
    fi
  done
  if [[ "${_PHP_EXTRA_CONF}" =~ "--with-tidy" ]] \
    && [ ! -e "${_pthLog}/libtidy-${_LIB_TIDY_VRN}.log" ]; then
    if [ -e "/usr/lib/libtidy.so" ]; then
      ###
      for _PKG in libtidy-dev libtidy-0.99-0 tidy; do
        if _pkg_installed "${_PKG}"; then
          _mrun "apt-get remove ${_PKG} -y --purge --auto-remove -qq"
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "PCKG: ${_PKG} removed as requested."
          fi
        fi
      done
      ###
    fi
    cd /var/opt
    rm -rf tidy*
    _apt_clean_update
    for _PKG in cmake; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done
    _get_dev_src "tidy-html5-${_LIB_TIDY_VRN}.tar.gz"
    cd tidy-html5-${_LIB_TIDY_VRN}/build/cmake
    _mrun "cmake ../.. -DCMAKE_INSTALL_PREFIX=/usr/"
    _mrun "make -j $(nproc) --quiet"
    _mrun "make --quiet install"
    ldconfig 2> /dev/null
    if [ -e "/usr/lib/libtidy.so" ]; then
      cd /usr/lib
      ln -sfn libtidy.so.${_LIB_TIDY_VRN} libtidy-0.99.so.0
      touch ${_pthLog}/libtidy-${_LIB_TIDY_VRN}.log
    fi
  fi
  cd /var/opt
  rm -rf php*
  # No sources, no build: configuring in /var/opt would only fail later with
  # errors that name another cause; the caller says the build failed and the
  # installed one keeps serving.
  if ! _get_dev_src "php-${_PHP_VERSION}.tar.bz2" \
    || [ ! -d "/var/opt/php-${_PHP_VERSION}" ]; then
    _msg "WARN: PHP ${_PHP_VERSION} sources not fetched or not unpacked, not built"
    return 1
  fi
  _msg "INFO: Building PHP ${_PHP_VERSION} part 1/3"
  cd /var/opt/php-${_PHP_VERSION}
  if [ "${_OS_CODE}" = "stretch" ] \
    || [ "${_OS_CODE}" = "jessie" ]; then
    _mrun "sh ./buildconf --force"
    #_patchFile="disable_SSLv2_for_openssl_1_0_0.patch"
    #patch -p1 < ${_bldPth}/aegir/patches/${_patchFile}
  fi
  ### cd sapi/fpm/fpm
  ### patch -p1 < ${_bldPth}/aegir/patches/fpm_main.c.patch &> /dev/null
  ### cd /var/opt/php-${_PHP_VERSION}
  _msg "INFO: Building PHP ${_PHP_VERSION} part 2/3"
  # intl requires ICU. 7.4 and newer always get intl, against the ICU this
  # box builds (_resolve_icu_target). 7.4 and 8.0 compile intl as C++11, but
  # the headers of ICU 75 and newer need C++17: ICU_CXXFLAGS lands after
  # their forced -std on the intl compile line, so it raises the standard for
  # the intl sources only, as PHP 8.1 itself does for these ICU versions.
  # Re-check 7.4/8.0 intl whenever the default ICU moves. 7.2/7.3 intl does
  # not compile against ICU 70 or newer and 5.6-7.1 stopped building it on
  # newer systems, so 7.3 and older are built without it, pinned or not.
  # The standard follows the ICU configure will find: the installed one
  # (_installed_icu_vrn), or the target when there is none yet.
  _resolve_icu_target
  _ICU_MAJOR="${_ICU_TARGET_VRN%%[._-]*}"
  _ICU_HDR_VRN="$(_installed_icu_vrn)"
  [ -n "${_ICU_HDR_VRN}" ] && _ICU_MAJOR="${_ICU_HDR_VRN%%.*}"
  _ICU_CXX_ENV=""
  if [ "$1" -ge 74 ]; then
    _PHP_EXTRA="${_PHP_EXTRA} --enable-intl"
    if [ "$1" -lt 81 ] && [ "${_ICU_MAJOR}" -ge 75 ]; then
      _ICU_CXX_ENV="ICU_CXXFLAGS=\"-std=c++17\" "
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: PHP ${_PHP_VERSION} intl is compiled as C++17 for ICU ${_ICU_HDR_VRN:-${_ICU_TARGET_VRN}}"
      fi
    fi
  fi
  if [ -e "/root/.install.modern.openssl.cnf" ] \
    && [ -x "/usr/local/ssl3/bin/openssl" ]; then
    _SSL_BINARY=/usr/local/ssl3/bin/openssl
  else
    _SSL_BINARY=/usr/local/ssl/bin/openssl
  fi
  _SSL_ITD=$(${_SSL_BINARY} version 2>&1 \
    | tr -d "\n" \
    | cut -d" " -f2 \
    | awk '{ print $1}')
  if [[ "${_SSL_ITD}" =~ "${_OPENSSL_MODERN_VRN}" ]] \
    || [ -e "/usr/local/ssl3/lib64/libssl.so.3" ]; then
    _SSL_PATH="/usr/local/ssl3"
    _SSL_LIB_PATH="${_SSL_PATH}/lib64"
  else
    _SSL_PATH="/usr/local/ssl"
    _SSL_LIB_PATH="${_SSL_PATH}/lib"
  fi
  ### PHP before 7.4 takes OpenSSL 1.x only where OpenSSL 3 is missing: with
  ### its security backports (aegir/patches/php-sec) it builds and runs on 3,
  ### the version libcurl and nginx use, and 1.1 gets no fixes since 2023.
  if [ "$1" -lt 74 ] && [ ! -e "/usr/local/ssl3/lib64/libssl.so.3" ]; then
    if [ -e "/usr/local/ssl/lib/libssl.so.1.1" ] \
      || [ -e "/usr/local/ssl/lib/libssl.so.1.0.0" ] \
      || [ -e "/usr/local/ssl/lib/libssl.so.1.0.1" ] \
      || [ -e "/usr/local/ssl/lib/libssl.so.1.0.2" ]; then
      _SSL_PATH="/usr/local/ssl"
      _SSL_LIB_PATH="${_SSL_PATH}/lib"
    fi
  fi
  _PKG_CONFIG_PATH="${_SSL_LIB_PATH}/pkgconfig"
  if [ "$1" -lt 74 ] && [ "${_SSL_PATH}" = "/usr/local/ssl3" ]; then
    ### configure before 7.4 looks for the libraries of a named OpenSSL in
    ### its lib dir only, and OpenSSL 3 has lib64: it finds it by pkg-config
    _PHP_EXTRA="${_PHP_EXTRA} --with-openssl"
  elif [ -e "${_SSL_LIB_PATH}" ]; then
    _PHP_EXTRA="${_PHP_EXTRA} --with-openssl=${_SSL_PATH}"
  else
    _PHP_EXTRA="${_PHP_EXTRA} --with-openssl"
  fi
  if [ -d "/usr/local/include/curl" ]; then
    _PHP_EXTRA="${_PHP_EXTRA} --with-curl=/usr/local"
  else
    _PHP_EXTRA="${_PHP_EXTRA} --with-curl"
  fi
  _PRE_SNFR="--enable-zip \
             --with-gd \
             --with-jpeg-dir=/usr \
             --with-png-dir=/usr \
             --with-xpm-dir=/usr \
             --with-webp-dir=/usr \
             --with-ldap \
             --with-gmp \
             --with-xmlrpc"
  _NEW_SNFR="--with-zip \
             --enable-gd \
             --with-jpeg \
             --with-xpm \
             --with-webp \
             --with-freetype \
             --with-ldap \
             --with-gmp"
  if [ "${_OS_CODE}" != "jessie" ]; then
    _NEW_SNFR="${_NEW_SNFR} --with-sodium"
  fi
  if [ "$1" -gt 73 ]; then
    _PHP_EXTRA=$(echo "${_PHP_EXTRA}" | sed "s/--with-freetype-dir=\/usr//g" 2>&1)
    _PHP_EXTRA="${_PHP_EXTRA} ${_NEW_SNFR}"
  elif [ "$1" = "73" ]; then
    _PHP_EXTRA="${_PHP_EXTRA} ${_PRE_SNFR}"
  elif [ "$1" = "72" ]; then
    _PHP_EXTRA="${_PHP_EXTRA} ${_PRE_SNFR}"
  elif [ "$1" = "71" ]; then
    _PHP_EXTRA="${_PHP_EXTRA} ${_PRE_SNFR} --enable-gd-native-ttf --with-mcrypt"
  elif [ "$1" = "70" ]; then
    _PHP_EXTRA="${_PHP_EXTRA} ${_PRE_SNFR} --enable-gd-native-ttf --with-mcrypt"
  elif [ "$1" = "56" ]; then
    _PHP_EXTRA="${_PHP_EXTRA} ${_PRE_SNFR} --enable-gd-native-ttf --with-mcrypt --with-mysql=mysqlnd"
    if [ "${_OS_CODE}" != "jessie" ]; then
      _patchFile="PHP-5.6.31-OpenSSL-1.1.0-compatibility-20170801.patch"
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        patch -p1 < ${_bldPth}/aegir/patches/${_patchFile}
      else
        patch -p1 &> /dev/null < ${_bldPth}/aegir/patches/${_patchFile}
      fi
    fi
  fi
  if [ "$1" -lt 74 ]; then
    _PHP_EXTRA="${_PHP_EXTRA} $(_php_freetype_extra)"
  fi
  _PHP_NO_AVIF=NO
  if [ "$1" -gt 80 ]; then
    # Without the libavif GD's AVIF needs (_php_avif_ready), or with an
    # older one, PHP is built without AVIF in GD instead of not at all; the
    # build records that (_php_avif_mark) and is rebuilt once libavif is
    # there (_check_php_avif)
    if _php_avif_ready "$1"; then
      _PHP_EXTRA="${_PHP_EXTRA} --with-avif"
    else
      _PHP_NO_AVIF=YES
      _msg "NOTE: libavif $(_php_avif_min "$1") or newer not found, PHP ${_PHP_VERSION} is built without AVIF"
    fi
  fi
  if [ "${_OS_CODE}" = "excalibur" ] \
    || [ "${_OS_CODE}" = "daedalus" ] \
    || [ "${_OS_CODE}" = "chimaera" ] \
    || [ "${_OS_CODE}" = "beowulf" ] \
    || [ "${_OS_CODE}" = "bookworm" ] \
    || [ "${_OS_CODE}" = "bullseye" ] \
    || [ "${_OS_CODE}" = "buster" ]; then
    if [ "$1" -lt 74 ]; then
      _patchFile="freetype.patch"
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        patch -p1 < ${_bldPth}/aegir/patches/${_patchFile}
      else
        patch -p1 &> /dev/null < ${_bldPth}/aegir/patches/${_patchFile}
      fi
    fi
    if [ "$1" -lt 81 ]; then
      _patchFile="php-8.1-openssl3.patch"
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        patch -p1 < ${_bldPth}/aegir/patches/${_patchFile}
      else
        patch -p1 &> /dev/null < ${_bldPth}/aegir/patches/${_patchFile}
      fi
    fi
  fi
  ### BOA's security backports for this exact release (_php_sec_patches), all
  ### of them or no build: a patch that does not apply exactly (no fuzz, so
  ### no hunk lands in another function) builds nothing, so the build that
  ### runs now keeps serving and the next pass tries again.
  local _secId _secOut
  _PHP_SEC_DONE=""
  for _secId in $(_php_sec_patches); do
    if ! _secOut=$(patch -p1 --fuzz=0 --forward --batch \
      < "${_bldPth}/aegir/patches/php-sec/php-${_PHP_VERSION}-${_secId}.patch" 2>&1); then
      _msg "ALRT: Security patch ${_secId} does not apply to PHP ${_PHP_VERSION}, not building it"
      [ "${_DEBUG_MODE}" = "YES" ] && echo "${_secOut}"
      return 1
    fi
    [ "${_DEBUG_MODE}" = "YES" ] && echo "${_secOut}"
    _PHP_SEC_DONE="${_PHP_SEC_DONE} ${_secId}"
    _msg "INFO: PHP ${_PHP_VERSION} security patch ${_secId} applied"
  done
  if [ "${_OS_CODE}" != "jessie" ] \
    && [ "${_OS_CODE}" != "excalibur" ] \
    && [ "$1" -lt 85 ] \
    && [ ! -e "/root/.rebuild_src_on_auto_before_reboot.info" ] \
    && [ ! -e "/root/.skip-aegir-master-upgrade.cnf" ]; then
    _PHP_EXTRA="${_PHP_EXTRA} \
                --with-imap \
                --with-imap-ssl \
                --with-kerberos"
  fi
  if [ "$1" -lt 85 ]; then
    _PHP_EXTRA="${_PHP_EXTRA} --with-pear --enable-opcache"
  fi
  if [ ! -z "${_PHP_EXTRA}" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      echo "${_PHP_EXTRA}" | fmt -su -w 2500 > /var/backups/php_extra_${_PHP_VERSION}.txt
      _DISPLAY_PHP_EXTRA=$(cat /var/backups/php_extra_${_PHP_VERSION}.txt 2>&1)
      _DISPLAY_PHP_EXTRA=$(echo -n ${_DISPLAY_PHP_EXTRA} | tr -d '\n')
      _msg "INFO: This PHP ${_PHP_VERSION} is built with:"
      _msg "INFO: ${_DISPLAY_PHP_EXTRA}"
    fi
  fi
  ### GCC 14 on Excalibur promotes several legacy-C diagnostics to hard
  ### errors (incompatible-pointer-types, implicit-function-declaration,
  ### implicit-int, int-conversion, return-mismatch); pre-7.4 PHP and its
  ### bundled libs (Zend macros, libmagic) trip them, so relax the full
  ### GCC 14 porting set to warnings for pre-7.4 builds only.
  _LGC_CFL=""
  if [ "${_OS_CODE}" = "excalibur" ] && [ "$1" -lt 74 ]; then
    _LGC_CFL="CFLAGS=\"-g -O2 -Wno-error=incompatible-pointer-types -Wno-error=implicit-function-declaration -Wno-error=implicit-int -Wno-error=int-conversion -Wno-error=return-mismatch -Wno-error=declaration-missing-parameter-type\" "
  fi
  ### PHP 8.4 added Pdo\Sqlite::loadExtension, which loads a native shared
  ### object from any path: sqlite3.extension_dir and open_basedir do not
  ### apply to it, so a pool that disables the exec family could still run
  ### native code through it. Compile that one method out; pdo_sqlite, the
  ### sqlite: DSN and createFunction stay. The system libsqlite3 supports
  ### extension loading, so PHP never sets this define on its own.
  ### _check_php_sqlite_loadext rebuilds a version built before this.
  _PDO_SQL_CFL=""
  if [ "$1" -ge 84 ]; then
    _PDO_SQL_CFL="CPPFLAGS=\"-DPDO_SQLITE_OMIT_LOAD_EXTENSION=1\" "
  fi
  _mrun "${_LGC_CFL}${_PDO_SQL_CFL}${_ICU_CXX_ENV}LIBS=\"-ldl -lpthread\" PKG_CONFIG_PATH=\"${_PKG_CONFIG_PATH}\" ./configure \
                --prefix=/opt/php$1 \
                --enable-fpm \
                --enable-bcmath \
                --enable-calendar \
                --enable-exif \
                --enable-ftp \
                --enable-mbstring \
                --enable-pcntl \
                --enable-soap \
                --with-fpm-group=www-data \
                --with-fpm-user=www-data \
                --with-mysql-sock=/run/mysqld/mysqld.sock \
                --with-mysqli=mysqlnd \
                --with-pdo-mysql=mysqlnd \
                --with-xsl \
                --with-zlib \
                --with-bz2 \
                ${_PHP_EXTRA}"
  if [ -e "/var/opt/php-${_PHP_VERSION}/Makefile" ]; then
    _msg "INFO: Building PHP ${_PHP_VERSION} part 3/3"
    _msg "WAIT: This may take a while, please wait..."
    sed -i "s/^EXTRA_LIBS = \-lcrypt/EXTRA_LIBS = \-llber \-lcrypt/g" /var/opt/php-${_PHP_VERSION}/Makefile
    _mrun "make -j $(nproc)"
    _mrun "make install"
    ldconfig 2> /dev/null
  else
    _msg "WARN: No Makefile, configure for PHP ${_PHP_VERSION} failed"
    _msg "INFO: Waiting 60 seconds before trying again..."
    sleep 60
    _msg "INFO: Building PHP ${_PHP_VERSION} part 2/3 (again)"
    _mrun "make clean"
    _mrun "${_LGC_CFL}${_PDO_SQL_CFL}${_ICU_CXX_ENV}LIBS=\"-ldl -lpthread\" PKG_CONFIG_PATH=\"${_PKG_CONFIG_PATH}\" ./configure \
                --prefix=/opt/php$1 \
                --enable-fpm \
                --enable-bcmath \
                --enable-calendar \
                --enable-exif \
                --enable-ftp \
                --enable-mbstring \
                --enable-pcntl \
                --enable-soap \
                --with-fpm-group=www-data \
                --with-fpm-user=www-data \
                --with-mysql-sock=/run/mysqld/mysqld.sock \
                --with-mysqli=mysqlnd \
                --with-pdo-mysql=mysqlnd \
                --with-xsl \
                --with-zlib \
                ${_PHP_EXTRA}"
    if [ -f "/var/opt/php-${_PHP_VERSION}/Makefile" ]; then
      sed -i "s/^EXTRA_LIBS = \-lcrypt/EXTRA_LIBS = \-llber \-lcrypt/g" /var/opt/php-${_PHP_VERSION}/Makefile
      _msg "INFO: Building PHP ${_PHP_VERSION} part 3/3 (again)"
      _msg "WAIT: This may take a while, please wait..."
      _mrun "make -j $(nproc)"
      _mrun "make install"
      ldconfig 2> /dev/null
    else
      _msg "ALRT: No Makefile, building PHP ${_PHP_VERSION} failed again!"
      _msg "INFO: Waiting 3 minutes for your input or ctrl-c..."
      sleep 180
      _msg "INFO: Moving on..."
    fi
  fi
}

#
# Record PHP $1 as built in this run when this build replaced the binary (its
# inode differs from $2, the one before the build: dpkg and make install both
# write a new file and rename it into place) and the new binary runs and
# reports the wanted version. A force (an operator's, a full reinstall, the
# first run after a major OS upgrade) then does not build that version again
# in the same run; the record starts again where a major OS upgrade step
# starts or ends. A failed build leaves the old binary, often at the same
# release: it drops the version from the record, so it keeps its retry. In the
# run that follows a major OS upgrade the record is also kept as a marker file.
_php_note_build() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_note_build $1"
  fi
  local _mrk="${_pthLog}/re-installed-php${1}-on-post_major_os_upgrade.info"
  local _itd
  local _ino
  local _v
  local _keep=""
  local _logArc
  _itd=$(/opt/php$1/bin/php -v 2>/dev/null | grep -E 'PHP [758]' | awk '{print $2}')
  _ino=$(stat -c %i "/opt/php$1/bin/php" 2>/dev/null)
  if [ -n "${_PHP_VERSION}" ] && [ "${_itd}" = "${_PHP_VERSION}" ] \
    && [ -n "${_ino}" ] && [ "${_ino}" != "${2}" ]; then
    _PHP_BUILT_IN_RUN="${_PHP_BUILT_IN_RUN} $1"
    if [ -e "/root/.run_post_major_os_upgrade.info" ]; then
      touch "${_mrk}"
    fi
    # What the old binary logged says nothing about this one, and the run
    # sweeps the logs aside at its end, not after each build: an OnigEncoding
    # line left there would make _check_php_broken_segfault rebuild it again
    # in this run.
    # The copy gets its own name, or the end-of-run move into the same
    # directory would replace it with the new binary's log. An empty log is
    # left in place: the PHP monitor reloads a version whose log is missing.
    if [ -e "/var/log/php/php$1-fpm-error.log" ]; then
      _logArc="/var/backups/php-logs/${_NOW:-$(date +%y%m%d-%H%M%S)}"
      mkdir -p "${_logArc}"
      mv -f "/var/log/php/php$1-fpm-error.log" \
        "${_logArc}/php$1-fpm-error-pre-build-$(date +%H%M%S).log" &> /dev/null
      touch "/var/log/php/php$1-fpm-error.log"
      chmod 600 "/var/log/php/php$1-fpm-error.log"
    fi
  else
    for _v in ${_PHP_BUILT_IN_RUN}; do
      [ "${_v}" = "$1" ] || _keep="${_keep} ${_v}"
    done
    _PHP_BUILT_IN_RUN="${_keep}"
    if [ -e "/root/.run_post_major_os_upgrade.info" ]; then
      rm -f "${_mrk}"
    fi
  fi
}

_install_php_multi() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _install_php_multi $1"
  fi
  local _binIno
  _binIno=$(stat -c %i "/opt/php$1/bin/php" 2>/dev/null)
  _if_to_do_fix
  # Prebuilt package path (_USE_PREBUILT_PKGS): replaces only the source
  # build; the shared post-install below (CLI/phpize symlinks, extensions,
  # FPM init script) runs unchanged for both paths.
  _PHP_DEB_INSTALLED=NO
  if [ "${_USE_PREBUILT_PKGS}" = "YES" ]; then
    _install_php_deb "$1"
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      if [ -e "/var/opt/php$1-pre-deb" ]; then
        _msg "INFO: PHP $1 pre-deb copy after the package step: left"
      else
        _msg "INFO: PHP $1 pre-deb copy after the package step: none"
      fi
    fi
  fi
  if [ "${_PHP_DEB_INSTALLED}" = "NO" ]; then
    # A prebuilt package that failed its check was purged and the previous
    # build put back, as the same files or as a copy with new inodes; measure
    # what the source build will replace, not what was there before.
    _binIno=$(stat -c %i "/opt/php$1/bin/php" 2>/dev/null)
    _install_php_multi_src "$1"
    # make and make install run under _mrun, which never fails. make install
    # writes each file new and renames it into place, so a build that
    # installed nothing leaves no binary or the one it should have replaced.
    if [ ! -x "/opt/php$1/bin/php" ]; then
      _msg "ALRT: Building PHP ${_PHP_VERSION} failed, /opt/php$1 has no PHP binary"
    elif [ -n "${_binIno}" ] \
      && [ "$(stat -c %i "/opt/php$1/bin/php" 2>/dev/null)" = "${_binIno}" ]; then
      _msg "ALRT: Building PHP ${_PHP_VERSION} failed, the previous build in /opt/php$1 keeps serving"
    else
      _php_sec_mark "$1"
      _php_avif_mark "$1"
    fi
  fi
  if [ -x "/opt/php$1/bin/php" ]; then
    rm -f /usr/bin/php
    rm -f /usr/bin/php-cli
    ln -sfn /opt/php$1/bin/php /usr/bin/php
    ln -sfn /opt/php$1/bin/php /usr/bin/php-cli
    if [ -x "/opt/php$1/bin/phpize" ]; then
      rm -f /usr/bin/phpize
      ln -sfn /opt/php$1/bin/phpize /usr/bin/phpize
    fi
    if [ -x "/opt/php$1/bin/php-config" ]; then
      rm -f /usr/bin/php-config
      ln -sfn /opt/php$1/bin/php-config /usr/bin/php-config
    fi
    _T_PHP_VRN="${_PHP_VERSION}"
    _T_PHP_PTH="/opt/php$1/bin"
    _T_PHP_CFG="/opt/php$1/bin/php-config"
    _THIS_PHP_EXT_DIR=
    if [ "$1" = "56" ]; then
      _THIS_PHP_EXT_DIR="/opt/php56/lib/php/extensions/no-debug-non-zts-${_PHP56_API}"
    elif [ "$1" = "70" ]; then
      _THIS_PHP_EXT_DIR="/opt/php70/lib/php/extensions/no-debug-non-zts-${_PHP70_API}"
    elif [ "$1" = "71" ]; then
      _THIS_PHP_EXT_DIR="/opt/php71/lib/php/extensions/no-debug-non-zts-${_PHP71_API}"
    elif [ "$1" = "72" ]; then
      _THIS_PHP_EXT_DIR="/opt/php72/lib/php/extensions/no-debug-non-zts-${_PHP72_API}"
    elif [ "$1" = "73" ]; then
      _THIS_PHP_EXT_DIR="/opt/php73/lib/php/extensions/no-debug-non-zts-${_PHP73_API}"
    elif [ "$1" = "74" ]; then
      _THIS_PHP_EXT_DIR="/opt/php74/lib/php/extensions/no-debug-non-zts-${_PHP74_API}"
    elif [ "$1" = "80" ]; then
      _THIS_PHP_EXT_DIR="/opt/php80/lib/php/extensions/no-debug-non-zts-${_PHP80_API}"
    elif [ "$1" = "81" ]; then
      _THIS_PHP_EXT_DIR="/opt/php81/lib/php/extensions/no-debug-non-zts-${_PHP81_API}"
    elif [ "$1" = "82" ]; then
      _THIS_PHP_EXT_DIR="/opt/php82/lib/php/extensions/no-debug-non-zts-${_PHP82_API}"
    elif [ "$1" = "83" ]; then
      _THIS_PHP_EXT_DIR="/opt/php83/lib/php/extensions/no-debug-non-zts-${_PHP83_API}"
    elif [ "$1" = "84" ]; then
      _THIS_PHP_EXT_DIR="/opt/php84/lib/php/extensions/no-debug-non-zts-${_PHP84_API}"
    elif [ "$1" = "85" ]; then
      _THIS_PHP_EXT_DIR="/opt/php85/lib/php/extensions/no-debug-non-zts-${_PHP85_API}"
    elif [ "$1" = "86" ]; then
      _THIS_PHP_EXT_DIR="/opt/php86/lib/php/extensions/no-debug-non-zts-${_PHP86_API}"
    fi
    if [ ! -z "${_THIS_PHP_EXT_DIR}" ]; then
      _install_php_extensions "$1"
    else
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "WARN: _THIS_PHP_EXT_DIR for PHP $1 empty in _install_php_multi"
      fi
    fi
    rm -f /etc/init.d/php$1-fpm*
    cp -af ${_locCnf}/php/php$1-fpm /etc/init.d/php$1-fpm
    chmod 755 /etc/init.d/php$1-fpm
    _php_note_build "$1" "${_binIno}"
    _mrun "update-rc.d php$1-fpm defaults"
  fi
}

#
# Update PHP extensions
_php_multi_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_multi_update $1"
  fi
  _T_PHP_VRN="${_PHP_VERSION}"
  _T_PHP_PTH="/opt/php$1/bin"
  _T_PHP_CFG="/opt/php$1/bin/php-config"
  _THIS_PHP_EXT_DIR=
  if [ "$1" = "56" ]; then
    _THIS_PHP_EXT_DIR="/opt/php56/lib/php/extensions/no-debug-non-zts-${_PHP56_API}"
  elif [ "$1" = "70" ]; then
    _THIS_PHP_EXT_DIR="/opt/php70/lib/php/extensions/no-debug-non-zts-${_PHP70_API}"
  elif [ "$1" = "71" ]; then
    _THIS_PHP_EXT_DIR="/opt/php71/lib/php/extensions/no-debug-non-zts-${_PHP71_API}"
  elif [ "$1" = "72" ]; then
    _THIS_PHP_EXT_DIR="/opt/php72/lib/php/extensions/no-debug-non-zts-${_PHP72_API}"
  elif [ "$1" = "73" ]; then
    _THIS_PHP_EXT_DIR="/opt/php73/lib/php/extensions/no-debug-non-zts-${_PHP73_API}"
  elif [ "$1" = "74" ]; then
    _THIS_PHP_EXT_DIR="/opt/php74/lib/php/extensions/no-debug-non-zts-${_PHP74_API}"
  elif [ "$1" = "80" ]; then
    _THIS_PHP_EXT_DIR="/opt/php80/lib/php/extensions/no-debug-non-zts-${_PHP80_API}"
  elif [ "$1" = "81" ]; then
    _THIS_PHP_EXT_DIR="/opt/php81/lib/php/extensions/no-debug-non-zts-${_PHP81_API}"
  elif [ "$1" = "82" ]; then
    _THIS_PHP_EXT_DIR="/opt/php82/lib/php/extensions/no-debug-non-zts-${_PHP82_API}"
  elif [ "$1" = "83" ]; then
    _THIS_PHP_EXT_DIR="/opt/php83/lib/php/extensions/no-debug-non-zts-${_PHP83_API}"
  elif [ "$1" = "84" ]; then
    _THIS_PHP_EXT_DIR="/opt/php84/lib/php/extensions/no-debug-non-zts-${_PHP84_API}"
  elif [ "$1" = "85" ]; then
    _THIS_PHP_EXT_DIR="/opt/php85/lib/php/extensions/no-debug-non-zts-${_PHP85_API}"
  elif [ "$1" = "86" ]; then
    _THIS_PHP_EXT_DIR="/opt/php86/lib/php/extensions/no-debug-non-zts-${_PHP86_API}"
  fi
  if [ ! -z "${_THIS_PHP_EXT_DIR}" ]; then
    _php_extensions_update "$1"
  else
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "WARN: _THIS_PHP_EXT_DIR for PHP $1 empty in _php_multi_update"
    fi
  fi
}

#
# Update New Relic key if outdated.
_newrelic_key_check() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _newrelic_key_check"
  fi
  _NR_KEY_UPDATED=NO
  local _key_path="/etc/apt/keyrings/newrelic.gpg"
  local _key_url_upstream="https://download.newrelic.com/NEWRELIC_APT_2DAD550E.public"
  local _key_url_mirror="${_urlDev}/newrelic-key-${_NEWRELIC_KEY_FILE}.gpg"
  local _key_fpr="2EA7DB7738A22D92945E8EC732FA4C172DAD550E"
  local _tmp_key_raw _tmp_key
  local _fp_installed=""
  _tmp_key_raw=$(mktemp /tmp/newrelic-key-XXXXXX.raw)
  _tmp_key=$(mktemp /tmp/newrelic-key-XXXXXX.gpg)

  curl ${_crlGet} "${_key_url_upstream}" -o "${_tmp_key_raw}"
  if [ ! -s "${_tmp_key_raw}" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: New Relic upstream unreachable, trying mirror: ${_key_url_mirror}"
    fi
    curl ${_crlGet} "${_key_url_mirror}" -o "${_tmp_key_raw}"
    if declare -F _boa_sign_dl > /dev/null; then
      _boa_sign_dl "${_key_url_mirror}" "${_tmp_key_raw}"
    fi
  fi

  if [ ! -s "${_tmp_key_raw}" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Cannot fetch New Relic APT key from upstream or mirror"
    fi
    rm -f "${_tmp_key_raw}" "${_tmp_key}"
    return 1
  fi

  # The key by its full fingerprint, alone: one fetched from the vendor is
  # vouched for by no signed list of ours
  if ! _apt_key_pinned "${_GPG}" "${_tmp_key_raw}" "${_tmp_key}" "${_key_fpr}"; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Downloaded key is not the New Relic APT key ${_key_fpr}"
    fi
    rm -f "${_tmp_key_raw}" "${_tmp_key}"
    return 1
  fi

  # Installed as current only when it holds that key alone
  if [ -e "${_key_path}" ]; then
    _fp_installed=$(${_GPG} --with-colons --import-options show-only \
      --import "${_key_path}" 2>/dev/null \
      | awk -F: '$1 == "pub" { p = 1; next } p && $1 == "fpr" { print $10; p = 0 }')
  fi

  if [ "${_fp_installed}" != "${_key_fpr}" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: New Relic APT key missing or outdated — reinstalling"
    fi
    mv -f "${_tmp_key}" "${_key_path}"
    chmod 0644 "${_key_path}"
    _NR_KEY_UPDATED=YES
  else
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: New Relic APT key is current"
    fi
  fi

  rm -f "${_tmp_key_raw}" "${_tmp_key}"
}

#
# Update New Relic.
_newrelic_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _newrelic_update"
  fi
  ###--------------------###
  _X86_64_TEST=$(uname -m)
  if [ "${_X86_64_TEST}" = "x86_64" ]; then
    _SYSTEM_ARCH="x64"
  else
    _SYSTEM_ARCH="x32"
  fi
  if [ ! -z "${_NEWRELIC_KEY}" ] && [ "${_SYSTEM_ARCH}" = "x64" ]; then
    if [ -x "/usr/bin/gpg2" ]; then
      _GPG=gpg2
    else
      _GPG=gpg
    fi
    _NEWRELIC_KEYS_SIG="548C16BF"
    _NEWRELIC_KEY_FILE="apt-2DAD550E"
    _nrList="/etc/apt/sources.list.d/newrelic.list"
    if [ -e "/etc/newrelic/newrelic.cfg" ] \
      || [ -e "/etc/apt/sources.list.d/newrelic.list" ]; then
      _msg "INFO: Uninstalling previous version of New Relic Apps Monitor..."
      cd /var/opt
      if [ ! -e "/etc/apt/keyrings" ]; then
        mkdir -m 0755 -p /etc/apt/keyrings
      fi
      if [ -e "/etc/apt/trusted.gpg.d/newrelic.gpg" ]; then
        rm -f /etc/apt/trusted.gpg.d/newrelic.gpg*
      fi
      if [ -e "/etc/apt/keyrings/newrelic-key-${_NEWRELIC_KEYS_SIG}.gpg" ]; then
        rm -f /etc/apt/keyrings/newrelic-key-${_NEWRELIC_KEYS_SIG}.gpg
      fi
      apt-key del ${_NEWRELIC_KEYS_SIG} &> /dev/null
      _newrelic_key_check
      _apt_clean_update
      _mrun "${_RMAPP} newrelic-php5 \
        newrelic-php5-common \
        newrelic-daemon \
        newrelic-sysmond"
      mkdir -p ${_vBs}/nr
      mv -f /etc/newrelic \
        ${_vBs}/nr/etc-newrelic-pre-${_xSrl}-${_X_VERSION}-${_NOW} &> /dev/null
      _pthNrx="lib/php/extensions/no-debug-non-zts"
      _PHP_EXT_DIR_86="/opt/php86/${_pthNrx}-${_PHP86_API}"
      _PHP_EXT_DIR_85="/opt/php85/${_pthNrx}-${_PHP85_API}"
      _PHP_EXT_DIR_84="/opt/php84/${_pthNrx}-${_PHP84_API}"
      _PHP_EXT_DIR_83="/opt/php83/${_pthNrx}-${_PHP83_API}"
      _PHP_EXT_DIR_82="/opt/php82/${_pthNrx}-${_PHP82_API}"
      _PHP_EXT_DIR_81="/opt/php81/${_pthNrx}-${_PHP81_API}"
      _PHP_EXT_DIR_80="/opt/php80/${_pthNrx}-${_PHP80_API}"
      _PHP_EXT_DIR_74="/opt/php74/${_pthNrx}-${_PHP74_API}"
      _PHP_EXT_DIR_73="/opt/php73/${_pthNrx}-${_PHP73_API}"
      _PHP_EXT_DIR_72="/opt/php72/${_pthNrx}-${_PHP72_API}"
      _msg "INFO: Installing latest version of New Relic Apps Monitor..."
      echo "## New Relic APT Repository" > ${_nrList}
      if [ -e "/etc/apt/keyrings/newrelic.gpg" ]; then
        echo "deb [signed-by=/etc/apt/keyrings/newrelic.gpg] http://apt.newrelic.com/debian/ newrelic non-free" >> ${_nrList}
      else
        echo "deb http://apt.newrelic.com/debian/ newrelic non-free" >> ${_nrList}
      fi
      _apt_clean_update
      _mrun "apt-get install newrelic-php5-common ${_nrmUpArg}"
      _mrun "apt-get install newrelic-daemon ${_nrmUpArg}"
      _mrun "apt-get install newrelic-php5 ${_nrmUpArg}"
      # cd /var/opt
      # rm -rf /opt/newrelic*
      # wget ${_wgetGet} ${_urlDev}/newrelic-php5-common_${_NEW_RELIC_VRN}_all.deb
      # wget ${_wgetGet} ${_urlDev}/newrelic-daemon_${_NEW_RELIC_VRN}_all.deb
      # wget ${_wgetGet} ${_urlDev}/newrelic-php5_${_NEW_RELIC_VRN}_all.deb
      # dpkg -i /var/opt/newrelic-php5-common_${_NEW_RELIC_VRN}_all.deb &> /dev/null
      # dpkg -i /var/opt/newrelic-daemon_${_NEW_RELIC_VRN}_amd64.deb &> /dev/null
      # dpkg -i /var/opt/newrelic-php5_${_NEW_RELIC_VRN}_amd64.deb &> /dev/null
      NR_PHPLIST="/opt/php72/bin:/opt/php73/bin:/opt/php74/bin:/opt/php80/bin:/opt/php81/bin:/opt/php82/bin:/opt/php83/bin:/opt/php84/bin:/opt/php85/bin:/opt/php86/bin"
      NR_SILENT="silent"
      export NR_INSTALL_PHPLIST="${NR_PHPLIST}"
      export NR_INSTALL_SILENT="${NR_SILENT}"
      newrelic-install install &> /dev/null
      _X86_64_TEST=$(uname -m)
      if [ "${_X86_64_TEST}" = "x86_64" ]; then
        _SYSTEM_ARCH="x64"
      else
        _SYSTEM_ARCH="x32"
      fi
      _pthNra="/usr/lib/newrelic-php5/agent"
      if [ -e "${_PHP_EXT_DIR_86}" ] && [ ! -e "${_PHP_EXT_DIR_86}/newrelic.so" ] \
        && [ -e "${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP86_API}.so" ]; then
        ln -sfn ${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP86_API}.so \
          ${_PHP_EXT_DIR_86}/newrelic.so
      fi
      if [ -e "${_PHP_EXT_DIR_85}" ] && [ ! -e "${_PHP_EXT_DIR_85}/newrelic.so" ] \
        && [ -e "${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP85_API}.so" ]; then
        ln -sfn ${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP85_API}.so \
          ${_PHP_EXT_DIR_85}/newrelic.so
      fi
      if [ -e "${_PHP_EXT_DIR_84}" ] && [ ! -e "${_PHP_EXT_DIR_84}/newrelic.so" ] \
        && [ -e "${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP84_API}.so" ]; then
        ln -sfn ${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP84_API}.so \
          ${_PHP_EXT_DIR_84}/newrelic.so
      fi
      if [ -e "${_PHP_EXT_DIR_83}" ] && [ ! -e "${_PHP_EXT_DIR_83}/newrelic.so" ] \
        && [ -e "${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP83_API}.so" ]; then
        ln -sfn ${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP83_API}.so \
          ${_PHP_EXT_DIR_83}/newrelic.so
      fi
      if [ -e "${_PHP_EXT_DIR_82}" ] && [ ! -e "${_PHP_EXT_DIR_82}/newrelic.so" ] \
        && [ -e "${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP82_API}.so" ]; then
        ln -sfn ${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP82_API}.so \
          ${_PHP_EXT_DIR_82}/newrelic.so
      fi
      if [ -e "${_PHP_EXT_DIR_81}" ] && [ ! -e "${_PHP_EXT_DIR_81}/newrelic.so" ] \
        && [ -e "${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP81_API}.so" ]; then
        ln -sfn ${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP81_API}.so \
          ${_PHP_EXT_DIR_81}/newrelic.so
      fi
      if [ -e "${_PHP_EXT_DIR_80}" ] && [ ! -e "${_PHP_EXT_DIR_80}/newrelic.so" ] \
        && [ -e "${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP80_API}.so" ]; then
        ln -sfn ${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP80_API}.so \
          ${_PHP_EXT_DIR_80}/newrelic.so
      fi
      if [ -e "${_PHP_EXT_DIR_74}" ] && [ ! -e "${_PHP_EXT_DIR_74}/newrelic.so" ] \
        && [ -e "${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP74_API}.so" ]; then
        ln -sfn ${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP74_API}.so \
          ${_PHP_EXT_DIR_74}/newrelic.so
      fi
      if [ -e "${_PHP_EXT_DIR_73}" ] && [ ! -e "${_PHP_EXT_DIR_73}/newrelic.so" ] \
        && [ -e "${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP73_API}.so" ]; then
        ln -sfn ${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP73_API}.so \
          ${_PHP_EXT_DIR_73}/newrelic.so
      fi
      if [ -e "${_PHP_EXT_DIR_72}" ] && [ ! -e "${_PHP_EXT_DIR_72}/newrelic.so" ] \
        && [ -e "${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP72_API}.so" ]; then
        ln -sfn ${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP72_API}.so \
          ${_PHP_EXT_DIR_72}/newrelic.so
      fi
      if [ ! -e "/etc/newrelic/newrelic.cfg" ]; then
        echo "## New Relic Configuration" > \
          /etc/newrelic/newrelic.cfg
        echo "license_key=${_NEWRELIC_KEY}" >> \
          /etc/newrelic/newrelic.cfg
        echo "pidfile=/run/newrelic-daemon.pid" >> \
          /etc/newrelic/newrelic.cfg
        echo "logfile=/var/log/newrelic/newrelic-daemon.log" >> \
          /etc/newrelic/newrelic.cfg
        echo "loglevel=error" >> \
          /etc/newrelic/newrelic.cfg
      else
        sed -i "s/REPLACE_WITH_REAL_KEY/${_NEWRELIC_KEY}/g" \
          /etc/newrelic/newrelic.cfg &> /dev/null
        wait
      fi
      sed -i "s/REPLACE_WITH_REAL_KEY/${_NEWRELIC_KEY}/g" \
        /etc/newrelic/nrsysmond.cfg &> /dev/null
      wait
    fi
  fi
}

#
# Install New Relic.
_if_install_php_newrelic() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_install_php_newrelic"
  fi
  ###--------------------###
  _X86_64_TEST=$(uname -m)
  if [ "${_X86_64_TEST}" = "x86_64" ]; then
    _SYSTEM_ARCH="x64"
  else
    _SYSTEM_ARCH="x32"
  fi
  if [ ! -z "${_NEWRELIC_KEY}" ] && [ "${_SYSTEM_ARCH}" = "x64" ]; then
    if [ -x "/usr/bin/gpg2" ]; then
      _GPG=gpg2
    else
      _GPG=gpg
    fi
    _MULTI_NR=NO
    _NR_KEY_UPDATED=NO
    _NEWRELIC_KEYS_SIG="548C16BF"
    _NEWRELIC_KEY_FILE="apt-2DAD550E"
    _nrList="/etc/apt/sources.list.d/newrelic.list"
    _NR_INST_V=""
    _NRS_BIN="$(which newrelic-daemon 2>/dev/null)"
    if [ ! -z "${_NRS_BIN}" ]; then
      _NR_INST_V=$(newrelic-daemon --version 2>&1 \
        | tr -d "\n" \
        | cut -d" " -f5 \
        | awk '{ print $1}' \
        | cut -d"-" -f1 \
        | awk '{ print $1}' 2>&1)
    fi
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      if [ ! -z "${_NR_INST_V}" ]; then
        _msg "INFO: New Relic installed: ${_NR_INST_V} target: ${_NEW_RELIC_VRN}"
      else
        _msg "INFO: New Relic not installed, target: ${_NEW_RELIC_VRN}"
      fi
    fi
    if [ ! -e "/etc/apt/keyrings" ]; then
      mkdir -m 0755 -p /etc/apt/keyrings
    fi
    if [ -e "/etc/apt/trusted.gpg.d/newrelic.gpg" ]; then
      rm -f /etc/apt/trusted.gpg.d/newrelic.gpg*
    fi
    if [ -e "/etc/apt/keyrings/newrelic-key-${_NEWRELIC_KEYS_SIG}.gpg" ]; then
      rm -f /etc/apt/keyrings/newrelic-key-${_NEWRELIC_KEYS_SIG}.gpg
    fi
    apt-key del ${_NEWRELIC_KEYS_SIG} &> /dev/null
    _newrelic_key_check
    _PHP_EXT_DIR_86="/opt/php86/lib/php/extensions/no-debug-non-zts-${_PHP86_API}"
    _PHP_EXT_DIR_85="/opt/php85/lib/php/extensions/no-debug-non-zts-${_PHP85_API}"
    _PHP_EXT_DIR_84="/opt/php84/lib/php/extensions/no-debug-non-zts-${_PHP84_API}"
    _PHP_EXT_DIR_83="/opt/php83/lib/php/extensions/no-debug-non-zts-${_PHP83_API}"
    _PHP_EXT_DIR_82="/opt/php82/lib/php/extensions/no-debug-non-zts-${_PHP82_API}"
    _PHP_EXT_DIR_81="/opt/php81/lib/php/extensions/no-debug-non-zts-${_PHP81_API}"
    _PHP_EXT_DIR_80="/opt/php80/lib/php/extensions/no-debug-non-zts-${_PHP80_API}"
    _PHP_EXT_DIR_74="/opt/php74/lib/php/extensions/no-debug-non-zts-${_PHP74_API}"
    _PHP_EXT_DIR_73="/opt/php73/lib/php/extensions/no-debug-non-zts-${_PHP73_API}"
    _PHP_EXT_DIR_72="/opt/php72/lib/php/extensions/no-debug-non-zts-${_PHP72_API}"
    if [ -e "${_PHP_EXT_DIR_86}" ] \
      && [ ! -e "${_PHP_EXT_DIR_86}/newrelic.so" ] \
      && ls /usr/lib/newrelic-php5/agent/*/newrelic-${_PHP86_API}.so &> /dev/null; then
      _MULTI_NR=YES
    fi
    if [ -e "${_PHP_EXT_DIR_85}" ] \
      && [ ! -e "${_PHP_EXT_DIR_85}/newrelic.so" ]; then
      _MULTI_NR=YES
    fi
    if [ -e "${_PHP_EXT_DIR_84}" ] \
      && [ ! -e "${_PHP_EXT_DIR_84}/newrelic.so" ]; then
      _MULTI_NR=YES
    fi
    if [ -e "${_PHP_EXT_DIR_83}" ] \
      && [ ! -e "${_PHP_EXT_DIR_83}/newrelic.so" ]; then
      _MULTI_NR=YES
    fi
    if [ -e "${_PHP_EXT_DIR_82}" ] \
      && [ ! -e "${_PHP_EXT_DIR_82}/newrelic.so" ]; then
      _MULTI_NR=YES
    fi
    if [ -e "${_PHP_EXT_DIR_81}" ] \
      && [ ! -e "${_PHP_EXT_DIR_81}/newrelic.so" ]; then
      _MULTI_NR=YES
    fi
    if [ -e "${_PHP_EXT_DIR_80}" ] \
      && [ ! -e "${_PHP_EXT_DIR_80}/newrelic.so" ]; then
      _MULTI_NR=YES
    fi
    if [ -e "${_PHP_EXT_DIR_74}" ] \
      && [ ! -e "${_PHP_EXT_DIR_74}/newrelic.so" ]; then
      _MULTI_NR=YES
    fi
    if [ -e "${_PHP_EXT_DIR_73}" ] \
      && [ ! -e "${_PHP_EXT_DIR_73}/newrelic.so" ]; then
      _MULTI_NR=YES
    fi
    if [ -e "${_PHP_EXT_DIR_72}" ] \
      && [ ! -e "${_PHP_EXT_DIR_72}/newrelic.so" ]; then
      _MULTI_NR=YES
    fi
    if [ "${_MULTI_NR}" = "YES" ] \
      || [ "${_NR_KEY_UPDATED}" = "YES" ] \
      || [ ! -e "${_pthLog}/newrelic-${_xSrl}-${_X_VERSION}.log" ] \
      || [ ! -e "/etc/newrelic/newrelic.cfg" ] \
      || [ ! -e "/etc/newrelic/nrsysmond.cfg" ] \
      || [ ! -e "/etc/apt/keyrings/newrelic.gpg" ] \
      || [ ! -e "/etc/apt/sources.list.d/newrelic.list" ]; then
      if [ -z "${_NR_INST_V}" ] \
        || [ "${_NR_INST_V}" != "${_NEW_RELIC_VRN}" ] \
        || [ "${_NR_KEY_UPDATED}" = "YES" ]; then
        _msg "INFO: Installing New Relic Apps Monitor ${_NEW_RELIC_VRN}..."
      elif [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: New Relic ${_NR_INST_V} current, checking extensions and config..."
      fi
      cd /var/opt
      echo "## New Relic APT Repository" > ${_nrList}
      if [ -e "/etc/apt/keyrings/newrelic.gpg" ]; then
        echo "deb [signed-by=/etc/apt/keyrings/newrelic.gpg] http://apt.newrelic.com/debian/ newrelic non-free" >> ${_nrList}
      else
        echo "deb http://apt.newrelic.com/debian/ newrelic non-free" >> ${_nrList}
      fi
      _apt_clean_update
      _mrun "apt-get install newrelic-php5-common ${_nrmUpArg}"
      _mrun "apt-get install newrelic-daemon ${_nrmUpArg}"
      _mrun "apt-get install newrelic-php5 ${_nrmUpArg}"
      # cd /var/opt
      # rm -rf /opt/newrelic*
      # wget ${_wgetGet} ${_urlDev}/newrelic-php5-common_${_NEW_RELIC_VRN}_all.deb
      # wget ${_wgetGet} ${_urlDev}/newrelic-daemon_${_NEW_RELIC_VRN}_all.deb
      # wget ${_wgetGet} ${_urlDev}/newrelic-php5_${_NEW_RELIC_VRN}_all.deb
      # dpkg -i /var/opt/newrelic-php5-common_${_NEW_RELIC_VRN}_all.deb &> /dev/null
      # dpkg -i /var/opt/newrelic-daemon_${_NEW_RELIC_VRN}_amd64.deb &> /dev/null
      # dpkg -i /var/opt/newrelic-php5_${_NEW_RELIC_VRN}_amd64.deb &> /dev/null
      if [ "${_MULTI_NR}" = "YES" ] \
        || [ "${_NR_KEY_UPDATED}" = "YES" ]; then
        _msg "INFO: Installing latest version of New Relic Apps Monitor..."
        NR_PHPLIST="/opt/php72/bin:/opt/php73/bin:/opt/php74/bin:/opt/php80/bin:/opt/php81/bin:/opt/php82/bin:/opt/php83/bin:/opt/php84/bin:/opt/php85/bin:/opt/php86/bin"
        NR_SILENT="silent"
        export NR_INSTALL_PHPLIST="${NR_PHPLIST}"
        export NR_INSTALL_SILENT="${NR_SILENT}"
        newrelic-install install &> /dev/null
        _X86_64_TEST=$(uname -m)
        if [ "${_X86_64_TEST}" = "x86_64" ]; then
          _SYSTEM_ARCH="x64"
        else
          _SYSTEM_ARCH="x32"
        fi
        _pthNra="/usr/lib/newrelic-php5/agent"
        if [ -e "${_PHP_EXT_DIR_86}" ] && [ ! -e "${_PHP_EXT_DIR_86}/newrelic.so" ] \
          && [ -e "${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP86_API}.so" ]; then
          ln -sfn ${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP86_API}.so \
            ${_PHP_EXT_DIR_86}/newrelic.so
        fi
        if [ -e "${_PHP_EXT_DIR_85}" ] && [ ! -e "${_PHP_EXT_DIR_85}/newrelic.so" ] \
          && [ -e "${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP85_API}.so" ]; then
          ln -sfn ${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP85_API}.so \
            ${_PHP_EXT_DIR_85}/newrelic.so
        fi
        if [ -e "${_PHP_EXT_DIR_84}" ] && [ ! -e "${_PHP_EXT_DIR_84}/newrelic.so" ] \
          && [ -e "${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP84_API}.so" ]; then
          ln -sfn ${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP84_API}.so \
            ${_PHP_EXT_DIR_84}/newrelic.so
        fi
        if [ -e "${_PHP_EXT_DIR_83}" ] && [ ! -e "${_PHP_EXT_DIR_83}/newrelic.so" ] \
          && [ -e "${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP83_API}.so" ]; then
          ln -sfn ${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP83_API}.so \
            ${_PHP_EXT_DIR_83}/newrelic.so
        fi
        if [ -e "${_PHP_EXT_DIR_82}" ] && [ ! -e "${_PHP_EXT_DIR_82}/newrelic.so" ] \
          && [ -e "${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP82_API}.so" ]; then
          ln -sfn ${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP82_API}.so \
            ${_PHP_EXT_DIR_82}/newrelic.so
        fi
        if [ -e "${_PHP_EXT_DIR_81}" ] && [ ! -e "${_PHP_EXT_DIR_81}/newrelic.so" ] \
          && [ -e "${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP81_API}.so" ]; then
          ln -sfn ${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP81_API}.so \
            ${_PHP_EXT_DIR_81}/newrelic.so
        fi
        if [ -e "${_PHP_EXT_DIR_80}" ] && [ ! -e "${_PHP_EXT_DIR_80}/newrelic.so" ] \
          && [ -e "${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP80_API}.so" ]; then
          ln -sfn ${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP80_API}.so \
            ${_PHP_EXT_DIR_80}/newrelic.so
        fi
        if [ -e "${_PHP_EXT_DIR_74}" ] && [ ! -e "${_PHP_EXT_DIR_74}/newrelic.so" ] \
          && [ -e "${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP74_API}.so" ]; then
          ln -sfn ${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP74_API}.so \
            ${_PHP_EXT_DIR_74}/newrelic.so
        fi
        if [ -e "${_PHP_EXT_DIR_73}" ] && [ ! -e "${_PHP_EXT_DIR_73}/newrelic.so" ] \
          && [ -e "${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP73_API}.so" ]; then
          ln -sfn ${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP73_API}.so \
            ${_PHP_EXT_DIR_73}/newrelic.so
        fi
        if [ -e "${_PHP_EXT_DIR_72}" ] && [ ! -e "${_PHP_EXT_DIR_72}/newrelic.so" ] \
          && [ -e "${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP72_API}.so" ]; then
          ln -sfn ${_pthNra}/${_SYSTEM_ARCH}/newrelic-${_PHP72_API}.so \
            ${_PHP_EXT_DIR_72}/newrelic.so
        fi
        if [ ! -e "/etc/newrelic/newrelic.cfg" ]; then
          echo "## New Relic Configuration" > \
            /etc/newrelic/newrelic.cfg
          echo "license_key=${_NEWRELIC_KEY}" >> \
            /etc/newrelic/newrelic.cfg
          echo "pidfile=/run/newrelic-daemon.pid" >> \
            /etc/newrelic/newrelic.cfg
          echo "logfile=/var/log/newrelic/newrelic-daemon.log" >> \
            /etc/newrelic/newrelic.cfg
          echo "loglevel=error" >> \
            /etc/newrelic/newrelic.cfg
        else
          sed -i "s/REPLACE_WITH_REAL_KEY/${_NEWRELIC_KEY}/g" \
            /etc/newrelic/newrelic.cfg &> /dev/null
          wait
        fi
        sed -i "s/REPLACE_WITH_REAL_KEY/${_NEWRELIC_KEY}/g" \
          /etc/newrelic/nrsysmond.cfg &> /dev/null
        wait
      fi
    fi
    # the agent's versions are listed above; 8.6 is not one of them
    if [ -x "/opt/php86/bin/php" ] \
      && [ ! -e "/opt/php86/lib/php/extensions/no-debug-non-zts-${_PHP86_API}/newrelic.so" ]; then
      _php86_note_once newrelic \
        "New Relic is not enabled for PHP ${_PHP86_VRN}: no agent build for it is checked yet"
    fi
    touch ${_pthLog}/newrelic-${_xSrl}-${_X_VERSION}.log
  fi
}

#
# Exit 1 when PHP $1 was built from sources without AVIF (boa-no-avif), its
# GD still lacks it and pkg-config finds a new enough libavif now: a pass on
# which the libavif-dev install failed is healed by the next one. On a host
# whose packages carry no libavif it never fires.
_check_php_avif() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _check_php_avif $1"
  fi
  local _av
  [ -e "/opt/php${1}/lib/boa-no-avif" ] || return 0
  _php_avif_ready "$1" || return 0
  _av=$("/opt/php${1}/bin/php" -r 'echo function_exists("imageavif") ? "avif:on" : "avif:off";' 2>/dev/null)
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: PHP $1 GD AVIF probe: ${_av:-no answer}"
  fi
  if [[ "${_av}" =~ "avif:off" ]]; then
    return 1
  fi
  return 0
}

#
# Check if the PHP rebuild is required.
_check_php_rebuild() {
  # Debug mode: log the function call
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _check_php_rebuild $1"
  fi
  local _ownWhy=NO

  _if_to_do_fix

  # Get PHP version (prioritize PHP 7, PHP 5, and PHP 8)
  _PHP_ITD=$(/opt/php$1/bin/php -v | grep -E 'PHP [758]' | awk '{print $2}' 2>&1)
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "INFO: Detected PHP version: ${_PHP_ITD}"
  fi

  # Compare installed PHP version with expected version
  if [[ "${_PHP_ITD}" != "${_PHP_VERSION}" ]]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Upgrade needed from PHP ${_PHP_ITD} to ${_PHP_VERSION}"
    fi
    _PHP_FORCE_REINSTALL=YES
    _ownWhy=YES
  else
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: PHP version ${_PHP_VERSION} already installed"
    fi
  fi

  # Run the SSL version check for all PHP versions
  if ! _check_php_ssl_version "$1"; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: PHP ${_PHP_ITD} uses incorrect OpenSSL, forcing rebuild"
    fi
    _PHP_FORCE_REINSTALL=YES
    _ownWhy=YES
  fi

  if [ "$1" -ge 74 ]; then
    # 7.4 and newer all carry intl (see _install_php_multi_src), so one built
    # without it, or against an ICU other than the one this box expects, is
    # rebuilt: the expected version comes from the same resolver the build
    # used, so the install-vs-expected rebuild loop cannot form. That holds
    # only once the expected ICU is the installed one: when its install
    # failed (_install_icu says so in its ALRT), every build would compile
    # against the ICU still there and mismatch again on each pass. Then only
    # a build without intl at all is rebuilt, against that ICU when one is
    # complete, once; the others keep serving until a pass installs the
    # expected ICU.
    _resolve_icu_target
    _icuHave="$(_installed_icu_vrn)"
    if [ "${_icuHave}" != "${_ICU_TARGET_VRN/[_-]/.}" ]; then
      if [ -n "${_icuHave}" ] \
        && ! /opt/php$1/bin/php -i 2> /dev/null | grep -q "^ICU version"; then
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: PHP ${_PHP_ITD} has no intl, rebuilding against the installed ICU"
        fi
        _PHP_FORCE_REINSTALL=YES
        _ownWhy=YES
      fi
    elif ! _check_php_icu_version "$1"; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: PHP ${_PHP_ITD} uses incorrect ICU, forcing rebuild"
      fi
      _PHP_FORCE_REINSTALL=YES
      _ownWhy=YES
    fi
  fi

  if ! _check_php_sqlite_loadext "$1"; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: PHP ${_PHP_ITD} can load SQLite extensions via PDO, forcing rebuild"
    fi
    _PHP_FORCE_REINSTALL=YES
    _ownWhy=YES
  fi

  if ! _check_php_sec_patches "$1"; then
    _msg "INFO: PHP ${_PHP_ITD} lacks a BOA security patch, forcing rebuild"
    _PHP_FORCE_REINSTALL=YES
    _ownWhy=YES
  fi

  if [ "$1" -gt 80 ] && ! _check_php_avif "$1"; then
    _msg "INFO: PHP ${_PHP_ITD} was built without AVIF and libavif is there now, forcing rebuild"
    _PHP_FORCE_REINSTALL=YES
    _ownWhy=YES
  fi

  # Check for presence of PHP drivers
  if [ -x "/opt/php$1/bin/php" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Checking for mysql drivers in PHP $1"
    fi

    if [ "$1" = "56" ]; then
      # Check for 'with-mysql=mysqlnd' in PHP 5.6
      _PHP_DRIVERS=$(/opt/php$1/bin/php -i | grep "with-mysql=mysqlnd" 2>&1)
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: Checking for 'with-mysql=mysqlnd' in PHP 5.6"
      fi
    else
      # Check for 'with-mysqli=mysqlnd' in PHP 7 or 8
      _PHP_DRIVERS=$(/opt/php$1/bin/php -i | grep "with-mysqli=mysqlnd" 2>&1)
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: Checking for 'with-mysqli=mysqlnd' in PHP $1"
      fi
    fi

    # If drivers are not found, mark build as NO
    if [ -z "${_PHP_DRIVERS}" ]; then
      _PHP_DRIVERS_BUILD=NO
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: PHP $1 has missing mysql drivers, forcing rebuild"
      fi
      _PHP_FORCE_REINSTALL=YES
      _ownWhy=YES
    else
      _PHP_DRIVERS_BUILD=YES
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: PHP $1 with correct mysql drivers detected"
      fi
    fi
  else
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: PHP $1 binary not found, skipping mysql driver check"
    fi
  fi

  # Additional conditions for force rebuild or upgrade
  if [ "${_FULL_FORCE_REINSTALL}" = "YES" ] || [ "${_PHP_FORCE_REINSTALL}" = "YES" ]; then
    if [ -e "/var/log/boa" ]; then
      rm -f /var/log/boa/._php_libs_fix_*.pid
      # In the run after a major OS upgrade a marker means this version was
      # already rebuilt there and runs; outside that run any marker is stale.
      if [ ! -e "/root/.run_post_major_os_upgrade.info" ]; then
        rm -f /var/log/boa/re-installed-php*
      fi
    fi
    if [ "${_DO_FIX}" = "YES" ] || [ "${_STATUS}" != "UPGRADE" ]; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: PHP ${_PHP_ITD} rebuild on next barracuda update"
      fi
      _PHP_FORCE_REINSTALL=NO
    else
      # A version not at the wanted release is always built. In the run after
      # a major OS upgrade its marker says it was already rebuilt there. Else a
      # version built earlier in this run (recorded by _php_note_build) is not
      # built again for a force alone; its own reason (an OpenSSL or ICU
      # mismatch, a missing mysqli driver or PDO SQLite extension loading
      # found now) still builds it.
      if [ "${_PHP_ITD}" != "${_PHP_VERSION}" ] \
        || { [ ! -e "${_pthLog}/re-installed-php${1}-on-post_major_os_upgrade.info" ] \
          && { [ "${_ownWhy}" = "YES" ] \
            || [[ " ${_PHP_BUILT_IN_RUN} " != *" $1 "* ]]; }; }; then
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: PHP ${_PHP_ITD} rebuild happening now..."
        fi
        _install_php_multi "$1"
        _PHP_ALREADY_REBUILT=$1
      fi
    fi
  fi
}

#
# Check if the PHP build has broken freetype support.
_check_php_broken_freetype() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _check_php_broken_freetype $1"
  fi
  _isFreeType=
  _isFreeType=$(/opt/php$1/bin/php -i | grep with-freetype 2>&1)
  if [[ ! "${_isFreeType}" =~ "with-freetype" ]] \
    || [ -z "${_isFreeType}" ]; then
    if [ -x "/usr/bin/freetype-config" ]; then
      # This version was built in this run (it is on the record) and still
      # lacks it: that build did not add it, so another build in this run is
      # skipped. The next run starts a new record and checks it again.
      if [ ! -e "${_pthLog}/re-installed-php${1}-on-post_major_os_upgrade.info" ] \
        && [[ " ${_PHP_BUILT_IN_RUN} " != *" $1 "* ]]; then
        _msg "INFO: PHP ${_PHP_VERSION} rebuild required to fix freetype support..."
        _install_php_multi "$1"
        _PHP_ALREADY_REBUILT=$1
        _PHP_FORCE_REINSTALL=NO
      fi
    else
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "NOTE: PHP ${_PHP_VERSION} was built without freetype support"
      fi
    fi
  else
    _PHP_ALREADY_REBUILT=
  fi
}

#
# Check if the PHP build has broken GD support.
_check_php_broken_gd() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _check_php_broken_gd $1"
  fi
  _isGd=
  _isGd=$(/opt/php$1/bin/php -i | grep GD 2>&1)
  if [[ ! "${_isGd}" =~ "GD Support" ]] \
    || [ -z "${_isGd}" ]; then
    # As for freetype: built in this run and still no GD, not built again.
    if [ ! -e "${_pthLog}/re-installed-php${1}-on-post_major_os_upgrade.info" ] \
      && [[ " ${_PHP_BUILT_IN_RUN} " != *" $1 "* ]]; then
      _msg "INFO: PHP ${_PHP_VERSION} rebuild required to fix GD support..."
      _install_php_multi "$1"
      _PHP_ALREADY_REBUILT=$1
      _PHP_FORCE_REINSTALL=NO
    fi
  else
    _PHP_ALREADY_REBUILT=
  fi
}

#
# Check if the PHP build is totally broken.
_check_php_broken_segfault() {
  _isOnig=
  _isOnig=$(/opt/php$1/bin/php -v 2>&1)
  _isSegft=
  _isSegft=$(/opt/php$1/bin/php -v | grep cli 2>&1)
  _isSSLibs=
  _isSSLibs=$(/opt/php$1/bin/php -v 2>&1)
  _isOlog=
  if [ -e "/var/log/php/php$1-fpm-error.log" ]; then
    # The master's own lines only, and none that quote a request: a pool's
    # output (catch_workers_output) is the sites' text, and the master's slow
    # and timed-out request lines carry the visitor's query string.
    _isOlog=$(LC_ALL=C grep -a -v -E ' child [0-9]+(, script | said into std(err|out): )' \
      "/var/log/php/php$1-fpm-error.log" 2>/dev/null | LC_ALL=C grep -a -m1 OnigEncoding)
  fi
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _check_php_broken_segfault $1"
    _msg "CTRL: _isOnig for $1 is ${_isOnig}"
    _msg "CTRL: _isSegft for $1 is ${_isSegft}"
    _msg "CTRL: _isOlog for $1 is ${_isOlog}"
    _msg "CTRL: _isSSLibs for $1 is ${_isSSLibs}"
  fi
  if [[ ! "${_isSegft}" =~ "cli" ]] \
    || [ -z "${_isSegft}" ] \
    || [[ "${_isOnig}" =~ "OnigEncoding" ]] \
    || [[ "${_isSegft}" =~ "OnigEncoding" ]] \
    || [[ "${_isSSLibs}" =~ "no version information" ]] \
    || [[ "${_isOlog}" =~ "OnigEncoding" ]]; then
    if [ ! -e "${_pthLog}/re-installed-php${1}-on-post_major_os_upgrade.info" ] \
      || [[ "${_isOlog}" =~ "OnigEncoding" ]] \
      || [[ "${_isSSLibs}" =~ "no version information" ]] \
      || [[ "${_isOnig}" =~ "OnigEncoding" ]]; then
      _msg "INFO: PHP ${_PHP_VERSION} rebuild required to fix broken build..."
      _install_php_multi "$1"
      _PHP_ALREADY_REBUILT=$1
      _PHP_FORCE_REINSTALL=NO
    fi
  else
    _PHP_ALREADY_REBUILT=
  fi
}

#
# Check if the PHP build is broken.
_check_php_broken() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _check_php_broken $1"
  fi
  _check_php_broken_segfault "$1"
  _BROKEN_LIBCURL_TEST=$(/opt/php$1/bin/php -v 2>&1)
  if [[ "${_BROKEN_LIBCURL_TEST} " =~ "libcurl.so.4" ]]; then
    if [ ! -e "${_pthLog}/re-installed-php${1}-on-post_major_os_upgrade.info" ]; then
      _PHP_BIN_BROKEN=YES
      _msg "INFO: PHP ${_PHP_VERSION} rebuild required to fix broken libcurl..."
      _curl_install_src
      _install_php_multi "$1"
      _PHP_ALREADY_REBUILT=$1
      _PHP_FORCE_REINSTALL=NO
    fi
  else
    _PHP_ALREADY_REBUILT=
  fi
  _check_php_broken_gd "$1"
  _check_php_broken_freetype "$1"
}

#
# Enable previously disabled PHP-FPM versions
_php_not_used_enable_again() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_not_used_enable_again"
  fi
  _PHP_V="5.6 7.0 7.1 7.2 7.3 7.4 8.0 8.1 8.2 8.3 8.4 8.5 8.6"
  for e in ${_PHP_V}; do
    _re="${e}"
    _re=${_re//[^0-9]/}
    # only a version that is not installed: a parked copy of an installed
    # one (left by an older pass) never replaces its live init script
    if [ ! -e "/opt/php${_re}/bin/php" ]; then
      if [ -e "${_vBs}/off-php${_re}-arch/bin/php" ] \
        && [ ! -e "/opt/php${_re}/bin/php" ]; then
        rm -f -r /opt/php${_re}
        mv -f ${_vBs}/off-php${_re}-arch /opt/php${_re}
        _msg "INFO: ${_vBs}/off-php${_re}-arch moved to /opt/php${_re}"
      fi
      if [ -e "${_vBs}/initd-php${_re}-fpm" ]; then
        mv -f ${_vBs}/initd-php${_re}-fpm /etc/init.d/php${_re}-fpm
        # The parked copy may predate the boot order its header now gives
        # (after the database and Valkey): the links are made from this one.
        if [ -x "/opt/php${_re}/sbin/php-fpm" ] \
          && [ -s "${_locCnf}/php/php${_re}-fpm" ]; then
          cp -f "${_locCnf}/php/php${_re}-fpm" /etc/init.d/php${_re}-fpm
        fi
        chmod 755 /etc/init.d/php${_re}-fpm
        _mrun "update-rc.d php${_re}-fpm defaults"
        _mrun "service php${_re}-fpm start"
        _msg "INFO: ${_vBs}/initd-php${_re}-fpm moved to /etc/init.d/php${_re}-fpm"
      fi
    fi
  done
  [ -e "/root/.allow-php-multi-install-cleanup.cnf" ] && rm -f /root/.allow-php-multi-install-cleanup.cnf
}

#
# The control panel's own pool (oN.hm) lives in the tree of the version
# _HM_FPM_VERSION names, else the box default, and the ltd worker that moves
# it never runs during a pass: a panel whose pool lives in version $1, which
# is about to stop, would answer 502 until the worker's next run. Its include
# goes first, so the panel falls back to the account's default include, and
# nginx reloads once, its old workers waited for; the worker builds the pool
# again where the switch points and writes the include back. The addresses of
# a new panel (_PANEL_UI) that name a pool of that version go the same way, or
# the control panel's front page would lead to a pool that is gone: root's
# record, the account's file, and the text nginx was last seen to take
# (<account>.owed), which the worker would put back when nginx refuses the next
# one. Each goes by the socket it names itself: a pool file of that version can
# be left from a try nginx refused, or be gone already. A link under the file's
# name is not read: it goes, as a name, where root's record of that panel goes.
# Where the account's folder is no real one its file cannot go, and its record
# stays with it.
_php_panel_include_off() {
  local _pf _usr _inc _rec _did=NO _old _p _try _left _kept=" "
  for _pf in /opt/php"${1}"/etc/pool.d/*.hm.conf; do
    [ -f "${_pf}" ] || continue
    _usr="${_pf##*/}"
    _usr="${_usr%.hm.conf}"
    [[ "${_usr}" =~ ^[a-zA-Z0-9._-]+$ ]] || continue
    _inc="/data/disk/${_usr}/config/server_master/nginx/post.d"
    [ -f "${_inc}/fpm_include_panel.inc" ] && [ ! -L "${_inc}/fpm_include_panel.inc" ] || continue
    _acct_in_real_dir "${_inc}" rm -f -- ./fpm_include_panel.inc && _did=YES
  done
  for _pf in /data/disk/*/config/includes/ai_policy/*.conf.ui; do
    [ -f "${_pf}" ] || [ -L "${_pf}" ] || continue
    _inc="${_pf%/*}"
    _usr="${_inc#/data/disk/}"
    _usr="${_usr%%/*}"
    _acct_in_real_dir "${_inc}" true || { _kept="${_kept}${_usr} "; continue; }
    if [ -L "${_pf}" ]; then
      _rec="/data/conf/nginx_panel_ui.d/${_usr}.conf"
      [ -f "${_rec}" ] && [ ! -L "${_rec}" ] \
        && grep -qsF "/run/${_usr}.u${1}.fpm.socket" "${_rec}" \
        && [ "$(awk '{ print $4; exit }' "${_rec}").conf.ui" = "${_pf##*/}" ] || continue
    else
      _acct_read_in "${_inc}" "${_pf##*/}" | grep -qaF "/run/${_usr}.u${1}.fpm.socket" || continue
    fi
    _acct_in_real_dir "${_inc}" rm -f -- "./${_pf##*/}" && _did=YES
  done
  for _pf in /data/conf/nginx_panel_ui.d/*.conf /var/backups/ltd/panelui/*.owed; do
    [ -f "${_pf}" ] && [ ! -L "${_pf}" ] || continue
    _usr="${_pf##*/}"
    _usr="${_usr%.*}"
    [[ "${_pf}" = *.conf && "${_kept}" = *" ${_usr} "* ]] && continue
    grep -qsF "/run/${_usr}.u${1}.fpm.socket" "${_pf}" || continue
    rm -f -- "${_pf}" && _did=YES
  done
  [ "${_did}" = "YES" ] || return 0
  _old=$(pgrep -f '^nginx: worker process' 2> /dev/null | tr '\n' ' ')
  _mrun "service nginx reload"
  for _try in $(seq 1 60); do
    _left=
    for _p in ${_old}; do
      kill -0 "${_p}" 2> /dev/null && _left=YES && break
    done
    [ -z "${_left}" ] && break
    sleep 0.5
  done
}

#
# Stop version $1's FPM for good. The FPM monitor watches a version while
# its init script and CLI are in place and restarts a master it finds
# gone, so the version's monitor cooldown is stamped first: the stop and
# the parking of the init script that follows land inside it, and the
# monitor never brings back a version the pass is retiring.
_php_fpm_retire_stop() {
  date +%s > "/run/php${1}-fpm.cooldown"
  _php_panel_include_off "${1}"
  _mrun "service php${1}-fpm force-quit"
}

#
# Disable not used PHP-FPM versions
_php_not_used_disable() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_not_used_disable"
  fi
  _PHP_V="5.6 7.0 7.1 7.2 7.3 7.4 8.0 8.1 8.2 8.3 8.4 8.5 8.6"
  _PHP_A="${_PHP_MULTI_OPTIM}"
  for e in ${_PHP_V}; do
    _re=
    if [[ ${_PHP_A} == *"${e}"* ]]; then
      _IS_IDLE=NO
    else
      _IS_IDLE=YES
    fi
    if [ "${_IS_IDLE}" = "YES" ]; then
      _re="${e}"
      _re=${_re//[^0-9]/}
      if [ -e "/etc/init.d/php${_re}-fpm" ]; then
        _php_fpm_retire_stop "${_re}"
        _mrun "update-rc.d -f php${_re}-fpm remove"
        rm -f ${_vBs}/initd-php${_re}-fpm
        mv -f /etc/init.d/php${_re}-fpm ${_vBs}/initd-php${_re}-fpm
        _msg "INFO: /etc/init.d/php${_re}-fpm moved to ${_vBs}/initd-php${_re}-fpm"
      fi
      if [ -e "/opt/php${_re}/bin/php" ]; then
        rm -f -r ${_vBs}/off-php${_re}-arch
        mv -f /opt/php${_re} ${_vBs}/off-php${_re}-arch
        _msg "INFO: /opt/php${_re} moved to ${_vBs}/off-php${_re}-arch"
      else
        rm -f -r /opt/php${_re}
      fi
    fi
  done
}

#
# Fix init.d to disable deprecated PHP-FPM versions
_php_deprecated_cleanup() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_deprecated_cleanup"
  fi
  _PHP_V="55 54 53"
  for e in ${_PHP_V}; do
    if [ -e "/etc/init.d/php${e}-fpm" ] && [ -e "/opt/php${e}/bin/php" ]; then
      _mrun "service php${e}-fpm force-quit"
      _mrun "update-rc.d -f php${e}-fpm remove"
      mv -f /etc/init.d/php${e}-fpm ${_vBs}/initd-php${e}-fpm
      _msg "INFO: /etc/init.d/php${e}-fpm moved to ${_vBs}/initd-php${e}-fpm"
    fi
    if [ -e "/opt/php${e}/bin/php" ]; then
      mv -f /opt/php${e} ${_vBs}/off-php${e}-arch
      _msg "INFO: /opt/php${e} moved to ${_vBs}/off-php${e}-arch"
    fi
  done
}

#
# Fix init.d to disable not used PHP-FPM versions
#
# Every account's default include names its pool for the version it ran on
# until the ltd worker's next run rewrites it, and that worker never runs
# during a pass: the cleanup below stops the other versions' FPM at once, so
# an account still pointed at one answered 502 until the worker's tick. Point
# each at its pool for the single version first, where that pool is up, as
# the worker writes the include, and reload nginx once.
_php_single_point_accounts() {
  local _sv="$1" _inc _usr _pool _did=NO
  for _inc in /data/disk/*/config/server_master/nginx/post.d/fpm_include_default.inc; do
    [ -f "${_inc}" ] && [ ! -L "${_inc}" ] || continue
    _usr="${_inc#/data/disk/}"
    _usr="${_usr%%/*}"
    _pool="${_usr}.${_sv}"
    [ -S "/run/${_pool}.fpm.socket" ] || continue
    [[ "$(_acct_read_in "${_inc%/*}" "${_inc##*/}")" == *"\"${_pool}\""* ]] && continue
    _acct_put_in "${_inc%/*}" "${_inc##*/}" "set \$user_socket \"${_pool}\";" && _did=YES
  done
  # A site pinned in multi-fpm.info to a version that stops keeps its own
  # include naming that version's pool, and the worker rebuilds an existing
  # include only when multi-fpm.info changes: that site answered 502 until
  # then. Its include goes, as the worker's own rebuild drops a pin to a
  # version that is not installed, and the site falls back to the default
  # include above.
  for _inc in /data/disk/*/config/server_master/nginx/post.d/fpm_include_site_*.inc; do
    [ -f "${_inc}" ] && [ ! -L "${_inc}" ] || continue
    _usr="${_inc#/data/disk/}"
    _usr="${_usr%%/*}"
    _pool="${_usr}.${_sv}"
    [ -S "/run/${_pool}.fpm.socket" ] || continue
    [[ "$(_acct_read_in "${_inc%/*}" "${_inc##*/}")" == *"\"${_pool}\""* ]] && continue
    _acct_in_real_dir "${_inc%/*}" rm -f -- "./${_inc##*/}" && _did=YES
  done
  # The platform rules name a pool each, and the worker builds them again once
  # it runs: while any names another version's pool the include goes, and those
  # platforms' sites fall back to the default include above.
  for _inc in /data/disk/*/config/server_master/nginx/post.d/fpm_include_platform.inc; do
    [ -f "${_inc}" ] && [ ! -L "${_inc}" ] || continue
    _usr="${_inc#/data/disk/}"
    _usr="${_usr%%/*}"
    _pool="${_usr}.${_sv}"
    [ -S "/run/${_pool}.fpm.socket" ] || continue
    _acct_read_in "${_inc%/*}" "${_inc##*/}" | grep -E 'user_socket "' \
      | grep -qvF "\"${_pool}\"" || continue
    _acct_in_real_dir "${_inc%/*}" rm -f -- "./${_inc##*/}" && _did=YES
  done
  if [ "${_did}" = "YES" ]; then
    # the reload signals nginx and returns at once: its old workers keep
    # sending requests to the old pools until they have finished them, so
    # the old pools stop only once those workers are gone (at most 30 s)
    local _old _p _try _left
    _old=$(pgrep -f '^nginx: worker process' 2> /dev/null | tr '\n' ' ')
    _mrun "service nginx reload"
    for _try in $(seq 1 60); do
      _left=
      for _p in ${_old}; do
        kill -0 "${_p}" 2> /dev/null && _left=YES && break
      done
      [ -z "${_left}" ] && break
      sleep 0.5
    done
  fi
}

#
# Each account's task dispatcher (aegir.sh) and its Drush 8 (the drush.php
# and drush shebangs, the launcher's default) name the CLI they ran on until
# the ltd worker's next run rewrites them from cli.info, and that worker
# never runs during a pass: the cleanup below parks the other versions' CLI
# at once, so the account's queued tasks waited for the worker's tick. Point
# each account the worker serves (picked as its own loop picks them) at the
# single version first, edited as the worker edits them, inside the real
# directory and never through a link.
_php_single_point_accounts_cli() {
  local _sv="$1" _home _f
  for _home in /data/disk/*; do
    [ -d "${_home}" ] && [ ! -L "${_home}" ] || continue
    [ -e "${_home}/config/server_master/nginx/vhost.d" ] \
      && [ -e "${_home}/log/fpm.txt" ] \
      && [ ! -e "${_home}/log/proxied.pid" ] \
      && [ ! -e "${_home}/log/CANCELLED" ] || continue
    _acct_in_real_dir "${_home}" _ltd_sed_here aegir.sh \
      "s|/opt/php[0-9][0-9]/bin|/opt/php${_sv}/bin|g"
    for _f in drush.php drush; do
      _acct_in_real_dir "${_home}/tools/drush" _ltd_sed_here "${_f}" \
        "1s|^#!/opt/php[0-9][0-9]/bin/php|#!/opt/php${_sv}/bin/php|"
    done
    _acct_in_real_dir "${_home}/tools/drush" _ltd_sed_here drush.launcher \
      "/^export DRUSH_PHP=/s|/opt/php[0-9][0-9]/bin/php|/opt/php${_sv}/bin/php|"
  done
}

_php_single_initd_cleanup() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_single_initd_cleanup"
  fi
  if [ ! -z "${_PHP_SINGLE_INSTALL}" ]; then
    _FPM_INITD_CLEANUP=
    if [ -x "/opt/php${_PHP_SINGLE_INSTALL//./}/bin/php" ]; then
      _php_single_point_accounts "${_PHP_SINGLE_INSTALL//./}"
      _php_single_point_accounts_cli "${_PHP_SINGLE_INSTALL//./}"
    fi
    if [ "${_PHP_SINGLE_INSTALL}" = "8.6" ] && [ -x "/opt/php86/bin/php" ]; then
      _PHP_V="85 84 83 82 81 80 74 73 72 71 70 56"
      for e in ${_PHP_V}; do
        if [ -e "/etc/init.d/php${e}-fpm" ] && [ -e "/opt/php${e}/bin/php" ]; then
          _php_fpm_retire_stop "${e}"
          _mrun "update-rc.d -f php${e}-fpm remove"
          mv -f /etc/init.d/php${e}-fpm ${_vBs}/initd-php${e}-fpm
          _FPM_INITD_CLEANUP=YES
        fi
        if [ -e "/opt/php${e}/bin/php" ]; then
          mv -f /opt/php${e}/bin/php ${_vBs}/bin-php${e}-cli
        fi
      done
    elif [ "${_PHP_SINGLE_INSTALL}" = "8.5" ] && [ -x "/opt/php85/bin/php" ]; then
      _PHP_V="86 84 83 82 81 80 74 73 72 71 70 56"
      for e in ${_PHP_V}; do
        if [ -e "/etc/init.d/php${e}-fpm" ] && [ -e "/opt/php${e}/bin/php" ]; then
          _php_fpm_retire_stop "${e}"
          _mrun "update-rc.d -f php${e}-fpm remove"
          mv -f /etc/init.d/php${e}-fpm ${_vBs}/initd-php${e}-fpm
          _FPM_INITD_CLEANUP=YES
        fi
        if [ -e "/opt/php${e}/bin/php" ]; then
          mv -f /opt/php${e}/bin/php ${_vBs}/bin-php${e}-cli
        fi
      done
    elif [ "${_PHP_SINGLE_INSTALL}" = "8.4" ] && [ -x "/opt/php84/bin/php" ]; then
      _PHP_V="86 85 83 82 81 80 74 73 72 71 70 56"
      for e in ${_PHP_V}; do
        if [ -e "/etc/init.d/php${e}-fpm" ] && [ -e "/opt/php${e}/bin/php" ]; then
          _php_fpm_retire_stop "${e}"
          _mrun "update-rc.d -f php${e}-fpm remove"
          mv -f /etc/init.d/php${e}-fpm ${_vBs}/initd-php${e}-fpm
          _FPM_INITD_CLEANUP=YES
        fi
        if [ -e "/opt/php${e}/bin/php" ]; then
          mv -f /opt/php${e}/bin/php ${_vBs}/bin-php${e}-cli
        fi
      done
    elif [ "${_PHP_SINGLE_INSTALL}" = "8.3" ] && [ -x "/opt/php83/bin/php" ]; then
      _PHP_V="86 85 84 82 81 80 74 73 72 71 70 56"
      for e in ${_PHP_V}; do
        if [ -e "/etc/init.d/php${e}-fpm" ] && [ -e "/opt/php${e}/bin/php" ]; then
          _php_fpm_retire_stop "${e}"
          _mrun "update-rc.d -f php${e}-fpm remove"
          mv -f /etc/init.d/php${e}-fpm ${_vBs}/initd-php${e}-fpm
          _FPM_INITD_CLEANUP=YES
        fi
        if [ -e "/opt/php${e}/bin/php" ]; then
          mv -f /opt/php${e}/bin/php ${_vBs}/bin-php${e}-cli
        fi
      done
    fi
    if [ "${_FPM_INITD_CLEANUP}" = "YES" ]; then
      # only the versions cleaned above, by the titles their masters and
      # workers carry: a bare killall php-fpm also took the retained version
      for e in ${_PHP_V}; do
        pkill -9 -f "^php-fpm: master process .*/opt/php${e}/etc/php${e}-fpm.conf" &> /dev/null
        pkill -9 -f "^php-fpm: pool www${e}( |$)" &> /dev/null
      done
    fi
    rm -f /opt/local/bin/php
  fi
  [ -d "/var/backups/php-logs/${_NOW}" ] || mkdir -p /var/backups/php-logs/${_NOW}/
  mv -f /var/log/php/* /var/backups/php-logs/${_NOW}/ &> /dev/null
}

#
# Fix path to PHP-CLI if needed.
_check_php_cli() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _check_php_cli ${_PHP_CLI_VERSION}"
  fi
  if [ "${_PHP_CLI_VERSION}" = "8.4" ]; then
    _PHP_CLI_PATH="/opt/php84/bin/php"
  elif [ "${_PHP_CLI_VERSION}" = "8.5" ]; then
    _PHP_CLI_PATH="/opt/php85/bin/php"
  elif [ "${_PHP_CLI_VERSION}" = "8.6" ]; then
    _PHP_CLI_PATH="/opt/php86/bin/php"
  elif [ "${_PHP_CLI_VERSION}" = "8.3" ]; then
    _PHP_CLI_PATH="/opt/php83/bin/php"
  else
    _PHP_CLI_PATH=""
  fi
  if [ -x "${_PHP_CLI_PATH}" ]; then
    _USE_PHP_CLI_PATH="${_PHP_CLI_PATH}"
  else
    if  [ -x "/opt/php84/bin/php" ]; then
      _USE_PHP_CLI_PATH="/opt/php84/bin/php"
    elif  [ -x "/opt/php85/bin/php" ]; then
      _USE_PHP_CLI_PATH="/opt/php85/bin/php"
    elif  [ -x "/opt/php86/bin/php" ]; then
      _USE_PHP_CLI_PATH="/opt/php86/bin/php"
    elif  [ -x "/opt/php83/bin/php" ]; then
      _USE_PHP_CLI_PATH="/opt/php83/bin/php"
    fi
  fi
  if [ -x "${_USE_PHP_CLI_PATH}" ]; then
    rm -f /usr/bin/php
    rm -f /usr/bin/php-cli
    ln -sfn ${_USE_PHP_CLI_PATH} /usr/bin/php
    ln -sfn ${_USE_PHP_CLI_PATH} /usr/bin/php-cli
  else
    _msg "WAIT: I can not find PHP-CLI anywhere!"
    _msg "NOTE: BOA requires PHP 8.3 or newer"
  fi
}

_switch_php_cli() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _switch_php_cli $1"
  fi
  _isTest="$1"
  _isTest=${_isTest//[^0-9]/}
  if [ ! -z "${_isTest}" ]; then
    if [ -x "/opt/php$1/bin/php" ]; then
      rm -f /usr/bin/php
      rm -f /usr/bin/php-cli
      ln -sfn /opt/php$1/bin/php /usr/bin/php
      ln -sfn /opt/php$1/bin/php /usr/bin/php-cli
    fi
    if [ -x "/opt/php$1/bin/phpize" ]; then
      rm -f /usr/bin/phpize
      ln -sfn /opt/php$1/bin/phpize /usr/bin/phpize
    fi
    if [ -x "/opt/php$1/bin/php-config" ]; then
      rm -f /usr/bin/php-config
      ln -sfn /opt/php$1/bin/php-config /usr/bin/php-config
    fi
  fi
}

#
# Re-set default PHP-CLI.
_re_set_default_php_cli() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _re_set_default_php_cli ${_PHP_CLI_VERSION}"
  fi
  if [ "${_PHP_CLI_VERSION}" = "8.6" ]; then
    _switch_php_cli "86"
  elif [ "${_PHP_CLI_VERSION}" = "8.5" ]; then
    _switch_php_cli "85"
  elif [ "${_PHP_CLI_VERSION}" = "8.4" ]; then
    _switch_php_cli "84"
  elif [ "${_PHP_CLI_VERSION}" = "8.3" ]; then
    _switch_php_cli "83"
  fi
}

#
# PHP 8.6 is opt-in and never the box's php: a build of it, or
# a pass over it, points /usr/bin/php at it, so the default goes back.
_php_rc_cli_restore() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_rc_cli_restore"
  fi
  if [ "$(readlink /usr/bin/php 2>/dev/null)" = "/opt/php86/bin/php" ]; then
    _re_set_default_php_cli
    _check_php_cli
  fi
}

_php_upgrade_all() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_upgrade_all $1"
  fi
  # _check_php_rebuild sets _PHP_FORCE_REINSTALL=YES when this version needs a
  # rebuild (new release, OpenSSL/ICU header or mysqli driver mismatch, PDO
  # SQLite extension loading on 8.4 and newer) and the _check_php_broken_*
  # helpers set NO after fixing a broken build, so each version starts
  # again from the value the caller passed in: one version's
  # result must not decide the next one, and a caller force reaches them all.
  local _force_in="${_PHP_FORCE_REINSTALL}"
  if [ ! -z "${1}" ] && [ "${1}" != "force" ]; then
    _PHP_V="${1}"
  else
    if [ "${_OS_CODE}" = "stretch" ] || [ "${_OS_CODE}" = "jessie" ]; then
      _PHP_V="56 70 71 72 73 74 80 81"
    else
      _PHP_V="56 70 71 72 73 74 80 81 82 83 84 85"
      # a tree that pins no 8.6 release leaves an 8.6 build as it is
      if [ -n "${_PHP86_VRN}" ]; then
        _PHP_V="${_PHP_V} 86"
      fi
    fi
  fi
  for e in ${_PHP_V}; do
    if [ -x "/opt/php${e}/bin/php" ]; then
      if [ "${e}" = 56 ]; then
        _PHP_VERSION="${_PHP56_VRN}"
      elif [ "${e}" = 70 ]; then
        _PHP_VERSION="${_PHP70_VRN}"
      elif [ "${e}" = 71 ]; then
        _PHP_VERSION="${_PHP71_VRN}"
      elif [ "${e}" = 72 ]; then
        _PHP_VERSION="${_PHP72_VRN}"
      elif [ "${e}" = 73 ]; then
        _PHP_VERSION="${_PHP73_VRN}"
      elif [ "${e}" = 74 ]; then
        _PHP_VERSION="${_PHP74_VRN}"
      elif [ "${e}" = 80 ]; then
        _PHP_VERSION="${_PHP80_VRN}"
      elif [ "${e}" = 81 ]; then
        _PHP_VERSION="${_PHP81_VRN}"
      elif [ "${e}" = 82 ]; then
        _PHP_VERSION="${_PHP82_VRN}"
      elif [ "${e}" = 83 ]; then
        _PHP_VERSION="${_PHP83_VRN}"
      elif [ "${e}" = 84 ]; then
        _PHP_VERSION="${_PHP84_VRN}"
      elif [ "${e}" = 85 ]; then
        _PHP_VERSION="${_PHP85_VRN}"
      elif [ "${e}" = 86 ]; then
        _PHP_VERSION="${_PHP86_VRN}"
      fi
      _PHP_BIN_BROKEN=NO
      _BROKEN_LIBCURL_TEST=""
      _PHP_FORCE_REINSTALL="${_force_in}"
      _switch_php_cli "${e}"
      if [ "${1}" = "force" ]; then
        _install_php_multi "${e}"
      else
        _check_php_broken "${e}"
        _check_php_rebuild "${e}"
      fi
      _php_multi_update "${e}"
      # a module this step built for 8.6 is checked before the reload
      if [ "${e}" = 86 ]; then
        _THIS_FILE=/opt/php86/etc/php86.ini
        _php_ini_drop_unbuilt_ext
        _THIS_FILE=/opt/php86/lib/php.ini
        _php_ini_drop_unbuilt_ext
      fi
      _php_fpm_reload_say "${e}"
      _PHP_VERSION=""
      _T_PHP_VRN=""
      _T_PHP_PTH=""
    fi
  done
  _PHP_FORCE_REINSTALL="${_force_in}"
  _php_rc_cli_restore
}

_php_install_upgrade() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_install_upgrade"
  fi
  _if_to_do_fix
  if [ "${_STATUS}" = "UPGRADE" ]; then
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Checking if PHP upgrade is available"
    fi
    if dpkg-query -W -f='${Status}' php5-sasl 2>/dev/null | grep -q "install ok installed"; then
      _mrun "apt-get remove php5-sasl -y --purge --auto-remove -qq"
    fi
    if dpkg-query -W -f='${Status}' php5-suhosin 2>/dev/null | grep -q "install ok installed"; then
      _mrun "apt-get remove php5-suhosin -y --purge --auto-remove -qq"
    fi
  fi
  if [[ "${_PHP_MULTI_INSTALL}" =~ "5.6" ]] \
    && [ ! -x "/opt/php56/bin/php" ]; then
    _PHP_VERSION="${_PHP56_VRN}"
    _msg "INFO: PHP ${_PHP_VERSION} will be installed now"
    _install_php_multi "56"
    _switch_php_cli "56"
    _PHP_VERSION=""
    _T_PHP_VRN=""
    _T_PHP_PTH=""
    _FRESH_PHP56_BUILD=56
  fi
  if [[ "${_PHP_MULTI_INSTALL}" =~ "7.0" ]] \
    && [ ! -x "/opt/php70/bin/php" ]; then
    _PHP_VERSION="${_PHP70_VRN}"
    _msg "INFO: PHP ${_PHP_VERSION} will be installed now"
    _install_php_multi "70"
    _switch_php_cli "70"
    _PHP_VERSION=""
    _T_PHP_VRN=""
    _T_PHP_PTH=""
    _FRESH_PHP70_BUILD=70
  fi
  if [[ "${_PHP_MULTI_INSTALL}" =~ "7.1" ]] \
    && [ ! -x "/opt/php71/bin/php" ]; then
    _PHP_VERSION="${_PHP71_VRN}"
    _msg "INFO: PHP ${_PHP_VERSION} will be installed now"
    _install_php_multi "71"
    _switch_php_cli "71"
    _PHP_VERSION=""
    _T_PHP_VRN=""
    _T_PHP_PTH=""
    _FRESH_PHP71_BUILD=71
  fi
  if [[ "${_PHP_MULTI_INSTALL}" =~ "7.2" ]] \
    && [ ! -x "/opt/php72/bin/php" ]; then
    _PHP_VERSION="${_PHP72_VRN}"
    _msg "INFO: PHP ${_PHP_VERSION} will be installed now"
    _install_php_multi "72"
    _switch_php_cli "72"
    _PHP_VERSION=""
    _T_PHP_VRN=""
    _T_PHP_PTH=""
    _FRESH_PHP72_BUILD=72
  fi
  if [[ "${_PHP_MULTI_INSTALL}" =~ "7.3" ]] \
    && [ ! -x "/opt/php73/bin/php" ]; then
    _PHP_VERSION="${_PHP73_VRN}"
    _msg "INFO: PHP ${_PHP_VERSION} will be installed now"
    _install_php_multi "73"
    _switch_php_cli "73"
    _PHP_VERSION=""
    _T_PHP_VRN=""
    _T_PHP_PTH=""
    _FRESH_PHP73_BUILD=73
  fi
  if [[ "${_PHP_MULTI_INSTALL}" =~ "7.4" ]] \
    && [ ! -x "/opt/php74/bin/php" ]; then
    _PHP_VERSION="${_PHP74_VRN}"
    _msg "INFO: PHP ${_PHP_VERSION} will be installed now"
    _install_php_multi "74"
    _switch_php_cli "74"
    _PHP_VERSION=""
    _T_PHP_VRN=""
    _T_PHP_PTH=""
    _FRESH_PHP74_BUILD=74
  fi
  if [[ "${_PHP_MULTI_INSTALL}" =~ "8.0" ]] \
    && [ ! -x "/opt/php80/bin/php" ]; then
    _PHP_VERSION="${_PHP80_VRN}"
    _msg "INFO: PHP ${_PHP_VERSION} will be installed now"
    _install_php_multi "80"
    _switch_php_cli "80"
    _PHP_VERSION=""
    _T_PHP_VRN=""
    _T_PHP_PTH=""
    _FRESH_PHP80_BUILD=80
  fi
  if [[ "${_PHP_MULTI_INSTALL}" =~ "8.1" ]] \
    && [ ! -x "/opt/php81/bin/php" ]; then
    _PHP_VERSION="${_PHP81_VRN}"
    _msg "INFO: PHP ${_PHP_VERSION} will be installed now"
    _install_php_multi "81"
    _switch_php_cli "81"
    _PHP_VERSION=""
    _T_PHP_VRN=""
    _T_PHP_PTH=""
    _FRESH_PHP81_BUILD=81
  fi
  if [ "${_OS_CODE}" != "stretch" ] && [ "${_OS_CODE}" != "jessie" ]; then
    if [[ "${_PHP_MULTI_INSTALL}" =~ "8.2" ]] \
      && [ ! -x "/opt/php82/bin/php" ]; then
      _PHP_VERSION="${_PHP82_VRN}"
      _msg "INFO: PHP ${_PHP_VERSION} will be installed now"
      _install_php_multi "82"
      _switch_php_cli "82"
      _PHP_VERSION=""
      _T_PHP_VRN=""
      _T_PHP_PTH=""
      _FRESH_PHP82_BUILD=82
    fi
    if [[ "${_PHP_MULTI_INSTALL}" =~ "8.3" ]] \
      && [ ! -x "/opt/php83/bin/php" ]; then
      _PHP_VERSION="${_PHP83_VRN}"
      _msg "INFO: PHP ${_PHP_VERSION} will be installed now"
      _install_php_multi "83"
      _switch_php_cli "83"
      _PHP_VERSION=""
      _T_PHP_VRN=""
      _T_PHP_PTH=""
      _FRESH_PHP83_BUILD=83
    fi
    if [[ "${_PHP_MULTI_INSTALL}" =~ "8.4" ]] \
      && [ ! -x "/opt/php84/bin/php" ]; then
      _PHP_VERSION="${_PHP84_VRN}"
      _msg "INFO: PHP ${_PHP_VERSION} will be installed now"
      _install_php_multi "84"
      _switch_php_cli "84"
      _PHP_VERSION=""
      _T_PHP_VRN=""
      _T_PHP_PTH=""
      _FRESH_PHP84_BUILD=84
    fi
    if [[ "${_PHP_MULTI_INSTALL}" =~ "8.5" ]] \
      && [ ! -x "/opt/php85/bin/php" ]; then
      _PHP_VERSION="${_PHP85_VRN}"
      _msg "INFO: PHP ${_PHP_VERSION} will be installed now"
      _install_php_multi "85"
      _switch_php_cli "85"
      _PHP_VERSION=""
      _T_PHP_VRN=""
      _T_PHP_PTH=""
      _FRESH_PHP85_BUILD=85
    fi
    # 8.6 is outside the default set: built only when listed
    if [[ "${_PHP_MULTI_INSTALL}" =~ "8.6" ]] \
      && [ -n "${_PHP86_VRN}" ] \
      && [ ! -x "/opt/php86/bin/php" ]; then
      _PHP_VERSION="${_PHP86_VRN}"
      _msg "INFO: PHP ${_PHP_VERSION} will be installed now"
      _install_php_multi "86"
      _PHP_VERSION=""
      _T_PHP_VRN=""
      _T_PHP_PTH=""
      _FRESH_PHP86_BUILD=86
      _php_rc_cli_restore
    fi
  fi
}

_php_check_if_rebuild() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_check_if_rebuild"
  fi
  _check_php_cli
  _isLber=
  # php cannot load after a codename hop until it is rebuilt (its old
  # image libs are gone); keep the loader error out of the pass log, where the
  # launcher reads it as a failed pass.
  _isLber=$(php -i 2>/dev/null | grep liblber 2>&1)
  if [[ "${_isLber}" =~ "liblber" ]]; then
    _msg "INFO: PHP rebuild required to fix liblber..."
    _PHP_FORCE_REINSTALL=YES
    _php_if_versions_cleanup_cnf
    _php_upgrade_all force
    _PHP_FORCE_REINSTALL=NO
  fi
  _isSeg=
  _isSeg=$(php -v 2>/dev/null | grep cli 2>&1)
  if [[ ! "${_isSeg}" =~ "cli" ]] || [ -z "${_isSeg}" ]; then
    _msg "INFO: PHP rebuild required to fix broken libs..."
    _PHP_FORCE_REINSTALL=YES
    _php_if_versions_cleanup_cnf
    _php_upgrade_all force
    _PHP_FORCE_REINSTALL=NO
  fi
  _isOnig=
  _isOnig=$(php -i 2>/dev/null | grep libonig 2>&1)
  if [[ "${_isOnig}" =~ "libonig.so" ]]; then
    _msg "INFO: PHP rebuild required to fix libonig..."
    _PHP_FORCE_REINSTALL=YES
    _php_if_versions_cleanup_cnf
    _php_upgrade_all force
    _PHP_FORCE_REINSTALL=NO
  fi
  _isIcu=
  _isIcu=$(php -i 2>/dev/null | grep libicuio 2>&1)
  if [[ "${_isIcu}" =~ "libicuio" ]] \
    || [ ! -e "/usr/local/lib/icu/current" ]; then
    _msg "INFO: PHP rebuild required to fix ICU support..."
    _icuForceIn="${_PHP_FORCE_REINSTALL}"
    _PHP_FORCE_REINSTALL=YES
    _php_install_deps
    # Rebuilding every version helps only once the ICU is there: after a
    # failed install (its ALRT is in the log) the builds would fail or miss
    # it again on every pass, so they wait for a pass that installs it, and
    # a force set before this check is left for the main PHP pass.
    _resolve_icu_target
    if [ "$(_installed_icu_vrn)" = "${_ICU_TARGET_VRN/[_-]/.}" ]; then
      _php_libs_fix
      _php_if_versions_cleanup_cnf
      _php_upgrade_all force
      _PHP_FORCE_REINSTALL=NO
    else
      _msg "INFO: ICU ${_ICU_TARGET_VRN} is not installed, the PHP rebuild waits for it"
      _PHP_FORCE_REINSTALL="${_icuForceIn}"
    fi
  fi
  if [ -x "/opt/php74/bin/php" ] && [ "${_OS_CODE}" != "jessie" ]; then
    _isSodium=
    _isSodium=$(/opt/php74/bin/php -i | grep with-sodium 2>&1)
    if [[ ! "${_isSodium}" =~ "with-sodium" ]] \
      || [ -z "${_isSodium}" ]; then
      _msg "INFO: PHP rebuild required to add Sodium support..."
      # A force already set rebuilds, in the full pass that always follows
      # this check, every version not already built in this run: a pass over
      # some of them now would build those twice, and ending it on NO would
      # cancel the force for the rest.
      if [ "${_PHP_FORCE_REINSTALL}" != "YES" ] \
        && [ "${_FULL_FORCE_REINSTALL}" != "YES" ]; then
        _PHP_FORCE_REINSTALL=YES
        _php_if_versions_cleanup_cnf
        if [ "${_OS_CODE}" = "stretch" ]; then
          _php_upgrade_all "74 80 81"
        else
          _php_upgrade_all "74 80 81 82 83 84"
        fi
        _PHP_FORCE_REINSTALL=NO
      fi
    fi
  fi
  if [ -x "/opt/php56/bin/php" ]; then
    _isIgbinary=
    _isIgbinary=$(/opt/php56/bin/php -i | grep igbinary 2>&1)
    if [[ ! "${_isIgbinary}" =~ "igbinary" ]] \
      || [ -z "${_isIgbinary}" ]; then
      _msg "INFO: PHP 5.6 rebuild required to add igbinary support..."
      if [ "${_PHP_FORCE_REINSTALL}" != "YES" ] \
        && [ "${_FULL_FORCE_REINSTALL}" != "YES" ]; then
        _PHP_FORCE_REINSTALL=YES
        _php_if_versions_cleanup_cnf
        _php_upgrade_all "56"
        _PHP_FORCE_REINSTALL=NO
      fi
    fi
  fi
  _isWebP=
  _isWebP=$(php -i | grep with-webp 2>&1)
  if [[ ! "${_isWebP}" =~ "with-webp" ]] \
    || [ -z "${_isWebP}" ]; then
    _msg "INFO: PHP rebuild required to add WebP support..."
    _PHP_FORCE_REINSTALL=YES
    _php_if_versions_cleanup_cnf
    _php_upgrade_all force
    _PHP_FORCE_REINSTALL=NO
  fi
  if [[ "${_PHP_EXTRA_CONF}" =~ "--with-tidy" ]] \
    && [ ! -e "${_pthLog}/libtidy-${_LIB_TIDY_VRN}.log" ]; then
    _apt_clean_update
    for _PKG in libonig-dev; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done
    if [ -e "/usr/lib/libtidy.so" ]; then
      ###
      for _PKG in libtidy-dev libtidy-0.99-0 tidy; do
        if _pkg_installed "${_PKG}"; then
          _mrun "apt-get remove ${_PKG} -y --purge --auto-remove -qq"
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "PCKG: ${_PKG} removed as requested."
          fi
        fi
      done
      ###
    fi
    cd /var/opt
    rm -rf tidy*
    _apt_clean_update
    for _PKG in cmake; do
      if ! _pkg_installed "${_PKG}"; then
        _mrun "${_INSTAPP} ${_PKG}"
      fi
    done
    _get_dev_src "tidy-html5-${_LIB_TIDY_VRN}.tar.gz"
    cd tidy-html5-${_LIB_TIDY_VRN}/build/cmake
    _mrun "cmake ../.. -DCMAKE_INSTALL_PREFIX=/usr/"
    _mrun "make -j $(nproc) --quiet"
    _mrun "make --quiet install"
    ldconfig 2> /dev/null
    if [ -e "/usr/lib/libtidy.so" ]; then
      cd /usr/lib
      ln -sfn libtidy.so.${_LIB_TIDY_VRN} libtidy-0.99.so.0
      touch ${_pthLog}/libtidy-${_LIB_TIDY_VRN}.log
    fi
    _msg "INFO: PHP rebuild required to add --with-tidy option..."
    _PHP_FORCE_REINSTALL=YES
    _php_if_versions_cleanup_cnf
    _php_upgrade_all force
    _PHP_FORCE_REINSTALL=NO
  fi
}

_php_ioncube_check_if_update() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _php_ioncube_check_if_update"
  fi
  if [ "${_PHP_IONCUBE}" = "YES" ]; then
    if [ ! -e "${_pthLog}/ioncube-update-${_IONCUBE_VRN}.log" ] \
      || [ "${_PHP_FORCE_REINSTALL}" = "YES" ] \
      || [ "${_FULL_FORCE_REINSTALL}" = "YES" ]; then
      if [ -e "/var/log/boa" ]; then
        rm -f /var/log/boa/._php_libs_fix_*.pid
      fi
      _if_install_php_ioncube
    fi
  fi
}

_composer_install_upgrade() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _composer_install_upgrade"
  fi
  _COMPOSER_FROM_STATIC=NO
  if [ "${_COMPOSER_FROM_STATIC}" = "YES" ]; then
    _COMPOSER_IS=$(composer --no-interaction --version 2>&1 \
      | tr -d "\n" \
      | cut -d" " -f35 \
      | awk '{ print $1}' 2>&1)
    if [ "${_COMPOSER_IS}" != "${_COMPOSER_VRN}" ]; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: Installed Composer ${_COMPOSER_IS}, update required"
      fi
      cd /var/opt
      rm -rf composer*
      _get_dev_src "composer-${_COMPOSER_VRN}.phar.gz"
      if [ -e "/var/opt/composer-${_COMPOSER_VRN}.phar" ]; then
        mv -f composer-${_COMPOSER_VRN}.phar /usr/local/bin/composer
        chmod 755 /usr/local/bin/composer
        ln -sfn /usr/local/bin/composer /usr/bin/composer
        _msg "INFO: Composer updated to version ${_COMPOSER_VRN}"
      fi
    else
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: Installed Composer ${_COMPOSER_VRN}, no action needed"
      fi
    fi
  else
    if [ -x "/usr/local/bin/composer" ]; then
      /usr/local/bin/composer self-update --2 &> /dev/null
    fi
    if [ ! -x "/usr/local/bin/composer" ] || [ ! -L "/usr/bin/composer" ]; then
      rm -f /usr/local/bin/composer
      rm -f /usr/bin/composer
      rm -rf /root/.composer
      mkdir -p /var/opt
      cd /var/opt
      rm -f /var/opt/composer.phar
      # The installer comes gzip or brotli encoded, under a third of its size,
      # only when asked, and only a curl built with zlib can ask.
      local _crlZ=""
      curl -V 2>/dev/null | grep -q '^Features:.* libz' && _crlZ="--compressed"
      curl -sS ${_crlZ} https://getcomposer.org/installer | php &> /dev/null
      mv -f composer.phar /usr/local/bin/composer
      ln -sfn /usr/local/bin/composer /usr/bin/composer
    fi
    _COMPOSER_IS=$(composer --no-interaction --version 2>&1 \
      | tr -d "\n" \
      | cut -d" " -f35 \
      | awk '{ print $1}' 2>&1)
    if [ "${_COMPOSER_IS}" != "${_COMPOSER_VRN}" ]; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: Installed Composer ${_COMPOSER_IS}, update required"
      fi
      composer self-update ${_COMPOSER_VRN} &> /dev/null
    fi
    _COMPOSER_IS=$(composer --no-interaction --version 2>&1 \
      | tr -d "\n" \
      | cut -d" " -f35 \
      | awk '{ print $1}' 2>&1)
    if [ "${_DEBUG_MODE}" = "YES" ]; then
      _msg "INFO: Installed Composer ${_COMPOSER_IS}"
    fi
  fi
}
