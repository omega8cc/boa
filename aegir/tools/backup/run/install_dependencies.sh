#!/bin/bash

export HOME=/root
export SHELL=/bin/bash
export PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:/usr/libexec

_PTN_VRN=3.14.10
_PTN_MNR="${_PTN_VRN%.*}"
_DCY_VRN=3.2.0.2
_DCY_CMD="/usr/local/bin/duplicity"
_DCY_PTN="/usr/local/bin/python${_PTN_MNR}"
_PTN_BIN="/usr/local/bin/python${_PTN_MNR}"
_PIPX_VNV="/opt/pipx/venvs/venvs"

_crlGet="-L --max-redirs 3 -s --fail --retry 9 --retry-delay 9 -A iCab"
_wgetGet="--max-redirect=3 -q --tries=9 --wait=9 --user-agent='iCab'"
_aptAllow="--allow-unauthenticated"
_aptYesUnth="-y ${_aptAllow}"

_apt_clean_update() {
  ${_APT_UPDATE} -qq 2>/dev/null
  _CALLER_SCRIPT="$(basename "${BASH_SOURCE[-1]}")"
  _CALLER_SCRIPT="${_CALLER_SCRIPT//[^a-zA-Z0-9._-]/_}"
  date +%s > "/run/_latest_apt_clean_update.${_CALLER_SCRIPT}.pid"
}

_check_root() {
  if [ "$(id -u)" -eq 0 ]; then
    ionice -c2 -n7 -p $$
    renice 0 -p $$
    chmod a+w /dev/null
    [ -e "/root/.gnupg" ] && chmod 700 /root/.gnupg
    # shellcheck disable=SC1091
    [ -e "/root/.barracuda.cnf" ] && source /root/.barracuda.cnf
  else
    echo "ERROR: This script should be run as a root user"
    exit 1
  fi
  _DF_TEST="$(LC_ALL=C command df -P -l / 2>/dev/null | awk '
    NR==1 { for (i=1; i<=NF; i++) if ($i=="Use%" || $i=="Capacity") u=i }
    NR==2 && u { gsub(/%/,"",$u); print $u }')"
  [[ "${_DF_TEST}" =~ ^[0-9]+$ ]] || _DF_TEST=""
  if [ ! -z "${_DF_TEST}" ] && [ "${_DF_TEST}" -gt 90 ]; then
    echo "ERROR: Your disk space is almost full !!! ${_DF_TEST}/100"
    echo "ERROR: We can not proceed until it is below 90/100"
    exit 1
  fi
  _DI_TEST="$(LC_ALL=C command df -P -i -l / 2>/dev/null | awk '
    NR==1 { for (i=1; i<=NF; i++) if ($i=="IUse%") u=i }
    NR==2 && u { gsub(/%/,"",$u); print $u }')"
  [[ "${_DI_TEST}" =~ ^[0-9]+$ ]] || _DI_TEST=""
  if [ ! -z "${_DI_TEST}" ] && [ "${_DI_TEST}" -gt 90 ]; then
    echo "ERROR: Your disk is almost out of inodes !!! ${_DI_TEST}/100"
    echo "ERROR: We can not proceed until inode use is below 90/100"
    echo "ERROR: Every file takes an inode, free space alone is not enough: df -i /"
    exit 1
  fi
}

_check_openssl() {
  # New OpenSSL 3.x version is required
  if [ ! -x "/usr/local/ssl3/bin/openssl" ]; then
    echo "New OpenSSL 3.x version is required"
    exit 1
  fi
}

