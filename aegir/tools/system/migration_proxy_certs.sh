#!/bin/bash

###
### migration_proxy_certs.sh -- the certificate mirror for migration proxies.
###
### A converted source serves each site over HTTPS with its OWN certificate,
### frozen at cutover: renewals stop on a proxied account by design (owl.sh
### and the fleet LE sweep both skip it, and the proxy forwards ACME
### challenges to the target), so the TARGET is the sole issuer from
### conversion onwards. Without this mirror a long-lived proxy presents an
### expired certificate within one certificate lifetime of cutover, silently,
### to exactly the visitors whose owners took the "no hurry" advice.
###
### Daily from cron (a quiet no-op on boxes with no proxied account): for
### every HTTPS proxy vhost, read the same domain's live certificate set over
### ssh from the LE store of the account the root policy record pairs this
### one with on the target (for a record imported from an older tool's copy,
### only once the target's create marker confirms that account was made for
### this one from this box) and, when the target's notAfter is strictly newer,
### pull privkey/fullchain/chain into the local LE store, with cert.pem
### written from the pulled fullchain's leaf -- staged, verified (parse +
### enddate + key/cert pubkey match, chain.pem certificates), ownership and
### mode preserved, with a .bak set kept. The real files live under
### tools/le/certs/<domain>/; the openssl.* names in ssl.d are symlinks into
### them (provision_hosting_le), so the symlink topology is never touched.
### A custom certificate installed on the target as the SSL docs describe
### leaves the old leaf at cert.pem there, so cert.pem is never pulled: what
### openssl.crt names here is the leaf served. One nginx -t + reload at the end
### under the shared config lock; a failed configtest restores every set
### swapped this run, does not reload, and still reaches the warning below.
###
### Safe when the target is unreachable: nothing newer is found and the last
### good certificate stays in place -- the proxy's TLS depends only on files
### already on its own disk. Mails the admin when the earliest certificate
### behind a retained proxy vhost is within _MIGRATION_PROXY_CERT_WARN_DAYS
### (default 21) and could not be refreshed; this is the only warning path
### that exists on a proxied box. The target renews a set well before that
### window, so one inside it (and inside the last quarter of its lifetime)
### that the target holds nothing newer for counts as not refreshed, expired
### or not, unless the target never renews it nightly by design: its site
### disabled in the panel there, a custom certificate behind its
### dont-overwrite marker, or a name of the .dev./.test. classes. Such a set
### is named and left out.
###
### All proxied accounts are mirrored regardless of mode: a temporary proxy
### that overstays decays exactly the same way, and fresh TLS during any
### residual relay window harms nothing. Withdrawal is an operator act
### (xoct proxy-retire), never a certificate accident.
###
### One class is NOT mirrored, because nothing can be: a site that was named
### under this box's own hostname was renamed on the target by the cutover,
### and its old name is answered here with a bare 301 to the new one. No
### proxy_pass names a peer and the target no longer issues for the retired
### name, so its certificate simply runs out. That is reported, by name and
### by mail, once when it enters the warning window and once when it has
### expired -- an HTTPS visitor of the old URL then meets the browser's
### warning before the redirect, and only the site's owner can act on that.
###
### Usage: migration_proxy_certs.sh [--dry]
###

export HOME=/root
export SHELL=/bin/bash
export PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

_DRY=NO
[ "$1" = "--dry" ] && _DRY=YES

