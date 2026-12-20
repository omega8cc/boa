
_if_install_bzr() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_install_bzr"
  fi
  if [[ "${_XTRAS_LIST}" =~ "BZR" ]]; then
    _PATH_BZR="/usr/local/bin/bzr"
    if [ ! -e "${_PATH_BZR}" ] \
      || [ ! -e "${_pthLog}/bzr-${_BZR_VRN}.log" ] \
      || [ "${_FULL_FORCE_REINSTALL}" = "YES" ]; then
      _msg "INFO: Building Bazaar (bzr) ${_BZR_VRN} from sources..."
      if [ -e "/usr/local/lib/python2.6/dist-packages/bzrlib" ]; then
        rm -rf /usr/local/lib/python2.6/dist-packages/bzrlib
      fi
      if [ -e "/usr/local/lib/python2.7/dist-packages/bzrlib" ]; then
        rm -rf /usr/local/lib/python2.7/dist-packages/bzrlib
      fi
      if [ -e "/usr/local/lib/python3.4/dist-packages/bzrlib" ]; then
        rm -rf /usr/local/lib/python3.4/dist-packages/bzrlib
      fi
      if [ -e "/usr/local/lib/python3.5/dist-packages/bzrlib" ]; then
        rm -rf /usr/local/lib/python3.5/dist-packages/bzrlib
      fi
      if [ -e "/usr/local/lib/python3.9/dist-packages/bzrlib" ]; then
        rm -rf /usr/local/lib/python3.9/dist-packages/bzrlib
      fi
      if [ -e "/usr/local/lib/python3.11/dist-packages/bzrlib" ]; then
        rm -rf /usr/local/lib/python3.11/dist-packages/bzrlib
      fi
      if [ -e "/usr/local/lib/python3.12/dist-packages/bzrlib" ]; then
        rm -rf /usr/local/lib/python3.12/dist-packages/bzrlib
      fi
      cd /var/opt
      rm -rf bzr*
      _get_dev_src "bzr-${_BZR_VRN}.tar.gz"
      cd /var/opt/bzr-${_BZR_VRN}
      _isPythonTwo="$(which python2)"
      _isPythonThree="$(which python3)"
      if [ -x "${_isPythonThree}" ]; then
        _usePyth=python3
      elif [ -x "${_isPythonTwo}" ]; then
        _usePyth=python2
      fi
      _mrun "${_usePyth} setup.py --quiet install build_ext --allow-python-fallback"
      _mrun "make -j $(nproc) --quiet"
      touch ${_pthLog}/bzr-${_BZR_VRN}.log
      mkdir -p /root/.bazaar
      echo ignore_missing_extensions=True > /root/.bazaar/bazaar.conf
    fi
  fi
}

