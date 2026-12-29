#!/bin/bash
#
# boasig.inc: the check of BOA's signed manifests. Sourced, never run.
#
# One copy serves every caller: BOA.sh.txt and clear.sh on a server, the
# barracuda and octopus libs, getboa on the mirror master and boasign on the
# signing Mac (so it stays bash 3.2 and BSD-tool clean, and leaves regex
# intervals to grep: a server's awk is mawk). A server keeps it at
# /root/.boa-sign/boasig.inc, installed by the same fetch as its tools; a
# platform build's account phase, which cannot read /root, checks with the
# copy root hands it (_bsig_hand).
#
# What is signed: versions/<tree>/boa.manifest lists every file of the boa
# tree at one commit; dev/artifacts.manifest lists every file a server
# downloads under dev/, core/ and distro/. Each carries two signatures over
# its exact bytes, <manifest>.ed25519 and <manifest>.mldsa65, and is accepted
# only when both verify with the two keys of one key set the server holds.
# Where OpenSSL has no ML-DSA yet (before BOA's own OpenSSL build), Ed25519
# alone is checked and the log says so.
#
# _BOA_SIGN_CHECK in /root/.barracuda.cnf:
#   NO      no check at all
#   REPORT  check and log only (default)
#   YES     refuse a file that fails, once a signed manifest of its kind and
#           tree has verified on this server (the ratchet): from then on a
#           missing manifest fails like a wrong one; on a server the checked
#           install line set up (state/seeded), a missing manifest of every
#           tree fails from the first run
# While /root/.barracuda.cnf sets no mode, the one the checked install line
# recorded in /root/.boa-sign/mode (_bsig_seed); the install writes it into
# that file and removes the record.
# Nothing is checked until a key list is pinned at /root/.boa-sign/keys, nor
# where no OpenSSL can check a signature or the pinned file is no key list. A
# file is used then in every mode, since what ends the first two states is a
# download itself: BOA.sh.txt, which pins the first key list, and the upgrade
# that builds an OpenSSL. A pinned file that is no key list stays until someone
# removes it; the next run of BOA.sh.txt then pins one again. YES writes a line
# for every file (_bsig_unchecked).
# Log: /var/log/boa/boasign.log. A mismatch that lasts, and a refused upgrade
# tree, are also mailed to _MY_EMAIL, at most once a day for each kind
# (_bsig_notice).

_BSIG_DIR="${_BSIG_DIR:-/root/.boa-sign}"
_BSIG_LOG="${_BSIG_LOG:-/var/log/boa/boasign.log}"
# A mismatch is first read as a mirror not caught up with a publish; one that
# lasts this long is also written to the incident log.
_BSIG_LAG_MIN="${_BSIG_LAG_MIN:-60}"
_BSIG_INCIDENT="${_BSIG_INCIDENT:-/var/log/boa/mirror.incident.log}"
# How long a caller waits, in seconds, while another works on the same list,
# each time it loads one; then it fetches and checks a copy of its own, which
# takes the time a fetch takes.
_BSIG_WAIT="${_BSIG_WAIT:-60}"
# The mode: the caller's, else the last line of /root/.barracuda.cnf that
# sets it, else the one the checked install line recorded (_bsig_seed), which
# the install moves into that file; anything but NO, REPORT or YES reads as
# REPORT.
if [[ -z "${_BOA_SIGN_CHECK:-}" ]]; then
  _BOA_SIGN_CHECK="$(sed -n -E "s/^[[:space:]]*(export[[:space:]]+)?_BOA_SIGN_CHECK=[\"']?([A-Za-z]+).*/\2/p" \
    "${_BSIG_CNF:-/root/.barracuda.cnf}" 2>/dev/null | tail -n 1 | tr '[:lower:]' '[:upper:]')"
  if [[ -z "${_BOA_SIGN_CHECK}" ]]; then
    _BOA_SIGN_CHECK="$(sed -n -E "s/^_BOA_SIGN_CHECK=([A-Z]+)$/\1/p" \
      "${_BSIG_DIR}/mode" 2>/dev/null | tail -n 1)"
  fi
fi
case "${_BOA_SIGN_CHECK}" in
  NO|REPORT|YES) ;;
  *) _BOA_SIGN_CHECK=REPORT ;;
esac

_bsig_say() {
  local _d="${_BSIG_LOG%/*}"
  [[ -d "${_d}" ]] || return 0
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')" "$*" >> "${_BSIG_LOG}" 2>/dev/null
}

# SHA-256 of a file, or of stdin given /dev/stdin.
_bsig_sha256() {
  local _h=""
  if command -v sha256sum > /dev/null 2>&1; then
    _h="$(sha256sum 2>/dev/null < "$1")"
  else
    _h="$(shasum -a 256 2>/dev/null < "$1")"
  fi
  _h="${_h%% *}"
  [[ "${_h}" =~ ^[0-9a-f]{64}$ ]] || return 1
  echo "${_h}"
}

# "<hash> <type>" of a path as a manifest lists it: a symlink (l) by the hash
# of its target text, a file (f) by its bytes.
_bsig_entry_hash() {
  local _t _h
  if [[ -L "$1" ]]; then
    _t="$(readlink "$1")" || return 1
    _h="$(printf '%s' "${_t}" | _bsig_sha256 /dev/stdin)" || return 1
    echo "${_h} l"
  else
    [[ -f "$1" ]] || return 1
    _h="$(_bsig_sha256 "$1")" || return 1
    echo "${_h} f"
  fi
}

# The OpenSSL to verify with: one with ML-DSA-65 if any, else one that can
# verify Ed25519 over raw input. _BSIG_OPENSSL_TRY overrides the list.
_bsig_openssl() {
  [[ -n "${_BSIG_OSSL:-}" ]] && return 0
  local _c _try
  _try="${_BSIG_OPENSSL_TRY:-/usr/local/ssl3/bin/openssl /opt/local/bin/openssl /usr/local/ssl/bin/openssl /usr/bin/openssl}"
  _BSIG_MLDSA=NO
  for _c in ${_try}; do
    [[ -x "${_c}" ]] || continue
    "${_c}" pkeyutl -help < /dev/null 2>&1 | grep -q -- '-rawin' || continue
    if "${_c}" list -signature-algorithms < /dev/null 2>/dev/null | grep -qi 'ML-DSA-65'; then
      _BSIG_OSSL="${_c}"
      _BSIG_MLDSA=YES
      return 0
    fi
  done
  for _c in ${_try}; do
    [[ -x "${_c}" ]] || continue
    "${_c}" pkeyutl -help < /dev/null 2>&1 | grep -q -- '-rawin' || continue
    if "${_c}" list -public-key-algorithms < /dev/null 2>/dev/null | grep -qi 'ED25519'; then
      _BSIG_OSSL="${_c}"
      return 0
    fi
  done
  return 1
}

# Split a key list into <dir>/<set>.<alg>.pem; print the sets that have both
# keys. Fails on a file that is not a key list.
_bsig_keys_split() {
  local _k="$1" _o="$2" _p _s
  [[ "$(head -n 1 "${_k}" 2>/dev/null)" == "BOA-SIGN-KEYS 1" ]] || return 1
  rm -rf "${_o}"
  mkdir -p "${_o}" || return 1
  awk -v o="${_o}" '
    w { print > f; if ($0 == "-----END PUBLIC KEY-----") { close(f); w = 0 }; next }
    /^key: [a-z0-9-]+ (ed25519|mldsa65)$/ { f = o "/" $2 "." $3 ".pem"; w = 1; next }
  ' "${_k}" || return 1
  for _p in "${_o}"/*.ed25519.pem; do
    [[ -s "${_p}" ]] || continue
    _s="${_p##*/}"
    _s="${_s%.ed25519.pem}"
    [[ -s "${_o}/${_s}.mldsa65.pem" ]] && echo "${_s}"
  done
  return 0
}

# Prints the set whose keys verify both signatures of a manifest (Ed25519
# alone where OpenSSL has no ML-DSA).
_bsig_sigs_ok() {
  local _m="$1" _kd="$2" _sets="$3" _s
  for _s in ${_sets}; do
    "${_BSIG_OSSL}" pkeyutl -verify -pubin -inkey "${_kd}/${_s}.ed25519.pem" \
      -rawin -in "${_m}" -sigfile "${_m}.ed25519" < /dev/null > /dev/null 2>&1 || continue
    if [[ "${_BSIG_MLDSA}" == "YES" ]]; then
      "${_BSIG_OSSL}" pkeyutl -verify -pubin -inkey "${_kd}/${_s}.mldsa65.pem" \
        -rawin -in "${_m}" -sigfile "${_m}.mldsa65" < /dev/null > /dev/null 2>&1 || continue
    fi
    echo "${_s}"
    return 0
  done
  return 1
}

# Header value of a manifest: _bsig_head <file> <key>
_bsig_head() {
  awk -v k="$2" '$0 == "--" { exit } index($0, k ": ") == 1 { print substr($0, length(k) + 3); exit }' "$1"
}