### The policy record and the proxied marker root reads:
### /root/.<oN>.migproxy.cnf and /root/.<oN>.migproxy.proxied, root:root
### 0600, parsed and never sourced. The account's log/ copies (migproxy.cnf,
### proxied.pid) are never read: the account can write them. Plain
### assignments, never taken from the environment.
_MIG_REC_DIR="/root"
_MIG_ADOPT_STAMP="/root/.migration.records.adopted"
_MIG_TRUST_TOOL="/var/xdrago/migration_proxy_trust.sh"
_MPC_OCTET="(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])"
### ./$1 read through one handle opened O_RDONLY|O_NOFOLLOW|O_NONBLOCK, and
### only while that handle is a regular file with one link, owned by root,
### writable by no one else, at most 64 KiB. Prints the handle's mtime on a
### line of its own, then the bytes.
_MIG_HREAD_PL='use Fcntl; use Errno qw(ENOENT); my ($n, $s) = @ARGV; exit 4 unless defined $s && ($s eq "root" || $s eq "legacy"); sysopen(my $h, $n, O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or exit($! == ENOENT ? 3 : 4); my @t = stat($h); exit 4 unless @t && -f _ && $t[3] == 1 && $t[4] == 0 && $t[7] <= 65536 && ($t[2] & 022) == 0; exit 4 if $s eq "legacy" && !($t[5] == 0 && ($t[2] & 07777) == 0600); my ($d, $r) = (""); while ($r = sysread($h, my $c, 65536)) { $d .= $c; exit 4 if length($d) > 65536; } exit 5 unless defined $r; close($h); binmode(STDOUT); print "$t[9]\n", $d or exit 5; exit 0'
# Where $1 leads now, printed as realpath -e prints it, walked by the kernel:
# GNU realpath walks links in user space, never ends on a link cycle an
# account can make in its own tree (coreutils before gnulib's 2026-09 fix,
# its memory growing all the while) and takes seconds on a deep path of
# links. A directory is opened once and named through /proc (40 links at
# most, a cycle refused; /. opens nothing but a directory, so a FIFO swapped
# in is never opened; a user other than root that may enter a folder it may
# not read has the kernel name it by cd -P and /bin/pwd -P); for any other name its directory is, and a link at the
# name is followed one hop at a time, 40 hops at most, so a chain of more
# than 40 links is refused as a loop, as the kernel refuses it. A name that
# holds a line end is refused, never shortened by the capture. Status 1,
# nothing printed, when the path or a link on it is missing or loops.
_path_real() {
  local _p="${1}" _d _b _r _n=0
  while :; do
    case "${_p}" in
      ""|*$'\n'*) return 1 ;;
    esac
    if [ -d "${_p}" ]; then
      _r="$(readlink /proc/self/fd/3 2> /dev/null 3< "${_p}/." && echo .)" \
        || { [ "${EUID}" -ne 0 ] \
          && _r="$(CDPATH= cd -P -- "${_p}" 2> /dev/null && /bin/pwd -P && echo .)"; } \
        || return 1
      _r="${_r%.}"
      _r="${_r%$'\n'}"
      case "${_r}" in
        *$'\n'*) return 1 ;;
        /*" (deleted)") [ -d "${_r}" ] && [ "${_r}" -ef "${_p}" ] || return 1 ;;
        /*) ;;
        *) return 1 ;;
      esac
      printf '%s\n' "${_r}"
      return 0
    fi
    [ -e "${_p}" ] || return 1
    case "${_p}" in
      */*) _d="${_p%/*}"; _b="${_p##*/}"; [ -n "${_d}" ] || _d="/" ;;
      *) _d="."; _b="${_p}" ;;
    esac
    _d="$(_path_real "${_d}")" || return 1
    _d="${_d%/}"
    if [ -L "${_d}/${_b}" ]; then
      _n=$(( _n + 1 ))
      [ "${_n}" -le 40 ] || return 1
      _r="$(readlink -- "${_d}/${_b}" 2> /dev/null && echo .)" || return 1
      _r="${_r%.}"
      _r="${_r%$'\n'}"
      case "${_r}" in
        /*) _p="${_r}" ;;
        *) _p="${_d}/${_r}" ;;
      esac
      continue
    fi
    printf '%s\n' "${_d}/${_b}"
    return 0
  done
}

### The root file $1 (a name in _MIG_REC_DIR) without its mtime line, CR
### stripped, once it reads in the root shape and keeps the record grammar
### (each non-blank line a comment or one _MIG_ key, no key twice); status 1
### otherwise.
_mpc_root_text() {
  local _t
  [ "${1%/*}" = "${_MIG_REC_DIR}" ] || return 1
  _t="$( ( cd -P -- "${_MIG_REC_DIR}" 2> /dev/null && perl -e "${_MIG_HREAD_PL}" -- "./${1##*/}" root ) )" || return 1
  _t="$(printf '%s\n' "${_t}" | sed 1d | tr -d '\r')"
  printf '%s\n' "${_t}" | awk '/^[ \t]*$/ || /^#/ { next }
    /^_MIG_[A-Z_]+=/ { k = $0; sub(/=.*/, "", k); if (k in s) b = 1; s[k] = 1; next }
    { b = 1 }
    END { exit b }' || return 1
  printf '%s\n' "${_t}"
}
### The peer the source-role root record of this box names for the account
### $1, as "<ip> <oN> <how>": a strict dotted quad, the account's name there
### (_MIG_PEER_OCT; empty means the same name as here) and "root", or
### "adopted" for a record imported from an older tool's copy. Nothing when
### there is no such record; nothing and status 2 when the peer account it
### names is not an account name (status 3 for an imported record), so
### nothing is pulled on a guess.
_mpc_rec_peer() {
  local _t _h _p _o _how=root
  [[ "${1}" =~ ^[a-zA-Z0-9._-]+$ ]] && [ "${1#.}" = "${1}" ] || return 0
  _t="$(_mpc_root_text "${_MIG_REC_DIR}/.${1}.migproxy.cnf")" || return 0
  grep -qx "_MIG_ROLE=source" <<< "${_t}" || return 0
  _h="$(grep -m1 '^_MIG_HOST_IP=' <<< "${_t}" | cut -d= -f2-)"
  [ -n "${_h}" ] && hostname -I 2> /dev/null | tr ' ' '\n' | grep -qxF -- "${_h}" || return 0
  _p="$(grep -m1 '^_MIG_PEER_IP=' <<< "${_t}" | cut -d= -f2-)"
  [[ "${_p}" =~ ^(${_MPC_OCTET}\.){3}${_MPC_OCTET}$ ]] || return 0
  [ "${_p}" != "0.0.0.0" ] && [[ "${_p}" != 127.* ]] || return 0
  # Older tools copied a source record's peer account from the account's
  # log/ copy, so an imported one is never taken as it stands, whatever name
  # it holds: _pull_domain confirms it on the target first.
  grep -q '^_MIG_ADOPTED=.' <<< "${_t}" && _how=adopted
  _o="$(grep -m1 '^_MIG_PEER_OCT=' <<< "${_t}" | cut -d= -f2-)"
  [ -n "${_o}" ] || _o="${1}"
  if [[ ! "${_o}" =~ ^[a-zA-Z0-9._-]+$ ]] || [ "${_o#.}" != "${_o}" ]; then
    [ "${_how}" = "adopted" ] && return 3
    return 2
  fi
  printf '%s %s %s\n' "${_p}" "${_o}" "${_how}"
}
### This box as a create marker names it: hostname -f, nothing and status 1
### when that is not a hostname. Same text as xoct's _xoct_create_src_host.
_mpc_create_src_host() {
  local _h
  _h="$(hostname -f 2> /dev/null | tr -d '\n')"
  case "${_h}" in
    ''|*[!a-zA-Z0-9.-]*|.*|*.|*..*) return 1 ;;
  esac
  printf '%s' "${_h}"
}
### The accounts this box proxies, one per line: each holds a valid root
### proxied marker (COMPLETE, a sane date no later than a day ahead) and a
### real /data/disk/<oN>. Only xoct and xmass write one, after a conversion.
_mpc_proxied_accts() {
  local _m _a _t _at
  for _m in "${_MIG_REC_DIR}"/.*.migproxy.proxied; do
    [ -e "${_m}" ] || continue
    _a="${_m##*/}"; _a="${_a#.}"; _a="${_a%.migproxy.proxied}"
    [[ "${_a}" =~ ^[a-zA-Z0-9._-]+$ ]] && [ "${_a#.}" = "${_a}" ] || continue
    [ -d "/data/disk/${_a}" ] && [ ! -L "/data/disk/${_a}" ] || continue
    _t="$(_mpc_root_text "${_MIG_REC_DIR}/.${_a}.migproxy.proxied")" || continue
    grep -qx "_MIG_PROXIED=COMPLETE" <<< "${_t}" || continue
    _at="$(grep -m1 '^_MIG_PROXIED_AT=' <<< "${_t}" | cut -d= -f2-)"
    [[ "${_at}" =~ ^[0-9]{9,11}$ ]] || continue
    [ "${_at}" -le "$(( $(date +%s) + 86400 ))" ] || continue
    printf '%s\n' "${_a}"
  done
}
### Accounts converted by older tools carry only log/proxied.pid until the
### trust tool's adopt --once gives them a root marker. The BOA agent pass
### runs it; this is the fallback, a no-op once its stamp exists. A dry run
### writes nothing, so it only says the import is still owed.
_mpc_adopt_once() {
  [ -e "${_MIG_ADOPT_STAMP}" ] && return 0
  if [ "${_DRY}" = "YES" ]; then
    echo "migration_proxy_certs: DRY: record adoption has not run on this box yet; accounts converted by older tools are listed only after it has (a real run does it first)"
    return 0
  fi
  [ -x "${_MIG_TRUST_TOOL}" ] || return 0
  bash "${_MIG_TRUST_TOOL}" adopt --once \
    || echo "migration_proxy_certs: ALRT: record adoption did not complete; log records stay unread (no decision is taken from them)"
  return 0
}

_mpc_adopt_once
### Every box's daily run, whether it proxies or not: trust no record needs.
[ "${_DRY}" = "YES" ] || { [ -x "${_MIG_TRUST_TOOL}" ] && bash "${_MIG_TRUST_TOOL}" prune; }
### Quiet no-op unless this box actually proxies something.
[ -n "$(_mpc_proxied_accts)" ] || exit 0

# shellcheck disable=SC1091
[ -r /opt/local/bin/lock.inc ] && . /opt/local/bin/lock.inc
command -v _single_instance_lock >/dev/null 2>&1 && _single_instance_lock

# shellcheck disable=SC1091
[ -e /root/.barracuda.cnf ] && . /root/.barracuda.cnf
_ADM_EMAIL=${_MY_EMAIL//\\\@/\@}
_WARN_DAYS="${_MIGRATION_PROXY_CERT_WARN_DAYS:-21}"
case "${_WARN_DAYS}" in ''|*[!0-9]*) _WARN_DAYS=21 ;; esac
### Leading zeros dropped, then held to five digits of the value, so the day
### arithmetic below never reads octal, fails or overflows (000021 is 21).
_WARN_DAYS="${_WARN_DAYS#"${_WARN_DAYS%%[!0]*}"}"
[ "${#_WARN_DAYS}" -le 5 ] || _WARN_DAYS=99999
_WARN_DAYS="${_WARN_DAYS:-0}"
### A set the target holds nothing newer for counts as not renewed within
### that window, and never within more than the last quarter of its own
### lifetime (_pull_domain): the target renews a set once a third of its
### lifetime is left (dehydrated's default), so a wider window would name
### every healthy set for part of each cycle, and the gap between the two
### leaves the target's nightly run and this daily one time to act.

_SSH="ssh -o BatchMode=yes -o ConnectTimeout=20 -o StrictHostKeyChecking=accept-new"
_LOCK_FILE="/run/boa_nginx_config.lock"
_NOW_EPOCH=$(date -u '+%s')

