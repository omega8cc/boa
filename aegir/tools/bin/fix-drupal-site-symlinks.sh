#!/bin/bash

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

# Help menu
print_help() {
cat <<-HELP
This script converts a single Drupal site's files/private directories into
symlinks pointing at the per-account static store, by invoking the BOA
autosymlink tool in its narrow single-site mode. It is the NOPASSWD-sudo entry
point used by Provision (clone task) so the unprivileged Ægir/Octopus user can
trigger the conversion for ONE site WITHOUT being able to reach autosymlink's
global batch/live modes (which operate on every account on the box).

  --site:    Site URL (e.g. example.com). Required.
  --account: Owning Octopus account dir name (e.g. o1). Optional. A tenant is
             held to its own account either way; for root and the master's
             user autosymlink resolves it from the vhost+alias pair when omitted.
  --force-unshare: Break an inherited cross-account files symlink even if a
             share control file exists. Used by the clone task so a freshly
             cloned site gets its own separate copy (it never opted into sharing).

  --archive-store: Set the site's whole per-account store aside into
             static/files/.archived/<stamp>/<site>/ (never deleted). Used by
             the delete task, before the site's alias goes, so the live name
             is clean at once instead of at the next nightly sweep, and by
             the install, clone and rename tasks for a store left at the
             name they are about to take (with --account, the caller's own).
Usage: (sudo) ${0##*/} --site=URL [--account=oNNN] [--force-unshare|--archive-store]
HELP
exit 0
}

if [ "$(id -u)" != 0 ]; then
  printf "Error: You must run this with sudo or root.\n"
  exit 1
fi

# Fixed, hardcoded target. The caller can only influence WHICH site/account is
# passed through, never the autosymlink mode, so this entry point cannot be
# coaxed into a global batch/live run.
_AUTOSYMLINK="/opt/local/bin/autosymlink"

_site=""
_account=""
_force_unshare="NO"
_archive_store="NO"

# Parse named arguments only; reject anything else fail-closed.
while [ "$#" -gt 0 ]; do
  case "$1" in
    --site=*)    _site="${1#*=}" ;;
    --account=*) _account="${1#*=}" ;;
    --force-unshare) _force_unshare="YES" ;;
    --archive-store) _archive_store="YES" ;;
    --help)      print_help ;;
    *)
      printf "Error: Invalid argument, run --help for valid arguments.\n"
      exit 1
      ;;
  esac
  shift
done

# Fail-closed token validation (mirror autosymlink narrow mode): reject empty,
# traversal, path separators, and anything outside the expected charset before
# the value is passed to a root-level tool.
case "${_site}" in
  ""|*..*|*/*)
    printf "Error: missing or invalid --site.\n"
    exit 1
    ;;
esac
if ! printf '%s' "${_site}" | grep -qE '^[a-z0-9][a-z0-9._-]*$'; then
  printf "Error: invalid --site token.\n"
  exit 1
fi

if [ -n "${_account}" ]; then
  case "${_account}" in
    *..*|*/*)
      printf "Error: invalid --account.\n"
      exit 1
      ;;
  esac
  if ! printf '%s' "${_account}" | grep -qE '^[A-Za-z0-9._-]+$'; then
    printf "Error: invalid --account token.\n"
    exit 1
  fi
fi