# Is this a well-formed manifest of the kind and tree asked for?
_bsig_form_ok() {
  local _m="$1" _kind="$2" _tree="$3" _bad
  [[ "$(head -n 1 "${_m}" 2>/dev/null)" == "BOA-MANIFEST 1" ]] || return 1
  grep -qx -- '--' "${_m}" || return 1
  [[ "$(_bsig_head "${_m}" kind)" == "${_kind}" ]] || return 1
  [[ "$(_bsig_head "${_m}" published)" =~ ^[0-9]{9,11}$ ]] || return 1
  if [[ "${_kind}" == "tree" ]]; then
    [[ "$(_bsig_head "${_m}" tree)" == "${_tree}" ]] || return 1
    [[ "$(_bsig_head "${_m}" commit)" =~ ^[0-9a-f]{40}$ ]] || return 1
  fi
  _bad="$(awk 'f { print } $0 == "--" { f = 1 }' "${_m}" \
    | grep -Evc '^[0-9a-f]{64} [fl] [^/]')"
  [[ "${_bad}" == "0" ]]
}

# Two callers never work on one list, or unpack the keys, at the same moment.
# The lock is a symbolic link: making one is a single step that fails when it
# is there, with BSD's tools as with GNU's (flock is not on the signing Mac,
# and children keep it). Its target names the owner, "<process>:<mark>", text
# that is no path: a link to a folder would take a second link inside it.

# The number of the process that runs this, for $( ) alone. In a subshell,
# where nearly every caller runs this lib, $$ is the parent's, and bash 3.2
# has no BASHPID.
_bsig_pid() {
  exec sh -c 'echo "${PPID}"'
}

# Is the lock $1, read with the owner $2, a dead one? Its process is gone, or
# it is older than five minutes, longer than any fetch lasts (its number can
# be another process's by then).
_bsig_lock_dead() {
  local _p="${2%%:*}"
  [[ -n "$2" ]] || return 1
  [[ "${_p}" =~ ^[0-9]+$ ]] && ! kill -0 "${_p}" 2>/dev/null && return 0
  [[ -n "$(find "$1" -maxdepth 0 -mmin +5 2>/dev/null)" ]]
}

# The short claim under which alone a lock is taken away: a folder, which one
# caller at a time can make. One older than two minutes is a killed caller's.
_bsig_lock_claim() {
  mkdir "$1.claim" 2>/dev/null && return 0
  [[ -n "$(find "$1.claim" -maxdepth 0 -mmin +2 2>/dev/null)" ]] && rmdir "$1.claim" 2>/dev/null
  return 1
}

# Take the lock $1 as the owner $2, waiting at most $3 seconds for another
# that holds it. 1: another still holds it, or it cannot be made here (the
# folder cannot be written), which is not waited for.
_bsig_lock() {
  local _l="$1" _w="${3:-${_BSIG_WAIT}}" _own _end _i=0 _none=0
  _end=$(( $(date +%s) + _w ))
  while :; do
    ln -sn "$2" "${_l}" 2>/dev/null && return 0
    _own="$(readlink "${_l}" 2>/dev/null)"
    if [[ -z "${_own}" ]]; then
      # given back in this very moment, or not to be made at all
      _none=$(( _none + 1 ))
      [[ "${_none}" -lt 5 ]] || return 1
      continue
    fi
    _none=0
    if _bsig_lock_dead "${_l}" "${_own}" && _bsig_lock_claim "${_l}"; then
      # read again in the claim: what was judged outside it can be another
      # caller's living lock by now
      [[ "$(readlink "${_l}" 2>/dev/null)" == "${_own}" ]] && rm -f "${_l}"
      rmdir "${_l}.claim" 2>/dev/null
    else
      sleep 0.2
    fi
    _i=$(( _i + 1 ))
    [[ "${_i}" -lt $(( _w * 5 )) ]] && [[ "$(date +%s)" -lt "${_end}" ]] || return 1
  done
}

# Give the lock $1 back, if it is still the owner's, $2.
_bsig_unlock() {
  local _i=0 _claim=NO
  while [[ "${_i}" -lt 20 ]]; do
    _bsig_lock_claim "$1" && { _claim=YES; break; }
    sleep 0.1
    _i=$(( _i + 1 ))
  done
  [[ "$(readlink "$1" 2>/dev/null)" == "$2" ]] && rm -f "$1"
  [[ "${_claim}" == "YES" ]] && rmdir "$1.claim" 2>/dev/null
  return 0
}

# Is $1 a whole folder of keys: a list of sets, and both key files of each to
# their last line? Sets _BSIG_SETS.
_bsig_keys_whole() {
  local _s _a _sets=""
  [[ -s "$1/.sets" ]] || return 1
  while IFS= read -r _s; do
    [[ -n "${_s}" ]] || continue
    for _a in ed25519 mldsa65; do
      [[ "$(cat "$1/${_s}.${_a}.pem" 2>/dev/null)" == *"-----END PUBLIC KEY-----" ]] || return 1
    done
    _sets="${_sets}${_s} "
  done < "$1/.sets"
  [[ -n "${_sets}" ]] || return 1
  _BSIG_SETS="${_sets}"
}

# Unpack the key list $1 into the new folder $2: 0 whole, 1 the file is no key
# list with a complete set, 2 it could not be done. A set counts when both its
# keys reach their last line, as _bsig_keys_split writes them: a line of a kind
# this lib does not know costs nothing, a key named again counts as it is there
# the last time, and one cut short takes with it whatever follows, up to the
# next key's last line. The sets that are left are checked with.
_bsig_keys_unpack() {
  local _l="" _want
  # read answers with a failure for a last line without its line end too, so
  # whether the file can be read is asked apart from what it holds
  [[ -s "$1" ]] && [[ -r "$1" ]] || return 2
  IFS= read -r _l 2>/dev/null < "$1"
  [[ "${_l}" == "BOA-SIGN-KEYS 1" ]] || return 1
  _want="$(awk '
    w { if ($0 == "-----END PUBLIC KEY-----") { a[w] = 1; w = "" } else delete a[w]; next }
    /^key: [a-z0-9-]+ (ed25519|mldsa65)$/ { w = $2 " " $3; if (!($2 in s)) { s[$2] = 1; o[n++] = $2 } }
    END { for (i = 0; i < n; i++) if (((o[i] " ed25519") in a) && ((o[i] " mldsa65") in a)) print o[i] }' "$1")" || return 2
  [[ -n "${_want}" ]] || return 1
  _bsig_keys_split "$1" "$2" > /dev/null || return 2
  printf '%s\n' "${_want}" | LC_ALL=C sort 2>/dev/null > "$2/.sets" && _bsig_keys_whole "$2" || return 2
}

# The key list this process checks with, split once into a folder named by
# its hash (kept across runs). It is hashed and unpacked from a copy of its
# own, so a list replaced meanwhile never comes under another's name, and gets
# its name whole, under a lock: a folder of that name that is not whole (an
# unpacking that was killed, a full disk) is moved away first, or the new one
# would be moved into it. A caller that gets no lock checks with its own.
# 0 ready, 1 no key list, 2 it could not be read or unpacked.
_bsig_keys_load() {
  local _k="${_BSIG_DIR}/keys" _h _d _o _own="" _me _rc
  [[ -s "${_k}" ]] || return 1
  _h="$(_bsig_sha256 "${_k}")" || return 2
  [[ -n "${_BSIG_SETS:-}" ]] && [[ "${_BSIG_KH:-}" == "${_h}" ]] \
    && [[ -s "${_BSIG_KD:-}/.sets" ]] && return 0
  _BSIG_SETS=""
  _BSIG_KD=""
  _d="${_BSIG_DIR}/.keys-${_h:0:16}"
  if ! _bsig_keys_whole "${_d}"; then
    _own="$(mktemp -d "${_BSIG_DIR}/.unpack.XXXXXX" 2>/dev/null)" || return 2
    _rc=2
    if cp -f "${_k}" "${_own}/keys" 2>/dev/null && _h="$(_bsig_sha256 "${_own}/keys")"; then
      _bsig_keys_unpack "${_own}/keys" "${_own}/k"
      _rc=$?
    fi
    [[ "${_rc}" == "0" ]] || { rm -rf "${_own}"; _BSIG_SETS=""; return "${_rc}"; }
    _d="${_BSIG_DIR}/.keys-${_h:0:16}"
    _me="$(_bsig_pid):${_own##*.}"
    if _bsig_lock "${_BSIG_DIR}/.keys.lock" "${_me}" 15; then
      if ! _bsig_keys_whole "${_d}" && [[ "$(readlink "${_BSIG_DIR}/.keys.lock")" == "${_me}" ]]; then
        [[ -e "${_d}" ]] && mv -f "${_d}" "${_own}/was" 2>/dev/null
        [[ -e "${_d}" ]] || mv -f "${_own}/k" "${_d}" 2>/dev/null
      fi
      _bsig_unlock "${_BSIG_DIR}/.keys.lock" "${_me}"
    fi
    # read back at its place, before it counts as unpacked
    if ! _bsig_keys_whole "${_d}"; then
      _bsig_keys_whole "${_own}/k" || { rm -rf "${_own}"; _BSIG_SETS=""; return 2; }
      _BSIG_KD="${_own}/k"
    fi
  fi
  _BSIG_KH="${_h}"
  if [[ -z "${_BSIG_KD}" ]]; then
    _BSIG_KD="${_d}"
    [[ -z "${_own}" ]] || rm -rf "${_own}"
  fi
  # the folder of another key list is marked when it is first seen beside
  # this one and goes an hour later: a caller may still be checking with it
  [[ ! -e "${_d}/.old" ]] || rm -f "${_d}/.old"
  for _o in "${_BSIG_DIR}"/.keys-*; do
    [[ -d "${_o}" ]] && [[ "${_o}" != "${_d}" ]] || continue
    if [[ ! -e "${_o}/.old" ]]; then
      touch "${_o}/.old" 2>/dev/null
    elif [[ -n "$(find "${_o}/.old" -mmin +60 2>/dev/null)" ]]; then
      rm -rf "${_o}"
    fi
  done
  find "${_BSIG_DIR}" -maxdepth 1 -type d -name '.unpack.*' -mmin +1440 -exec rm -rf {} + 2>/dev/null
  return 0
}