_msg() { echo "migration_proxy_certs: $*"; }

_valid_ip()  { [[ "$1" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; }
_valid_dom() { [[ "$1" =~ ^[a-zA-Z0-9]([a-zA-Z0-9.-]*[a-zA-Z0-9])?$ ]]; }

### notAfter of the certificate on stdin as epoch seconds; empty on any
### failure.
_cert_end_epoch() {
  local _end
  _end=$(openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)
  [ -n "${_end}" ] || return 1
  date -ud "${_end}" '+%s' 2>/dev/null
}

### notBefore of the certificate on stdin as epoch seconds; empty on any
### failure.
_cert_start_epoch() {
  local _beg
  _beg=$(openssl x509 -noout -startdate 2>/dev/null | cut -d= -f2)
  [ -n "${_beg}" ] || return 1
  date -ud "${_beg}" '+%s' 2>/dev/null
}

### An account owns its log/, config/ and tools/le (the LE store is handed to
### it), so any name there can be a link or a FIFO, and any directory on the
### way can itself be a link. Root reads and writes those names only inside
### the real directory: reads are bounded and never follow a link or block
### on a FIFO, writes are fresh files renamed over the name.
###
### Run "$@" inside the real directory $1, never one reached through a link
### an account planted on the way. Below /home and /data/disk (root's) every
### name on the path must be a real directory; elsewhere the last name is
### checked against its resolved parent. Once entered, ./name stays in that
### directory whatever is swapped.
_mpc_in_real_dir() {
  local _d="${1}" _a="" _want
  shift
  case "${_d}" in
    /home/?*) _a=/home ;;
    /data/disk/?*) _a=/data/disk ;;
  esac
  if [ -n "${_a}" ]; then
    _want="$(cd -P -- "${_a}" 2> /dev/null && /bin/pwd -P)${_d#"${_a}"}"
  else
    _want="$(cd -P -- "${_d%/*}" 2> /dev/null && /bin/pwd -P)/${_d##*/}"
  fi
  ( cd -P -- "${_d}" 2> /dev/null && [ "$(/bin/pwd -P)" = "${_want}" ] && "$@" )
}
### ./$1 in the current (pinned) directory: never through a link, never
### blocked on a FIFO, at most 1 MiB. Empty for anything else.
_mpc_read_here() {
  timeout 10 dd if="./${1}" iflag=nofollow,nonblock,fullblock \
    bs=1048576 count=1 status=none 2> /dev/null
}
### $2 in the real directory $1, read as _mpc_read_here reads it.
_mpc_read_in() {
  _mpc_in_real_dir "${1}" _mpc_read_here "${2}"
}
### The name ./$1 of the current (pinned) LE store resolves to: dehydrated
### keeps each name as a link to the dated file beside it, so such a link is
### followed one step, and only to a plain name in this same directory.
_mpc_cert_name_here() {
  local _l
  if [ -L "./${1}" ]; then
    _l=$(readlink -- "./${1}" 2> /dev/null)
    [[ "${_l}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || return 1
    printf '%s' "${_l}"
  else
    printf '%s' "${1}"
  fi
}
### ./$1 of the current (pinned) LE store, read as _mpc_read_here reads it,
### after the one step _mpc_cert_name_here allows.
_mpc_cert_here() {
  local _n
  _n=$(_mpc_cert_name_here "${1}") || return 1
  _mpc_read_here "${_n}"
}
### $2 of the LE store $1, read as _mpc_cert_here reads it.
_mpc_cert_in() {
  _mpc_in_real_dir "${1}" _mpc_cert_here "${2}"
}
### "<uid>:<gid> <mode>" of ./$1 in the current (pinned) directory when it
### is a regular file itself; nothing, status 1, for anything else.
_mpc_plain_attrs_here() {
  local _st
  _st=$(stat -c '%u:%g %a %F' -- "./${1}" 2> /dev/null) || return 1
  case "${_st}" in
    *" regular file"|*" regular empty file") printf '%s' "${_st% regular*}" ;;
    *) return 1 ;;
  esac
}
### "<uid>:<gid> <mode>" of the regular file ./$1 of the current (pinned) LE
### store names (after the one step _mpc_cert_name_here allows); nothing,
### status 1, for anything else.
_mpc_cert_attrs_here() {
  local _n
  _n=$(_mpc_cert_name_here "${1}") || return 1
  _mpc_plain_attrs_here "${_n}"
}
### The file $2 (a root-only staged copy) put at ./$1 in the current
### (pinned) LE store: a fresh file given the owner and mode $3
### ("<uid>:<gid> <mode>"; empty leaves it as root created it, 0600), then
### renamed over the name, so a link or a FIFO put at the name is replaced,
### never followed or opened. The fresh file is created, written, owned and
### moded through one handle opened O_EXCL|O_NOFOLLOW (_ACCT_PUT_MODE_PL),
### never by name: the store is the account's, and a hard link renamed over
### the temp name in between would have been given that owner and mode.
_ACCT_PUT_MODE_PL='use Fcntl; my ($n, $u, $g, $m) = @ARGV; local $/; my $d = <STDIN>; sysopen(my $h, $n, O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0600) or exit 1; (print {$h} $d) or exit 1; chown($u, $g, $h) or exit 1; chmod(oct($m) & 0777, $h) or exit 1; close($h) or exit 1; exit 0'
_mpc_put_here() {
  local _t="./.${1}.put.$$.${RANDOM}" _own="" _mod="600" _uid=-1 _gid=-1
  [ -z "${3}" ] || read -r _own _mod <<< "${3}"
  if [ -n "${_own}" ]; then
    _uid="${_own%%:*}"
    _gid="${_own#*:}"
  fi
  [[ "${_uid}" =~ ^(-1|[0-9]+)$ && "${_gid}" =~ ^(-1|[0-9]+)$ \
    && "${_mod}" =~ ^[0-7]+$ ]] || return 1
  rm -f -- "${_t}"
  if perl -e "${_ACCT_PUT_MODE_PL}" "${_t}" "${_uid}" "${_gid}" "${_mod}" \
    2> /dev/null < "${2}" \
    && mv -f -T -- "${_t}" "./${1}"; then
    return 0
  fi
  rm -f -- "${_t}"
  return 1
}
### The staged set in $1 put over the names of the current (pinned) LE store:
### each old file kept as <name>.bak and the new one put in its place, both
### with the old file's owner and mode (a dehydrated link is judged by the
### dated file it names, never by the link itself), as _mpc_put_here puts
### them. Every .bak is written first, and nothing is put unless each name
### that had a file got one (status 4), so a rollback never mixes an old and
### a new half; a name with no file drops any .bak left from before. Status
### 3 when not every name could be put in place.
_mpc_swap_here() {
  local _stg="${1}" _f _a _i=0 _rc=0
  local -a _as=()
  for _f in ${_CERT_SET}; do
    if _a=$(_mpc_cert_attrs_here "${_f}"); then
      { _mpc_cert_here "${_f}" > "${_stg}/${_f}.old" \
        && _mpc_put_here "${_f}.bak" "${_stg}/${_f}.old" "${_a}"; } || return 4
    else
      _a=""
      rm -f -- "./${_f}.bak"
    fi
    _as[_i]="${_a}"
    _i=$(( _i + 1 ))
  done
  _i=0
  for _f in ${_CERT_SET}; do
    _mpc_put_here "${_f}" "${_stg}/${_f}" "${_as[_i]}" || _rc=3
    _i=$(( _i + 1 ))
  done
  return "${_rc}"
}
### Every name of the set in the current (pinned) LE store given back the
### content, owner and mode of its .bak, as _mpc_put_here puts it; only a
### .bak that is a regular file itself is used, read never through a link or
### a FIFO.
_mpc_restore_here() {
  local _w _f _a
  _w=$(mktemp -d /var/backups/.boa-mig-certs.XXXXXX 2> /dev/null) || return 1
  for _f in ${_CERT_SET}; do
    _a=$(_mpc_plain_attrs_here "${_f}.bak") || continue
    _mpc_read_here "${_f}.bak" > "${_w}/${_f}" \
      && _mpc_put_here "${_f}" "${_w}/${_f}" "${_a}"
  done
  rm -rf "${_w}"
}
### The set and its .bak copies in the current (pinned) LE store that a
### mirror run of an earlier release left as regular files with mode 0777
### (it gave each the mode of the dehydrated link it replaced) get the mode
### dehydrated writes them with, 0600, through handles that never follow a
### link. Any other mode is left as it is, so this changes nothing once
### healed. A file with a second link is left alone: the store is the
### account's, and it could put a hard link to another file at a name.
_MPC_HEAL777_PL='use Fcntl;
for my $f (@ARGV) {
  sysopen(my $h, $f, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or next;
  my @s = stat($h);
  chmod(0600, $h) if @s && -f _ && $s[3] == 1 && ($s[2] & 07777) == 0777;
  close($h);
}'
_mpc_heal_here() {
  local _f
  local -a _n=()
  for _f in ${_CERT_SET}; do
    _n+=( "./${_f}" "./${_f}.bak" )
  done
  perl -e "${_MPC_HEAL777_PL}" "${_n[@]}" 2> /dev/null
}
### $3 of the LE store $2 on the target $1, printed as _mpc_cert_here prints
### it here: the same helpers run there, so the target's copy is read inside
### its real directory too, never through a link or into a FIFO the account
### put on that side.
_mpc_remote_cert() {
  { declare -f _mpc_in_real_dir _mpc_read_here _mpc_cert_name_here _mpc_cert_here
    printf '_mpc_in_real_dir %q _mpc_cert_here %q\n' "${2}" "${3}"
  } | ${_SSH} root@"${1}" "bash -s" 2>/dev/null
}
### A path named in an account's own vhost, as the same file below the
### account root $1 with no link left on the way; nothing, status 1, when it
### resolves anywhere else, so the read never leaves the account's tree.
_mpc_acct_path() {
  local _r _p
  [ -n "${2}" ] || return 1
  _r=$(cd -P -- "${1}" 2> /dev/null && /bin/pwd -P) || return 1
  _p=$(_path_real "${2}" 2> /dev/null) || return 1
  case "${_p}" in
    "${_r}"/?*) printf '%s' "${1}${_p#"${_r}"}" ;;
    *) return 1 ;;
  esac
}
### The HTTPS proxy vhost names in the current (pinned) vhost.d, one per
### line; the glob expands in this directory only.
_mpc_https_names_here() {
  local _v
  for _v in ./https.*; do
    _v="${_v#./}"
    case "${_v}" in *$'\n'*) continue ;; esac
    [ -e "./${_v}" ] && printf '%s\n' "${_v}"
  done
}