# The release ./index.php names when it is a plain compiled Adminer, nothing
# otherwise. Read without following a link or waiting on a FIFO, and never
# more than a little: an earlier release left the folder to the web pool.
_xtra_adminer_ver_here() {
  local _h
  _h="$(_acct_read_here index.php | head -c 1024 | tr -d '\0')"
  case "${_h}" in
    "<?php"$'\n'"/** Adminer - Compact database management"$'\n'*) ;;
    *) return 0 ;;
  esac
  sed -n 's/^\* @version \([0-9][0-9.]*\)$/\1/p' <<< "${_h}" | head -n 1
}
# The pinned Adminer fetched and unpacked in the fresh root directory $1, as
# $1/adminer/index.php: the compiled file of that release and nothing else
# (the release's source archive has no such file). Three tries, as a fresh
# install has no copy to keep.
_xtra_adminer_stage() {
  local _t _arc="adminer-${_ADMINER_VRN}.tar.gz"
  for _t in 1 2 3; do
    if ( cd -- "${1}" \
        && curl ${_crlGet} --max-filesize 4194304 \
          "${_urlDev}/src/${_arc}?r=$(date +%s)" -o "${_arc}" \
        && ! _dl_is_page "${_arc}" \
        && { ! declare -F _boa_sign_dl > /dev/null \
          || _boa_sign_dl "${_urlDev}/src/${_arc}" "${_arc}"; } \
        && _extract_archive "${_arc}" ) &> /dev/null \
      && mv -f -T -- "${1}/adminer/adminer-${_ADMINER_VRN}-mysql.php" \
        "${1}/adminer/index.php" 2> /dev/null \
      && [ "$(_acct_in_real_dir "${1}/adminer" _xtra_adminer_ver_here)" = "${_ADMINER_VRN}" ] \
      && [ "$(stat -c %s -- "${1}/adminer/index.php")" -gt 102400 ]; then
      return 0
    fi
    [ "${_t}" -lt 3 ] && sleep 9
  done
  return 1
}
# The pinned Adminer put in place of what is in /var/www/adminer, unless a
# newer plain one is there. The whole tree is staged and checked first
# (_xtra_adminer_stage); then the two trees swap names in one rename
# (_SAT_SWAP_PL), or, where that cannot be done, the old one is renamed aside
# and put back when the new one cannot take the name. The access/ cache moves
# over. So a failed fetch, an archive that is not the installable one or a
# name that cannot be renamed keeps the copy in place (the marker is then not
# written, so the next run tries again).
_xtra_adminer_fetch() {
  local _new _old _is _top="/var/www/adminer" _rc=1
  _is="$(_acct_in_real_dir "${_top}" _xtra_adminer_ver_here 2> /dev/null)"
  if [ -n "${_is}" ] \
    && dpkg --compare-versions "${_is}" gt "${_ADMINER_VRN}"; then
    _msg "INFO: Adminer ${_is} is newer than ${_ADMINER_VRN}, kept"
    return 0
  fi
  _new=$(mktemp -d /var/www/.adminer.new.XXXXXX 2> /dev/null) || return 1
  if _xtra_adminer_stage "${_new}"; then
    if [ ! -e "${_top}" ] && [ ! -L "${_top}" ]; then
      mv -f -T -- "${_new}/adminer" "${_top}" &> /dev/null && _rc=0
    elif [ -n "${_SAT_SWAP_PL}" ] \
      && perl -e "${_SAT_SWAP_PL}" -- "${_new}/adminer" "${_top}" 2> /dev/null; then
      _rc=0
    elif _old=$(mktemp -d /var/www/.adminer.old.XXXXXX 2> /dev/null); then
      if mv -f -T -- "${_top}" "${_old}/adminer" &> /dev/null; then
        if mv -f -T -- "${_new}/adminer" "${_top}" &> /dev/null; then
          _rc=0
          mv -f -T -- "${_old}/adminer" "${_new}/adminer" &> /dev/null
        else
          mv -f -T -- "${_old}/adminer" "${_top}" &> /dev/null
        fi
      fi
      rmdir -- "${_old}" &> /dev/null
    fi
  fi
  # the old tree, where it was swapped out, is now at the staged name
  if [ "${_rc}" = "0" ] && [ -d "${_new}/adminer/access" ] \
    && [ ! -L "${_new}/adminer" ] && [ ! -L "${_new}/adminer/access" ]; then
    mv -f -T -- "${_new}/adminer/access" "${_top}/access" &> /dev/null
  fi
  rm -rf -- "${_new}" &> /dev/null
  return "${_rc}"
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
# The group of a web tool under /var/www (Adminer, Chive, SQL Buddy,
# Collectd Graph Panel), given the owner it is handed to. Two parties open
# the tool's PHP: the master pool that serves it and nginx (www-data), which
# opens the entry file itself for index and try_files (Adminer's index.php is
# 0440). The group serves whichever of them the owner is not:
#   - owned by the master pool (_PHP_CN): www-data, at every level, as at
#     none, so a revert needs nothing;
#   - owned by www-data (no _PHP_CN known): the pool reads through the
#     group, www-data until the master is converted to its own web group
#     (_master_web_group_conv), then wg-aegir, which every master pool holds.
_xtra_tool_group() {
  if [ "${1}" != "www-data" ]; then
    echo "www-data"
  elif [ -n "$(_master_web_group_conv)" ]; then
    echo "wg-aegir"
  else
    echo "www-data"
  fi
}

# The opt-in web apps under /var/www (Chive, SQL Buddy, Collectd Graph Panel)
# run on the master pool, whose user owns them: nothing else writes there,
# so directories are 0755 and files 0644, as Adminer's always were (0775 and
# 0664 in group www-data let every account edit PHP the master pool runs).
# Modes go through a handle that never follows a link, from find -execdir
# inside the real directory, so a name swapped for a link while the tree was
# still group-writable is never followed, and a regular file with more than
# one link is left alone (it may share its inode with a file elsewhere).
_XTRA_FCHMOD_PL='use Fcntl;
for my $f (@ARGV) {
  sysopen(my $h, $f, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or next;
  my @s = stat($h);
  if (-d _) { chmod(0755, $h); }
  elsif (-f _ && $s[3] == 1) { chmod(0644, $h); }
  close($h);
}'
_xtra_app_modes() {
  ( PATH=/usr/local/bin:/usr/bin:/bin
    cd -P -- "${1}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${1}" ] || exit 1
    find . \( -type d -o -type f \) \
      -execdir perl -e "${_XTRA_FCHMOD_PL}" {} + ) &> /dev/null
}

# True when the Adminer access/ tree $1 is a real directory holding nothing
# the pool could have left for root's nightly writes: every entry root's, a
# directory or a single-link regular file, none writable by anyone else
# (group root aside), and none carrying an ACL (root made it under a top
# the pool had given a default ACL). Its top sits in the root-owned
# /var/www/adminer.
_xtra_adminer_access_clean() {
  [ -d "${1}" ] && [ ! -L "${1}" ] || return 1
  [ -z "$(env PATH=/usr/local/bin:/usr/bin:/bin find -P "${1}" \
    \( ! -uid 0 -o ! \( -type d -o -type f \) -o \( -type f -links +1 \) \
    -o -perm /002 -o \( -perm /020 ! -gid 0 \) \) -print -quit 2> /dev/null)" ] \
    || return 1
  ! env LC_ALL=C PATH=/usr/local/bin:/usr/bin:/bin find -P "${1}" \
    -exec ls -ld -- {} + 2> /dev/null | grep -q '^.\{10\}+'
}
# True when $1 itself (a link is not followed) carries an ACL, access or
# default: ls marks either with a '+' after the mode, no ACL tool needed.
_xtra_has_acl() {
  case "$(env LC_ALL=C PATH=/usr/local/bin:/usr/bin:/bin ls -ld -- "${1}" 2> /dev/null)" in
    ??????????+*) return 0 ;;
  esac
  return 1
}
# Every name in the real directory $1 but access/ and a retired copy of it
# moved into $2: renamed, never followed.
_xtra_adminer_names_move() {
  ( PATH=/usr/local/bin:/usr/bin:/bin
    cd -P -- "${1}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${1}" ] || exit 1
    find . -mindepth 1 -maxdepth 1 ! -name access ! -name '.access.retired.*' \
      -exec mv -f -t "${2}" -- {} + ) &> /dev/null
}
# The Adminer top rebuilt without its ACL: a fresh root directory beside it
# takes every app name (the pool can add, rename or remove no name in the
# root-owned top, so the set holds), the old top is renamed into a fresh
# root-only directory, and the fresh one takes the name. The old top need
# not be empty: a pool process still writing in its access/ cannot stop a
# rename, where it could stop an rm. The old top is then removed as far as
# that goes; what such a process keeps alive there is off every path root
# writes or nginx serves, and the next run sweeps it. A step that fails puts
# the old top and the app names back, and the next run rebuilds.
_xtra_adminer_top_renew() {
  local _new _old _left
  _new=$(mktemp -d /var/www/.adminer.new.XXXXXX 2> /dev/null) || return 1
  chown root:www-data "${_new}" &> /dev/null
  chmod 0755 "${_new}" &> /dev/null
  _xtra_adminer_names_move /var/www/adminer "${_new}"
  _left=$(find /var/www/adminer -mindepth 1 -maxdepth 1 ! -name access \
    ! -name '.access.retired.*' -print -quit 2> /dev/null)
  if [ -z "${_left}" ]; then
    _old=$(mktemp -d /var/www/.adminer.old.XXXXXX 2> /dev/null)
    if [ -n "${_old}" ] \
      && mv -f -T -- /var/www/adminer "${_old}/adminer" &> /dev/null; then
      if mv -f -T -- "${_new}" /var/www/adminer &> /dev/null; then
        rm -rf -- "${_old}" &> /dev/null
        return 0
      fi
      mv -f -T -- "${_old}/adminer" /var/www/adminer &> /dev/null
    fi
    [ -n "${_old}" ] && rmdir -- "${_old}" &> /dev/null
  fi
  _xtra_adminer_names_move "${_new}" /var/www/adminer
  rmdir -- "${_new}" &> /dev/null
  _msg "NOTE: Adminer tree top carries an ACL, rebuild deferred"
  return 1
}
# In the pinned Adminer top: every app name (all but access/ and a retired
# copy of it) handed to uid $1 and gid $2 through a handle opened without
# following a link, as _master_reown_here hands a tree: a directory or a
# single-link regular file only.
_xtra_adminer_app_reown_here() {
  env PATH=/usr/local/bin:/usr/bin:/bin find . -mindepth 1 \
    \( -path ./access -o -path './.access.retired.*' \) -prune \
    -o \( -type d -o -type f \) \
    -execdir perl -e "${_ACCT_REOWN_PL}" -- "${1}" "${2}" {} + 2> /dev/null
}