# Accept a manifest (with its two signature files beside it).
#   0 accepted  1 bad signature or form  2 older than the newest accepted
#   3 nothing to check with (no key list, no usable OpenSSL; _BSIG_WHY)
#   4 the pinned key list could not be read or unpacked, twice
# An accepted manifest that is newer than the one on record becomes the
# record (when the state can be written), and marks the ratchet. Its published
# time stays in _BSIG_PUB.
_bsig_accept() {
  local _m="$1" _kind="$2" _tree="$3" _set _pub _sum _old _oldPub _oldSum _st _t _rc
  _bsig_keys_load
  _rc=$?
  # a failure that can pass by itself is no "nothing to check with": tried
  # once more, then there is no accepted list
  [[ "${_rc}" == "2" ]] && { _bsig_keys_load; _rc=$?; }
  case "${_rc}" in
    0) ;;
    1) _BSIG_WHY="the file pinned as the key list is none"; return 3 ;;
    *) return 4 ;;
  esac
  _bsig_openssl || _bsig_openssl \
    || { _BSIG_WHY="no OpenSSL here can check a signature"; return 3; }
  [[ -s "${_m}" ]] && [[ -s "${_m}.ed25519" ]] || return 1
  [[ "${_BSIG_MLDSA}" == "NO" ]] || [[ -s "${_m}.mldsa65" ]] || return 1
  _bsig_form_ok "${_m}" "${_kind}" "${_tree}" || return 1
  _set="$(_bsig_sigs_ok "${_m}" "${_BSIG_KD}" "${_BSIG_SETS}")" || return 1
  _BSIG_SET="${_set}"
  _pub="$(_bsig_head "${_m}" published)"
  _BSIG_PUB="${_pub}"
  _sum="$(_bsig_sha256 "${_m}")" || return 1
  _st="${_BSIG_DIR}/state/${_kind}-${_tree}"
  _old="$(head -n 1 "${_st}.accepted" 2>/dev/null)"
  _oldPub="${_old%% *}"
  _oldSum="${_old#* }"
  if [[ "${_oldPub}" =~ ^[0-9]+$ ]]; then
    [[ "${_pub}" -lt "${_oldPub}" ]] && return 2
    [[ "${_pub}" -eq "${_oldPub}" ]] && [[ "${_sum}" != "${_oldSum}" ]] && return 2
  fi
  if mkdir -p "${_BSIG_DIR}/state" 2>/dev/null; then
    if [[ "${_pub}" != "${_oldPub}" ]]; then
      _t="${_st}.accepted.$$.${RANDOM}"
      printf '%s %s\n' "${_pub}" "${_sum}" 2>/dev/null > "${_t}"
      # read again: a caller that did not wait for the lock can have recorded
      # a newer one since
      _old="$(head -n 1 "${_st}.accepted" 2>/dev/null)"
      _old="${_old%% *}"
      if [[ -s "${_t}" ]] && ! { [[ "${_old}" =~ ^[0-9]+$ ]] && [[ "${_pub}" -lt "${_old}" ]]; }; then
        mv -f "${_t}" "${_st}.accepted" 2>/dev/null
      fi
      rm -f "${_t}"
    fi
    [[ -e "${_st}.seen" ]] || touch "${_st}.seen" 2>/dev/null
  fi
  return 0
}

# Fetch a manifest and its signatures into the caller's own folder $5 (as
# "list"), from a local webroot when given and present, else from a mirror
# (https://<name>). 0 a new copy is there, 3 the held one is current, 1
# nothing came. An unchanged manifest costs a 304; a cache-busting query keeps
# an edge from answering with an old copy. The 304 is asked for only by a held
# time not later than the fetch and within a day of the last whole read
# (.asked, itself not later than the fetch, or a clock set back would hold the
# daily read off until it came round again): curl reports a 304 whenever the
# mirror's time is not later than the one sent, so a copy kept with a time in
# the future would be kept on every later run, however new the list the mirror
# serves by then. A copy the mirror dates later than the fetch began is kept
# with an old time, so the next request asks for the list whole: given the
# time of the fetch, it could answer 304 to a newer list published before it
# that a lagging mirror had not sent. $6 YES when the caller holds the list's
# lock: only then is the whole read noted. $7 WHOLE asks for no 304.
_bsig_fetch() {
  local _kind="$1" _tree="$2" _base="$3" _lr="$4" _n="$5/list" _rel _c _x _code _q _t0="$5/t0"
  case "${_kind}" in
    tree) _rel="versions/${_tree}/boa.manifest" ;;
    artifacts) _rel="dev/artifacts.manifest" ;;
    *) return 1 ;;
  esac
  _c="${_BSIG_DIR}/cache/${_kind}-${_tree}.manifest"
  rm -f "${_n}" "${_n}.ed25519" "${_n}.mldsa65"
  if [[ -n "${_lr}" ]] && [[ -s "${_lr}/${_rel}" ]]; then
    for _x in "" .ed25519 .mldsa65; do
      # with its own time, which a later conditional request sends
      cp -pf "${_lr}/${_rel}${_x}" "${_n}${_x}" 2>/dev/null
    done
  elif [[ -n "${_base}" ]]; then
    _q="?r=$(date +%s)"
    touch "${_t0}" 2>/dev/null
    if [[ "${7:-}" != "WHOLE" ]] && [[ -s "${_c}" ]] && [[ -s "${_c}.ed25519" ]] && [[ ! "${_c}" -nt "${_t0}" ]] \
      && [[ ! "${_c}.asked" -nt "${_t0}" ]] \
      && [[ -n "$(find "${_c}.asked" -mmin -1440 2>/dev/null)" ]]; then
      # a transfer cut midway leaves no part copy to be taken for a whole read
      _code="$(curl -L --max-redirs 3 -s --fail --max-time 60 -A iCab --compressed \
        -R -z "${_c}" -w '%{http_code}' -o "${_n}" "${_base}/${_rel}${_q}" 2>/dev/null)" \
        || rm -f "${_n}"
      if [[ "${_code}" == "304" ]]; then
        rm -f "${_n}"
        return 3
      fi
    else
      curl -L --max-redirs 3 -s --fail --max-time 60 -A iCab --compressed \
        -R -o "${_n}" "${_base}/${_rel}${_q}" 2>/dev/null || rm -f "${_n}"
    fi
    if [[ -s "${_n}" ]]; then
      [[ "$6" == "YES" ]] && touch "${_c}.asked" 2>/dev/null
      [[ "${_n}" -nt "${_t0}" ]] && touch -t 200001010000 "${_n}" 2>/dev/null
    fi
    [[ -s "${_n}" ]] || { rm -f "${_n}"; return 1; }
    for _x in .ed25519 .mldsa65; do
      curl -L --max-redirs 3 -s --fail --max-time 30 -A iCab \
        -o "${_n}${_x}" "${_base}/${_rel}${_x}${_q}" 2>/dev/null || rm -f "${_n}${_x}"
    done
  else
    return 1
  fi
  [[ -s "${_n}" ]]
}

# Move the list $1 with its signatures over the held one $2, each file by one
# rename, so the list itself is never away. Only the caller whose lock it
# still is ($3, as the owner $4) does: one that slept past its lock's time
# must not write beside the next. The list goes last: cut off before it, the
# held one's older time brings the new one whole on the next request. A held
# signature the new list has none for goes, it is another list's.
_bsig_place() {
  local _x
  [[ -s "$1" ]] && [[ "$(readlink "$3" 2>/dev/null)" == "$4" ]] || return 1
  for _x in .ed25519 .mldsa65 ""; do
    if [[ -e "$1${_x}" ]]; then
      mv -f "$1${_x}" "$2${_x}" 2>/dev/null || return 1
    else
      rm -f "$2${_x}"
    fi
  done
  return 0
}

# Check a copy of the held list $1, taken into the folder $2 (as "list"): for
# a caller without the lock, who can meet another's renames, so a copy that
# fails is taken once more. Status as _bsig_accept.
_bsig_accept_copy() {
  local _try _x _rc=1 _from="$2/list"
  for _try in 1 2; do
    [[ "${_try}" == "1" ]] || sleep 0.3
    for _x in "" .ed25519 .mldsa65; do
      rm -f "$2/list${_x}"
      [[ -e "$1${_x}" ]] && { cp -pf "$1${_x}" "$2/list${_x}" 2>/dev/null || _from="$1"; }
    done
    # no copy could be written (a full disk): the held one where it is
    [[ "${_from}" == "$2/list" ]] || rm -f "$2/list"
    _bsig_accept "${_from}" "$3" "$4"
    _rc=$?
    [[ "${_rc}" == "1" ]] || break
  done
  return "${_rc}"
}