_CHANGED=NO
_FAIL_REFRESH=""
_RETIRED=""
_SWAPPED_DIRS=""
_NOT_RENEWED=""
_DISABLED=""
_BY_HAND=""
_UNDONE=NO

### True for the cutover's redirect vhost: the HTTPS proxy header is still
### there, but every location (and with it every proxy_pass) was replaced by
### a bare 301 to the renamed site.
### $1 is the vhost's text.
_is_retired_vhost() {
  ! grep -q 'proxy_pass' <<< "$1" \
    && grep -q '^[[:space:]]*return 301 ' <<< "$1"
}
_EARLIEST_EPOCH=""
_EARLIEST_DOM=""

### The four real files behind the ssl.d symlinks; chain.pem is also
### referenced directly by the proxy vhost (ssl_trusted_certificate). The
### three pulled from the target; cert.pem is written from fullchain.pem.
_CERT_SET="privkey.pem fullchain.pem cert.pem chain.pem"
_PULL_SET="privkey.pem fullchain.pem chain.pem"

### The domain $2 of the account $1, whose imported record names an account
### on the target $3 that the target did not confirm ($4 says why), is not
### mirrored. The restate is told once per account, with the target account
### to be named by root: the copy's name is never offered as one.
_UNCONF_TOLD=""
_mpc_unconfirmed() {
  _msg "ALRT: ${1}/${2}: ${4} -- not mirrored"
  _FAIL_REFRESH="${_FAIL_REFRESH} ${2}"
  case " ${_UNCONF_TOLD} " in *" ${1} "*) return 0 ;; esac
  _UNCONF_TOLD="${_UNCONF_TOLD} ${1}"
  _msg "ALRT:   the root policy record of ${1} was imported from an older tool's copy, so the account it names on ${3} is the copy's and is not taken;"
  _msg "ALRT:   confirm on ${3} which account serves the sites of ${1}, then restate it: xoct proxy ${1} ${3} <target-oN> --repair (it keeps its mode; a retired pair stays retired)"
}

### Why the target $1 never renews the set of the site $3 nightly, read in
### one call there: "disabled" when the site is disabled in the panel, read
### as xtrim reads it: its vhost holds the placeholder a Disable writes and
### its alias says 'site_enabled' => false (a placeholder alone is a botched
### state or a task's own short one). Every live account's copy of the name
### must agree and the paired account $2 must hold one, so a live copy
### anywhere, or none in the paired account, is not a disabled site. Else
### "custom" when the paired account holds the dont-overwrite marker of the
### name, or of the alias its site redirects to, as the nightly's own LE leg
### tests it (20-sites.sh): a custom certificate, renewed there by hand.
### Each file is read inside its real directory with the helpers
### _mpc_remote_cert runs there; nothing for an unreachable target.
_mpc_remote_left_out() {
  { declare -f _mpc_in_real_dir _mpc_read_here
    printf '_dom=%q; _poct=%q\n' "${3}" "${2}"
    cat <<'RDIS'
_n=0; _ok=0; _own=""
for _a in /data/disk/*; do
  _v="${_a}/config/server_master/nginx/vhost.d"
  [ -e "${_v}/${_dom}" ] || [ -L "${_v}/${_dom}" ] || continue
  [ -e "${_a}/log/CANCELLED" ] && continue
  _n=$(( _n + 1 ))
  _mpc_in_real_dir "${_v}" _mpc_read_here "${_dom}" \
    | grep -qE 'Do not reveal Aegir front-end URL|root[[:space:]]+/var/www/nginx-default' \
    || continue
  _mpc_in_real_dir "${_a}/.drush" _mpc_read_here "${_dom}.alias.drushrc.php" \
    | grep -qiE "'site_enabled'[[:space:]]*=>[[:space:]]*false" || continue
  _ok=$(( _ok + 1 ))
  [ "${_a##*/}" = "${_poct}" ] && _own=YES
done
[ "${_n}" -gt 0 ] && [ "${_n}" = "${_ok}" ] && [ "${_own}" = "YES" ] && echo disabled && exit 0
_m="/data/disk/${_poct}/tools/le/.ctrl/dont-overwrite-"
[ -e "${_m}${_dom}.pid" ] && echo custom && exit 0
_r=$(_mpc_in_real_dir "/data/disk/${_poct}/.drush" _mpc_read_here "${_dom}.alias.drushrc.php" \
  | grep "'redirection' => '" | head -n 1 | sed "s/.*'redirection' => '//; s/'.*//")
[[ "${_r}" =~ ^[A-Za-z0-9.-]+$ ]] && [ -e "${_m}${_r}.pid" ] && echo custom
exit 0
RDIS
  } | ${_SSH} root@"${1}" "bash -s" 2> /dev/null
}