_if_install_adminer() {
  local _o
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_install_adminer"
  fi
  ### Hosted systems are treated as ADM without cnf surgery: the hosted
  ### welcome email documents /sqladmin, so the existing fleet must converge
  ### on its routine runs, not only boxes whose cnf carries ADM.
  _if_hosted_sys
  if [[ "${_XTRAS_LIST}" =~ "ALL" ]] \
    || [[ "${_XTRAS_LIST}" =~ "ADM" ]] \
    || [ "${_hostedSys}" = "YES" ] \
    || [ -d "/var/www/chive" ]; then
    _ADMINER_VHOST="${_mtrNgx}/vhost.d/adminer.${_THIS_FRONT}"
    if [ ! -e "/var/www/adminer/index.php" ] \
      || [ ! -f "${_ADMINER_VHOST}" ] \
      || [ ! -f "${_pthLog}/adminer-${_ADMINER_VRN}-sync-new-ip-access.log" ]; then
      echo " "
      if _prompt_yes_no "Do you want to install Adminer Manager?" ; then
        true
        _msg "INFO: Installing Adminer Manager..."
        local _admGot=NO
        _xtra_adminer_fetch && _admGot=YES
        _validate_public_ip &> /dev/null
        _validate_xtras_ip &> /dev/null
        cp -af ${_locCnf}/nginx/nginx_sql_adminer.conf ${_ADMINER_VHOST}
        sed -i "s/127.0.0.1:80/${_XTRAS_THISHTIP}:80/g"               ${_ADMINER_VHOST}
        wait
        sed -i "s/127.0.0.1:443/${_XTRAS_THISHTIP}:443/g"             ${_ADMINER_VHOST}
        wait
        sed -i "s/adminer_name/adminer.${_THIS_FRONT} ${_THISHTIP}/g" ${_ADMINER_VHOST}
        wait
        if [ "${_admGot}" = "YES" ]; then
          touch ${_pthLog}/adminer-${_ADMINER_VRN}-sync-new-ip-access.log
          _msg "INFO: Adminer Manager installed"
        else
          _msg "ALRT: Adminer ${_ADMINER_VRN} was not installed, the next run tries again"
        fi
      else
        _msg "INFO: Adminer Manager installation skipped"
      fi
    fi
  fi
  # A run cut off between two renames left the tree beside its name: back.
  if [ ! -e "/var/www/adminer" ] && [ ! -L "/var/www/adminer" ]; then
    for _o in /var/www/.adminer.old.*/adminer; do
      [ -d "${_o}" ] && [ ! -L "${_o}" ] || continue
      mv -f -T -- "${_o}" /var/www/adminer &> /dev/null && break
    done
  fi
  # What an earlier top rebuild left beside the tree (an old top a pool
  # process kept alive, an interrupted run's copy) is never served or
  # written: removed on every run (_xtra_adminer_top_renew).
  find /var/www -mindepth 1 -maxdepth 1 \
    \( -name '.adminer.new.*' -o -name '.adminer.old.*' \) \
    -exec rm -rf -- {} + &> /dev/null
  if [ -d "/var/www/adminer" ]; then
    local _admUsr=www-data _admGrp _admOwn _admU _admG _acc="/var/www/adminer/access" _ret
    if [ ! -z "${_PHP_CN}" ]; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: _PHP_CN set to ${_PHP_CN} for Adminer Manager"
      fi
      _admUsr="${_PHP_CN}"
    else
      _msg "NOTE: _PHP_CN not set for Adminer Manager"
    fi
    _admGrp=$(_xtra_tool_group "${_admUsr}")
    _admOwn="${_admUsr}:${_admGrp}"
    # The Adminer app files are the master pool's to serve (its owner), like
    # the sibling web apps. access/ is NOT the app -- goaccess writes it as
    # root every night -- so access/, and the tree top, stay root's: the pool
    # must never own a name root writes through, or it could leave a link there
    # for the nightly write to follow out of the tree. The top goes to root
    # FIRST, so from here on the pool can add, rename or remove no name in it.
    chown root:www-data /var/www/adminer &> /dev/null
    chmod 0755 /var/www/adminer &> /dev/null
    # chown and chmod never touch a default ACL, and the pool, owning the top
    # for years, could set one: root's nightly mkdir of access/ and of each
    # report directory would inherit it, writable by the pool again. No ACL
    # tool is sure to be there, so a top that still carries an ACL (ls marks
    # it) is rebuilt: a fresh root directory takes the app names and the name
    # (_xtra_adminer_top_renew), and the old top goes, access/ with it.
    if _xtra_has_acl /var/www/adminer; then
      _xtra_adminer_top_renew
    fi
    # Earlier builds handed access/ to the pool, so it may hold a link, a FIFO,
    # a hard link or a directory the pool still writes, anywhere. It is a cache
    # weblogx rebuilds (and removes whole when goaccess is off), so one that is
    # not wholly root's real directories and single-link files, with no ACL, is
    # retired whole: moved into a fresh directory root makes in the root-owned
    # top, where the name access can come back only as weblogx makes it (as
    # root), then removed (rm never follows a link); removed in place if it
    # could not be moved. A non-directory at the name goes the same way.
    if [ -L "${_acc}" ] || { [ -e "${_acc}" ] && ! _xtra_adminer_access_clean "${_acc}"; }; then
      _ret=$(mktemp -d /var/www/adminer/.access.retired.XXXXXX 2> /dev/null)
      if [ -z "${_ret}" ] || ! mv -f -T -- "${_acc}" "${_ret}/access" &> /dev/null; then
        rm -rf -- "${_acc}" &> /dev/null
      fi
    fi
    find /var/www/adminer -mindepth 1 -maxdepth 1 -name '.access.retired.*' \
      -exec rm -rf -- {} + &> /dev/null
    # The app handed to the pool through a handle (_ACCT_REOWN_PL): a link or
    # a hard link the pool left at a name it owned is never followed or handed
    # over.
    _admU=$(id -u -- "${_admOwn%%:*}" 2> /dev/null)
    _admG=$(getent group "${_admGrp}" 2> /dev/null | cut -d: -f3)
    if [[ "${_admU}" =~ ^[0-9]+$ && "${_admG}" =~ ^[0-9]+$ ]]; then
      _acct_in_real_dir /var/www/adminer \
        _xtra_adminer_app_reown_here "${_admU}" "${_admG}"
    fi
    # 0755 dirs / 0644 files across the tree, set through a handle that never
    # follows a link (as the sibling apps do); index.php stays read-only, set
    # the same way.
    _xtra_app_modes /var/www/adminer
    _acct_in_real_dir /var/www/adminer \
      perl -e "${_MASTER_NOFOLLOW_CHMOD_PL}" f 0440 ./index.php &> /dev/null
  fi
}