# Load (fetch and accept) a manifest once per process and source.
# Sets _BSIG_ST (ok bad older none failed nocheck), _BSIG_MF (the file) and
# _BSIG_PUB (its published time). One caller at a time works on a list, and
# each in a folder of its own: a list goes into the cache only once it is
# accepted, by the caller that holds the lock. One that waited in vain, or
# whose lock was taken over, checks with its own copy and never writes the
# cache; the copy stays as long as its process, which looks files up in it,
# and the next holder of the lock removes it a day later.
_bsig_load() {
  local _kind="$1" _tree="$2" _base="$3" _lr="${4:-}" _v _x _rc="" _c _own _me="" _lock=NO _got _new=NO
  _v="_BSIG_LD_${_kind}_${_tree}"
  _c="${_BSIG_DIR}/cache/${_kind}-${_tree}.manifest"
  _BSIG_MF="${_c}"
  _BSIG_PUB=""
  _BSIG_WHY=""
  if [[ "${!_v:-}" == "${_base}|${_lr}|"* ]]; then
    _BSIG_ST="${!_v##*|}"
    _x="${_v}_MF"
    _BSIG_MF="${!_x:-${_c}}"
    _x="${_v}_PUB"
    _BSIG_PUB="${!_x:-}"
    _x="${_v}_WHY"
    _BSIG_WHY="${!_x:-}"
    return 0
  fi
  mkdir -p "${_BSIG_DIR}/cache" 2>/dev/null
  _own="$(mktemp -d "${_BSIG_DIR}/cache/.own.XXXXXX" 2>/dev/null)"
  if [[ -z "${_own}" ]]; then
    # no folder of its own (a full disk): the held list where it is, as after
    # a fetch that brought nothing
    if [[ -s "${_c}" ]]; then
      _bsig_accept "${_c}" "${_kind}" "${_tree}"
      _rc=$?
      [[ "${_rc}" == "1" ]] && { sleep 0.3; _bsig_accept "${_c}" "${_kind}" "${_tree}"; _rc=$?; }
    fi
  else
    _me="$(_bsig_pid):${_own##*.}"
    if _bsig_lock "${_c}.lock" "${_me}"; then
      _lock=YES
      find "${_BSIG_DIR}/cache" -maxdepth 1 -type d -name '.own.*' ! -path "${_own}" -mmin +1440 \
        -exec rm -rf {} + 2>/dev/null
      # what older code left
      for _x in "" .ed25519 .mldsa65; do rm -f "${_c}.new${_x}" "${_c}.prev${_x}"; done
    fi
    _bsig_fetch "${_kind}" "${_tree}" "${_base}" "${_lr}" "${_own}" "${_lock}"
    _got=$?
    if [[ "${_got}" == "0" ]]; then
      _new=YES
      _bsig_accept "${_own}/list" "${_kind}" "${_tree}"
      _rc=$?
    elif [[ -s "${_c}" ]]; then
      if [[ "${_lock}" == "YES" ]]; then
        _bsig_accept "${_c}" "${_kind}" "${_tree}"
      else
        _bsig_accept_copy "${_c}" "${_own}" "${_kind}" "${_tree}"
      fi
      _rc=$?
      # a held list that fails its own signatures would answer every request
      # with a 304 until the daily whole read: it is asked for whole at once,
      # and after one that did not help, not again within the hour
      if [[ "${_rc}" == "1" ]] && [[ "${_got}" == "3" ]] \
        && [[ -z "$(find "${_c}.reread" -mmin -60 2>/dev/null)" ]]; then
        _bsig_say "${_kind} ${_tree}: the signed list held here fails its check, asked for whole (from ${_base})"
        if _bsig_fetch "${_kind}" "${_tree}" "${_base}" "${_lr}" "${_own}" "${_lock}" WHOLE; then
          _new=YES
          _bsig_accept "${_own}/list" "${_kind}" "${_tree}"
          _rc=$?
        fi
        if [[ "${_rc}" == "0" ]]; then rm -f "${_c}.reread"; else touch "${_c}.reread" 2>/dev/null; fi
      fi
    fi
    if [[ "${_new}" == "YES" ]]; then
      # one that could not be checked goes in only where no list of its kind
      # was ever accepted: others look files up in the held one
      if [[ "${_rc}" == "0" ]] \
        || { [[ "${_rc}" == "3" ]] && [[ ! -e "${_BSIG_DIR}/state/${_kind}-${_tree}.seen" ]] \
          && [[ ! -e "${_BSIG_DIR}/state/seeded" ]]; }; then
        if [[ "${_lock}" == "YES" ]]; then
          _bsig_place "${_own}/list" "${_c}" "${_c}.lock" "${_me}" || _lock=LOST
        fi
      fi
    fi
    if [[ "${_rc}" == "0" ]] && [[ "${_lock}" != "YES" ]] && [[ -s "${_own}/list" ]]; then
      _BSIG_MF="${_own}/list"
    else
      rm -rf "${_own}"
    fi
    [[ "${_lock}" == "NO" ]] || _bsig_unlock "${_c}.lock" "${_me}"
  fi
  case "${_rc}" in
    "") _BSIG_ST=none ;;
    0) _BSIG_ST=ok ;;
    2) _BSIG_ST=older ;;
    3) _BSIG_ST=nocheck ;;
    4) _BSIG_ST=failed ;;
    *) _BSIG_ST=bad ;;
  esac
  printf -v "${_v}" '%s' "${_base}|${_lr}|${_BSIG_ST}"
  printf -v "${_v}_MF" '%s' "${_BSIG_MF}"
  printf -v "${_v}_PUB" '%s' "${_BSIG_PUB}"
  printf -v "${_v}_WHY" '%s' "${_BSIG_WHY}"
  if [[ "${_BSIG_ST}" == "failed" ]]; then
    _bsig_say "${_kind} ${_tree}: signed list failed, the pinned key list could not be read or unpacked (from ${_lr:-${_base}})"
  elif [[ "${_BSIG_ST}" != "ok" ]]; then
    _bsig_say "${_kind} ${_tree}: signed list ${_BSIG_ST} (from ${_lr:-${_base}})"
  elif [[ "${_BSIG_MLDSA}" == "NO" ]]; then
    _bsig_say "${_kind} ${_tree}: Ed25519 alone checked, ${_BSIG_OSSL} has no ML-DSA"
  fi
  return 0
}

# Forget what this process loaded, so the next check fetches again (after a
# switch of mirror or of the key list).
_bsig_reset() {
  local _v
  for _v in $(compgen -v _BSIG_LD_); do
    unset "${_v}"
  done
  _BSIG_SETS=""
  _BSIG_KD=""
  _BSIG_KH=""
}

# The listed "<hash> <type>" of one path.
_bsig_lookup() {
  awk -v p="$2" 'f && substr($0, 68) == p { print substr($0, 1, 66); exit } $0 == "--" { f = 1 }' "$1"
}

# Check one file against the manifest of its kind and tree, whatever the mode.
#   _bsig_check <tree|artifacts> <tree|all> <path in manifest> <file> <https://mirror> [local webroot]
#   0 listed and matching  1 differs  2 not listed  3 no accepted manifest
#   4 nothing to check with (_BSIG_WHY: no key list pinned, no usable OpenSSL,
#     a pinned file that is no key list)
_bsig_check() {
  local _kind="$1" _tree="$2" _rel="$3" _f="$4" _base="$5" _lr="${6:-}" _exp _got
  # no key list: nothing checked, and no state an earlier list left behind
  [[ -s "${_BSIG_DIR}/keys" ]] || { _BSIG_ST=nokeys; _BSIG_WHY="no key list is pinned here"; return 4; }
  _bsig_load "${_kind}" "${_tree}" "${_base}" "${_lr}"
  [[ "${_BSIG_ST}" == "nocheck" ]] && return 4
  [[ "${_BSIG_ST}" == "ok" ]] || return 3
  _exp="$(_bsig_lookup "${_BSIG_MF}" "${_rel}")"
  [[ -n "${_exp}" ]] || return 2
  _got="$(_bsig_entry_hash "${_f}")" || return 1
  [[ "${_exp}" == "${_got}" ]] || return 1
  return 0
}

# Is a manifest of this kind and tree to be insisted on here? (YES mode, and
# the ratchet marked or the server set up by the checked install line: there a
# mirror cannot run the install on another tree's files whose list it leaves
# out.)
_bsig_enforced() {
  [[ "${_BOA_SIGN_CHECK:-REPORT}" == "YES" ]] || return 1
  [[ -e "${_BSIG_DIR}/state/$1-$2.seen" ]] || [[ -e "${_BSIG_DIR}/state/seeded" ]]
}

# A setting of /root/.barracuda.cnf ($1), as its last line setting it says.
_bsig_cnf() {
  sed -n -E "s/^[[:space:]]*(export[[:space:]]+)?$1=[\"']?([^\"'[:space:]]*).*/\2/p" \
    "${_BSIG_CNF:-/root/.barracuda.cnf}" 2>/dev/null | tail -n 1
}