### True for a name of the classes whose sets the nightly never renews
### (20-sites.sh calls its LE leg for no such site): only a Verify with the
### dev flag renews them there.
_mpc_no_nightly_name() {
  case "${1}" in
    *.dev.*|*.devel.*|*.temp.*|*.tmp.*|*.temporary.*|*.test.*|*.testing.*) return 0 ;;
  esac
  return 1
}

### The set of $1/$2 ends at $5, inside the window, and the target $3
### (account $4 there) holds nothing newer. The target renews a set well
### before that window, so its renewal is failing there, or the set expired
### before the move and travelled as it was: named here, and mailed below
### as a set that could not be refreshed. A set the target never renews
### nightly by design (a disabled site, a custom certificate, a .dev./.test.
### name) is named and left out instead.
_mpc_not_renewed() {
  local _when _why=""
  if [ "${5}" -le "${_NOW_EPOCH}" ]; then
    _when="certificate EXPIRED on $(date -ud @"${5}" '+%Y-%m-%d')"
  else
    _when="certificate valid to $(date -ud @"${5}" '+%Y-%m-%d') ($(( (${5} - _NOW_EPOCH) / 86400 )) day(s) left)"
  fi
  if _mpc_no_nightly_name "${2}"; then
    _why="a .dev./.test.-class name, which the target's nightly never renews (only a Verify there does)"
  else
    case "$(_mpc_remote_left_out "${3}" "${4}" "${2}")" in
      disabled)
        _DISABLED="${_DISABLED} ${1}/${2}"
        _msg "${1}/${2}: ${_when}; left out, its site disabled in the panel on the target (not renewed while disabled)"
        return 0
        ;;
      custom) _why="a custom certificate on the target (its dont-overwrite marker), renewed there by hand" ;;
    esac
  fi
  if [ -n "${_why}" ]; then
    _BY_HAND="${_BY_HAND} ${1}/${2}"
    _msg "${1}/${2}: ${_when}; left out, ${_why}"
    return 0
  fi
  _NOT_RENEWED="${_NOT_RENEWED} ${1}/${2}"
  _FAIL_REFRESH="${_FAIL_REFRESH} ${2}"
  _msg "ALRT: ${1}/${2}: ${_when}, and target ${3} holds nothing newer -- renew it on the target, or retire that proxy (xoct proxy-retire ${1})"
}

