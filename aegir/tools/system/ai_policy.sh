#!/bin/bash

# ai_policy.sh — per-site AI bot policy, GLOBAL across all Octopus instances.
#
# Abstraction of the per-Octopus nginx_ip_access_<oct>.sh pattern: a single
# script that loops over every Octopus instance under /data/disk/<oct> which has
# an ACTIVATED control file at /data/disk/<oct>/static/control/ai/policy.txt, and
# for each generates per-site nginx fragments into that instance's own
# /data/disk/<oct>/config/includes/ai_policy/<site>.conf — exactly the path the
# per-satellite vhost pulls via `include $server->include_path/ai_policy/<uri>.conf*`.
#
# Control records: `<site>  [train-allow] [evasive-allow] [search-block] [user-block] [utility-block]`
# turning the global AI default (training + evasive blocked; search/user/utility
# allowed + rate-limited) on/off for that site:
#   train-allow    -> set $ai_train_allow 1;            (allow AI training)
#   evasive-allow  -> set $ai_evasive_allow 1;          (allow evasive user-fetch, e.g. Perplexity)
#   search-block   -> if ($is_ai_search)  { return 444; }
#   user-block     -> if ($is_ai_user)    { return 444; }
#   utility-block  -> if ($is_ai_utility) { return 444; }
# A site with no record keeps the global defaults.  No SSH/server-IP anti-lockout
# logic — that is an ip_access (IP allow/deny) concern, irrelevant to AI classes.

# Shared advisory lock so all BOA nginx-config writers (ip_access /
# cloudflare_realip / nginx_deny / ai_policy) never overlap their
# configtest+reload; wait up to 30s, then skip this run and retry next tick.
_lock_file="/run/boa_nginx_config.lock"
# Bump when the emitted directive shape changes, or how the control file is
# read, to force regeneration independent of the control-file mtime.
_emit_version="3"
_site_name_regex="^([a-zA-Z0-9_-]+\.)*[a-zA-Z0-9_-]+\.[a-zA-Z]{2,}$"

# Re-entrancy guard for the whole global run.
{ exec 9>"${_lock_file}"; } 2>/dev/null
if ! flock -w 30 9; then
  echo "Could not acquire the shared nginx-config lock; skipping this run."
  exit 0
fi

if ! command -v nginx >/dev/null 2>&1; then
  echo "nginx not installed; nothing to do."
  exit 0
fi


# A held web tier (replication standby) makes `service nginx reload` return
# rc 7 forever, and the revert branch below would then rewrite this instance's
# backup tarball into the SYNCED undo/ tree on every 2-minute pass -- a
# permanent mirror-side divergence, because the sync legs are rsync -u and the
# mirror's copy is always the newer one. On a held standby: keep the generated
# fragments (they are correct on disk and activate when promotion starts
# nginx), advance the change-gate markers as a success would, and skip both
# the reload and the revert.
_nginx_held_down() {
  # The nginx watchdog's published verdict: the promoted latch. Absent means
  # HELD, and here "held" only ever means "write the fragments, skip the
  # reload and the revert" -- an unjudged box costs a deferred reload, never
  # a write into the synced undo/ trees on a box whose nginx is down.
  [ -e "/root/.standby.cnf" ] && [ ! -e "/root/.standby.serve.cnf" ] \
    && [ ! -e "/var/log/boa/.standby_promoted.pid" ]
}