# Mail the operator (_MY_EMAIL) what a check found, the way BOA's incident
# mails go (_INCIDENT_REPORT: OFF or NO sends nothing, CRIT a refusal only):
# at most once a day for each kind, tree and failure ($1, a name), a refusal
# apart from a report, never once a tick. $2 YES when the file or tree was
# refused, UNCHECKED when it was used without a check, $3 what was found.
_bsig_notice() {
  local _k="$1" _ref="$2" _m="$3" _to _ir _st="${_BSIG_DIR}/state/notice" _h _s _do
  _to="${_MY_EMAIL:-$(_bsig_cnf _MY_EMAIL)}"
  [[ "${_to}" =~ ^[^@[:space:]]+@[^@[:space:]]+$ ]] || return 0
  _ir="${_INCIDENT_REPORT:-$(_bsig_cnf _INCIDENT_REPORT)}"
  case "$(printf '%s' "${_ir}" | tr '[:lower:]' '[:upper:]')" in
    OFF|NO) return 0 ;;
    CRIT) [[ "${_ref}" != "NO" ]] || return 0 ;;
  esac
  command -v s-nail > /dev/null 2>&1 || return 0
  _k="$(printf '%s' "${_k}" | tr -c 'A-Za-z0-9._-' '_')"
  [[ "${_ref}" == "YES" ]] && _k="${_k}.refused"
  mkdir -p "${_st}" 2>/dev/null || return 0
  [[ -n "$(find "${_st}/${_k}" -mmin -1440 2>/dev/null)" ]] && return 0
  touch "${_st}/${_k}" 2>/dev/null || return 0
  _h="$(hostname -f 2>/dev/null)"
  [[ -n "${_h}" ]] || _h="$(uname -n)"
  if [[ "${_ref}" == "YES" ]]; then
    _s="BOA download refused on [${_h}]: not the signed one"
    _do="Refused: this server keeps the copy it has and tries again on its next run."
  elif [[ "${_ref}" == "UNCHECKED" ]]; then
    _s="BOA downloads used without a check on [${_h}]"
    _do="Used as they came: _BOA_SIGN_CHECK=YES refuses nothing while this server has nothing to check with."
  else
    _s="BOA download not the signed one on [${_h}]"
    _do="Reported only (_BOA_SIGN_CHECK=${_BOA_SIGN_CHECK:-REPORT}): the download was used as it came."
  fi
  printf '%s\n' "$(date) on ${_h}: ${_m}." "${_do}" \
    "Log: ${_BSIG_LOG}; a mismatch that lasts is also in ${_BSIG_INCIDENT}." \
    "This notice is sent at most once a day for each kind of mismatch; the log names every file." \
    | s-nail -s "${_s}" "${_to}" > /dev/null 2>&1
  return 0
}

# Where the marks of failing files are kept: those of root's own checks, or,
# for what a platform build's account phase found, the account's ($1) apart.
#   _bsig_miss_dir [account]
_bsig_miss_dir() {
  local _a
  if [[ -z "${1:-}" ]]; then
    printf '%s' "${_BSIG_DIR}/state/miss"
    return 0
  fi
  _a="$(printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_')"
  [[ "${_a}" == .* ]] && _a="_${_a}"
  printf '%s' "${_BSIG_DIR}/state/miss/account/${_a}"
}

# A file's mark, by what it was checked against.
#   _bsig_miss_key <tree|artifacts> <tree|all> <path in manifest>
_bsig_miss_key() {
  printf '%s' "$1-$2-$3" | tr -c 'A-Za-z0-9._-' '_'
}

# Mark a failure ($1, the mark's file) and, once it has lasted past
# _BSIG_LAG_MIN, tell the incident log and the operator ($2 what was found, $3
# the notice's name, $4 as _bsig_notice's second, $5 where it was checked).
# Each failure is noted apart from the mark (.seen): one that finds the last
# failure over a day old, or none noted, starts a new mark, so a file a later
# build fetches again during a short lag, days after it last failed, is not
# read as failing all that time.
_bsig_lasts() {
  local _mk="$1" _m="$2 for over ${_BSIG_LAG_MIN} minutes${5:-}"
  mkdir -p "${_mk%/*}" 2>/dev/null
  [[ -n "$(find "${_mk}.seen" -mmin -1440 2>/dev/null)" ]] || rm -f "${_mk}" "${_mk}.told" 2>/dev/null
  [[ -e "${_mk}" ]] || touch "${_mk}" 2>/dev/null
  touch "${_mk}.seen" 2>/dev/null
  [[ -n "$(find "${_mk}" -mmin "+${_BSIG_LAG_MIN}" 2>/dev/null)" ]] || return 0
  if [[ ! -e "${_mk}.told" ]] && [[ -d "${_BSIG_INCIDENT%/*}" ]]; then
    echo "$(date) OOPS: ${_m}" >> "${_BSIG_INCIDENT}"
    touch "${_mk}.told" 2>/dev/null
  fi
  _bsig_notice "$3" "$4" "${_m}"
}

# A file or an unpacked tree ($3) used without a check, because this server
# has nothing to check with (_BSIG_WHY). In the refusing mode it never passes
# in silence: each gets its line, and where a list of that kind is insisted on
# (_bsig_enforced) and it lasts, the incident log and the operator hear of it
# as of a mismatch that lasts, for the list, not for each file. What a
# platform build's account phase used so ($5 the account) has its line alone:
# root's own checks meet the same state.
#   _bsig_unchecked <tree|artifacts> <tree|all> <what> [where] [account]
_bsig_unchecked() {
  local _at=""
  [[ "${_BOA_SIGN_CHECK:-REPORT}" == "YES" ]] || return 0
  [[ -n "${4:-}" ]] && _at=" ($4)"
  _bsig_say "unchecked $1 $2 $3: used without a check, ${_BSIG_WHY:-nothing to check with}${_at}"
  [[ -z "${5:-}" ]] && _bsig_enforced "$1" "$2" || return 0
  _bsig_lasts "$(_bsig_miss_dir)/$(_bsig_miss_key "$1" "$2" .unchecked)" \
    "downloads of $1 $2 are used without a check, ${_BSIG_WHY:-nothing to check with}," \
    "$1-$2-unchecked" UNCHECKED
}

# Something of this kind and tree was checked again: the mark goes.
_bsig_checked() {
  local _mk
  _mk="$(_bsig_miss_dir)/$(_bsig_miss_key "$1" "$2" .unchecked)"
  [[ ! -e "${_mk}" ]] || rm -f "${_mk}" "${_mk}.told" "${_mk}.seen" 2>/dev/null
}

# What a check of one file found ($4, a _bsig_check status), told: a match
# clears the file's mark; a failure is logged and marked, and one that lasts
# goes to the incident log and the operator (_bsig_lasts). $5 YES when
# the file is refused; $6, if given, says where it was checked; $7, if given,
# is the account whose platform build checked it, whose marks and notices
# are its own, never root's. 0 use the file, 1 refuse it.
#   _bsig_tell <tree|artifacts> <tree|all> <path in manifest> <status> <YES|NO> [where] [account]
_bsig_tell() {
  local _kind="$1" _tree="$2" _rel="$3" _rc="$4" _ref="${5:-NO}" _at=""
  local _what="" _mk _md _cls _nk="$1-$2"
  [[ -n "${6:-}" ]] && _at=" (${6})"
  _md="$(_bsig_miss_dir "${7:-}")"
  [[ -n "${7:-}" ]] && _nk="account-${_md##*/}-${_nk}"
  _mk="${_md}/$(_bsig_miss_key "${_kind}" "${_tree}" "${_rel}")"
  [[ "${_rc}" == "4" ]] || [[ -n "${7:-}" ]] || _bsig_checked "${_kind}" "${_tree}"
  case "${_rc}" in
    0) rm -f "${_mk}" "${_mk}.told" "${_mk}.seen" 2>/dev/null; return 0 ;;
    4) _bsig_unchecked "${_kind}" "${_tree}" "${_rel}" "${6:-}" "${7:-}"; return 0 ;;
    1) _what="differs from the signed list"; _cls=differs ;;
    2) _what="is not in the signed list"; _cls=unlisted ;;
    *) _what="has no accepted signed list (${_BSIG_ST:-none})"; _cls=nolist ;;
  esac
  # a missing list counts once it is refused: before the ratchet every server
  # has none, and says so in its log only
  if [[ "${_rc}" == "1" ]] || [[ "${_rc}" == "2" ]] || [[ "${_ref}" == "YES" ]]; then
    _bsig_lasts "${_mk}" "${_rel} (${_kind} ${_tree}) ${_what}" "${_nk}-${_cls}" "${_ref}" "${_at}"
  fi
  if [[ "${_ref}" == "YES" ]]; then
    _bsig_say "REFUSED ${_kind} ${_tree} ${_rel}: ${_what}${_at}"
    return 1
  fi
  _bsig_say "report ${_kind} ${_tree} ${_rel}: ${_what}${_at}"
  return 0
}

# The download gate: 0 use the file, 1 refuse it. Logs what fails.
#   _bsig_gate <tree|artifacts> <tree|all> <path in manifest> <file> <https://mirror> [local webroot]
_bsig_gate() {
  local _rc _ref=NO
  [[ "${_BOA_SIGN_CHECK:-REPORT}" == "NO" ]] && return 0
  _bsig_check "$@"
  _rc=$?
  if [[ "${_rc}" != "0" ]] && [[ "${_rc}" != "4" ]]; then
    _bsig_enforced "$1" "$2" && _ref=YES
  fi
  _bsig_tell "$1" "$2" "$3" "${_rc}" "${_ref}"
}