### $1 the account here, $2 the domain its vhost names, $3 the target and
### $4 the account there, both from the root policy record, $5 "adopted"
### when that record was imported from an older tool's copy.
_pull_domain() {
  local _oct="$1" _dom="$2" _tip="$3" _poct="$4" _how="$5"
  local _root="/data/disk/${_oct}"
  local _dir="${_root}/tools/le/certs/${_dom}"
  local _rdir _lend _lbeg _life _nrw _rend _f _ok _stg _rc _src=""

  if [ ! -d "${_dir}" ] || [ ! -e "${_dir}/fullchain.pem" ]; then
    _msg "ALRT: ${_oct}/${_dom}: no local LE store at ${_dir}; skipping"
    _FAIL_REFRESH="${_FAIL_REFRESH} ${_dom}"
    return 1
  fi
  [ "${_DRY}" = "YES" ] || _mpc_in_real_dir "${_dir}" _mpc_heal_here

  _lend=$(_mpc_cert_in "${_dir}" fullchain.pem | _cert_end_epoch)
  if [ -z "${_lend}" ]; then
    _msg "ALRT: ${_oct}/${_dom}: local fullchain.pem unreadable as a certificate"
    _FAIL_REFRESH="${_FAIL_REFRESH} ${_dom}"
    return 1
  fi
  ### The not-renewed window of this set: the warning window, never above a
  ### quarter of the set's own lifetime (above); of 90 days when its start
  ### cannot be read.
  _lbeg=$(_mpc_cert_in "${_dir}" fullchain.pem | _cert_start_epoch)
  _life=$(( 90 * 86400 ))
  if [ -n "${_lbeg}" ] && [ "${_lend}" -gt "${_lbeg}" ]; then
    _life=$(( _lend - _lbeg ))
  fi
  _nrw=$(( _WARN_DAYS * 86400 ))
  [ "${_nrw}" -le "$(( _life / 4 ))" ] || _nrw=$(( _life / 4 ))
  if [ -z "${_EARLIEST_EPOCH}" ] || [ "${_lend}" -lt "${_EARLIEST_EPOCH}" ]; then
    _EARLIEST_EPOCH="${_lend}"; _EARLIEST_DOM="${_dom}"
  fi

  ### Only the store of the paired account on the target, by its exact path.
  ### The domain comes from a vhost the account writes, so a search across
  ### every account there would hand it whichever tenant holds that domain.
  ### A rename-mode move is covered by the record naming the account there.
  _rdir="/data/disk/${_poct}/tools/le/certs/${_dom}"
  if [[ ! "${_rdir}" =~ ^/data/disk/[A-Za-z0-9._-]+/tools/le/certs/[a-zA-Z0-9.-]+$ ]] \
    || [ "${_rdir##*/}" != "${_dom}" ]; then
    _msg "ALRT: ${_oct}/${_dom}: unexpected LE store path on target ${_tip}; refusing to guess"
    _FAIL_REFRESH="${_FAIL_REFRESH} ${_dom}"
    return 1
  fi
  if [ "${_how}" = "adopted" ] && ! _src="$(_mpc_create_src_host)"; then
    _mpc_unconfirmed "${_oct}" "${_dom}" "${_tip}" \
      "this box's hostname -f is not a name a create marker can hold, so the account on target ${_tip} cannot be confirmed"
    return 1
  fi
  ### A real directory at that path, judged there as the reads below judge
  ### it: no link at the name or on the way. For an imported record the
  ### same call first confirms the account from root's create marker there:
  ### a regular root file with one link, read through a handle that never
  ### follows a link, naming this box and this account, and the uid and
  ### /data/disk there it records are the account's now, as xoct's create
  ### gate judges them (status 3 if not).
  { declare -f _mpc_in_real_dir
    if [ "${_how}" = "adopted" ]; then
      printf '_m="$( ( cd -P -- /root && perl -e %q -- %q root ) 2> /dev/null )" || exit 3\n' \
        "${_MIG_HREAD_PL}" "./.${_poct}.migration-create.txt"
      printf 'grep -qxF -- %q <<< "${_m}" && grep -qxF -- %q <<< "${_m}" || exit 3\n' \
        "_MIG_CREATE_SRC_HOST=${_src}" "_MIG_CREATE_SRC_OCT=${_oct}"
      printf '_u="$(id -u %q 2> /dev/null)"; _i="$(stat -c %%i:%%W -- %q 2> /dev/null)"\n' \
        "${_poct}" "/data/disk/${_poct}"
      printf 'case "${_u}/${_i}" in *[!0-9:/]*) exit 3 ;; [0-9]*/[0-9]*:[0-9]*) ;; *) exit 3 ;; esac\n'
      printf 'grep -qxF -- "_MIG_CREATE_TGT_UID=${_u}" <<< "${_m}" && grep -qxF -- "_MIG_CREATE_TGT_INODE=${_i}" <<< "${_m}" || exit 3\n'
    fi
    printf '_mpc_in_real_dir %q true\n' "${_rdir}"
  } | ${_SSH} root@"${_tip}" "bash -s" > /dev/null 2>&1
  _rc=$?
  if [ "${_rc}" -eq 255 ]; then
    _msg "ALRT: ${_oct}/${_dom}: target ${_tip} unreachable; keeping the local certificate"
    _FAIL_REFRESH="${_FAIL_REFRESH} ${_dom}"
    return 1
  fi
  if [ "${_how}" = "adopted" ] && [ "${_rc}" -eq 3 ]; then
    _mpc_unconfirmed "${_oct}" "${_dom}" "${_tip}" \
      "target ${_tip} holds no create marker naming this box and ${_oct} for the account the imported record names there"
    return 1
  fi
  if [ "${_rc}" -ne 0 ]; then
    _msg "ALRT: ${_oct}/${_dom}: no LE store at ${_rdir} on target ${_tip}; keeping the local certificate"
    _FAIL_REFRESH="${_FAIL_REFRESH} ${_dom}"
    return 1
  fi

  _rend=$(_mpc_remote_cert "${_tip}" "${_rdir}" fullchain.pem | _cert_end_epoch)
  if [ -z "${_rend}" ]; then
    _msg "ALRT: ${_oct}/${_dom}: cannot read the target certificate's expiry"
    _FAIL_REFRESH="${_FAIL_REFRESH} ${_dom}"
    return 1
  fi

  if [ "${_rend}" -le "${_lend}" ]; then
    [ "${_DRY}" = "YES" ] && _msg "DRY: ${_oct}/${_dom}: target is not newer ($(date -ud @"${_rend}" '+%Y-%m-%d') <= $(date -ud @"${_lend}" '+%Y-%m-%d')); nothing to do"
    if [ "$(( _lend - _NOW_EPOCH ))" -lt "${_nrw}" ]; then
      _mpc_not_renewed "${_oct}" "${_dom}" "${_tip}" "${_poct}" "${_lend}"
    fi
    return 0
  fi

  if [ "${_DRY}" = "YES" ]; then
    _msg "DRY: ${_oct}/${_dom}: WOULD pull (target $(date -ud @"${_rend}" '+%Y-%m-%d') > local $(date -ud @"${_lend}" '+%Y-%m-%d'))"
    return 0
  fi

  ### Stage the whole set from the same remote directory in one pass, so a
  ### renewal landing on the target mid-copy cannot produce a torn pair. The
  ### set is staged in a root-only directory, never in the account's store.
  _stg=$(mktemp -d /var/backups/.boa-mig-certs.XXXXXX 2>/dev/null)
  if [ -z "${_stg}" ]; then
    _msg "ALRT: ${_oct}/${_dom}: no private staging directory; aborting this domain"
    _FAIL_REFRESH="${_FAIL_REFRESH} ${_dom}"
    return 1
  fi
  for _f in ${_PULL_SET}; do
    if ! _mpc_remote_cert "${_tip}" "${_rdir}" "${_f}" > "${_stg}/${_f}"; then
      _msg "ALRT: ${_oct}/${_dom}: staging ${_f} from target failed; aborting this domain"
      rm -rf "${_stg}"
      _FAIL_REFRESH="${_FAIL_REFRESH} ${_dom}"
      return 1
    fi
  done

  ### Verify the staged set before anything is touched: the certificate must
  ### parse to the expiry we were promised, and the staged key must actually
  ### belong to the staged certificate (pubkey compare works for RSA and EC).
  _ok=$(_cert_end_epoch < "${_stg}/fullchain.pem")
  if [ "${_ok}" != "${_rend}" ]; then
    _msg "ALRT: ${_oct}/${_dom}: staged certificate does not match the promised expiry; discarding"
    rm -rf "${_stg}"
    _FAIL_REFRESH="${_FAIL_REFRESH} ${_dom}"
    return 1
  fi
  if [ "$(openssl x509 -pubkey -noout -in "${_stg}/fullchain.pem" 2>/dev/null | openssl md5 2>/dev/null)" \
    != "$(openssl pkey -pubout -in "${_stg}/privkey.pem" 2>/dev/null | openssl md5 2>/dev/null)" ]; then
    _msg "ALRT: ${_oct}/${_dom}: staged key does not match the staged certificate; discarding"
    rm -rf "${_stg}"
    _FAIL_REFRESH="${_FAIL_REFRESH} ${_dom}"
    return 1
  fi
  ### cert.pem is what openssl.crt names for the readers of the served leaf
  ### (xoct's and xmass's expiry checks), so it is written from the staged
  ### fullchain's first certificate. The target's own is never taken: the
  ### SSL docs' custom certificate procedure replaces privkey, fullchain and
  ### chain there and leaves the old leaf at that name.
  if ! openssl x509 -in "${_stg}/fullchain.pem" -out "${_stg}/cert.pem" > /dev/null 2>&1 \
    || [ ! -s "${_stg}/cert.pem" ]; then
    _msg "ALRT: ${_oct}/${_dom}: cert.pem could not be written from the staged certificate; discarding"
    rm -rf "${_stg}"
    _FAIL_REFRESH="${_FAIL_REFRESH} ${_dom}"
    return 1
  fi
  ### chain.pem is loaded by the proxy vhost itself (ssl_trusted_certificate):
  ### one nginx cannot read fails the run's configtest and undoes every set
  ### swapped with it, so it is refused here, for this domain alone.
  if ! openssl x509 -noout -in "${_stg}/chain.pem" > /dev/null 2>&1 \
    || ! openssl crl2pkcs7 -nocrl -certfile "${_stg}/chain.pem" > /dev/null 2>&1; then
    _msg "ALRT: ${_oct}/${_dom}: staged chain.pem does not read as certificates; discarding"
    rm -rf "${_stg}"
    _FAIL_REFRESH="${_FAIL_REFRESH} ${_dom}"
    return 1
  fi

  ### Swap the set inside the real store, preserving each file's exact
  ### ownership and mode and keeping a .bak copy for the configtest rollback.
  _mpc_in_real_dir "${_dir}" _mpc_swap_here "${_stg}"
  _rc=$?
  rm -rf "${_stg}"
  if [ "${_rc}" -eq 4 ]; then
    _msg "ALRT: ${_oct}/${_dom}: the current set could not be kept as .bak; nothing swapped"
    _FAIL_REFRESH="${_FAIL_REFRESH} ${_dom}"
    return 1
  fi
  if [ "${_rc}" -ne 0 ] && [ "${_rc}" -ne 3 ]; then
    _msg "ALRT: ${_oct}/${_dom}: ${_dir} is not a real directory; nothing swapped"
    _FAIL_REFRESH="${_FAIL_REFRESH} ${_dom}"
    return 1
  fi
  [ "${_rc}" -eq 3 ] \
    && _msg "ALRT: ${_oct}/${_dom}: not every file of the set could be put in place"
  _CHANGED=YES
  _SWAPPED_DIRS="${_SWAPPED_DIRS} ${_dir}"
  _msg "${_oct}/${_dom}: refreshed from target ${_tip} (now valid to $(date -ud @"${_rend}" '+%Y-%m-%d'))"
  return 0
}