# oN owns /data/disk/oN (config/, undo/ and every directory in them), so any
# name there can be a link or a FIFO, and any directory on the way can itself
# be a link. Root reads and writes those names only through these, inside the
# real directory; the control file is copied once from its own real
# directory, and the fragments and archives are made in a root-only work
# directory in /run first. The last-good archive in undo/ is oN's to replace:
# it is copied out without following a link, unpacked with no owner and no
# mode taken from it and only whole within 32 MiB, and only a regular file
# with a fragment's name is put back.
#
# Run "$@" inside the real directory $1, never one reached through a link an
# account planted on the way (helper.sh.inc).
_acct_in_real_dir() {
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
# ./$1 in the current (pinned) directory with the content $2 (0644): a
# fresh file created exclusively, then renamed over the name, so a link or a
# FIFO put at the name is replaced, never followed or opened.
_acct_put_here() {
  local _t="./.${1}.put.$$.${RANDOM}"
  rm -f -- "${_t}"
  ( umask 022
    printf '%s\n' "${2}" | dd of="${_t}" conv=excl status=none 2> /dev/null ) \
    && mv -f -T -- "${_t}" "./${1}" && return 0
  rm -f -- "${_t}"
  return 1
}
# stdin as the fresh file $1, owned by uid $2 and gid $3 with the mode $4,
# through the one handle that created it O_EXCL|O_NOFOLLOW (helper.sh.inc).
_ACCT_PUT_PL='use Fcntl; my ($n, $u, $g, $m) = @ARGV; local $/; my $d = <STDIN>; sysopen(my $h, $n, O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0600) or exit 1; (print {$h} $d) or exit 1; chown($u, $g, $h) or exit 1; chmod(oct($m) & 0666, $h) or exit 1; close($h) or exit 1; exit 0'
# The file $1 (root's own) put as ./$2 in the current (pinned) directory,
# root's and 0644: written under a fresh name through one handle
# (_ACCT_PUT_PL), then renamed over the name, so a link or a FIFO at the name
# is replaced, never written through or opened; a directory there, which the
# rename cannot replace, is removed first.
_conf_put_file_here() {
  local _t="./.${2}.put.$$.${RANDOM}"
  rm -f -- "${_t}"
  if [ -d "./${2}" ] && [ ! -L "./${2}" ]; then
    rm -rf -- "./${2}"
  fi
  if perl -e "${_ACCT_PUT_PL}" "${_t}" 0 0 644 < "${1}" \
    && mv -f -T -- "${_t}" "./${2}"; then
    return 0
  fi
  rm -f -- "${_t}"
  return 1
}
# Each source and destination pair on stdin (NUL-separated) after a byte
# cap $1: the source opened without following a link or blocking on a
# FIFO, and copied only while that handle is a regular file of at most $1
# bytes, into the fresh destination (0600, never through a link), which a
# write that fails (a full /run) removes again. Exit 1 when a pair was not
# copied.
_ACCT_COPY_PL='use Fcntl; my $c = shift; local $/ = "\0"; my $rc = 0; while (defined(my $i = <STDIN>)) { my $o = <STDIN>; defined $o or last; chomp($i); chomp($o); my $ok = 0; if (sysopen(my $h, $i, O_RDONLY|O_NOFOLLOW|O_NONBLOCK)) { my @s = stat($h); if (@s && -f _ && $s[7] <= $c) { my ($d, $b, $n) = (""); while ($n = sysread($h, $b, 1048576)) { $d .= $b; last if length($d) > $c; } if (defined $n && length($d) <= $c && sysopen(my $w, $o, O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0600)) { $ok = (print {$w} $d) && close($w); unlink($o) unless $ok; } } close($h); } $rc = 1 unless $ok; } exit $rc'
# ./$1 in the current (pinned) directory copied into the root-only file $2
# as _ACCT_COPY_PL copies, whole within 32 MiB. Status 1 when it was not.
_acct_copy_here() {
  rm -f -- "${2}"
  printf '%s\0' "./${1}" "${2}" | perl -e "${_ACCT_COPY_PL}" 33554432
}
#
# An account's static/control is taken only as its own. Every other
# account's .ftp login is in the box-wide group, which an account not yet on
# its own group still has on static/ and on what its login makes there, so
# such a login could put a directory of its own at control/, or a file of
# its own in a group-writable directory below it, for root to act on as the
# account's. A name is taken only when it, the directory it is in and every
# directory above that up to / are root's or one of the account's
# identities' (the uids given second, _acct_walk_uids, with the account's
# recorded removed identities); otherwise it reads as not there. Status 0 taken, 2 no
# such name in a place of the account's, 1 refused.
#   e  the name exists (lstat; a link of the account's only when it leads
#      somewhere) and is the account's
#   r  the name's bytes through one handle opened without following a
#      link or blocking on a FIFO, only when it is a regular file of the
#      account's no longer than the count given third
_ACCT_OWN_READ_PL='use Fcntl;
my ($op, $o, $c, $n) = @ARGV;
exit 1 unless defined $n && $n =~ m{^[^/\0]+$};
my %own = map { $_ => 1 } grep { /^[0-9]+$/ } split(/,/, $o);
sub own { my $u = shift; return exists $own{$u} ? 1 : 0; }
my ($p, $ok, @d, @x) = (".", 0);
for (1 .. 256) {
  @x = stat($p) or last;
  last unless own($x[4]);
  if (@d && $x[0] == $d[0] && $x[1] == $d[1]) { $ok = 1; last; }
  @d = @x;
  $p .= "/..";
}
exit 1 unless $ok;
if ($op eq "e") { my @s = lstat("./$n") or exit($!{ENOENT} ? 2 : 1); exit 1 unless own($s[4]); exit(-e "./$n" ? 0 : 2); }
exit 1 unless $op eq "r" && $c =~ /^[0-9]+$/;
sysopen(my $h, "./$n", O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or exit($!{ENOENT} ? 2 : 1);
my @s = stat($h);
exit 1 unless @s && -f _ && own($s[4]);
my ($d, $r) = ("");
while ($r = sysread($h, my $b, 65536)) { $d .= $b; last if length($d) > $c; }
exit 1 unless defined $r && length($d) <= $c;
binmode(STDOUT);
print $d;
exit 0;'
# The uids root's walks over the account $1's trees act on, comma-separated:
# root's own (0, what root wrote there for the account) and those of every
# identity of the account as passwd names them: oN and oN.<name>, that is
# its .ftp login, its client sub-accounts oN.<client> and oN.<client>-dev
# and its PHP-FPM users oN.web and oN.<ver>.web. An account name holds no
# dot, so the match is exact: o1 never takes o10's. Status 1, and nothing,
# unless the account itself is in passwd.
_acct_walk_uids() {
  local _a="${1}" _n _p _u _r _x="0" _self=NO
  case "${_a}" in
    ""|*[!a-z0-9-]*) return 1 ;;
  esac
  while IFS=: read -r _n _p _u _r; do
    [[ "${_n}" =~ ^${_a}(\.[a-z0-9]+(-dev)?|\.[0-9]+\.web)?$ ]] || continue
    [[ "${_u}" =~ ^[1-9][0-9]*$ ]] || continue
    _x="${_x},${_u}"
    [ "${_n}" = "${_a}" ] && _self=YES
  done < <(getent passwd 2> /dev/null)
  [ "${_self}" = "YES" ] || return 1
  # the account's removed identities, their numbers recorded by root before
  # deluser freed them; a number a user has again is not taken
  while IFS= read -r _u; do
    [[ "${_u}" =~ ^[1-9][0-9]*$ ]] || continue
    getent passwd "${_u}" > /dev/null 2>&1 && continue
    _x="${_x},${_u}"
  done 2> /dev/null < "/data/conf/acct-uids/${_a}.gone"
  echo "${_x}"
}
# 0 when the current (pinned) directory and every one above it are root's
# or the account $1's own (_ACCT_OWN_READ_PL).
_acct_own_dir_here() {
  local _o
  _o=$(_acct_walk_uids "${1}") || return 0
  perl -e "${_ACCT_OWN_READ_PL}" e "${_o}" 0 . 2> /dev/null
}
# ./$1 of the current (pinned) directory copied into the root-only file $2
# whole (at most 32 MiB), as _acct_copy_here copies it, only as the account
# $3's own (_ACCT_OWN_READ_PL; an account no passwd entry names: as before).
# Status 1 when it was not.
_acct_own_copy_here() {
  local _o
  _o=$(_acct_walk_uids "${3}") || { _acct_copy_here "${1}" "${2}"; return; }
  rm -f -- "${2}"
  ( umask 077
    perl -e "${_ACCT_OWN_READ_PL}" r "${_o}" 33554432 "${1}" > "${2}" ) 2> /dev/null \
    && return 0
  rm -f -- "${2}"
  return 1
}
# The names $2... of the current (pinned) directory copied under their own
# names into the root-only directory $1 as _ACCT_COPY_PL copies, each whole
# within 1 MiB; a name that is not copied is left out.
_acct_copies_here() {
  local _d="${1}" _n
  shift
  for _n in "$@"; do
    printf '%s\0' "./${_n}" "${_d}/${_n}"
  done | perl -e "${_ACCT_COPY_PL}" 1048576
  return 0
}
# The first line of the root-only file $2 (nothing when there is none) put
# in the variable named $1.
_line_get() {
  local _l=""
  [[ -f "${2}" ]] && IFS= read -r _l < "${2}"
  printf -v "${1}" '%s' "${_l}"
}
# Each name and value pair given put in the current (pinned) directory as
# _acct_put_here puts it. Status 1 when one was not.
_acct_put_pairs_here() {
  local _rc=0
  while [[ $# -ge 2 ]]; do
    _acct_put_here "$1" "$2" || _rc=1
    shift 2
  done
  return "${_rc}"
}
# Every regular file with a single link and a fragment's name (<site>.conf,
# <site>.http.conf, <site>.srv.conf) in the root-only directory $1 put under
# its own name in the current (pinned) directory, each map (*.http.conf)
# before the gate (*.srv.conf) that reads it, and no gate whose map was not
# put. Anything else in $1 is left where it is. Status 1 when $1 is not a
# real directory or a file was not put.
_confs_put_here() {
  local _p _s _n _bad=" " _rc=0
  [[ -d "${1}" && ! -L "${1}" ]] || return 1
  for _p in maps rest; do
    for _s in "${1}"/*.conf; do
      _n="${_s##*/}"
      if [[ "${_n}" == *.http.conf ]]; then
        [[ "${_p}" == "maps" ]] || continue
      else
        [[ "${_p}" == "rest" ]] || continue
      fi
      [[ -f "${_s}" && ! -L "${_s}" ]] || continue
      [[ "$(stat -c %h -- "${_s}" 2> /dev/null)" == "1" ]] || continue
      [[ "${_n%.conf}" =~ ${_site_name_regex} ]] || continue
      if [[ "${_n}" == *.srv.conf && "${_bad}" == *" ${_n%.srv.conf} "* ]]; then
        _rc=1
        continue
      fi
      if ! _conf_put_file_here "${_s}" "${_n}"; then
        _rc=1
        [[ "${_n}" != *.http.conf ]] || _bad="${_bad}${_n%.http.conf} "
      fi
    done
  done
  return "${_rc}"
}
# Every ./*.conf of the current (pinned) directory removed, the gates
# (*.srv.conf) before the maps they read. Prints yes when there was one.
_confs_drop_here() {
  local _f _any=""
  for _f in ./*.srv.conf ./*.conf; do
    [[ -e "${_f}" ]] || continue
    rm -f -- "${_f}"
    _any="yes"
  done
  [[ -z "${_any}" ]] || echo "yes"
}
# Status 0 when the current (pinned) directory holds a ./*.conf.
_confs_any_here() {
  local _f
  for _f in ./*.conf; do
    [[ -e "${_f}" ]] && return 0
  done
  return 1
}
# Every ./*.conf of the current (pinned) directory that is not kept removed,
# the gates (*.srv.conf) first: $1 = what the log calls one, $2 = where, $3 =
# the suffix a kept name leaves off, then the kept names.
_prune_here() {
  local _what="$1" _where="$2" _x="$3" _f _base _keep _s
  shift 3
  for _f in ./*.srv.conf ./*.conf; do
    [[ -e "${_f}" ]] || continue
    _base="${_f#./}"
    _base="${_base%"${_x}"}"
    _keep=""
    for _s in "$@"; do
      [[ "${_s}" == "${_base}" ]] && _keep="yes" && break
    done
    if [[ -z "${_keep}" ]]; then
      rm -f -- "${_f}"
      echo "Pruned stale ${_what}: ${_base}${_x} (${_where})"
    fi
  done
}
# The names $2... of the current (pinned) directory packed as they are (a
# link stays a link, never followed; holes skipped, not read) into the
# root-only file $1, whole within 60 seconds and 32 MiB. Status 1 otherwise.
_snap_here() {
  local _o="${1}" _rc
  shift
  timeout 60 tar --sparse -czf - -- "$@" 2> /dev/null | head -c 33554433 > "${_o}"
  _rc="${PIPESTATUS[0]}"
  [[ "${_rc}" == "0" || "${_rc}" == "1" ]] || return 1
  [[ "$(stat -c %s -- "${_o}" 2> /dev/null || echo 33554433)" -le 33554432 ]]
}
# The names $4... of the real directory $1 packed as _snap_here packs them,
# then put as $3 in the real directory $2.
_snap_store() {
  local _s="${1}" _d="${2}" _n="${3}"
  shift 3
  rm -f -- "${_work}/snap.tgz"
  _acct_in_real_dir "${_s}" _snap_here "${_work}/snap.tgz" "$@" \
    && _acct_in_real_dir "${_d}" _conf_put_file_here "${_work}/snap.tgz" "${_n}"
}
# The members $4... of the root-only directory $1 packed, proved readable,
# then put as $3 in the real directory $2. Status 1 when one step failed.
_lg_store() {
  local _s="${1}" _d="${2}" _n="${3}"
  shift 3
  rm -f -- "${_s}.tgz"
  tar -czf "${_s}.tgz" -C "${_s}" -- "$@" 2> /dev/null \
    && tar -tzf "${_s}.tgz" &> /dev/null \
    && _acct_in_real_dir "${_d}" _conf_put_file_here "${_s}.tgz" "${_n}"
}
# The archive $1 (root's own copy) unpacked into the fresh root-only
# directory $2: names and contents only, never an owner or a mode, and only
# when it unpacks whole within 32 MiB, counted as the files it made would
# be written out, holes included. Status 1 otherwise.
_lg_unpack() {
  local _rc _sz
  rm -rf -- "${2}" "${2}.tar"
  mkdir -m 0700 -- "${2}" || return 1
  gzip -dc 2> /dev/null < "${1}" | head -c 33554433 > "${2}.tar"
  _rc="${PIPESTATUS[0]}"
  [[ "${_rc}" == "0" ]] || return 1
  [[ "$(stat -c %s -- "${2}.tar" 2> /dev/null || echo 33554433)" -le 33554432 ]] || return 1
  tar -tf "${2}.tar" &> /dev/null \
    && tar -xf "${2}.tar" -C "${2}" --no-same-owner --no-same-permissions &> /dev/null \
    || return 1
  _sz="$(du -sbl -- "${2}" 2> /dev/null | cut -f1)"
  [[ "${_sz}" =~ ^[0-9]+$ ]] && [[ "${_sz}" -le 33554432 ]]
}
# The last-good archive $2 of the real directory $1 copied out as
# _acct_copy_here copies and unpacked as _lg_unpack unpacks into $3.
# Status 1 when it is not there whole.
_lg_fetch() {
  _acct_in_real_dir "${1}" _acct_copy_here "${2}" "${3}.tgz" \
    && _lg_unpack "${3}.tgz" "${3}"
}

# An ALRT for the operator: each line $3... printed, and once a day for the
# condition $1 a dated line with the subject $2 in
# /var/log/boa/nginx.incident.log and a mail to _MY_EMAIL unless
# _INCIDENT_REPORT is OFF. Cron discards this tool's output, so the printed
# lines alone reach nobody. The box config is read with grep: sourcing it
# would set its variables in this run. Each value is taken as sourcing sets
# it: the last definition, without the trailing " #..." comment the
# documented template puts after each setting.
_policy_alert() {
  local _stamp="/run/nginx_policy_alert.${1//[^a-zA-Z0-9._-]/_}" _sub="${2}"
  local _log="/var/log/boa/nginx.incident.log" _l _lvl _mail _host
  shift 2
  for _l in "$@"; do
    echo "ALRT: ${_l}"
  done
  [[ -z "$(find "${_stamp}" -mmin -1440 2> /dev/null)" ]] || return 0
  # a stamp that cannot be written fails open: the alert matters more
  touch "${_stamp}" 2> /dev/null
  mkdir -p "${_log%/*}" 2> /dev/null
  echo "$(date) ${_sub}: $*" >> "${_log}"
  _lvl="$(grep -E '^[[:space:]]*(export[[:space:]]+)?_INCIDENT_REPORT=' \
    /root/.barracuda.cnf 2> /dev/null | tail -n 1 \
    | sed -E 's/^[^=]*=//; s/[[:space:]]+#.*$//' | tr -cd 'A-Za-z')"
  _lvl="${_lvl^^}"
  [[ "${_lvl}" != "OFF" && "${_lvl}" != "NO" ]] || return 0
  _mail="$(grep -E '^[[:space:]]*(export[[:space:]]+)?_MY_EMAIL=' \
    /root/.barracuda.cnf 2> /dev/null | tail -n 1 \
    | sed -E 's/^[^=]*=//; s/[[:space:]]+#.*$//' | tr -d "\"' \\\\")"
  if [[ -z "${_mail}" ]] || ! command -v s-nail > /dev/null 2>&1; then
    return 0
  fi
  _host="$(tr -d '\n' 2> /dev/null < /etc/hostname)"
  [[ -n "${_host}" ]] || _host="$(hostname -f 2> /dev/null)"
  # the mailer, and a delivery it may leave running, never holds the shared
  # nginx-config lock (fd 9)
  printf '%s\n' "${_sub} on ${_host}" "" "$@" "" "Logged to ${_log}" "" "--" \
    "This email has been sent by a BOA nginx policy tool" \
    | s-nail -s "ALERT [${_host}]: ${_sub}" "${_mail}" > /dev/null 2>&1 9>&-
  return 0
}

_work="$(mktemp -d /run/.ai_policy.XXXXXX 2> /dev/null)" \
  || { echo "Cannot create a work directory in /run; skipping this run."; exit 1; }
trap 'rm -rf -- "${_work}"' EXIT

# An account's change reloads the box-wide nginx at most once in
# _ACCT_RELOAD_SECS for this tool: a change inside that time waits, its
# markers untouched, for the first pass after it, which judges it afresh. The
# account's last reload is a root-only stamp beside its restart requests'.
_ACCT_RELOAD_SECS=900
_ACCT_REQ_DIR="/run/boa_acct_requests"
_RELOAD_TOOL="ai_policy"
# Status 0 while the account $1's last reload by this tool is younger than
# the allowance; a held change is said once. Root's own run that must apply at
# once (edgetest, a run by hand) sets _ACCT_RELOAD_HOLD=NO in its environment.
_acct_reload_held() {
  local _st="${_ACCT_REQ_DIR}/${_RELOAD_TOOL}.${1}" _ts _now
  [[ "${_ACCT_RELOAD_HOLD:-}" == "NO" ]] && return 1
  _now=$(date +%s)
  _ts=$(tr -dc '0-9' 2> /dev/null < "${_st}")
  [[ "${_ts}" =~ ^[1-9][0-9]{0,11}$ ]] || return 1
  (( _now - _ts >= 0 && _now - _ts < _ACCT_RELOAD_SECS )) || return 1
  if [[ ! -e "${_st}.noted" ]]; then
    : > "${_st}.noted"
    echo "${_RELOAD_TOOL} change of ${1} waits: its last reload was under $(( _ACCT_RELOAD_SECS / 60 )) minutes ago."
  fi
  return 0
}
_acct_reload_stamp() {
  mkdir -p -m 0700 "${_ACCT_REQ_DIR}" 2> /dev/null
  date +%s > "${_ACCT_REQ_DIR}/${_RELOAD_TOOL}.${1}"
  rm -f "${_ACCT_REQ_DIR}/${_RELOAD_TOOL}.${1}.noted"
}

# The fragments in the real directory $3 replaced by those of the last-good
# archive $2 in the real directory $1. The archive is proved whole before
# anything on disk is deleted: one that does not unpack whole leaves the
# fragments as they are, status 1. A put that fails after the drop alerts
# for the running _process_instance's root.
_ai_revert() {
  _lg_fetch "${1}" "${2}" "${_work}/lg" || return 1
  _acct_in_real_dir "${3}" _confs_drop_here > /dev/null
  if ! _acct_in_real_dir "${3}" _confs_put_here "${_work}/lg"; then
    _policy_alert "ai_policy.restore.${_root}" \
      "ai_policy: restoring the last-good backup FAILED (${_root})" \
      "restoring ${1}/${2} FAILED after the fragments were removed."
  fi
  return 0
}

_process_instance() {
  local _root="$1"
  local _input_file="${_root}/static/control/ai/policy.txt"
  local _ai_path="${_root}/config/includes/ai_policy"
  local _backup_dir="${_root}/undo"
  local _current_name=".nginx_ai_policy.current.bak.tar.gz"
  local _last_good_name=".nginx_ai_policy.last_good.bak.tar.gz"
  local _last_good_backup="${_backup_dir}/${_last_good_name}"
  local _new="${_work}/new" _ctrl="${_work}/ctrl" _mk="${_work}/mk"

  # Only instances with a real includes dir. An instance without the control
  # file keeps the global defaults: the fragments a file since deleted left
  # are removed as a file with no site lines would remove them, and one that
  # never had a file has none and stops here. A missing control folder is
  # not a deletion (an instance being moved or restored), so nothing is
  # touched then, and neither is a control folder that is not the account's
  # own (another account's login can put one there while the account is on
  # the box-wide group): a file it lacks is not the account's deletion.
  [[ -d "${_root}/config/includes" ]] || return 0
  local _nofile=""
  if [[ ! -f "${_input_file}" ]]; then
    [[ -d "${_root}/static/control" ]] || return 0
    _acct_in_real_dir "${_root}/static/control" _acct_own_dir_here "${_root##*/}" || return 0
    _acct_in_real_dir "${_ai_path}" _confs_any_here || return 0
    _nofile="yes"
  fi

  # Change-gate: control-file mtime + emit version. The markers are copied
  # out of their real directory in one pass; one that is not there, not a
  # regular file, or in a directory that is not real reads as none, and so
  # does a time that is not a number: it is compared as a number.
  local _current_mod_time _last_mod_time _last_version
  if [[ -z "${_nofile}" ]]; then
    _current_mod_time=$(stat -c %Y "${_input_file}" 2>/dev/null) || return 0
    rm -rf -- "${_mk}"
    mkdir -m 0700 -- "${_mk}" || return 1
    _acct_in_real_dir "${_ai_path}" _acct_copies_here "${_mk}" .policy_last_mod_time .emit_version
    _line_get _last_mod_time "${_mk}/.policy_last_mod_time"
    [[ "${_last_mod_time}" =~ ^[0-9]+$ ]] || _last_mod_time=0
    _line_get _last_version "${_mk}/.emit_version"
    if [[ "${_current_mod_time}" -le "${_last_mod_time}" && "${_last_version}" == "${_emit_version}" ]]; then
      return 0
    fi
  fi
  _acct_reload_held "${_root##*/}" && return 0

  _acct_in_real_dir "${_root}/config/includes" mkdir -p ./ai_policy 2> /dev/null
  _acct_in_real_dir "${_root}" mkdir -p ./undo 2> /dev/null
  if ! _acct_in_real_dir "${_ai_path}" true || ! _acct_in_real_dir "${_backup_dir}" true; then
    echo "ai_policy/ or undo/ of ${_root} is not a real directory; skipped."
    return 0
  fi
  # The control file is read only as the copy taken from its real directory,
  # and only as the account's own (_acct_own_copy_here); no file reads as an
  # empty one.
  if [[ -n "${_nofile}" ]]; then
    : > "${_ctrl}" || return 1
  elif ! _acct_in_real_dir "${_input_file%/*}" _acct_own_copy_here "${_input_file##*/}" "${_ctrl}" "${_root##*/}"; then
    echo "The control file of ${_root} is not the account's own regular file in a real directory; skipped."
    return 0
  fi

  # Back up the instance's current fragments before regenerating.
  _snap_store "${_ai_path}" "${_backup_dir}" "${_current_name}" .

  # Generate fragments; track configured sites for pruning. The work dir is
  # 0755 so the last-good archive packed from it carries the mode the live
  # directory has.
  local -a _configured=()
  local _line _flag _site _body
  rm -rf -- "${_new}"
  mkdir -m 0755 -- "${_new}" || return 1
  while LC_ALL=C IFS= read -r _line || [[ -n "${_line}" ]]; do
    _line="${_line%%#*}"
    [[ -z "${_line// /}" ]] && continue
    read -ra _fields <<< "${_line}"
    _site=$(echo "${_fields[0]}" | tr '[:upper:]' '[:lower:]')
    if [[ ! ${_site} =~ ${_site_name_regex} ]]; then
      echo "Invalid site name: ${_site} (${_root}). Skipping."
      continue
    fi
    _body=""
    for _flag in "${_fields[@]:1}"; do
      case "${_flag}" in
        train-allow)   _body+="set \$ai_train_allow 1;"$'\n' ;;
        evasive-allow) _body+="set \$ai_evasive_allow 1;"$'\n' ;;
        search-block)  _body+="if (\$is_ai_search)  { return 444; }"$'\n' ;;
        user-block)    _body+="if (\$is_ai_user)    { return 444; }"$'\n' ;;
        utility-block) _body+="if (\$is_ai_utility) { return 444; }"$'\n' ;;
        *) echo "Unknown policy flag '${_flag}' for ${_site} (${_root}). Skipping flag." ;;
      esac
    done
    if [[ -z "${_body}" ]]; then
      echo "No valid policy flags for ${_site} (${_root}); no fragment written."
      continue
    fi
    {
      echo "# Generated by /var/xdrago/ai_policy.sh — DO NOT EDIT BY HAND."
      echo "# Per-site AI policy for ${_site}."
      printf '%s' "${_body}"
    } > "${_new}/${_site}.conf"
    _configured+=("${_site}")
  done < "${_ctrl}"

  if ! _acct_in_real_dir "${_ai_path}" _confs_put_here "${_new}"; then
    echo "Could not put every AI policy fragment in ${_ai_path}; retrying next run."
    return 1
  fi

  # Prune fragments for sites no longer present in the control file.
  _acct_in_real_dir "${_ai_path}" _prune_here "AI policy fragment" "${_root}" .conf \
    "${_configured[@]}"

  if _nginx_held_down; then
    if [[ -n "${_nofile}" ]]; then
      # no file, no markers: a file put back later is always read
      _acct_in_real_dir "${_ai_path}" rm -f -- ./.policy_last_mod_time ./.emit_version
    else
      _acct_in_real_dir "${_ai_path}" _acct_put_pairs_here \
        .policy_last_mod_time "${_current_mod_time}" .emit_version "${_emit_version}"
    fi
    echo "AI policy written (${_root}); replication standby -- reload skipped (web tier held)."
    return 0
  fi

  # Validate the whole host nginx config; revert THIS instance on failure.
  local _ct
  _acct_reload_stamp "${_root##*/}"
  _ct=$(service nginx configtest 2>&1)
  if [[ $? -ne 0 ]]; then
    echo "Nginx configtest failed after AI policy update (${_root}): ${_ct}"
    if [[ -f "${_last_good_backup}" ]]; then
      echo "Reverting ${_root} AI policy to last known good."
      if _ai_revert "${_backup_dir}" "${_last_good_name}" "${_ai_path}"; then
        service nginx reload
      else
        _policy_alert "ai_policy.refused.${_root}" \
          "ai_policy: last-good backup unreadable, fragments kept (${_root})" \
          "last-good backup ${_last_good_backup} is unreadable -- keeping the" \
          "fragments now on disk rather than deleting them for an archive" \
          "that cannot be restored. Fix ${_input_file} and re-run."
      fi
    fi
    return 1
  fi

  if ! service nginx reload; then
    echo "Nginx reload failed after AI policy update (${_root}); reverting."
    if [[ -f "${_last_good_backup}" ]]; then
      if _ai_revert "${_backup_dir}" "${_last_good_name}" "${_ai_path}"; then
        service nginx reload
      else
        _policy_alert "ai_policy.refused.${_root}" \
          "ai_policy: last-good backup unreadable, fragments kept (${_root})" \
          "last-good backup ${_last_good_backup} is unreadable -- fragments left in place."
      fi
    fi
    return 1
  fi

  # Success: refresh this instance's last-good backup + change-gate markers.
  _lg_store "${_new}" "${_backup_dir}" "${_last_good_name}" .
  if [[ -n "${_nofile}" ]]; then
    _acct_in_real_dir "${_ai_path}" rm -f -- ./.policy_last_mod_time ./.emit_version
    echo "AI policy removed (${_root}): no control file, the global defaults apply; Nginx reloaded."
    return 0
  fi
  _acct_in_real_dir "${_ai_path}" _acct_put_pairs_here \
    .policy_last_mod_time "${_current_mod_time}" .emit_version "${_emit_version}"
  echo "AI policy updated (${_root}): ${_configured[*]:-none}; Nginx reloaded."
  return 0
}

# Loop over every Octopus instance. Real instances carry tools/drush; the
# BOA-canonical instance test (see autosymlink) transparently skips every
# non-instance pseudo-dir (arch, all, legacy, global, static, custom, …).
for _root in /data/disk/*; do
  [[ -d "${_root}" && -e "${_root}/tools/drush" ]] || continue
  _process_instance "${_root}"
done

exit 0