_if_install_chive() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_install_chive"
  fi
  if [[ "${_XTRAS_LIST}" =~ "CHV" ]] || [ -d "/var/www/chive" ]; then
    _CHIVE_VHOST="${_mtrNgx}/vhost.d/chive.${_THIS_FRONT}"
    if [ ! -d "/var/www/chive" ] \
      || [ ! -f "${_CHIVE_VHOST}" ] \
      || [ ! -f "${_pthLog}/chive-${_CHIVE_VRN}.sync-new-ip-access.log" ]; then
      echo " "
      if _prompt_yes_no "Do you want to install Chive Manager?" ; then
        true
        _msg "INFO: Installing Chive Manager..."
        cd /var/www
        rm -rf /var/www/chive &> /dev/null
        _get_dev_arch "chive_${_CHIVE_VRN}.tar.gz"
        _validate_public_ip &> /dev/null
        _validate_xtras_ip &> /dev/null
        cp -af ${_locCnf}/nginx/nginx_sql_chive.conf ${_CHIVE_VHOST}
        sed -i "s/127.0.0.1:80/${_XTRAS_THISHTIP}:80/g"    ${_CHIVE_VHOST}
        wait
        sed -i "s/127.0.0.1:443/${_XTRAS_THISHTIP}:443/g"  ${_CHIVE_VHOST}
        wait
        sed -i "s/chive_name/chive.${_THIS_FRONT}/g"       ${_CHIVE_VHOST}
        wait
        touch ${_pthLog}/chive-${_CHIVE_VRN}.sync-new-ip-access.log
        _msg "INFO: Chive Manager installed"
      else
        _msg "INFO: Chive Manager installation skipped"
      fi
    fi
  fi
  if [ -d "/var/www/chive" ]; then
    if [ ! -z "${_PHP_CN}" ]; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: _PHP_CN set to ${_PHP_CN} for Chive Manager"
      fi
      chown -R ${_PHP_CN}:"$(_xtra_tool_group "${_PHP_CN}")" /var/www/chive
    else
      _msg "NOTE: _PHP_CN not set for Chive Manager"
      chown -R www-data:"$(_xtra_tool_group www-data)" /var/www/chive
    fi
    _xtra_app_modes /var/www/chive
  fi
}