### Walk the HTTPS proxy vhosts of every account holding a root proxied
### marker. Root connects to the peer over ssh, so the peer and the account
### there are the ones the account's root policy record names, never what
### the account wrote: each vhost's own proxy_pass (what is actually serving)
### must agree with that peer. A disagreement is exactly the half-repointed
### state --repair --retarget exists to fix, so refuse rather than pull
### certificates from either candidate; an account without a usable record is
### not mirrored at all, nor one whose imported record names an account the
### target does not confirm.
for _OCT in $(_mpc_proxied_accts); do
  _ROOT="/data/disk/${_OCT}"
  _REC="$(_mpc_rec_peer "${_OCT}")"
  _REC_RC=$?
  read -r _REC_IP _REC_OCT _REC_HOW <<< "${_REC}"
  _NOREC=""
  _VD="${_ROOT}/config/server_master/nginx/vhost.d"
  while IFS= read -r -u 9 _V; do
    _VHS="${_VD}/${_V}"
    _VHC=$(_mpc_read_in "${_VD}" "${_V}")
    grep -q "Secure HTTPS proxy for" <<< "${_VHC}" || continue
    _DOM=$(grep -m1 "Secure HTTPS proxy for" <<< "${_VHC}" \
      | sed 's/.*proxy for //; s/ (START).*//')
    ### A retired (renamed) name has no peer to pull from: its own class,
    ### reported below, never a parse failure.
    if _is_retired_vhost "${_VHC}"; then
      _valid_dom "${_DOM}" && _RETIRED="${_RETIRED} ${_OCT}/${_DOM}"
      continue
    fi
    if [ -z "${_REC_IP}" ] || [ -z "${_REC_OCT}" ]; then
      if [ -z "${_NOREC}" ]; then
        if [ "${_REC_RC}" -eq 3 ]; then
          _msg "ALRT: ${_OCT}: the root policy record (/root/.${_OCT}.migproxy.cnf) was imported from an older tool's copy and names no valid account on the target -- not mirrored;"
          _msg "ALRT:   confirm on the target which account serves the sites of ${_OCT}, then restate it: xoct proxy ${_OCT} <target-ip> <target-oN> --repair (it keeps its mode; a retired pair stays retired)"
          _UNCONF_TOLD="${_UNCONF_TOLD} ${_OCT}"
        else
          if [ "${_REC_RC}" -eq 2 ]; then
            _msg "ALRT: ${_OCT}: the root policy record (/root/.${_OCT}.migproxy.cnf) names no valid account on the target -- not mirrored;"
          else
            _msg "ALRT: ${_OCT}: no root policy record (/root/.${_OCT}.migproxy.cnf, role source, this box's own) names the target;"
            _msg "ALRT:   a vhost is the account's to write, so root does not connect where it points -- not mirrored;"
          fi
          _msg "ALRT:   restate it: xoct proxy ${_OCT} <target-ip> [<target-oN>] --repair --proxy-mode=<mode>"
        fi
        _NOREC=YES
      fi
      _valid_dom "${_DOM}" && _FAIL_REFRESH="${_FAIL_REFRESH} ${_DOM}"
      continue
    fi
    _VIP=$(grep -m1 'proxy_pass' <<< "${_VHC}" \
      | sed 's/.*https:\/\///; s/;.*//' | tr -d ' ')
    if ! _valid_dom "${_DOM}" || ! _valid_ip "${_VIP}"; then
      _msg "ALRT: ${_OCT}: cannot parse domain/target from ${_VHS}; skipping"
      continue
    fi
    if [ "${_REC_IP}" != "${_VIP}" ]; then
      _msg "ALRT: ${_OCT}/${_DOM}: vhost forwards to ${_VIP} but the root policy record says ${_REC_IP};"
      _msg "ALRT:   refusing to mirror until they agree -- repair with:"
      _msg "ALRT:   xoct proxy ${_OCT} <correct-ip> --repair --retarget"
      _FAIL_REFRESH="${_FAIL_REFRESH} ${_DOM}"
      continue
    fi
    _pull_domain "${_OCT}" "${_DOM}" "${_REC_IP}" "${_REC_OCT}" "${_REC_HOW}"
  done 9< <(_mpc_in_real_dir "${_VD}" _mpc_https_names_here)
done

### One configtest + reload for the whole run, under the shared writer lock.
### A failed test restores every set swapped this run and reloads nothing:
### the proxy keeps serving the last good certificates. Those sets were not
### refreshed, so the warning below still speaks for them, and the run
### exits 1 at its end.
if [ "${_CHANGED}" = "YES" ]; then
  exec 8>"${_LOCK_FILE}"
  if flock -w 30 8; then
    if nginx -t >/dev/null 2>&1; then
      service nginx reload >/dev/null 2>&1
      _msg "nginx reloaded with the refreshed certificate set(s)"
    else
      for _DIR in ${_SWAPPED_DIRS}; do
        _mpc_in_real_dir "${_DIR}" _mpc_restore_here
        _FAIL_REFRESH="${_FAIL_REFRESH} ${_DIR##*/}"
      done
      _msg "ALRT: nginx configtest FAILED after the swap; every set swapped this run was restored and nginx was NOT reloaded"
      _UNDONE=YES
    fi
    flock -u 8
  else
    _msg "ALRT: could not take ${_LOCK_FILE} within 30s; certificates swapped but nginx NOT reloaded -- next run (or any config writer) will pick them up"
  fi
fi

### The only expiry warning a proxied box has: recompute the earliest horizon
### over the vhosts we track and mail when it is close AND a refresh failed.
_EARLIEST_EPOCH=""
_EARLIEST_DOM=""
for _OCT in $(_mpc_proxied_accts); do
  _ROOT="/data/disk/${_OCT}"
  _VD="${_ROOT}/config/server_master/nginx/vhost.d"
  while IFS= read -r -u 9 _V; do
    _VHC=$(_mpc_read_in "${_VD}" "${_V}")
    grep -q "Secure HTTPS proxy for" <<< "${_VHC}" || continue
    ### A retired name cannot be refreshed, so it has no place in the horizon
    ### that the refresh-failure mail speaks for; it is reported on its own.
    _is_retired_vhost "${_VHC}" && continue
    _DOM=$(grep -m1 "Secure HTTPS proxy for" <<< "${_VHC}" \
      | sed 's/.*proxy for //; s/ (START).*//')
    _valid_dom "${_DOM}" || continue
    ### Nor does a set the target never renews nightly by design (a site
    ### disabled in the panel there, a custom certificate, a .dev./.test.
    ### name), left out above.
    case " ${_DISABLED} " in *" ${_OCT}/${_DOM} "*) continue ;; esac
    case " ${_BY_HAND} " in *" ${_OCT}/${_DOM} "*) continue ;; esac
    _END=$(_mpc_cert_in "${_ROOT}/tools/le/certs/${_DOM}" fullchain.pem | _cert_end_epoch)
    [ -n "${_END}" ] || continue
    if [ -z "${_EARLIEST_EPOCH}" ] || [ "${_END}" -lt "${_EARLIEST_EPOCH}" ]; then
      _EARLIEST_EPOCH="${_END}"; _EARLIEST_DOM="${_DOM}"
    fi
  done 9< <(_mpc_in_real_dir "${_VD}" _mpc_https_names_here)
done