# A download by its URL: a file of a versions/<tree>/boa tree against that
# tree's list, one under dev/, core/ or distro/ against the artifact list;
# any other is not covered and passes. Same answer as _bsig_gate.
#   _bsig_url <https://mirror/path> <file> [local webroot]
_bsig_url() {
  local _u="${1%%\?*}" _b _p
  [[ "${_u}" =~ ^(https?://[^/]+)/(.+)$ ]] || return 0
  _b="${BASH_REMATCH[1]}"
  _p="${BASH_REMATCH[2]}"
  if [[ "${_p}" =~ ^versions/([^/]+)/boa/(.+)$ ]]; then
    _bsig_gate tree "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "$2" "${_b}" "${3:-}"
  elif [[ "${_p}" =~ ^(dev|core|distro)/ ]]; then
    _bsig_gate artifacts all "${_p}" "$2" "${_b}" "${3:-}"
  else
    return 0
  fi
}

# The accepted list, copied into an account phase's folder $1.
_bsig_hand_list() {
  cp -f "${_BSIG_MF}" "$1/artifacts.manifest.$$" 2>/dev/null \
    && chmod 644 "$1/artifacts.manifest.$$" \
    && mv -f "$1/artifacts.manifest.$$" "$1/artifacts.manifest"
}

# What an account phase checks with could not be handed over ($1, its folder):
# said, in the refusing mode, since that phase then uses what it downloads.
# Without the copy of this lib it asks nothing and reports nothing, so root's
# line is the only one.
_bsig_hand_none() {
  [[ "${_BOA_SIGN_CHECK:-REPORT}" == "YES" ]] || return 0
  _bsig_say "unchecked artifacts all: nothing could be handed over to a platform build's account phase ($1), its downloads are used without a check"
}

# The account phase of a platform build runs as the account's own user, who
# cannot read this server's check under /root. Before it, root hands over
# what that phase checks with: the artifact list root accepts, a copy of this
# lib and one line, "<_BOA_SIGN_CHECK> <refused YES|NO> <list state>", all
# root's and readable, in <dir> (_bsig_held reads them).
#   _bsig_hand <dir> <https://mirror> [local webroot]
_bsig_hand() {
  local _h="$1" _base="$2" _lr="${3:-}" _st _enf=NO _lib="${BASH_SOURCE[0]}"
  if [[ -L "${_h}" ]] || ! mkdir -p "${_h}" 2>/dev/null || ! chmod 755 "${_h}" 2>/dev/null; then
    _bsig_hand_none "${_h}"
    return 1
  fi
  if [[ "${_BOA_SIGN_CHECK:-REPORT}" == "NO" ]]; then
    _st=off
  elif [[ ! -s "${_BSIG_DIR}/keys" ]]; then
    _st=nokeys
  else
    _bsig_load artifacts all "${_base}" "${_lr}"
    _st="${_BSIG_ST}"
    _bsig_enforced artifacts all && _enf=YES
  fi
  if [[ "${_st}" == "ok" ]] && { _bsig_hand_list "${_h}" || _bsig_hand_list "${_h}"; }; then
    :
  else
    rm -f "${_h}/artifacts.manifest.$$" "${_h}/artifacts.manifest"
    # a copy root could not write, tried twice, is no accepted list there: a
    # full disk is not one of the states in which nothing can be checked
    [[ "${_st}" == "ok" ]] && _st=failed
  fi
  if [[ -s "${_lib}" ]] \
    && { cp -f "${_lib}" "${_h}/boasig.inc.$$" 2>/dev/null || cp -f "${_lib}" "${_h}/boasig.inc.$$" 2>/dev/null; }; then
    chmod 644 "${_h}/boasig.inc.$$" && mv -f "${_h}/boasig.inc.$$" "${_h}/boasig.inc"
  fi
  rm -f "${_h}/boasig.inc.$$"
  printf '%s %s %s\n' "${_BOA_SIGN_CHECK:-REPORT}" "${_enf}" "${_st}" > "${_h}/state.$$" \
    && chmod 644 "${_h}/state.$$" && mv -f "${_h}/state.$$" "${_h}/state"
  rm -f "${_h}/state.$$"
  [[ -s "${_h}/state" ]] && [[ -s "${_h}/boasig.inc" ]] || _bsig_hand_none "${_h}"
  return 0
}

# A download in the account phase, checked as _bsig_gate would check it as
# root, against what root handed over (_bsig_hand). A file that fails is said
# on stdout and written, one line "<report|REFUSED> <differs|unlisted|nolist>
# <path>", to <report> for root to log after the build (_bsig_hand_back); one
# that matches is written "ok match <path>", so root can clear its mark; one
# used without a check in the refusing mode "unchecked <nokeys|nocheck>
# <path>", or "unchecked nostate <path>" when nothing was handed over, which
# leaves this phase not knowing the mode.
#   _bsig_held <dir> <path in the artifact list> <file> [report]
#   0 use the file, 1 refuse it
_bsig_held() {
  local _h="$1" _rel="$2" _f="$3" _rep="${4:-}" _mode _enf _st _exp _got _cls="" _w=report
  if [[ ! -r "${_h}/state" ]] || ! read -r _mode _enf _st 2>/dev/null < "${_h}/state"; then
    [[ -n "${_rep}" ]] && printf 'unchecked nostate %s\n' "${_rel}" >> "${_rep}" 2>/dev/null
    return 0
  fi
  [[ "${_mode}" == "NO" ]] && return 0
  case "${_st}" in
    ok)
      # root said it handed the list over: one that cannot be read is no
      # accepted list
      [[ ! -r "${_h}/artifacts.manifest" ]] || _exp="$(_bsig_lookup "${_h}/artifacts.manifest" "${_rel}")"
      if [[ ! -r "${_h}/artifacts.manifest" ]]; then
        _cls=nolist
      elif [[ -z "${_exp}" ]]; then
        _cls=unlisted
      else
        _got="$(_bsig_entry_hash "${_f}")"
        [[ "${_got}" == "${_exp}" ]] || _cls=differs
      fi
      ;;
    bad|older|none|failed) _cls=nolist ;;
    *) _cls=unchecked ;;
  esac
  if [[ "${_cls}" == "unchecked" ]]; then
    if [[ "${_mode}" == "YES" ]]; then
      echo "BOASIG: unchecked ${_st} ${_rel}"
      [[ -n "${_rep}" ]] && printf 'unchecked %s %s\n' "${_st}" "${_rel}" >> "${_rep}" 2>/dev/null
    fi
    return 0
  fi
  if [[ -z "${_cls}" ]]; then
    [[ -n "${_rep}" ]] && printf 'ok match %s\n' "${_rel}" >> "${_rep}" 2>/dev/null
    return 0
  fi
  [[ "${_enf}" == "YES" ]] && _w=REFUSED
  echo "BOASIG: ${_w} ${_cls} ${_rel}"
  [[ -n "${_rep}" ]] && printf '%s %s %s\n' "${_w}" "${_cls}" "${_rel}" >> "${_rep}" 2>/dev/null
  [[ "${_w}" == "REFUSED" ]] && return 1
  return 0
}

# After the account phase: its report (_bsig_held), in a folder its user
# owns, read without following a link or waiting on a pipe, 64 KiB at most,
# failures first; only lines of the report's own form are taken, each told as
# root's own check would tell it, named with the account ($3), whose marks
# and notices are its own. A match clears the account's mark of that file
# unless the same phase also found it failing: a short mirror lag one build
# saw never reads as a lasting one on a later build, and one phase never
# clears what another phase of the same account found. With NO no line is
# taken, and with nothing handed over only those that say so. A line of a file
# used without a check is taken where root's own hand-over left the phase
# nothing to check with. The report goes. With no account named, nothing is
# done.
#   _bsig_hand_back <dir> <report> <account>
_bsig_hand_back() {
  local _h="$1" _rep="$2" _who="$3" _m="" _e="" _st="" _l _w _cls _rel _rc _ref _src
  local _fail="|" _ok=() _p='((dev|core|distro)/[A-Za-z0-9._+/-]+)'
  [[ -n "${_who}" ]] || return 0
  read -r _m _e _st 2>/dev/null < "${_h}/state"
  _BSIG_ST="${_st:-none}"
  [[ -e "${_rep}" ]] || [[ -L "${_rep}" ]] || _rep=""
  _src="${_rep}"
  [[ "${_m}" != "NO" ]] || _src=""
  case "${_st}" in
    nokeys) _BSIG_WHY="no key list is pinned here" ;;
    "") _BSIG_WHY="nothing was handed over to that phase" ;;
    *) _BSIG_WHY="nothing here can check a signature" ;;
  esac
  while IFS= read -r _l; do
    if [[ "${_l}" =~ ^ok\ match\ ((dev|core|distro)/[A-Za-z0-9._+/-]+)$ ]]; then
      [[ -z "${_m}" ]] || [[ "${BASH_REMATCH[1]}" == *..* ]] || _ok+=("${BASH_REMATCH[1]}")
      continue
    fi
    if [[ "${_l}" =~ ^unchecked\ (nokeys|nocheck|nostate)\ ${_p}$ ]]; then
      _cls="${BASH_REMATCH[1]}"
      _rel="${BASH_REMATCH[2]}"
      [[ "${_rel}" == *..* ]] && continue
      case "${_cls}:${_st}" in
        nostate:|nokeys:nokeys|nocheck:nocheck)
          _bsig_tell artifacts all "${_rel}" 4 NO "account phase of ${_who}" "${_who}" ;;
      esac
      continue
    fi
    [[ -n "${_m}" ]] || continue
    [[ "${_l}" =~ ^(report|REFUSED)\ (differs|unlisted|nolist)\ ((dev|core|distro)/[A-Za-z0-9._+/-]+)$ ]] || continue
    _w="${BASH_REMATCH[1]}"
    _cls="${BASH_REMATCH[2]}"
    _rel="${BASH_REMATCH[3]}"
    [[ "${_rel}" == *..* ]] && continue
    case "${_cls}" in
      differs) _rc=1 ;;
      unlisted) _rc=2 ;;
      *) _rc=3 ;;
    esac
    # refused only where root's own hand-over said so, whatever a line says
    _ref=NO
    [[ "${_w}" == "REFUSED" ]] && [[ "${_e}" == "YES" ]] && _ref=YES
    _fail="${_fail}${_rel}|"
    _bsig_tell artifacts all "${_rel}" "${_rc}" "${_ref}" "account phase of ${_who}" "${_who}"
  done < <(perl -e 'use Fcntl; sysopen(my $f, $ARGV[0], O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or exit 0; -f $f or exit 0; sysread($f, my $b, 65536); print $b' "${_src}" 2>/dev/null \
    | LC_ALL=C sort -u | awk '/^ok / { o[n++] = $0; next } { print } END { for (i = 0; i < n; i++) print o[i] }' \
    | head -n 400)
  for _rel in ${_ok[@]+"${_ok[@]}"}; do
    [[ "${_fail}" == *"|${_rel}|"* ]] && continue
    _bsig_tell artifacts all "${_rel}" 0 NO "account phase of ${_who}" "${_who}"
  done
  [[ -n "${_rep}" ]] && rm -f "${_rep}"
  return 0
}