_if_install_sqlbuddy() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_install_sqlbuddy"
  fi
  if [[ "${_XTRAS_LIST}" =~ "BDD" ]]; then
    _SQLBUDDY_VHOST="${_mtrNgx}/vhost.d/sqlbuddy.${_THIS_FRONT}"
    if [ ! -d "/var/www/sqlbuddy" ] \
      || [ ! -f "${_SQLBUDDY_VHOST}" ] \
      || [ ! -f "${_pthLog}/sqlbuddy.sync-new-ip-access.log" ]; then
      echo " "
      if _prompt_yes_no "Do you want to install SQL Buddy Manager?" ; then
        true
        _msg "INFO: Installing SQL Buddy Manager..."
        rm -rf /var/www/sqlbuddy
        cd /var/www
        _get_dev_arch "sqlbuddy_1_3_3.tar.gz"
        _validate_public_ip &> /dev/null
        _validate_xtras_ip &> /dev/null
        cp -af ${_locCnf}/nginx/nginx_sql_buddy.conf ${_SQLBUDDY_VHOST}
        sed -i "s/127.0.0.1:80/${_XTRAS_THISHTIP}:80/g"   ${_SQLBUDDY_VHOST}
        wait
        sed -i "s/127.0.0.1:443/${_XTRAS_THISHTIP}:443/g" ${_SQLBUDDY_VHOST}
        wait
        sed -i "s/buddy_name/sqlbuddy.${_THIS_FRONT}/g"   ${_SQLBUDDY_VHOST}
        wait
        touch ${_pthLog}/sqlbuddy.sync-new-ip-access.log
        _msg "INFO: SQL Buddy Manager installed"
      else
        _msg "INFO: SQL Buddy Manager installation skipped"
      fi
    fi
  fi
  if [ -d "/var/www/sqlbuddy" ]; then
    if [ ! -z "${_PHP_CN}" ]; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: _PHP_CN set to ${_PHP_CN} for SQL Buddy Manager"
      fi
      chown -R ${_PHP_CN}:"$(_xtra_tool_group "${_PHP_CN}")" /var/www/sqlbuddy
    else
      _msg "NOTE: _PHP_CN not set for SQL Buddy Manager"
      chown -R www-data:"$(_xtra_tool_group www-data)" /var/www/sqlbuddy
    fi
    _xtra_app_modes /var/www/sqlbuddy
  fi
}

_fix_collectd_rrd_syslog_flood() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_collectd_rrd_syslog_flood"
  fi
  _COLLECTD_CNF="/etc/collectd/collectd.conf"
  if [ -e "${_COLLECTD_CNF}" ]; then
    _COLLECTD_CNF_TEST=$(grep "rootfs" ${_COLLECTD_CNF} 2>&1)
    if [[ "${_COLLECTD_CNF_TEST}" =~ "rootfs" ]]; then
      _DO_NOTHING=YES
    else
      echo "<Plugin df>"                 >> ${_COLLECTD_CNF}
      echo "        FSType \"rootfs\""   >> ${_COLLECTD_CNF}
      echo "        IgnoreSelected true" >> ${_COLLECTD_CNF}
      echo "</Plugin>"                   >> ${_COLLECTD_CNF}
      _mrun "service collectd restart"
    fi
  fi
}
### Credit: http://emacstragic.net/collectd-causing-rrd-illegal-attempt-to-update-using-time-errors/

_fix_collectd_nginx() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _fix_collectd_nginx"
  fi
  _COLLECTD_CNF="/etc/collectd/collectd.conf"
  if [ -e "${_COLLECTD_CNF}" ]; then
    _COLLECTD_CNF_TEST=$(grep "^LoadPlugin nginx" ${_COLLECTD_CNF} 2>&1)
    if [[ "${_COLLECTD_CNF_TEST}" =~ "LoadPlugin nginx" ]]; then
      _DO_NOTHING=YES
    else
      echo "<Plugin nginx>"                                >> ${_COLLECTD_CNF}
      echo "        URL \"http://127.0.0.1/nginx_status\"" >> ${_COLLECTD_CNF}
      echo "        VerifyPeer false"                      >> ${_COLLECTD_CNF}
      echo "        VerifyHost false"                      >> ${_COLLECTD_CNF}
      echo "</Plugin>"                                     >> ${_COLLECTD_CNF}
      sed -i "s/^#LoadPlugin nginx/LoadPlugin nginx/g"        ${_COLLECTD_CNF}
      wait
      _mrun "service collectd restart"
    fi
  fi
}