if [ -n "${_EARLIEST_EPOCH}" ]; then
  _DAYS_LEFT=$(( (_EARLIEST_EPOCH - _NOW_EPOCH) / 86400 ))
  if [ "${_DAYS_LEFT}" -lt "${_WARN_DAYS}" ] && [ -n "${_FAIL_REFRESH}" ]; then
    ### _DAYS_LEFT rounds toward zero, so an expiry is judged by the epochs.
    if [ "${_EARLIEST_EPOCH}" -le "${_NOW_EPOCH}" ]; then
      _HORIZON="EXPIRED $(( (_NOW_EPOCH - _EARLIEST_EPOCH) / 86400 )) day(s) ago"
      _SUBJ_HORIZON="${_HORIZON}"
    else
      _HORIZON="expires in ${_DAYS_LEFT} day(s)"
      _SUBJ_HORIZON="${_DAYS_LEFT} day(s)"
    fi
    _msg "ALRT: earliest proxy certificate (${_EARLIEST_DOM}) ${_HORIZON} and could not be refreshed:${_FAIL_REFRESH}"
    if [ "${_DRY}" != "YES" ] && [ -n "${_ADM_EMAIL}" ]; then
      _MAILX_TEST=$(s-nail -V 2>&1)
      if [[ "${_MAILX_TEST}" =~ "built for Linux" ]]; then
        _HOST=$(hostname -f 2>/dev/null)
        ### The cron run's own output is discarded, so the restate an
        ### unconfirmed imported record needs travels in the mail, and so
        ### do the sets the target did not renew and the ones left out.
        _UNCONF_NOTE=""
        if [ -n "${_UNCONF_TOLD}" ]; then
          _UNCONF_NOTE=$'\n'"Not mirrored until root restates the pair:${_UNCONF_TOLD}"$'\n'
          _UNCONF_NOTE+="The policy record of each was imported from an older tool's copy, and"$'\n'
          _UNCONF_NOTE+="the target does not confirm the account it names there. Confirm on the"$'\n'
          _UNCONF_NOTE+="target which account serves its sites, then restate it:"$'\n'
          _UNCONF_NOTE+="xoct proxy <oN> <target-ip> <target-oN> --repair   (it keeps its mode; a retired pair stays retired)"$'\n'
        fi
        _RENEW_NOTE=""
        if [ -n "${_NOT_RENEWED}" ]; then
          _RENEW_NOTE=$'\n'"The target holds nothing newer for:${_NOT_RENEWED}"$'\n'
          _RENEW_NOTE+="It renews a certificate once a third of its lifetime is left, so its"$'\n'
          _RENEW_NOTE+="renewal is failing there, or the set expired before the move and"$'\n'
          _RENEW_NOTE+="travelled as it was. Renew it on the target, or retire that proxy"$'\n'
          _RENEW_NOTE+="(xoct proxy-retire <oN>) if it is no longer meant to serve."$'\n'
        fi
        _UNDONE_NOTE=""
        if [ "${_UNDONE}" = "YES" ]; then
          _UNDONE_NOTE=$'\n'"nginx -t failed after this run's swap, so every set it pulled was put back"$'\n'
          _UNDONE_NOTE+="and nginx was not reloaded; the next run pulls them again. Find what fails"$'\n'
          _UNDONE_NOTE+="nginx -t on this box."$'\n'
        fi
        _DISABLED_NOTE=""
        if [ -n "${_DISABLED}" ]; then
          _DISABLED_NOTE=$'\n'"Left out, the site disabled in the panel on the target (not renewed"$'\n'
          _DISABLED_NOTE+="while disabled):${_DISABLED}"$'\n'
        fi
        if [ -n "${_BY_HAND}" ]; then
          _DISABLED_NOTE+=$'\n'"Left out, the target never renews them nightly (a custom certificate"$'\n'
          _DISABLED_NOTE+="behind its dont-overwrite marker, or a .dev./.test.-class name):${_BY_HAND}"$'\n'
        fi
        cat <<EOF | s-nail -s "ALERT: migration proxy certificate horizon ${_SUBJ_HORIZON} on ${_HOST}" ${_ADM_EMAIL}
The earliest certificate behind a retained migration proxy vhost on ${_HOST}
(${_EARLIEST_DOM}) ${_HORIZON}, and the daily mirror could
not refresh:${_FAIL_REFRESH}
${_RENEW_NOTE}${_UNDONE_NOTE}${_UNCONF_NOTE}${_DISABLED_NOTE}
Once a certificate has expired, every HTTPS visitor still reaching those sites
through the old address sees a browser certificate warning. Check that the
target still holds a live store for each domain and that this box can reach it
over ssh, or retire the proxy (xoct proxy-retire) if it is no longer meant to
serve.

-- migration_proxy_certs.sh
EOF
      fi
    fi
  fi
fi

### Retired (renamed) names: nothing renews their certificates, so the expiry
### is reported rather than fought. One line per name on every run; one mail
### when a name first enters the warning window and one when it has expired
### (markers under /var/log/boa, cleared again if the certificate is ever
### healthy), so the notice is loud once instead of daily noise.
_RET_NEW=""
for _R in ${_RETIRED}; do
  _OCT="${_R%%/*}"
  _DOM="${_R#*/}"
  [ "${_DRY}" = "YES" ] \
    || _mpc_in_real_dir "/data/disk/${_OCT}/tools/le/certs/${_DOM}" _mpc_heal_here
  _VHC=$(_mpc_read_in "/data/disk/${_OCT}/config/server_master/nginx/vhost.d" "https.${_DOM}")
  _CRT=$(grep -m1 'ssl_certificate ' <<< "${_VHC}" | awk '{ print $2 }' | tr -d ';')
  ### The vhost is the account's, so the path it names is read only where it
  ### resolves inside the account's own tree; anything else falls back to the
  ### account's LE store, as an unreadable path always did.
  _CRT=$(_mpc_acct_path "/data/disk/${_OCT}" "${_CRT}") \
    || _CRT="/data/disk/${_OCT}/tools/le/certs/${_DOM}/fullchain.pem"
  _END=$(_mpc_cert_in "${_CRT%/*}" "${_CRT##*/}" | _cert_end_epoch)
  if [ -z "${_END}" ]; then
    _msg "${_OCT}/${_DOM}: retired name (answers 301 to its renamed site); its certificate could not be read"
    continue
  fi
  _RDAYS=$(( (_END - _NOW_EPOCH) / 86400 ))
  _MARK="/var/log/boa/.migration_proxy_certs.retired.${_DOM}"
  if [ "${_END}" -le "${_NOW_EPOCH}" ]; then
    _msg "${_OCT}/${_DOM}: retired name (answers 301 to its renamed site); certificate EXPIRED, nothing renews it"
    if [ ! -e "${_MARK}.expired" ]; then
      _RET_NEW="${_RET_NEW} ${_DOM}(EXPIRED)"
      [ "${_DRY}" != "YES" ] && : > "${_MARK}.expired"
    fi
  else
    _msg "${_OCT}/${_DOM}: retired name (answers 301 to its renamed site); certificate valid ${_RDAYS} more day(s), nothing renews it"
    if [ "${_RDAYS}" -lt "${_WARN_DAYS}" ]; then
      if [ ! -e "${_MARK}.warned" ]; then
        _RET_NEW="${_RET_NEW} ${_DOM}(${_RDAYS}d)"
        [ "${_DRY}" != "YES" ] && : > "${_MARK}.warned"
      fi
    elif [ "${_DRY}" != "YES" ]; then
      rm -f "${_MARK}.warned" "${_MARK}.expired"
    fi
  fi
done

if [ -n "${_RET_NEW}" ]; then
  _msg "ALRT: certificate(s) of retired site name(s) running out, nothing renews them:${_RET_NEW}"
  if [ "${_DRY}" != "YES" ] && [ -n "${_ADM_EMAIL}" ]; then
    _MAILX_TEST=$(s-nail -V 2>&1)
    if [[ "${_MAILX_TEST}" =~ "built for Linux" ]]; then
      _HOST=$(hostname -f 2>/dev/null)
      cat <<EOF | s-nail -s "NOTICE: certificate of a retired site name is running out on ${_HOST}" ${_ADM_EMAIL}
These site names were under this box's own hostname and were renamed on the
target by the migration; ${_HOST} answers them with a 301 to the new name:
${_RET_NEW}

Nothing renews their certificates: the target no longer issues for a retired
name, and there is no proxy behind it to mirror from. Once a certificate has
expired, an HTTPS visitor of the old URL meets the browser's warning before
the redirect; plain HTTP visitors are redirected as before.

Nothing on this box needs fixing. If the old HTTPS address is still in use,
have its links moved to the site's new name, or retire the proxy
(xoct proxy-retire) when it is no longer meant to serve. This notice is sent
once when a name enters the last ${_WARN_DAYS} day(s) and once when it expires.

-- migration_proxy_certs.sh
EOF
    fi
  fi
fi

[ "${_UNDONE}" = "YES" ] && exit 1
exit 0