_check_disk_headroom() {
  # The Python source build is inode-hungry, not just byte-hungry: a fresh
  # vanilla install measured ~51k inodes and ~1.7G end to end (staged
  # source tree ~6.4k, installed tree ~9.8k, tool venvs ~30k, plus apt
  # deps), an in-place upgrade ~22k -- while df -h still looks fine. On an
  # inode-exhausted box the run fails late, mid-extraction, with a
  # misleading bytes-flavoured "No space left on device" -- and such a box
  # has already lost duplicity itself (no inode for a temp file), so
  # refuse loudly before anything is fetched or written. Reclaiming space
  # is the operator's call, never automated here. Floors are ~1.5x the
  # measured fresh cost; staging, install and venv paths are each checked
  # in case they live on different filesystems. LC_ALL pins the df header
  # tokens; a filesystem without inode accounting (btrfs totals read
  # zero) is exempt from the inode floor, and unparsable df output skips
  # a check rather than blocking the install.
  local _hdr_path _hdr_dev _hdr_seen="" _ino_tot _ino_free _kbs_free _hdr_fail=NO
  local _ino_need=75000
  local _kbs_need=2621440
  for _hdr_path in /var/tmp /usr/local /opt/pipx; do
    [ -d "${_hdr_path}" ] || _hdr_path="${_hdr_path%/*}"
    _hdr_dev="$(LC_ALL=C command df -P -l "${_hdr_path}" 2>/dev/null | awk 'NR==2 { print $1 }')"
    if [ ! -z "${_hdr_dev}" ]; then
      case " ${_hdr_seen} " in *" ${_hdr_dev} "*) continue ;; esac
      _hdr_seen="${_hdr_seen} ${_hdr_dev}"
    fi
    _ino_tot=""
    _ino_free=""
    read -r _ino_tot _ino_free <<< "$(LC_ALL=C command df -P -l -i "${_hdr_path}" 2>/dev/null | awk '
      NR==1 { for (i=1; i<=NF; i++) { if ($i=="Inodes") t=i; if ($i=="IFree") f=i } }
      NR==2 && t && f { print $t, $f }')"
    [[ "${_ino_tot}" =~ ^[0-9]+$ ]] || _ino_tot=0
    [[ "${_ino_free}" =~ ^[0-9]+$ ]] || _ino_free=""
    if [ "${_ino_tot}" -gt 0 ] && [ ! -z "${_ino_free}" ] && [ "${_ino_free}" -lt "${_ino_need}" ]; then
      echo "ERROR: Not enough free inodes on ${_hdr_path}: ${_ino_free} free, ${_ino_need} required"
      echo "ERROR: This is inode exhaustion, not disk space -- df -h can look fine while df -i is full"
      _hdr_fail=YES
    fi
    _kbs_free="$(LC_ALL=C command df -P -l -k "${_hdr_path}" 2>/dev/null | awk '
      NR==1 { for (i=1; i<=NF; i++) if ($i=="Available" || $i=="Avail") u=i }
      NR==2 && u { print $u }')"
    [[ "${_kbs_free}" =~ ^[0-9]+$ ]] || _kbs_free=""
    if [ ! -z "${_kbs_free}" ] && [ "${_kbs_free}" -lt "${_kbs_need}" ]; then
      echo "ERROR: Not enough free disk space on ${_hdr_path}: $(( _kbs_free / 1024 ))M free, $(( _kbs_need / 1024 ))M required"
      _hdr_fail=YES
    fi
  done
  if [ "${_hdr_fail}" = "YES" ]; then
    echo "ERROR: Aborting before any download or change to the installed backup tooling"
    exit 1
  fi
}

_os_detection_minimal() {
  _APT_UPDATE="apt-get update"
  _OS_CODE=$(lsb_release -ar 2>/dev/null | grep -i codename | cut -s -f2)
  _OS_LIST="excalibur daedalus chimaera beowulf buster bullseye bookworm trixie"
  for e in ${_OS_LIST}; do
    if [ "${e}" = "${_OS_CODE}" ]; then
      _APT_UPDATE="apt-get update --allow-releaseinfo-change"
    fi
  done
}