# The files of an unpacked tree as manifest entries, sorted by path, without
# its .update.txt.
_bsig_tree_entries() {
  local _d="$1" _sum _p
  _sum="sha256sum"
  command -v sha256sum > /dev/null 2>&1 || _sum="shasum -a 256"
  (
    cd "${_d}" || exit 1
    find . -type f ! -path ./.update.txt -print0 | LC_ALL=C xargs -0 ${_sum} \
      | sed -e 's#^\([0-9a-f]*\)  \./#\1 f #'
    find . -type l -print | while IFS= read -r _p; do
      printf '%s %s\n' "$(_bsig_entry_hash "${_p}")" "${_p#./}"
    done
    # a device node, FIFO or socket is never a signed entry: listed so that it
    # differs from every list, never passed over
    find . ! -type f ! -type l ! -type d -print | while IFS= read -r _p; do
      printf '%064d x %s\n' 0 "${_p#./}"
    done
  ) | LC_ALL=C sort -k 3
}

# What differs between a manifest and an unpacked tree: one path per line. A
# comparison that could not be made (no temporary file, a full disk, diff
# itself failing) says so in a line of its own and returns 1: no answer is
# never read as no difference.
_bsig_tree_diff() {
  local _d="$1" _m="$2" _have="" _want="" _rc=1
  if _have="$(mktemp "${TMPDIR:-/tmp}/bsig.XXXXXX" 2>/dev/null)" \
    && _want="$(mktemp "${TMPDIR:-/tmp}/bsig.XXXXXX" 2>/dev/null)" \
    && _bsig_tree_entries "${_d}" 2>/dev/null > "${_have}" && [[ -s "${_have}" ]] \
    && awk 'f { print } $0 == "--" { f = 1 }' "${_m}" | LC_ALL=C sort -k 3 2>/dev/null > "${_want}" \
    && [[ -s "${_want}" ]]; then
    diff "${_want}" "${_have}" | grep -E '^[<>] ' | cut -c 3- \
      | awk '{ print substr($0, 68) }' | LC_ALL=C sort -u
    [[ "${PIPESTATUS[0]}" -le 1 ]] && _rc=0 || echo "(not compared: diff failed)"
  else
    echo "(could not be compared with the signed list)"
  fi
  [[ -z "${_have}" ]] || rm -f "${_have}"
  [[ -z "${_want}" ]] || rm -f "${_want}"
  return "${_rc}"
}

# A file every tree shares (the key list, this lib) is taken from a tree's
# signed list only when that list is not older than the one the copy held came
# with: the rollback records are per tree, so a tree this server never used
# could otherwise bring an older signed copy back. Goes by the published time
# of the list _bsig_check last accepted (_BSIG_PUB), never of one that lies in
# the cache by now; a list a lib before this one loaded has no such note.
#   _bsig_floor <keys|lib> <check|raise>
_bsig_floor() {
  local _f="${_BSIG_DIR}/state/$1.floor" _pub _old
  [[ "${_BSIG_ST:-}" == "ok" ]] || return 1
  _pub="${_BSIG_PUB:-$(_bsig_head "${_BSIG_MF}" published 2>/dev/null)}"
  [[ "${_pub}" =~ ^[0-9]+$ ]] || return 1
  _old="$(head -n 1 "${_f}" 2>/dev/null)"
  case "$2" in
    check)
      [[ "${_old}" =~ ^[0-9]+$ ]] && [[ "${_pub}" -lt "${_old}" ]] && return 1
      return 0 ;;
    raise)
      if ! [[ "${_old}" =~ ^[0-9]+$ ]] || [[ "${_pub}" -gt "${_old}" ]]; then
        mkdir -p "${_BSIG_DIR}/state" 2>/dev/null
        printf '%s\n' "${_pub}" > "${_f}.$$" 2>/dev/null && mv -f "${_f}.$$" "${_f}" 2>/dev/null
      fi
      return 0 ;;
  esac
  return 1
}

# Check a whole unpacked tree (the boa.tar.gz staging tree) against the tree
# manifest: every listed file present and matching, nothing else but
# .update.txt, and the commit .update.txt names the manifest's own.
#   _bsig_tree_check <dir> <tree> <https://mirror> [local webroot]
# Same return values and mode as _bsig_gate.
_bsig_tree_check() {
  local _d="$1" _tree="$2" _base="$3" _lr="${4:-}" _diff _n _stc _cmt _what="" _m
  [[ "${_BOA_SIGN_CHECK:-REPORT}" == "NO" ]] && return 0
  if [[ ! -s "${_BSIG_DIR}/keys" ]]; then
    _BSIG_ST=nokeys
    _BSIG_WHY="no key list is pinned here"
    _bsig_unchecked tree "${_tree}" "${_d}"
    return 0
  fi
  _bsig_load tree "${_tree}" "${_base}" "${_lr}"
  if [[ "${_BSIG_ST}" == "nocheck" ]]; then
    _bsig_unchecked tree "${_tree}" "${_d}"
    return 0
  fi
  _bsig_checked tree "${_tree}"
  if [[ "${_BSIG_ST}" != "ok" ]]; then
    _what="has no accepted signed list (${_BSIG_ST})"
  else
    # read twice, the files and the commit, so from one copy
    _m="$(mktemp "${TMPDIR:-/tmp}/bsig.XXXXXX" 2>/dev/null)" && cp -f "${_BSIG_MF}" "${_m}" 2>/dev/null \
      || { [[ -n "${_m}" ]] && rm -f "${_m}"; _m=""; }
    _diff="$(_bsig_tree_diff "${_d}" "${_m:-${_BSIG_MF}}")" \
      || _diff="$(_bsig_tree_diff "${_d}" "${_m:-${_BSIG_MF}}")"
    if [[ "$?" != "0" ]]; then
      _what="could not be compared with the signed list"
    elif [[ -n "${_diff}" ]]; then
      _n="$(printf '%s\n' "${_diff}" | wc -l | tr -d ' ')"
      _what="differs from the signed list in ${_n} file(s): $(printf '%s\n' "${_diff}" | head -n 5 | tr '\n' ' ')"
    fi
    _stc="$(tail -n 1 "${_d}/.update.txt" 2>/dev/null)"
    _cmt="$(_bsig_head "${_m:-${_BSIG_MF}}" commit)"
    [[ -z "${_m}" ]] || rm -f "${_m}"
    if [[ "${_stc}" =~ ^5\.x-[a-z]+\ ([0-9a-f]{7,40})$ ]] \
      && [[ "${_cmt}" != "${BASH_REMATCH[1]}"* ]]; then
      _what="${_what:+${_what}; }is commit ${BASH_REMATCH[1]}, the signed list names ${_cmt:0:12}"
    fi
  fi
  [[ -z "${_what}" ]] && return 0
  # an upgrade checks its tree once, so a refusal, or a tree that differs from
  # an accepted list, is mailed at once; a missing list before the ratchet is
  # only logged, as every server has none until its tree is published signed
  if _bsig_enforced tree "${_tree}"; then
    _bsig_notice "tree-${_tree}-unpacked" YES "the ${_tree} tree an upgrade unpacked ${_what}"
    _bsig_say "REFUSED tree ${_tree} ${_d}: ${_what}"
    return 1
  fi
  [[ "${_BSIG_ST}" == "ok" ]] \
    && _bsig_notice "tree-${_tree}-unpacked" NO "the ${_tree} tree an upgrade unpacked ${_what}"
  _bsig_say "report tree ${_tree} ${_d}: ${_what}"
  return 0
}