_if_install_collectd() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_install_collectd"
  fi
  if [[ "${_XTRAS_LIST}" =~ "CGP" ]]; then
    _CGP_VHOST="${_mtrNgx}/vhost.d/cgp.${_THIS_FRONT}"
    if [ ! -e "/var/log/boa/cloud_vhost.pid" ]; then
      if [ ! -d "/var/www/cgp" ] \
        || [ ! -f "${_CGP_VHOST}" ] \
        || [ ! -f "${_pthLog}/cgp-${_CGP_VRN}.sync-new-ip-access.log" ]; then
        echo " "
        if _prompt_yes_no "Do you want to install Collectd Graph Panel?" ; then
          true
          _msg "INFO: Installing Collectd Graph Panel..."
          for _PKG in collectd; do
            if ! _pkg_installed "${_PKG}"; then
              _mrun "${_INSTAPP} ${_PKG}"
            fi
          done
          rm -rf /var/www/cgp
          cd /var/www
          _get_dev_arch "cgp-${_CGP_VRN}.tar.gz"
          if [ -e "/var/www/cgp-${_CGP_VRN}" ]; then
            mv -f cgp-${_CGP_VRN} cgp &> /dev/null
          fi
          sed -i "s/>uncategorized</>Barracuda Server</g" /var/www/cgp/index.php
          wait
          sed -i "s/'uncategorized'/'Barracuda Server'/g" /var/www/cgp/index.php
          wait
          _validate_public_ip &> /dev/null
          _validate_xtras_ip &> /dev/null
          cp -af ${_locCnf}/nginx/nginx_sql_cgp.conf ${_CGP_VHOST}
          sed -i "s/127.0.0.1:80/${_XTRAS_THISHTIP}:80/g"    ${_CGP_VHOST}
          wait
          sed -i "s/127.0.0.1:443/${_XTRAS_THISHTIP}:443/g"  ${_CGP_VHOST}
          wait
          sed -i "s/cgp_name/cgp.${_THIS_FRONT}/g"           ${_CGP_VHOST}
          wait
          _mrun "update-rc.d collectd defaults"
          touch ${_pthLog}/cgp-${_CGP_VRN}.sync-new-ip-access.log
          _msg "INFO: Collectd Graph Panel installed"
        else
          _msg "INFO: Collectd Graph Panel installation skipped"
        fi
      fi
    fi
  fi
  if [ -d "/var/www/cgp" ] \
    && [ "${_VMFAMILY}" = "VS" ] \
    && [ ! -e "/boot/grub/grub.cfg" ] \
    && [ ! -e "/boot/grub/menu.lst" ]; then
    rm -f ${_mtrNgx}/vhost.d/cgp*
    _mrun "apt-get remove collectd -y --purge --auto-remove -qq"
    rm -rf /var/www/cgp
  fi
  if [ -d "/var/www/cgp" ]; then
    if [ ! -z "${_PHP_CN}" ]; then
      if [ "${_DEBUG_MODE}" = "YES" ]; then
        _msg "INFO: _PHP_CN set to ${_PHP_CN} for Collectd Graph Panel"
      fi
      chown -R ${_PHP_CN}:"$(_xtra_tool_group "${_PHP_CN}")" /var/www/cgp
    else
      _msg "NOTE: _PHP_CN not set for Collectd Graph Panel"
      chown -R www-data:"$(_xtra_tool_group www-data)" /var/www/cgp
    fi
    _xtra_app_modes /var/www/cgp
    _fix_collectd_rrd_syslog_flood
    _fix_collectd_nginx
  fi
}

_if_install_bind() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_install_bind"
  fi
  if [[ "${_XTRAS_LIST}" =~ "BND" ]]; then
    if [ ! -e "/usr/sbin/named" ] || [ "${_FULL_FORCE_REINSTALL}" = "YES" ]; then
      echo " "
      if _prompt_yes_no "Do you want to install Bind9 DNS Server?" ; then
        true
        _msg "INFO: Installing Bind9 DNS Server..."
        if [ -z "${_THISHTIP}" ]; then
          _LOC_DOM="${_THISHOST}"
          _find_correct_ip
          _THISHTIP="${_LOC_IP}"
        fi
        for _PKG in bind9; do
          if ! _pkg_installed "${_PKG}"; then
            _mrun "${_INSTAPP} ${_PKG}"
          fi
        done
        cp -af /etc/bind/named.conf.options \
          ${_vBs}/named.conf.options.pre-${_xSrl}-${_X_VERSION}-${_NOW}
        cp -af ${_locCnf}/var/named.conf.options /etc/bind/named.conf.options
        sed -i "s/127.0.1.1/${_THISHTIP}/g" /etc/bind/named.conf.options &> /dev/null
        _mrun "service bind9 restart"
        if [ ! -e "/etc/init.d/bind" ]; then
          ln -sfn /etc/init.d/bind9 /etc/init.d/bind
        fi
        _sd_tmp=$(mktemp /etc/.sudoers.boa.XXXXXX 2>/dev/null)
        if [ -n "${_sd_tmp}" ]; then
          cat /etc/sudoers > "${_sd_tmp}" 2>/dev/null
          sed -i "s/.*bind.*//g" "${_sd_tmp}" &> /dev/null
          sed -i "/^$/d" "${_sd_tmp}" &> /dev/null
          _sudoers_commit /etc/sudoers "${_sd_tmp}"
        fi
        _msg "INFO: Bind9 DNS Server installed"
      else
        _msg "INFO: Bind9 DNS Server installation skipped"
      fi
    fi
  fi
}