_find_fast_mirror_early() {
  _isNetc="$(which netcat)"
  if [ ! -x "${_isNetc}" ] || [ -z "${_isNetc}" ]; then
    if [ ! -e "/etc/apt/apt.conf.d/00sandboxoff" ] \
      && [ -e "/etc/apt/apt.conf.d" ]; then
      echo "APT::Sandbox::User \"root\";" > /etc/apt/apt.conf.d/00sandboxoff
    fi
    _apt_clean_update
    apt-get install netcat-traditional ${_aptYesUnth}
    wait
  fi
  _ffMirr=/opt/local/bin/ffmirror
  if [ -x "${_ffMirr}" ]; then
    _ffList="/var/backups/boa-mirrors-2026-07.txt"
    [ -d "/var/backups" ] || mkdir -p /var/backups
    if [ ! -e "${_ffList}" ]; then
      echo "files.boa.io"  > ${_ffList}
      echo "files.o8.io" >> ${_ffList}
      echo "files.host8.biz" >> ${_ffList}
      echo "files.aegir.biz" >> ${_ffList}
      echo "files.aoboshi.com" >> ${_ffList}
    fi
    if [ -e "${_ffList}" ]; then
      _BROKEN_FFMIRR_TEST=$(grep "stuff" ${_ffMirr} 2>&1)
      if [[ "${_BROKEN_FFMIRR_TEST}" =~ "stuff" ]]; then
        _CHECK_MIRROR=$(bash ${_ffMirr} < ${_ffList} 2>&1)
        _CHECK_MIRROR=$(bash ${_ffMirr} < ${_ffList} 2>&1)
        _USE_MIR="${_CHECK_MIRROR}"
        ### Anything but a mirror name (an empty answer from an older probe,
        ### an error page) falls back as a broken probe does.
        [[ "${_USE_MIR}" =~ ^[A-Za-z0-9.-]+\.[A-Za-z]+$ ]] || _USE_MIR="files.boa.io"
      else
        _USE_MIR="files.boa.io"
      fi
    else
      _USE_MIR="files.boa.io"
    fi
  else
    _USE_MIR="files.boa.io"
  fi
  # A mirror box (it holds a published tree's stamp) takes its files from
  # files.aegir.cc, the one mirror name with no cache in front of it, when
  # that name is not this box itself and serves that stamp; any other box,
  # or a mirror box where it does not, keeps the pick above.
  _mirStp=""
  for _mirStp in /var/www/static/versions/*/boa/.update.txt; do
    [[ -s "${_mirStp}" ]] && break
    _mirStp=""
  done
  if [[ -n "${_mirStp}" ]]; then
    _mirIp="$(getent ahostsv4 files.aegir.cc 2> /dev/null | awk '{ print $1; exit }')"
    if [[ -n "${_mirIp}" ]] \
      && ! ip -o addr show 2> /dev/null | grep -qF " ${_mirIp}/" \
      && curl -s --fail --max-time 10 -A iCab \
        "https://files.aegir.cc/${_mirStp#/var/www/static/}" 2> /dev/null \
        | head -c 64 | grep -q '^[^<]'; then
      _USE_MIR="files.aegir.cc"
    fi
  fi
  _urlDev="https://${_USE_MIR}/dev"
  _urlHmr="https://${_USE_MIR}/versions/${_tRee}/boa/aegir"
}

# The pin is only honoured when the venv actually runs on the pinned
# interpreter. A version match alone can hide a mixed venv: a box that
# jumps python and installs the pin in the same run ends with packages
# under the old lib tree, bin/python on the old binary, and pyvenv.cfg
# claiming the new version -- then silently depends on the old binary
# surviving. Field-verified on a box doing exactly that jump.
_duplicity_venv_on_pin() {
  local _VNV_PYT
  _VNV_PYT="$(readlink -f "${_PIPX_VNV}/duplicity/bin/python" 2>/dev/null)"
  [[ "${_VNV_PYT}" == *"python${_PTN_MNR}" ]] \
    && [ -x "${_VNV_PYT}" ] \
    && [ -d "${_PIPX_VNV}/duplicity/lib/python${_PTN_MNR}/site-packages/duplicity" ]
}

# The source-built interpreter to the patch level, the one test every
# rebuild decision uses: a version that only begins with the pin (3.14.10
# against a 3.14.1 pin) is not the pin.
_python_on_pin() {
  [ -x "${_DCY_PTN}" ] \
    && [ "$(${_DCY_PTN} --version 2>&1)" = "Python ${_PTN_VRN}" ]
}

# pipx install --force reuses an existing venv AND its interpreter -- it
# ignores --python on that path by design -- so a venv created under an
# older python must be removed first to be recreated on the pin.
_pipx_install_pinned() {
  local _PIP_PKG="$1"
  local _PIP_VNV="$2"
  local _VNV_PYT
  if [ -d "${_PIPX_VNV}/${_PIP_VNV}" ]; then
    _VNV_PYT="$(readlink -f "${_PIPX_VNV}/${_PIP_VNV}/bin/python" 2>/dev/null)"
    if [[ "${_VNV_PYT}" != *"python${_PTN_MNR}" ]] || [ ! -x "${_VNV_PYT}" ]; then
      echo "Recreating the ${_PIP_VNV} venv on python${_PTN_MNR}; found ${_VNV_PYT:-no interpreter}"
      rm -rf "${_PIPX_VNV:?}/${_PIP_VNV:?}"
    fi
  fi
  if [ -d "${_PIPX_VNV}/${_PIP_VNV}" ]; then
    # Existing venv already on the pin; pipx ignores --python next to
    # --force anyway (with a warning), so omit it on this path
    pipx install "${_PIP_PKG}" --include-deps --force
  else
    pipx install "${_PIP_PKG}" --python "${_PTN_BIN}" --include-deps --force
  fi
  _VNV_PYT="$(readlink -f "${_PIPX_VNV}/${_PIP_VNV}/bin/python" 2>/dev/null)"
  if [[ "${_VNV_PYT}" != *"python${_PTN_MNR}" ]]; then
    echo "ERROR: the ${_PIP_VNV} venv runs on ${_VNV_PYT:-no interpreter}, not the pinned python${_PTN_MNR}"
    exit 1
  fi
}

# Duplicity never maps the B2 SDK's missing-file error onto its own
# backend_not_found code, so deleting a file already absent on the
# backend burns the full spaced retry budget per file instead of taking
# the no-need-to-retry branch; over one historically damaged chain that
# stalled a weekly retention for hours and starved the whole backup
# schedule on a hosted box. And the backend deletes by name: it looks
# each file's id up first, a download-class request B2 caps per day, so
# a retention pass or cleanup on a capped account fails file by file and
# leaves old chains holding storage. And the SDK sends any file over the
# storage side's recommended part size (100 MB) as a large file in
# parallel parts, so every 300 MiB volume is a start call, four parts and
# a finish call, and one part the storage side refuses fails the whole
# volume: runs gave up on 503 answers where a whole upload passes, and a
# first full copy of a large store stopped completing. The pinned venv
# copy gets the backend's _error_code hook, a _delete_list that deletes
# by version id from one listing and a _put that sends each volume in one
# request appended: marker-guarded (a copy that carries only some of the
# blocks has them replaced), exact-pin gated, and the candidate is
# compile-checked before an atomic same-directory swap, so a failed
# patch leaves the file as it was. Re-check the need at the next
# duplicity pin bump.
_patch_duplicity_b2backend() {
  local _b2fLive _b2fTemp _dcyLive
  # Cheapest guards first: this also runs from the nightly dcysetup
  # update path on every configured box, so the already-patched hot
  # path must cost a file read, not a duplicity --version subprocess
  _b2fLive="${_PIPX_VNV}/duplicity/lib/python${_PTN_MNR}/site-packages/duplicity/backends/b2backend.py"
  [ -f "${_b2fLive}" ] || return 0
  # every block's own marker line, never one alone and never the words
  # alone: a copy that carries some of the blocks, or a line of the stock
  # part that happens to hold a marker's words, must not read as patched
  if grep -q "^# BOA-b2-error-code:" "${_b2fLive}" \
    && grep -q "^# BOA-b2-delete-list:" "${_b2fLive}" \
    && grep -q "^# BOA-b2-one-request:" "${_b2fLive}"; then
    return 0
  fi
  _dcyLive=$(/usr/local/bin/duplicity --version 2>&1)
  [[ "${_dcyLive}" =~ "duplicity ${_DCY_VRN} " ]] || return 0
  _b2fTemp="${_b2fLive%.py}_boapatch$$.py"
  cp -af "${_b2fLive}" "${_b2fTemp}" || return 0
  # a copy patched before carries some of the blocks, appended at its
  # end from the first one's marker on: they go, the whole set below
  # replaces them
  if grep -q "^# BOA-b2-error-code:" "${_b2fTemp}"; then
    sed -i '/^# BOA-b2-error-code:/,$d' "${_b2fTemp}" || { rm -f "${_b2fTemp}"; return 0; }
  fi
  cat >> "${_b2fTemp}" <<'B2NOTFOUND'


# BOA-b2-error-code: map the SDK's missing-file error onto duplicity's
# backend_not_found so the retry loop drops the spaced sleeps between
# re-attempts of a deterministic not-found failure -- non-fatal legs
# like delete still make each attempt, fatal legs fail fast (a class
# name match keeps this independent of the b2sdk apiver namespace the
# backend imported above).
def _boa_b2_error_code(self, operation, e):
    if e.__class__.__name__ == "FileNotPresent":
        return log.ErrorCode.backend_not_found
    # Defining _error_code shadows the caller's errno fallback branch, so
    # local OSError codes are mapped here the same way duplicity's own
    # elif branch would have mapped them
    import errno as _boa_errno
    if hasattr(e, "errno"):
        if e.errno == _boa_errno.EACCES:
            return log.ErrorCode.backend_permission_denied
        elif e.errno == _boa_errno.ENOENT:
            return log.ErrorCode.backend_not_found
        elif e.errno == _boa_errno.ENOSPC:
            return log.ErrorCode.backend_no_space
    return None


B2Backend._error_code = _boa_b2_error_code


# BOA-b2-delete-list: delete by version id from one listing of the target,
# never by name: a name lookup is a download-class request B2 caps per
# day, so a retention pass or cleanup on a capped account failed file by
# file. Every version of each named file goes (a re-sent volume leaves
# two); a name no longer listed is gone already, so a retried batch
# finishes the rest. Hide mode keeps the stock path.
def _boa_b2_delete_list(self, filename_list):
    if config.b2_hide_files:
        for _boa_f in filename_list:
            self._delete(_boa_f)
        return
    _boa_want = set(self.path + os.fsdecode(_boa_f) for _boa_f in filename_list)
    _boa_seen = [
        _boa_fv
        for (_boa_fv, _boa_dir) in self.bucket.ls(self.path, latest_only=False)
        if _boa_fv is not None and _boa_fv.file_name in _boa_want
    ]
    for _boa_fv in _boa_seen:
        log.Log(f"Delete: {_boa_fv.file_name} (version {_boa_fv.id_})", log.INFO)
        self.bucket.delete_file_version(_boa_fv.id_, _boa_fv.file_name)
    for _boa_n in sorted(_boa_want - set(_boa_fv.file_name for _boa_fv in _boa_seen)):
        log.Log(f"Delete: {_boa_n} not listed, gone already", log.INFO)


B2Backend._delete_list = _boa_b2_delete_list


# BOA-b2-one-request: each volume goes up in one upload request. Left to
# itself the SDK sends any file over the storage side's recommended part
# size (100 MB) as a large file in parallel parts: a start call, the parts
# and a finish call per 300 MiB volume, and one part the storage side
# refuses fails the whole volume. A minimum part size above the volume
# makes the SDK send it whole; a larger file (the signatures of a big
# full) still goes in parts, of that size.
_BOA_B2_ONE_REQUEST = 536870912


def _boa_b2_put(self, source_path, remote_filename):
    log.Log(
        f"Put: {os.fsdecode(source_path.name)} -> {self.path + os.fsdecode(remote_filename)}",
        log.INFO,
    )
    self.bucket.upload_local_file(
        os.fsdecode(source_path.name),
        quote_plus(self.path + os.fsdecode(remote_filename), "/"),
        content_type="application/pgp-encrypted",
        progress_listener=B2ProgressListener(),
        min_part_size=_BOA_B2_ONE_REQUEST,
    )


B2Backend._put = _boa_b2_put
B2NOTFOUND
  if "${_PIPX_VNV}/duplicity/bin/python" -m py_compile "${_b2fTemp}" 2>/dev/null; then
    chmod 644 "${_b2fTemp}"
    mv -f "${_b2fTemp}" "${_b2fLive}"
    find "${_b2fLive%/*}/__pycache__" -name "b2backend*" -delete 2>/dev/null
    echo "Patched duplicity b2backend: one request a volume, deletions by version id, missing files no longer burn spaced retries"
  else
    rm -f "${_b2fTemp}"
    echo "NOTE: duplicity b2backend patch did not compile; stock file left in place"
  fi
}

# duplicity lstat()s each source entry and opens it later by name, and the
# backup tools run it as root over account trees. The pinned venv copy of
# path.py gets a Path.open override appended: a read open enters each
# directory below the walk's base without following a link, opens the file
# with O_NOFOLLOW and O_NONBLOCK, and reads it only when the handle is a
# regular file, so an entry swapped for a link, a FIFO, a socket or a
# directory is skipped, never read through or waited on. Marker-guarded,
# gated on the exact 3.2.0.2 file and version, compile- and load-checked
# before an atomic same-directory swap, so a failed patch leaves the stock
# file untouched. Verbatim in install_dependencies.sh, backboa and
# duobackboa. Re-check the stock Path.open at the next duplicity pin bump;
# until then the install paths ($1 = report) say when the venv's path.py is
# not the file the patch is made for, and the frequent patch-only call stays
# quiet.
_patch_duplicity_path_open() {
  local _pthLive _pthTemp _pthSum
  _pthLive="${_PIPX_VNV}/duplicity/lib/python${_PTN_MNR}/site-packages/duplicity/path.py"
  [ -f "${_pthLive}" ] || return 0
  if grep -q "BOA-path-open-nofollow" "${_pthLive}"; then
    return 0
  fi
  # The stock 3.2.0.2 path.py, byte for byte (sdist and wheels alike)
  _pthSum="$(sha256sum "${_pthLive}" 2>/dev/null)"
  if [ "${_pthSum%% *}" != "d8ec60be030314a29d97ae7b47a89967d0f8da07db39172920eb4da0d58f918e" ] \
    || [[ "$(/usr/local/bin/duplicity --version 2>&1)" != *"duplicity ${_DCY_VRN} "* ]]; then
    if [ "${1:-}" = "report" ]; then
      echo "NOTE: duplicity path patch not applied: it is made for the stock 3.2.0.2 path.py, and this venv's duplicity differs"
    fi
    return 0
  fi
  _pthTemp="${_pthLive%.py}_boapatch$$.py"
  cp -af "${_pthLive}" "${_pthTemp}" || return 0
  cat >> "${_pthTemp}" <<'PATHOPEN'


# BOA-path-open-nofollow: a read open reaches only the entry the walk
# listed. The walk lstat()s each entry and opens it later by name; here each
# directory below the walk's base is entered without following a link, the
# file is opened with O_NOFOLLOW (unless it was listed as a link, or
# --copy-links is set) and O_NONBLOCK, and it must be a regular file on the
# handle. O_NONBLOCK is cleared before the first read. An entry replaced in
# between by a link, a FIFO, a socket or a directory is skipped like a file
# that vanished during the run, never read through or waited on. Other
# modes open as before.
import fcntl as _boa_fcntl

_BOA_DIR_FLAGS = getattr(os, "O_PATH", os.O_RDONLY) | os.O_DIRECTORY


def _boa_path_open(self, mode="rb"):
    assert not self.opened, "Path is already marked as opened"
    if self.fileobj:
        return self.fileobj
    if mode not in ("rb", "r"):
        return open(self.name, mode)
    walk = not config.copy_links and not config.rename
    flags = os.O_RDONLY | os.O_NONBLOCK
    if walk and not self.issym():
        flags |= os.O_NOFOLLOW
    try:
        if walk and self.index:
            dfd = os.open(self.base, _BOA_DIR_FLAGS)
            try:
                for part in self.index[:-1]:
                    nfd = os.open(part, _BOA_DIR_FLAGS | os.O_NOFOLLOW, dir_fd=dfd)
                    os.close(dfd)
                    dfd = nfd
                fd = os.open(self.index[-1], flags, dir_fd=dfd)
            finally:
                os.close(dfd)
        else:
            fd = os.open(self.name, flags)
    except OSError as e:
        if e.errno in (errno.ELOOP, errno.ENOTDIR, errno.ENXIO):
            raise OSError(errno.ENOENT, "not the regular file listed, skipped", self.uc_name) from None
        if e.errno in (errno.EAGAIN, errno.EWOULDBLOCK):
            raise OSError(errno.EBUSY, "held under a lease, skipped", self.uc_name) from None
        raise
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise OSError(errno.ENOENT, "not the regular file listed, skipped", self.uc_name)
        _boa_fcntl.fcntl(fd, _boa_fcntl.F_SETFL, _boa_fcntl.fcntl(fd, _boa_fcntl.F_GETFL) & ~os.O_NONBLOCK)
    except BaseException:
        os.close(fd)
        raise
    return open(self.name, mode, opener=lambda _name, _flags: fd)


Path.open = _boa_path_open
PATHOPEN
  # Loaded, not only compiled: the appended code runs at import, and every
  # backup tool imports it
  if "${_PIPX_VNV}/duplicity/bin/python" -m py_compile "${_pthTemp}" 2>/dev/null \
    && "${_PIPX_VNV}/duplicity/bin/python" -B -c '
import importlib.util, sys
s = importlib.util.spec_from_file_location("duplicity._boa_path_check", sys.argv[1])
m = importlib.util.module_from_spec(s)
s.loader.exec_module(m)
sys.exit(0 if m.Path.open is m._boa_path_open else 1)
' "${_pthTemp}" > /dev/null 2>&1; then
    chmod 644 "${_pthTemp}"
    mv -f "${_pthTemp}" "${_pthLive}"
    find "${_pthLive%/*}/__pycache__" \( -name "path.*" -o -name "path_boapatch*" \) -delete 2>/dev/null
    echo "Patched duplicity path: source reads follow no link and never wait on a FIFO"
  else
    rm -f "${_pthTemp}"
    find "${_pthLive%/*}/__pycache__" -name "path_boapatch*" -delete 2>/dev/null
    echo "NOTE: duplicity path patch did not compile or load; stock file left in place"
  fi
}

# Function to install other dependencies
_install_other_dependencies() {
  echo "Checking and installing other dependencies..."

  echo "Installing boto3 for S3-compatible services..."
  _pipx_install_pinned boto3 boto3

  echo "Installing awscli for S3-compatible services..."
  _pipx_install_pinned awscli awscli

  echo "Installing azure-storage-blob for Azure Blob Storage..."
  _pipx_install_pinned azure-storage-blob azure-storage-blob

  echo "Installing b2sdk for Backblaze B2..."
  _pipx_install_pinned b2sdk b2sdk

  echo "All dependencies are installed."
}

_install_duplicity() {
  echo "Installing pipx..."

  ${_DCY_PTN} -m pip install pipx --break-system-packages --root-user-action ignore

  export PIPX_BIN_DIR=/usr/local/bin
  export PIPX_HOME=/opt/pipx/venvs

  # Skip only the duplicity reinstall on a matching version; the other
  # dependencies must still install on every run. The venv check keeps a
  # version match from masking a mixed venv -- that state must fall
  # through to the reinstall below so already-affected boxes converge
  if [ -x "${_DCY_CMD}" ]; then
    _DCY_TEST=$(${_DCY_CMD} --version 2>&1)
    if [[ "${_DCY_TEST}" =~ "duplicity ${_DCY_VRN}" ]]; then
      if _duplicity_venv_on_pin; then
        echo "Already Installed ${_DCY_TEST}"
        if [ ! -e "/root/.force.duplicity.reinstall.cnf" ]; then
          return 0
        fi
      else
        echo "Duplicity ${_DCY_VRN} venv is not on python${_PTN_MNR}, rebuilding it"
      fi
    fi
  fi

  # Pinned: an unpinned install delivers latest-at-install-time, so the
  # fleet drifts across duplicity versions and the check above can
  # never match once upstream moves
  echo "Installing Duplicity ${_DCY_VRN}..."
  _pipx_install_pinned "duplicity==${_DCY_VRN}" duplicity

  _DCY_TEST=$(${_DCY_CMD} --version 2>&1)
  echo "Just Installed ${_DCY_TEST}"

  if [[ ! "${_DCY_TEST}" =~ "duplicity ${_DCY_VRN}" ]]; then
    echo "Duplicity installation failed with ${_DCY_TEST}"
    exit 1
  fi
  if ! _duplicity_venv_on_pin; then
    echo "Duplicity ${_DCY_VRN} installed, but its venv is not on python${_PTN_MNR}"
    echo "Interpreter: $(readlink -f "${_PIPX_VNV}/duplicity/bin/python" 2>/dev/null)"
    exit 1
  fi
  echo "Duplicity installation complete!"
}

# Build in a private directory under /var/tmp, never in the shared
# /var/opt: a concurrent BARRACUDA or OCTOPUS pass clears that directory
# wholesale with 'rm -rf /var/opt/*' (system.sh.inc _finale at the end of
# every pass, and five more sites), and such passes run right through the
# first post-install hour -- exactly when an operator is told to run the
# install verb. On a fresh box that hour's first run died inside configure
# with "cannot find input file: 'Makefile.pre.in'" because the tree went
# out from under it. /opt/tmp is no refuge, it is blanket-purged just as
# widely. Nothing sweeps /var/tmp, so this build cleans up after itself.
_python_build_cleanup() {
  [ ! -z "${_PTN_DIR}" ] && [ -d "${_PTN_DIR}" ] && rm -rf "${_PTN_DIR}"
  return 0
}

#
# Signed downloads: is $2, fetched from the URL $1, the signed copy? The
# check is the one BOA.sh.txt keeps at /root/.boa-sign (_bsig_url in
# boasig.inc; _BOA_SIGN_CHECK in /root/.barracuda.cnf, REPORT by default:
# check and log only). 1: refused, and the file is removed.
_boa_sign_dl() {
  [ -s "${2}" ] && [ -s "/root/.boa-sign/boasig.inc" ] || return 0
  # shellcheck disable=SC1091
  ( source /root/.boa-sign/boasig.inc || exit 0
    declare -F _bsig_url > /dev/null || exit 0
    _bsig_url "${1}" "${2}" ) && return 0
  rm -f "${2}"
  echo "OOPS: ${1%%\?*} is not the signed copy; not used (/var/log/boa/boasign.log)"
  return 1
}

_python_stage_src() {
  mkdir -p /var/tmp
  rm -rf /var/opt/Python*
  # A run killed outright never reaches its trap; reap only trees old
  # enough that no live build can own one
  find /var/tmp -maxdepth 1 -name 'boa-python-build-*' -type d -mtime +0 \
    -exec rm -rf {} + 2>/dev/null
  _PTN_DIR="$(mktemp -d /var/tmp/boa-python-build-XXXXXX 2>/dev/null)"
  if [ -z "${_PTN_DIR}" ] || [ ! -d "${_PTN_DIR}" ]; then
    echo "Could not create a private Python build directory under /var/tmp"
    return 1
  fi
  trap _python_build_cleanup EXIT
  cd "${_PTN_DIR}" || { echo "Cannot enter ${_PTN_DIR}"; return 1; }
  # wget rc alone proves nothing on a soft-404, so the guarded
  # extraction doubles as the payload check
  wget ${_wgetGet} ${_urlDev}/src/Python-${_PTN_VRN}.tgz
  if [ ! -s "Python-${_PTN_VRN}.tgz" ] \
    || ! _boa_sign_dl "${_urlDev}/src/Python-${_PTN_VRN}.tgz" \
      "Python-${_PTN_VRN}.tgz" \
    || ! tar --no-same-owner -xzf "Python-${_PTN_VRN}.tgz"; then
    echo "Python ${_PTN_VRN} source archive missing or invalid on ${_urlDev}"
    return 1
  fi
  cd
  return 0
}

_python_install_src() {
  _check_disk_headroom
  if [ ! -e "/etc/apt/apt.conf.d/00sandboxoff" ] \
    && [ -e "/etc/apt/apt.conf.d" ]; then
    echo "APT::Sandbox::User \"root\";" > /etc/apt/apt.conf.d/00sandboxoff
  fi
  _find_fast_mirror_early
  _apt_clean_update
  apt-get install ${_aptYesUnth} \
    intltool \
    jq \
    libdb-dev \
    libffi-dev \
    libgdbm-compat-dev \
    libgdbm-dev \
    liblzma-dev \
    libncursesw5-dev \
    libreadline-dev \
    par2 \
    python3 \
    python3-pip \
    python3-venv \
    rclone \
    rdiff \
    tk-dev \
    tzdata \
    uuid-dev

  if ! _python_on_pin; then
    _python_stage_src || exit 1
    cd "${_PTN_DIR}/Python-${_PTN_VRN}" || { echo "Cannot enter the Python source tree"; exit 1; }
    if ! bash ./configure --with-openssl=/usr/local/ssl3; then
      echo "Python ${_PTN_VRN} configure failed"
      exit 1
    fi
    if ! make -j $(nproc) --quiet; then
      echo "Python ${_PTN_VRN} make failed"
      exit 1
    fi
    if ! make install --quiet; then
      echo "Python ${_PTN_VRN} make install failed"
      exit 1
    fi
    cd
  fi
  _PTN_TEST=$(${_DCY_PTN} --version 2>&1)
  if _python_on_pin; then
    echo "Python ${_PTN_VRN} installed"
    export PYTHONPATH="/usr/local/lib/python${_PTN_MNR}/site-packages"
  else
    echo "Python ${_PTN_VRN} installation failed with ${_PTN_TEST}"
    exit 1
  fi

  # Upgrade the pinned interpreter's own pip, never whatever pip3 is first
  # on PATH: a box whose earlier system-pip upgrade left a pip3 script bound
  # to the distro python has that script refused under PEP 668
  # (externally-managed-environment), so the upgrade silently never ran;
  # the pinned build under /usr/local carries no such marker.
  echo "Installing pip..."
  ${_DCY_PTN} -m pip install --upgrade pip --root-user-action ignore

  _install_duplicity
  _install_other_dependencies
}

_if_python_install_src() {
  _PYTHON_INSTALL=NO
  [ -e "/root/.gnupg" ] && chmod 700 /root/.gnupg
  if ! _python_on_pin; then
    echo "Python ${_PTN_VRN} installation is required to support Duplicity ${_DCY_VRN}"
    _python_install_src
  else
    # Converged means every venv this install creates runs on the pinned
    # interpreter: Duplicity's (its version and its interpreter) and the four
    # tool venvs. The former test imported boto3 and b2sdk on the pinned
    # interpreter itself, where the pipx design never puts them, so it tripped
    # on every box and the quick path below was never taken. The reinstall
    # switch still forces the full run.
    if [ -e "/root/.force.duplicity.reinstall.cnf" ]; then
      _PYTHON_INSTALL=YES
    elif ! _duplicity_venv_on_pin \
      || [[ ! "$(${_DCY_CMD} --version 2>&1)" =~ "duplicity ${_DCY_VRN}" ]]; then
      _PYTHON_INSTALL=YES
    fi
    for _vnvChk in boto3 awscli azure-storage-blob b2sdk; do
      _vnvChkPyt="$(readlink -f "${_PIPX_VNV}/${_vnvChk}/bin/python" 2>/dev/null)"
      if [[ "${_vnvChkPyt}" != *"python${_PTN_MNR}" ]] || [ ! -x "${_vnvChkPyt}" ]; then
        _PYTHON_INSTALL=YES
      fi
    done
    if [ "${_PYTHON_INSTALL}" = "YES" ]; then
      _python_install_src
    else
      echo "Python ${_PTN_VRN}, Duplicity ${_DCY_VRN} and the tool venvs are on the pin: nothing to install"
    fi
  fi
}

# Fast path: dcysetup update, which clear.sh runs on every five-minute
# pass of a server with a backup schedule, invokes this to apply the venv
# patch without touching apt, python or pipx -- the fleet must converge
# on the patch without an operator ever running the install verb. The
# patch function guards itself (pin gate, marker, compile check, atomic
# swap) and this path always exits 0: a deferred patch must never break
# the config regeneration that calls it.
if [ "${1:-}" = "--patch-only" ]; then
  if [ "$(id -u)" -ne 0 ]; then
    echo "ERROR: This script should be run as a root user"
    exit 1
  fi
  _patch_duplicity_b2backend
  _patch_duplicity_path_open
  exit 0
fi

_check_root
_check_openssl
_os_detection_minimal
_if_python_install_src
# Unconditional: the quick no-op path above (python, Duplicity and the tool
# venvs on the pin) must still converge an unpatched venv
_patch_duplicity_b2backend
_patch_duplicity_path_open report