# Caller-scope: an Octopus tenant may only convert a site that lives in ITS OWN
# account tree. autosymlink narrow mode trusts a caller-supplied --account
# (_ACCOUNT_DIR=/data/disk/<account>) and, when it is omitted, resolves the owner
# by scanning every /data/disk/* -- so without this gate tenant o1 could pass a
# victim --site (and/or --account=o2) to drive this root-run conversion/unshare
# against another tenant. Derive the sudo identity: a per-tenant caller (home
# /data/disk/oN) may only act on a site whose Drush alias -- the authoritative
# "owned here" marker -- exists under its OWN account, any explicit --account
# must name it, and with none it is passed its own, never the scan: the account
# can make a file of any name in its .drush, so the alias alone proves nothing
# about whose site the scan would find. aegir (master) and a direct root run are
# trusted. Rejection here is non-fatal to Provision (it logs a warning and leaves
# the site as plain dirs).
_caller="${SUDO_USER:-}"
_tenant_call="NO"
if [ -n "${_caller}" ]; then
  _caller_home=$(getent passwd "${_caller}" 2>/dev/null | cut -d: -f6)
  _caller_home="${_caller_home%/}"
  case "${_caller_home}" in
    /data/disk/*)
      _tenant_call="YES"
      _caller_acct="${_caller_home##*/}"
      if [ -n "${_account}" ] && [ "${_account}" != "${_caller_acct}" ]; then
        printf "Error: --account '%s' is not the caller's own account '%s'.\n" "${_account}" "${_caller_acct}" >&2
        exit 1
      fi
      # -f follows symlinks and ~oN/.drush is owned by the account (owner oN,
      # 0710), so a link planted here would let the caller nominate another
      # account's alias -- and with it another account's site_path; refuse a
      # link that leaves this .drush dir. The account's OWN control panel has
      # no per-site alias of its own: its alias is hostmaster.alias.drushrc.php
      # (the <panel-fqdn> symlink to it was a crutch that manage_ltd_users.sh
      # now purges, and it never existed during the install's first verify),
      # so the panel is recognised by the uri that alias carries.
      _alias_f="/data/disk/${_caller_acct}/.drush/${_site}.alias.drushrc.php"
      _alias_r=$(_path_real "${_alias_f}" 2>/dev/null)
      case "${_alias_r}" in
        "/data/disk/${_caller_acct}/.drush/"*) ;;
        *) _alias_r="" ;;
      esac
      if [ -z "${_alias_r}" ] || [ ! -f "${_alias_r}" ]; then
        _hm_f="/data/disk/${_caller_acct}/.drush/hostmaster.alias.drushrc.php"
        _hm_r=$(_path_real "${_hm_f}" 2>/dev/null)
        case "${_hm_r}" in
          "/data/disk/${_caller_acct}/.drush/"*) ;;
          *) _hm_r="" ;;
        esac
        if [ -n "${_hm_r}" ] && [ -f "${_hm_r}" ]; then
          # Read inside the directory it resolved to, entered for real, at
          # most 1 MiB and never through a link or from a FIFO put at the
          # name since.
          _hm_uri=$(cd -P -- "${_hm_r%/*}" 2>/dev/null \
            && [ "$(/bin/pwd -P)" = "${_hm_r%/*}" ] \
            && timeout 10 dd if="./${_hm_r##*/}" \
              iflag=nofollow,nonblock,fullblock bs=1048576 count=1 \
              status=none 2>/dev/null \
            | sed -n "s/.*'uri' *=> *'\([^']*\)'.*/\1/p" 2>/dev/null | head -1)
          if [ -n "${_hm_uri}" ] && [ "${_hm_uri}" = "${_site}" ]; then
            _alias_r="${_hm_r}"
          fi
        fi
      fi
      if [ -z "${_alias_r}" ] || [ ! -f "${_alias_r}" ]; then
        # A store at a name no site of the account carries: a clone's or a
        # rename's new name has no alias until the copy is made, and a Delete
        # may run after the alias went. The caller may set such a store aside
        # and nothing else: --archive-store alone, --account naming its own
        # account, a real directory at the store's name; a conversion or an
        # unshare still needs the alias. autosymlink keeps its own guards on
        # the move (the operator's switch, a share control file, a site still
        # reading the store), and a live site of the account always has its
        # alias, so this opens nothing the alias path did not allow.
        _store_d="/data/disk/${_caller_acct}/static/files/${_site}"
        if [ "${_archive_store}" = "YES" ] && [ "${_force_unshare}" = "NO" ] \
          && [ "${_account}" = "${_caller_acct}" ] \
          && [ -d "${_store_d}" ] && [ ! -L "${_store_d}" ]; then
          :
        else
          printf "Error: site '%s' is not owned by the caller account '%s'.\n" "${_site}" "${_caller_acct}" >&2
          exit 1
        fi
      fi
      # With no --account a site is one with its vhost as well as its alias, as
      # the scan asks; an explicit --account is trusted on the alias alone (an
      # install's hook, before the first Verify), so one the scan would have
      # passed over stops here.
      if [ -z "${_account}" ]; then
        if [ ! -f "/data/disk/${_caller_acct}/config/server_master/nginx/vhost.d/${_site}" ]; then
          printf "Site '%s' has no vhost under %s; nothing to do.\n" "${_site}" "${_caller_acct}"
          exit 0
        fi
        _account="${_caller_acct}"
      fi
      ;;
    /var/aegir)
      : # master aegir: trusted (narrow autosymlink only handles /data/disk sites)
      ;;
    *)
      printf "Error: unexpected sudo caller '%s' (home '%s'); refusing.\n" "${_caller}" "${_caller_home}" >&2
      exit 1
      ;;
  esac
fi

if [ ! -x "${_AUTOSYMLINK}" ]; then
  printf "Error: autosymlink not found at %s\n" "${_AUTOSYMLINK}"
  exit 1
fi

# Narrow single-site apply only. autosymlink itself re-validates the tokens,
# resolves the owning account by the vhost+alias pair when it is given none (a
# tenant always gives its own, above), refuses a site_path outside the account,
# runs a per-site clean dry-run before any change, and never touches the global
# state file.
# Build the fixed argument list (the parser already consumed our own args).
set -- --site "${_site}"
if [ -n "${_account}" ]; then
  set -- "$@" --account "${_account}"
fi
if [ "${_force_unshare}" = "YES" ]; then
  set -- "$@" --force-unshare
fi
if [ "${_archive_store}" = "YES" ]; then
  set -- "$@" --archive-store
fi
set -- "$@" --apply

# A tenant's call reads back its exit status and nothing else: the tool's lines
# say what root found on paths the account chose. They stay in the tool's log and
# the operator's mail; Provision reads only the status.
if [ "${_tenant_call}" = "YES" ]; then
  exec "${_AUTOSYMLINK}" "$@" > /dev/null 2>&1
fi
exec "${_AUTOSYMLINK}" "$@"