#
# Keep the NodeSource apt source and key for one Node major. The keyring holds
# the known NodeSource key alone (_apt_key_pinned); no downloaded script runs
# as root.
_node_source_setup() {
  local _nMaj="${1}"
  local _nKey="/etc/apt/keyrings/nodesource.gpg"
  local _nUrl="https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key"
  local _nFpr="6F71F525282841EEDAF851B42F59B5F99B1BE0B4"
  local _nArch _nGpg _tmpRaw
  _nArch="$(dpkg --print-architecture 2>/dev/null)"
  if [ "${_nArch}" != "amd64" ] && [ "${_nArch}" != "arm64" ]; then
    _msg "WARN: NodeSource has no Node packages for ${_nArch}"
    return 1
  fi
  if [ -x "/usr/bin/gpg2" ]; then
    _nGpg="/usr/bin/gpg2"
  else
    _nGpg="$(which gpg 2>/dev/null)"
  fi
  if [ ! -x "${_nGpg}" ]; then
    _msg "WARN: gpg is missing, Node ${_nMaj} can not be installed"
    return 1
  fi
  _tmpRaw=$(mktemp /tmp/nodesource-key-XXXXXX.raw)
  curl ${_crlGet} "${_nUrl}" -o "${_tmpRaw}"
  mkdir -p /etc/apt/keyrings
  # The known key alone: a key added beside it in the file is left out
  if ! _apt_key_pinned "${_nGpg}" "${_tmpRaw}" "${_nKey}" "${_nFpr}"; then
    _msg "WARN: NodeSource key not fetched or not the known key"
    rm -f "${_tmpRaw}"
    return 1
  fi
  rm -f "${_tmpRaw}"
  rm -f /etc/apt/sources.list.d/nodesource.list
  rm -f /usr/share/keyrings/nodesource.gpg
  {
    echo "Types: deb"
    echo "URIs: https://deb.nodesource.com/node_${_nMaj}.x"
    echo "Suites: nodistro"
    echo "Components: main"
    echo "Architectures: ${_nArch}"
    echo "Signed-By: ${_nKey}"
  } > /etc/apt/sources.list.d/nodesource.sources
  # Above the 700 every Devuan package gets, so the NodeSource line is the
  # candidate even where nodejs is not installed yet; below 1000, so apt never
  # downgrades to it.
  {
    echo "Package: nodejs"
    echo "Pin: origin deb.nodesource.com"
    echo "Pin-Priority: 990"
  } > /etc/apt/preferences.d/nodejs
  return 0
}

#
# Print the major version of the installed node, or nothing.
_node_major_installed() {
  local _isNode
  _isNode="$(which node 2>/dev/null)"
  if [ -x "${_isNode}" ]; then
    ${_isNode} --version 2>/dev/null | sed -n 's/^v\([0-9][0-9]*\)\..*/\1/p'
  fi
}

_if_install_node() {
  local _nMaj _nHave _isNode
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_install_node"
  fi
  if [ -e "/root/.allow.node.lshell.cnf" ]; then
    if [[ "${_XTRAS_LIST}" =~ "NPM" ]]; then
      _nMaj="${_NODE_MAJOR}"
      [ -z "${_nMaj}" ] && _nMaj=24
      _nHave="$(_node_major_installed)"
      if [ "${_OS_CODE}" = "stretch" ] || [ "${_OS_CODE}" = "jessie" ]; then
        # NodeSource builds need a newer glibc than these systems have.
        _msg "INFO: Node is not installed or upgraded on ${_OS_CODE}"
      elif [ -n "${_nHave}" ] && [ "${_nHave}" -ge "${_nMaj}" ]; then
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: Node ${_nHave} is current"
        fi
      else
        if [ -n "${_nHave}" ]; then
          _msg "INFO: Upgrading Node ${_nHave} to Node ${_nMaj}..."
        else
          _msg "INFO: Installing Node ${_nMaj}..."
        fi
        if _node_source_setup "${_nMaj}"; then
          _apt_clean_update
          _mrun "${_INSTAPP} nodejs/nodistro"
        fi
        _nHave="$(_node_major_installed)"
        if [ "${_nHave}" = "${_nMaj}" ]; then
          _msg "INFO: Node ${_nMaj} installed"
        else
          _msg "WARN: Node ${_nMaj} not installed, the next barracuda run retries"
        fi
      fi
      # The folder holds the accounts' npm trees: create it once node works,
      # never remove it.
      if [ -n "$(_node_major_installed)" ]; then
        [ ! -d "/opt/user/npm" ] && mkdir -p /opt/user/npm
        chown root:root /opt/user/npm
        chmod 1777 /opt/user/npm
      fi
    fi
  else
    _isNode="$(which node)"
    if [ -x "${_isNode}" ]; then
      _mrun "apt-get remove nodejs -y --purge --auto-remove -qq"
      _mrun "apt-get remove npm -y --purge --auto-remove -qq"
    fi
    rm -f /etc/apt/sources.list.d/nodesource.sources
    rm -f /etc/apt/sources.list.d/nodesource.list
    rm -f /etc/apt/preferences.d/nodejs
    rm -f /etc/apt/keyrings/nodesource.gpg
  fi
}