# A new server set up from what the checked install line verified: the key
# list whose fingerprint it checked, and this lib, which the tree's signed
# list it checked names. The key list is pinned; the tree's and the artifact
# signed lists are accepted from the mirror the line used, so a missing or
# wrong list is refused from the first run; the key list and this lib must
# be the ones the tree's list names. On a server that insists on the tree's
# list (_bsig_enforced), a lib that differs from the installed one is held to
# the floor, as an upgrade holds it (_bsig_floor). Then the lib is installed
# and, on a server BOA is not installed on yet (no master panel alias), the
# server is marked as set up by the line (state/seeded, the tree's name),
# which makes YES insist on the list of every tree; where its
# /root/.barracuda.cnf sets no mode, _BOA_SIGN_CHECK=YES is recorded for the
# install, which writes it into that file. The mark and the mode are written
# only when every step passed; a server holding another key list is left as
# it is.
#   _bsig_seed <tree> <https://mirror> <key list> <this lib> [local webroot]
_bsig_seed() {
  local _tree="$1" _base="$2" _keys="$3" _lib="$4" _lr="${5:-}" _sets _tk _what=""
  local _cnf="${_BSIG_CNF:-/root/.barracuda.cnf}" _alg="Ed25519 and ML-DSA-65"
  if [[ ! "${_tree}" =~ ^[a-z]+$ ]] || [[ ! -s "${_keys}" ]] || [[ ! -s "${_lib}" ]]; then
    echo "OOPS: _bsig_seed <tree> <https://mirror> <key list> <boasig.inc> [local webroot]"
    return 1
  fi
  if [[ -z "${_lr}" ]] && ! command -v curl > /dev/null 2>&1; then
    echo "OOPS: curl reads the signed lists and is not installed (apt-get install curl); nothing changed"
    return 1
  fi
  if [[ -s "${_BSIG_DIR}/keys" ]] && ! cmp -s "${_keys}" "${_BSIG_DIR}/keys"; then
    echo "OOPS: this server holds another key list, ${_BSIG_DIR}/keys; nothing changed"
    return 1
  fi
  _tk="$(mktemp -d "${TMPDIR:-/tmp}/bsig.XXXXXX")" || return 1
  _sets="$(_bsig_keys_split "${_keys}" "${_tk}/k" | tr '\n' ' ')"
  rm -rf "${_tk}"
  if [[ -z "${_sets// /}" ]]; then
    echo "OOPS: ${_keys} is not a key list with a complete set; nothing changed"
    return 1
  fi
  if ! _bsig_openssl; then
    echo "OOPS: no OpenSSL here can check an Ed25519 signature; nothing changed"
    return 1
  fi
  if ! mkdir -p "${_BSIG_DIR}" 2>/dev/null || ! chmod 700 "${_BSIG_DIR}" 2>/dev/null; then
    echo "OOPS: ${_BSIG_DIR} cannot be written; nothing changed"
    return 1
  fi
  if [[ ! -s "${_BSIG_DIR}/keys" ]]; then
    if ! { cp -f "${_keys}" "${_BSIG_DIR}/keys.$$" && chmod 600 "${_BSIG_DIR}/keys.$$" \
      && mv -f "${_BSIG_DIR}/keys.$$" "${_BSIG_DIR}/keys"; }; then
      rm -f "${_BSIG_DIR}/keys.$$"
      echo "OOPS: ${_BSIG_DIR}/keys cannot be written"
      return 1
    fi
    _bsig_reset
    _bsig_say "key list pinned by the checked install line: sets ${_sets}"
  fi
  _bsig_check tree "${_tree}" aegir/conf/var/boa-sign.keys "${_keys}" "${_base}" "${_lr}"
  case "$?" in
    0) ;;
    1|2) _what="the key list is not the one the ${_tree} tree's signed list names" ;;
    *) _what="the ${_tree} tree's signed list from ${_lr:-${_base}} is ${_BSIG_ST:-none}" ;;
  esac
  if [[ -z "${_what}" ]]; then
    _bsig_check tree "${_tree}" aegir/tools/system/boasig.inc "${_lib}" "${_base}" "${_lr}"
    case "$?" in
      0)
        if ! cmp -s "${_lib}" "${_BSIG_DIR}/boasig.inc" && _bsig_enforced tree "${_tree}" \
          && ! _bsig_floor lib check; then
          _what="the ${_tree} tree's signed list is older than the one the installed check came with"
        else
          _bsig_floor keys raise
          _bsig_floor lib raise
        fi ;;
      1|2) _what="${_lib} is not the check the ${_tree} tree's signed list names (published since it was fetched: run the line again)" ;;
      *) _what="the ${_tree} tree's signed list from ${_lr:-${_base}} is ${_BSIG_ST:-none}" ;;
    esac
  fi
  if [[ -z "${_what}" ]]; then
    _bsig_load artifacts all "${_base}" "${_lr}"
    [[ "${_BSIG_ST}" == "ok" ]] || _what="the artifact signed list from ${_lr:-${_base}} is ${_BSIG_ST}"
  fi
  if [[ -n "${_what}" ]]; then
    echo "OOPS: ${_what}; the check is not installed"
    return 1
  fi
  if ! cmp -s "${_lib}" "${_BSIG_DIR}/boasig.inc"; then
    if ! { cp -f "${_lib}" "${_BSIG_DIR}/boasig.inc.$$" && chmod 600 "${_BSIG_DIR}/boasig.inc.$$" \
      && mv -f "${_BSIG_DIR}/boasig.inc.$$" "${_BSIG_DIR}/boasig.inc"; }; then
      rm -f "${_BSIG_DIR}/boasig.inc.$$"
      echo "OOPS: ${_BSIG_DIR}/boasig.inc cannot be written"
      return 1
    fi
  fi
  [[ "${_BSIG_MLDSA}" == "YES" ]] || _alg="Ed25519 alone (${_BSIG_OSSL} has no ML-DSA)"
  echo "Signed downloads set up: key list sets ${_sets% } pinned, the check installed, the signed lists of the ${_tree} tree and of the artifacts accepted, checked with ${_alg}"
  if [[ -e "${_BSIG_INSTALLED:-/var/aegir/.drush/hm.alias.drushrc.php}" ]]; then
    echo "BOA is installed here: _BOA_SIGN_CHECK in ${_cnf} sets the mode"
    _bsig_say "set up by the checked install line: ${_tree} tree and artifact lists accepted"
    return 0
  fi
  if ! { printf '%s\n' "${_tree}" > "${_BSIG_DIR}/state/seeded.$$" \
    && mv -f "${_BSIG_DIR}/state/seeded.$$" "${_BSIG_DIR}/state/seeded"; }; then
    rm -f "${_BSIG_DIR}/state/seeded.$$"
    echo "OOPS: ${_BSIG_DIR}/state/seeded cannot be written; no mode recorded"
    return 1
  fi
  if grep -q -E "^[[:space:]]*(export[[:space:]]+)?_BOA_SIGN_CHECK=" "${_cnf}" 2>/dev/null; then
    echo "_BOA_SIGN_CHECK in ${_cnf} sets the mode, for the install too; no mode recorded"
    _bsig_say "set up by the checked install line: ${_tree} tree and artifact lists accepted"
    return 0
  fi
  if ! { printf '%s\n' "_BOA_SIGN_CHECK=YES" > "${_BSIG_DIR}/mode.$$" \
    && chmod 600 "${_BSIG_DIR}/mode.$$" && mv -f "${_BSIG_DIR}/mode.$$" "${_BSIG_DIR}/mode"; }; then
    rm -f "${_BSIG_DIR}/mode.$$"
    echo "OOPS: ${_BSIG_DIR}/mode cannot be written: the install runs in report mode"
    return 1
  fi
  echo "_BOA_SIGN_CHECK=YES: a download that is not the signed one is refused; the install writes this into ${_cnf}"
  _bsig_say "set up by the checked install line: ${_tree} tree and artifact lists accepted, _BOA_SIGN_CHECK=YES"
  return 0
}

# Take the tree's key list. Pinned on first sight; a pinned list is replaced
# only by a copy the signed tree manifest lists, checked with a key set this
# server already holds, whatever _BOA_SIGN_CHECK says.
#   _bsig_keys_take <fetched keys file> <tree> <https://mirror> [local webroot]
_bsig_keys_take() {
  local _new="$1" _tree="$2" _base="$3" _lr="${4:-}" _sets _tk
  [[ -s "${_new}" ]] || return 1
  _tk="$(mktemp -d "${TMPDIR:-/tmp}/bsig.XXXXXX")" || return 1
  _sets="$(_bsig_keys_split "${_new}" "${_tk}/k" | tr '\n' ' ')"
  rm -rf "${_tk}"
  if [[ -z "${_sets// /}" ]]; then
    _bsig_say "key list refused: not a key list with a complete set"
    return 1
  fi
  mkdir -p "${_BSIG_DIR}" 2>/dev/null && chmod 700 "${_BSIG_DIR}" 2>/dev/null
  if [[ ! -s "${_BSIG_DIR}/keys" ]]; then
    cp -f "${_new}" "${_BSIG_DIR}/keys.$$" && mv -f "${_BSIG_DIR}/keys.$$" "${_BSIG_DIR}/keys" || return 1
    _bsig_reset
    _bsig_say "key list pinned on first sight: sets ${_sets}"
    _bsig_check tree "${_tree}" aegir/conf/var/boa-sign.keys "${_new}" "${_base}" "${_lr}" \
      && _bsig_floor keys raise
    return 0
  fi
  if ! _bsig_check tree "${_tree}" aegir/conf/var/boa-sign.keys "${_new}" "${_base}" "${_lr}"; then
    cmp -s "${_new}" "${_BSIG_DIR}/keys" && return 0
    _bsig_say "key list change refused: the tree's copy is not one a held key signed"
    return 1
  fi
  if cmp -s "${_new}" "${_BSIG_DIR}/keys"; then
    _bsig_floor keys raise
    return 0
  fi
  if ! _bsig_floor keys check; then
    _bsig_say "key list change refused: the tree's signed list is older than the one the held key list came with"
    return 1
  fi
  cp -f "${_new}" "${_BSIG_DIR}/keys.$$" && mv -f "${_BSIG_DIR}/keys.$$" "${_BSIG_DIR}/keys" || return 1
  _bsig_say "key list replaced, signed by set ${_BSIG_SET}: sets now ${_sets}"
  _bsig_floor keys raise
  _bsig_reset
  return 0
}