_if_install_ruby_gems() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_install_ruby_gems"
  fi
  if [ -d "/opt/user/gems" ] \
    && [ -e "/usr/local/lib/ruby/gems/3.3.0" ] \
    && [ ! -e "/usr/local/lib/ruby/gems/3.3.0/gems/oily_png-1.1.1" ] \
    && [ -x "/usr/local/bin/ruby" ] \
    && [ -x "/usr/local/bin/gem" ]; then
    _msg "INFO: Running Ruby system update..."
    _mrun "gem update --system"
    _msg "INFO: Installing Ruby gems from sources..."
    _mrun "gem install --conservative bundler"
    _mrun "gem install --conservative bluecloth"
    _mrun "gem install --conservative eventmachine"
    _mrun "gem install --conservative ffi"
    _mrun "gem install --version 1.9.3 ffi"
    _mrun "gem install --version 1.9.18 ffi"
    _mrun "gem install --conservative hitimes"
    _mrun "gem install --conservative http_parser.rb"
    _mrun "gem install --conservative oily_png"
    _mrun "gem install --version 1.1.1 oily_png"
    _mrun "gem install --conservative yajl-ruby"
  fi
}

_if_install_ruby() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_install_ruby"
  fi
  if [[ "${_XTRAS_LIST}" =~ "CSS" ]]; then
    _RUBY_INSTALL_SCR=NO
    _isRuby="$(which ruby)"
    if [ -x "${_isRuby}" ]; then
      _RUBY_V=$(${_isRuby} --version \
        | cut -d" " -f2 \
        | awk '{ print $1}' 2>&1)
      if [ "${_RUBY_V}" != "${_RUBY_VRN}" ]; then
        _RUBY_INSTALL_SCR=YES
        _L_ST="upgrade"
      fi
    else
      _RUBY_INSTALL_SCR=YES
      _L_ST="install"
    fi
    if [ "${_RUBY_INSTALL_SCR}" = "YES" ] \
      || [ ! -d "/opt/user/gems" ] \
      || [ ! -e "/usr/local/lib/ruby/gems/3.3.0" ] \
      || [ ! -x "/usr/local/bin/ruby" ] \
      || [ ! -x "/usr/local/bin/gem" ]; then
      if _prompt_yes_no "Do you want to ${_L_ST} Ruby ${_RUBY_VRN} from sources?" ; then
        true
        _msg "INFO: Installing Ruby ${_RUBY_VRN} from sources..."
        mkdir -p /opt/user/gems
        chmod 1777 /opt/user/gems
        touch /run/manage_ruby_users.pid
        cd /var/opt
        rm -rf ruby*
        _get_dev_src "ruby-${_RUBY_VRN}.tar.gz"
        cd /var/opt/ruby-${_RUBY_VRN}
        _mrun "bash ./configure"
        _mrun "make -j $(nproc)"
        _mrun "make install"
        ldconfig 2> /dev/null
        _isRuby="$(which ruby)"
        if [ -x "${_isRuby}" ]; then
          _RUBY_V=$(${_isRuby} --version \
            | cut -d" " -f2 \
            | awk '{ print $1}' 2>&1)
        fi
        if [ -x "/usr/local/bin/gem" ] && [ "${_RUBY_V}" = "${_RUBY_VRN}" ]; then
          _msg "INFO: Ruby ${_RUBY_VRN} from sources ${_L_ST} completed"
          _if_install_ruby_gems
        else
          if [ "${_DEBUG_MODE}" = "YES" ]; then
            _msg "INFO: Ruby ${_RUBY_VRN} from sources ${_L_ST} failed"
          fi
        fi
      else
        if [ "${_DEBUG_MODE}" = "YES" ]; then
          _msg "INFO: Ruby ${_RUBY_VRN} from sources ${_L_ST} skipped"
        fi
      fi
    fi
  fi
  [ -e "/run/manage_ruby_users.pid" ] && rm -f /run/manage_ruby_users.pid
}

_if_install_ffmpeg() {
  if [ "${_DEBUG_MODE}" = "YES" ]; then
    _msg "PROC: _if_install_ffmpeg"
  fi
  # FFmpeg comes from the distribution's own main repository. The deb-multimedia
  # source written here before could never get its keyring from itself, so apt
  # reported it unsigned on every update and installed nothing from it. Remove
  # such a list, known by its first line, unless that keyring is installed.
  local _ffmpegList="/etc/apt/sources.list.d/ffmpeg.list"
  if [ -e "${_ffmpegList}" ] \
    && [ "$(head -n 1 "${_ffmpegList}")" = "## deb-multimedia APT Repository for FFmpeg" ] \
    && ! _pkg_installed deb-multimedia-keyring; then
    rm -f "${_ffmpegList}"
    _msg "INFO: Unsigned deb-multimedia source removed"
    _apt_clean_update
  fi
  if [[ "${_XTRAS_LIST}" =~ "FMG" ]]; then
    if [ ! -x "/usr/bin/ffmpeg" ]; then
      echo " "
      if _prompt_yes_no "Do you want to install FFmpeg?" ; then
        true
        _msg "INFO: Installing FFmpeg..."
        cd /var/opt
        _apt_clean_update
        for _PKG in ffmpeg; do
          if ! _pkg_installed "${_PKG}"; then
            _mrun "${_INSTAPP} ${_PKG}"
          fi
        done
        _msg "INFO: FFmpeg installed"
      else
        _msg "INFO: FFmpeg installation skipped"
      fi
    fi
  fi
}
