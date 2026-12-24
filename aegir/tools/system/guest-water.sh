#!/bin/bash

export HOME=/root
export SHELL=/bin/bash
export PATH=/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin:/usr/libexec

[ -d "/var/backups/csf/water" ] || mkdir -p /var/backups/csf/water

# BOA-canonical fetch options (the shared _crlGet): verified TLS, follow up to 3
# redirects, --fail so an HTTP error yields no body (an error page is never parsed
# as ranges), retry transient failures, iCab UA.
_crlGet="-L --max-redirs 3 -s --fail --retry 9 --retry-delay 9 -A iCab"

# Strict IPv4 / IPv4-CIDR validation. These lists feed the csf ALLOW whitelist,
# so only value-valid addresses (each octet 0-255, prefix 8-32) may be written:
# a merely digit-shaped token from a provider format change or a poisoned/garbage
# response (e.g. 999.1.1.1/99) must never reach the firewall. The prefix floor
# is /8: no provider publishes a range wider than that, and a /0-/7 that slipped
# through a mangled or hostile body would open the web ports to (most of) the
# IPv4 internet ahead of every deny -- the same floor logic the IPv6 validator
# applies to /0. _emit_valid_ips filters a candidate list on stdin and logs what
# it drops (same intent as the octet check already guarding the DHCP path below).
_ipv4_octet="(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])"
_is_ipv4_or_cidr() { [[ "$1" =~ ^(${_ipv4_octet}\.){3}${_ipv4_octet}(/(3[0-2]|[12][0-9]|[89]))?$ ]]; }
_emit_valid_ips() {
  local _x
  for _x in $(cat); do
    if _is_ipv4_or_cidr "${_x}"; then
      echo "${_x}"
    else
      echo "water: skipping invalid range: ${_x}" >&2
    fi
  done
}

# Strict IPv6 / IPv6-CIDR validation for the nginx-native v6 allow store below:
# the same address grammar scan_nginx.sh and nginx_deny6.sh accept (a strict
# subset of what nginx parses), so a merely colon-shaped token from a provider
# format change can never reach the whitelist. Prefix /1-/128; a bare address
# means an exact host. /0 is refused — it would whitelist the entire IPv6
# internet.
_ipv6_hex="[0-9A-Fa-f]{1,4}"
_ipv6_v4tail="(${_ipv4_octet}\.){3}${_ipv4_octet}"
_ipv6_addr="((${_ipv6_hex}:){7}${_ipv6_hex}|(${_ipv6_hex}:){1,7}:|(${_ipv6_hex}:){1,6}:${_ipv6_hex}|(${_ipv6_hex}:){1,5}(:${_ipv6_hex}){1,2}|(${_ipv6_hex}:){1,4}(:${_ipv6_hex}){1,3}|(${_ipv6_hex}:){1,3}(:${_ipv6_hex}){1,4}|(${_ipv6_hex}:){1,2}(:${_ipv6_hex}){1,5}|${_ipv6_hex}:((:${_ipv6_hex}){1,6})|:((:${_ipv6_hex}){1,7}|:)|::(ffff(:0{1,4})?:)?${_ipv6_v4tail}|(${_ipv6_hex}:){1,4}:${_ipv6_v4tail})"
_is_ipv6_or_cidr() { [[ "$1" =~ ^${_ipv6_addr}(/(12[0-8]|1[01][0-9]|[1-9][0-9]|[1-9]))?$ ]]; }
_emit_valid_ips6() {
  local _x
  for _x in $(cat); do
    if _is_ipv6_or_cidr "${_x}"; then
      echo "${_x}"
    else
      echo "water: skipping invalid IPv6 range: ${_x}" >&2
    fi
  done
}

# nginx-native IPv6 allow store consumed by scan_nginx's _is_whitelisted_ip:
# csf.allow cannot hold an IPv6 entry (csf is IPv4-only), so the published
# crawler ipv6Prefix ranges land here instead and exempt a legitimate IPv6
# crawler from the adaptive IDS scoring and the nginx-native v6 ban. Same
# remove-tagged-then-add refresh model as the csf.allow providers, with one
# deliberate difference: an empty fetch (endpoint down, format change) KEEPS
# the provider's existing entries — a failed refresh must never strip
# whitelist protection from a live crawler range. Untagged (manual operator)
# lines are never touched.
_WEB6_ALLOW="/var/xdrago/monitor/log/web6.allow"
_update_web6_allow() {
  local _tag="${1}" _list="${2}" _IP6
  [ -d "${_WEB6_ALLOW%/*}" ] || mkdir -p "${_WEB6_ALLOW%/*}"
  [ -f "${_WEB6_ALLOW}" ] || touch ${_WEB6_ALLOW}
  if [ -z "${_list}" ]; then
    echo "water: empty ${_tag} IPv6 list; keeping existing ${_WEB6_ALLOW} entries"
    return 0
  fi
  if [ ! -e "/etc/boa/.whitelist.dont.cleanup.cnf" ]; then
    echo removing ${_tag} ips from ${_WEB6_ALLOW}
    sed -i "/ # ${_tag} ips$/d" ${_WEB6_ALLOW}
    wait
  fi
  for _IP6 in ${_list}; do
    if ! grep -qF "${_IP6} # ${_tag}" ${_WEB6_ALLOW} 2>/dev/null; then
      echo "${_IP6} not yet listed in ${_WEB6_ALLOW}"
      echo "${_IP6} # ${_tag} ips" >> ${_WEB6_ALLOW}
    else
      echo "${_IP6} already listed in ${_WEB6_ALLOW}"
    fi
  done
}

# Escape dots so an IP can be used safely in a regex (dots are wildcards
# there — 1.2.3.4 would otherwise match 112.3.4).
_rx() {
  local _s="${1}"
  echo "${_s//./\\.}"
}

# Strict IPv4 for ban/promotion candidates: the archive logs are
# attacker-adjacent input, so only a value-valid address outside the
# reserved ranges (0/8, 127/8 loopback, 224+ multicast) may ever steer
# a csf -d at an address.
_is_ipv4_strict() {
  local _ip="${1}"
  [[ "${_ip}" =~ ^(${_ipv4_octet}\.){3}${_ipv4_octet}$ ]] || return 1
  local _o1="${_ip%%.*}"
  (( _o1 == 0 || _o1 == 127 || _o1 >= 224 )) && return 1
  return 0
}

# Return 0 if any CIDR block read from stdin covers the IP: one awk pass over
# the blocks. The shell loop it replaces forked a subshell per block for the
# address arithmetic, 500 forks per address on a box whose csf.allow carries
# the provider ranges, which held the daily sweep at three addresses a
# second. The rules are the loop's: a prefix of 1 to 31, a dotted-quad
# network of up to three digits an octet, the address arithmetic wrapped at
# 32 bits, the top prefix bits compared. Digit strings read as the shell's
# arithmetic read them: a leading zero makes the value octal, and an 8 or 9
# after it is an error, which skips the block (in the address: nothing
# matches). An empty octet is 0, as in the shell; a non-digit octet, which
# the shell read as a variable name, matches nothing here -- the blocks
# arrive pre-filtered to digits and every caller validates the address.
_cidr_covers_ip() {
  awk -v ip="${1}" '
    function sh_int(s,  v, i) {
      if (s == "") return 0
      if (s !~ /^[0-9]+$/) return -1
      if (s ~ /^0[0-9]/) {
        if (s ~ /[89]/) return -1
        v = 0
        for (i = 2; i <= length(s); i++) v = v * 8 + substr(s, i, 1)
        return v
      }
      return s + 0
    }
    function to_int(q,  o, n, a, b, c, d) {
      n = split(q, o, ".")
      if (n > 4) return -1
      a = sh_int(o[1]); b = sh_int(o[2]); c = sh_int(o[3]); d = sh_int(o[4])
      if (a < 0 || b < 0 || c < 0 || d < 0) return -1
      return (a * 16777216 + b * 65536 + c * 256 + d) % 4294967296
    }
    BEGIN { ipn = to_int(ip); if (ipn < 0) exit 1 }
    {
      n = index($0, "/")
      if (n == 0) next
      net = $0
      sub(/\/[^\/]*$/, "", net)
      pfx = substr($0, n + 1)
      if (pfx !~ /^[0-9]+$/) next
      pfx = sh_int(pfx)
      if (pfx < 1 || pfx > 31) next
      if (net !~ /^[0-9][0-9]?[0-9]?\.[0-9][0-9]?[0-9]?\.[0-9][0-9]?[0-9]?\.[0-9][0-9]?[0-9]?$/) next
      netn = to_int(net)
      if (netn < 0) next
      div = 2 ^ (32 - pfx)
      if (int(ipn / div) == int(netn / div)) { found = 1; exit }
    }
    END { exit found ? 0 : 1 }'
}

# Membership test against a CSF state file, honouring every entry form CSF
# accepts: plain first-field IP, IP/32, advanced syntax (s=/d=), and covering
# CIDR blocks anywhere in an entry — the same set the per-IP `csf -g` fork
# it replaces used to detect, tested in-shell instead.
_csf_file_matches_ip() {
  local _ip="${1}" _file="${2}"
  local _ip_rx; _ip_rx="$(_rx "${_ip}")"
  [[ -f "${_file}" ]] || return 1
  grep -qE "(^|\|s=|\|d=)${_ip_rx}(/32)?([[:space:]#|]|$)" "${_file}" 2>/dev/null \
    && return 0
  cut -d'#' -f1 "${_file}" 2>/dev/null \
    | grep -oE '([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}' \
    | sort -u \
    | _cidr_covers_ip "${_ip}"
}

# Return 0 if the IP has an active temp allow (any port).
# /var/lib/csf/csf.tempallow line format: epoch|ip|port|direction|ttl|comment
_is_temp_allowed() {
  local _ip="${1}"
  [[ -f "/var/lib/csf/csf.tempallow" ]] || return 1
  awk -F'|' -v ip="${_ip}" \
    '$2 == ip { _found=1; exit } END { exit !_found }' \
    /var/lib/csf/csf.tempallow 2>/dev/null
}

# Every provider refresh below strips its OWN lines before re-adding the fresh
# list, and the strip matches the exact tag shape it writes (" # <tag> ips" at
# the end of the line, " # migration proxy" for the proxy) -- never the bare
# provider word anywhere in the line. That keeps a manual operator line whose
# comment merely mentions a provider untouched and stops one tag swallowing
# another (the old .*site24x7.* pattern wiped the site24x7_extra ranges
# written moments earlier in the same pass, every pass). Every provider is
# allowed on BOTH web ports (ruling 2026-09-09): crawlers, WAF edges and
# monitors all reach the sites over https, and a d=80-only entry leaves 443
# exposed to a csf.deny hit because the per-port ALLOWIN rule precedes the
# all-port DENYIN one. Membership is an exact-line test, never a substring
# of the address: the old grep -F took a manual line carrying the same
# address as "already listed" and skipped the provider's own entry.
_whitelist_ip_pingdom() {
  # Pingdom provides probe IPs in multiple formats:
  #   Plain IPv4 list: https://my.pingdom.com/probes/ipv4  (preferred - no parsing needed)
  #   RSS feed:        https://my.pingdom.com/probes/feed  (fallback - XML parsing required)
  # The plain list is simpler and less fragile; RSS is kept as fallback.
  # Only a line that is nothing but an address counts: an error page served
  # with a 200 in place of the list shows the caller's address somewhere in
  # its text, and taken from anywhere in the body that one token replaced the
  # whole probe list. Such a body now yields nothing and the RSS feed (its
  # own <pingdom:ip> tag as the anchor) or the keep below applies.
  # Fetch BEFORE the tagged-line cleanup: an empty fetch (both endpoints down,
  # format change) must keep the existing entries -- never strip a monitor's
  # probes for a day. Allow both web ports: the probes check https far more
  # often than http, and a d=80-only entry leaves 443 exposed to a csf.deny hit.
  _IPS=$(curl ${_crlGet} https://my.pingdom.com/probes/ipv4 \
    | tr -d '\r' \
    | grep -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$' \
    | sort \
    | uniq 2>&1)
  if [ -z "${_IPS}" ]; then
    echo "pingdom ipv4 endpoint failed, falling back to RSS feed"
    _IPS=$(curl ${_crlGet} https://my.pingdom.com/probes/feed \
      | grep '<pingdom:ip>' \
      | sed 's/.*::.*//g' \
      | sed 's/[^0-9\.]//g' \
      | sort \
      | uniq 2>&1)
  fi
  _IPS=$(echo "${_IPS}" | _emit_valid_ips)
  echo _IPS pingdom list..
  echo ${_IPS}
  if [ -z "${_IPS}" ]; then
    echo "water: empty pingdom list; keeping existing csf.allow entries"
    return 0
  fi
  if [ ! -e "/etc/boa/.whitelist.dont.cleanup.cnf" ]; then
    echo removing pingdom ips from csf.allow
    _NOW=$(date +%y%m%d-%H%M%S)
    cp -a /etc/csf/csf.allow /var/backups/csf/water/csf.allow-pingdom-${_NOW}
    sed -i "/ # pingdom ips$/d" /etc/csf/csf.allow
    wait
  fi
  for _IP in ${_IPS}; do
    for _PORT in 80 443; do
      if ! grep -qF "tcp|in|d=${_PORT}|s=${_IP} # pingdom ips" /etc/csf/csf.allow 2>/dev/null; then
        echo "${_IP} not yet listed for d=${_PORT} in /etc/csf/csf.allow"
        echo "tcp|in|d=${_PORT}|s=${_IP} # pingdom ips" >> /etc/csf/csf.allow
      else
        echo "${_IP} already listed for d=${_PORT} in /etc/csf/csf.allow"
      fi
    done
  done
}

_whitelist_ip_uptimerobot() {
  # UptimeRobot publishes its monitoring addresses as plain text, one host per
  # line, no CIDRs, both families in one file (its IPv4-only twin is the same
  # list minus the v6 hosts), and the identical set as the A/AAAA records of
  # ip.uptimerobot.com. The DNS name is the fallback because it is a different
  # channel from the CDN, not a second URL on the same host.
  # Reference: https://uptimerobot.com/help/locations/
  # One fetch feeds both families: the IPv4 hosts go to csf.allow below, the
  # IPv6 hosts to the nginx-native v6 allow store (csf cannot hold IPv6), so a
  # monitor reaching a Cloudflare-fronted site over v6 is exempt from the IDS
  # scoring and the v6 web ban like every other listed provider.
  # Fetch BEFORE the tagged-line cleanup: an empty fetch (endpoint down,
  # format change) must keep the existing entries -- never strip a monitor's
  # addresses for a day, the same fail-safe the Google refreshes and the v6
  # store carry. Allow both web ports: monitors check https far more often
  # than http, and a d=80-only entry leaves 443 exposed to a csf.deny hit.
  _LIST=$(curl ${_crlGet} https://cdn.uptimerobot.com/api/IPv4andIPv6.txt 2>&1 | tr -d '\r')
  _IPS=$(echo "${_LIST}" \
    | grep -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$' \
    | sort \
    | uniq 2>&1)
  if [ -z "${_IPS}" ]; then
    echo "uptimerobot list endpoint failed, falling back to DNS"
    _IPS=$(dig +short +time=5 +tries=2 A ip.uptimerobot.com 2>/dev/null \
      | grep -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$' \
      | sort \
      | uniq 2>&1)
  fi
  _IPS=$(echo "${_IPS}" | _emit_valid_ips)
  _IPS6=$(echo "${_LIST}" \
    | grep -E '^[0-9A-Fa-f:]+$' \
    | grep ':' \
    | sort \
    | uniq 2>&1)
  if [ -z "${_IPS6}" ]; then
    _IPS6=$(dig +short +time=5 +tries=2 AAAA ip.uptimerobot.com 2>/dev/null \
      | grep -E '^[0-9A-Fa-f:]+$' \
      | grep ':' \
      | sort \
      | uniq 2>&1)
  fi
  _IPS6=$(echo "${_IPS6}" | _emit_valid_ips6)
  echo _IPS6 uptimerobot list..
  echo ${_IPS6}
  _update_web6_allow uptimerobot "${_IPS6}"
  echo _IPS uptimerobot list..
  echo ${_IPS}
  if [ -z "${_IPS}" ]; then
    echo "water: empty uptimerobot IPv4 list; keeping existing csf.allow entries"
    return 0
  fi
  if [ ! -e "/etc/boa/.whitelist.dont.cleanup.cnf" ]; then
    echo removing uptimerobot ips from csf.allow
    _NOW=$(date +%y%m%d-%H%M%S)
    cp -a /etc/csf/csf.allow /var/backups/csf/water/csf.allow-uptimerobot-${_NOW}
    sed -i "/ # uptimerobot ips$/d" /etc/csf/csf.allow
    wait
  fi
  for _IP in ${_IPS}; do
    for _PORT in 80 443; do
      if ! grep -qF "tcp|in|d=${_PORT}|s=${_IP} # uptimerobot ips" /etc/csf/csf.allow 2>/dev/null; then
        echo "${_IP} not yet listed for d=${_PORT} in /etc/csf/csf.allow"
        echo "tcp|in|d=${_PORT}|s=${_IP} # uptimerobot ips" >> /etc/csf/csf.allow
      else
        echo "${_IP} already listed for d=${_PORT} in /etc/csf/csf.allow"
      fi
    done
  done
}

_whitelist_ip_bugbug() {
  # BugBug runs a tenant's end-to-end browser tests from a handful of cloud
  # runner hosts, published as a JSON array of addresses by its API -- the
  # only channel it offers, so there is no fallback source and no static copy
  # here either: a stale built-in address would go on trusting a cloud host
  # its vendor has since handed back. A test suite replays logins and form
  # posts in bursts, which is what the web IDS scores, so an unlisted runner
  # gets banned mid-run and the tenant reads that as a failed release.
  # Reference: https://docs.bugbug.io/troubleshooting/ips-list-of-cloud-runners
  # The array is split into one element per line and only a line that is
  # nothing but a quoted address counts (no jq on a BOA box): an error page
  # served with a 200 that shows an address in its text, or carries one as a
  # quoted attribute, yields nothing, and so does any other shape of body, and
  # the keep below applies. A prefix is kept if one is ever published, and
  # every token is value-validated like any other provider's.
  # Fetch BEFORE the tagged-line cleanup: an empty fetch (endpoint down,
  # format change) must keep the existing entries -- never strip a tenant's
  # test runners for a day. Allow both web ports: the runners drive https,
  # and a d=80-only entry leaves 443 exposed to a csf.deny hit.
  _IPS=$(curl ${_crlGet} https://api.bugbug.io/v2/config/ips/ 2>/dev/null \
    | tr ',' '\n' \
    | tr -d '[] \t\r' \
    | grep -E '^"([0-9]{1,3}\.){3}[0-9]{1,3}(/[0-9]{1,2})?"$' \
    | tr -d '"' \
    | sort \
    | uniq 2>&1)
  _IPS=$(echo "${_IPS}" | _emit_valid_ips)
  echo _IPS bugbug list..
  echo ${_IPS}
  if [ -z "${_IPS}" ]; then
    echo "water: empty bugbug list; keeping existing csf.allow entries"
    return 0
  fi
  if [ ! -e "/etc/boa/.whitelist.dont.cleanup.cnf" ]; then
    echo removing bugbug ips from csf.allow
    _NOW=$(date +%y%m%d-%H%M%S)
    cp -a /etc/csf/csf.allow /var/backups/csf/water/csf.allow-bugbug-${_NOW}
    sed -i "/ # bugbug ips$/d" /etc/csf/csf.allow
    wait
  fi
  for _IP in ${_IPS}; do
    for _PORT in 80 443; do
      if ! grep -qF "tcp|in|d=${_PORT}|s=${_IP} # bugbug ips" /etc/csf/csf.allow 2>/dev/null; then
        echo "${_IP} not yet listed for d=${_PORT} in /etc/csf/csf.allow"
        echo "tcp|in|d=${_PORT}|s=${_IP} # bugbug ips" >> /etc/csf/csf.allow
      else
        echo "${_IP} already listed for d=${_PORT} in /etc/csf/csf.allow"
      fi
    done
  done
}

_whitelist_ip_cloudflare() {
  # Cloudflare publishes IPv4 ranges at two endpoints (both return identical data):
  #   Plain text: https://www.cloudflare.com/ips-v4  (primary)
  #   JSON API:   https://api.cloudflare.com/client/v4/ips  (fallback, no auth needed)
  # Reference: https://www.cloudflare.com/ips/
  # Allow both web ports: CF edges terminate visitors on 443 as much as 80, and
  # a d=80-only entry leaves 443 exposed to csf.deny hits on a busy edge.
  # Deliberately NOT mirrored into csf.ignore (unlike the migration proxy):
  # realip bans the real client at nginx, and an lfd-immune CF range would mask
  # a misbehaving edge. IPv6 ranges are also deliberately not ingested while
  # TCP6_IN excludes 80/443 - they would match no inbound traffic.
  # Fetch BEFORE the tagged-line cleanup: an empty fetch (both endpoints
  # down) must keep the existing edge ranges -- stripped edges on a proxied
  # box mean csf.deny hits on the edges and the box-wide 502 this list exists
  # to prevent.
  _IPS=$(curl ${_crlGet} https://www.cloudflare.com/ips-v4 \
    | grep -o '[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*/[0-9]*' \
    | sort \
    | uniq 2>&1)
  if [ -z "${_IPS}" ]; then
    echo "cloudflare ips-v4 endpoint failed, falling back to JSON API"
    _IPS=$(curl ${_crlGet} https://api.cloudflare.com/client/v4/ips \
      | grep -o '"[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*/[0-9]*"' \
      | sed 's/"//g' \
      | sort \
      | uniq 2>&1)
  fi
  _IPS=$(echo "${_IPS}" | _emit_valid_ips)
  echo _IPS cloudflare list..
  echo ${_IPS}
  if [ -z "${_IPS}" ]; then
    echo "water: empty cloudflare list; keeping existing csf.allow entries"
    return 0
  fi
  if [ ! -e "/etc/boa/.whitelist.dont.cleanup.cnf" ]; then
    echo removing cloudflare ips from csf.allow
    _NOW=$(date +%y%m%d-%H%M%S)
    cp -a /etc/csf/csf.allow /var/backups/csf/water/csf.allow-cloudflare-${_NOW}
    # Delete the tagged lines outright rather than blanking them: the old
    # s///-to-empty form left one blank line per wipe, and with two lines
    # (d=80 + d=443) per CIDR now they would accumulate twice as fast.
    sed -i "/ # cloudflare ips$/d" /etc/csf/csf.allow
    wait
  fi
  for _IP in ${_IPS}; do
    for _PORT in 80 443; do
      if ! grep -qF "tcp|in|d=${_PORT}|s=${_IP} # cloudflare ips" /etc/csf/csf.allow 2>/dev/null; then
        echo "${_IP} not yet listed for d=${_PORT} in /etc/csf/csf.allow"
        echo "tcp|in|d=${_PORT}|s=${_IP} # cloudflare ips" >> /etc/csf/csf.allow
      else
        echo "${_IP} already listed for d=${_PORT} in /etc/csf/csf.allow"
      fi
    done
  done
}

_whitelist_ip_migration_proxy() {
  # During an xmass/xoct migration the OLD host becomes a reverse proxy that
  # forwards all migrated traffic to this host, so the proxy is the only TCP
  # peer csf/lfd ever sees for those sites -- and lfd cannot be made realip-
  # aware. Hard-whitelist the proxy link on ports 80+443 and csf.ignore it so a
  # flood relayed through the proxy can never get the proxy itself banned (which
  # would blackhole every migrated site at once); the realip layer still recovers
  # and bans the real client at nginx. Source IPs come from the control file the
  # migration tooling writes; an absent file means no migration is in progress,
  # and the tagged entries are stripped (teardown). The tag is also added to the
  # csf.allow diff-guard's ignore list below so these entries are not treated as
  # a manual edit and reverted.
  if [ ! -e "/etc/boa/.whitelist.dont.cleanup.cnf" ]; then
    echo removing migration proxy ips from csf.allow and csf.ignore
    _NOW=$(date +%y%m%d-%H%M%S)
    cp -a /etc/csf/csf.allow /var/backups/csf/water/csf.allow-migproxy-${_NOW}
    sed -i "/ # migration proxy$/d" /etc/csf/csf.allow
    sed -i "/ # migration proxy$/d" /etc/csf/csf.ignore
    wait
  fi
  if [ ! -e "/root/.migration.proxy.ips.cnf" ]; then
    echo "no migration proxy control file; nothing to whitelist"
    return 0
  fi
  _IPS=$(cat /root/.migration.proxy.ips.cnf \
    | sed 's/#.*//' \
    | tr -s ' \t' '\n' \
    | sort \
    | uniq 2>&1)
  _IPS=$(echo "${_IPS}" | _emit_valid_ips)
  echo _IPS migration proxy list..
  echo ${_IPS}
  for _IP in ${_IPS}; do
    for _PORT in 80 443; do
      if ! grep -qF "tcp|in|d=${_PORT}|s=${_IP} # migration proxy" /etc/csf/csf.allow 2>/dev/null; then
        echo "${_IP} not yet listed for d=${_PORT} in /etc/csf/csf.allow"
        echo "tcp|in|d=${_PORT}|s=${_IP} # migration proxy" >> /etc/csf/csf.allow
      fi
    done
    if ! grep -qF "${_IP} # migration proxy" /etc/csf/csf.ignore 2>/dev/null; then
      echo "${_IP} not yet listed in /etc/csf/csf.ignore"
      echo "${_IP} # migration proxy" >> /etc/csf/csf.ignore
    fi
  done
}

_whitelist_ip_imperva() {
  # Imperva Cloud WAF IP ranges API - no authentication required:
  # https://my.imperva.com/api/integration/v1/ips
  # Formats: text | json | apache | nginx | iptables (default: json)
  # Reference: https://docs.imperva.com/howto/c85245b7
  # Current ranges (as of 2024): 199.83.128.0/21, 198.143.32.0/19, 149.126.72.0/21,
  #   103.28.248.0/22, 185.11.124.0/22, 192.230.64.0/18, 45.64.64.0/22, 107.154.0.0/16,
  #   45.60.0.0/16, 45.223.0.0/16, 131.125.128.0/17 (added May 2023)
  # Fetch BEFORE the tagged-line cleanup: an empty fetch (both formats down)
  # must keep the existing WAF ranges; the static csf.deny healing below runs
  # either way, deliberately before the empty-fetch guard.
  _IPS=$(curl ${_crlGet} --data "resp_format=text" https://my.imperva.com/api/integration/v1/ips \
    | grep -o '[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*/[0-9]*' \
    | sort \
    | uniq 2>&1)
  if [ -z "${_IPS}" ]; then
    echo "imperva text endpoint failed, falling back to JSON format"
    _IPS=$(curl ${_crlGet} --data "resp_format=json" https://my.imperva.com/api/integration/v1/ips \
      | grep -o '"[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*/[0-9]*"' \
      | sed 's/"//g' \
      | sort \
      | uniq 2>&1)
  fi
  _IPS=$(echo "${_IPS}" | _emit_valid_ips)
  echo _IPS imperva list..
  echo ${_IPS}
  # Clean up Imperva ranges from csf.deny
  # All current Imperva ranges by significant octets:
  sed -i "/^199\.83\./d" /etc/csf/csf.deny
  sed -i "/^198\.143\./d" /etc/csf/csf.deny
  sed -i "/^149\.126\./d" /etc/csf/csf.deny
  sed -i "/^103\.28\./d" /etc/csf/csf.deny
  sed -i "/^185\.11\./d" /etc/csf/csf.deny
  sed -i "/^192\.230\./d" /etc/csf/csf.deny
  sed -i "/^45\.64\./d" /etc/csf/csf.deny
  sed -i "/^107\.154\./d" /etc/csf/csf.deny
  sed -i "/^45\.60\./d" /etc/csf/csf.deny
  sed -i "/^45\.223\./d" /etc/csf/csf.deny
  sed -i "/^131\.125\./d" /etc/csf/csf.deny
  wait
  if [ -z "${_IPS}" ]; then
    echo "water: empty imperva list; keeping existing csf.allow entries"
    return 0
  fi
  if [ ! -e "/etc/boa/.whitelist.dont.cleanup.cnf" ]; then
    echo removing imperva ips from csf.allow
    _NOW=$(date +%y%m%d-%H%M%S)
    cp -a /etc/csf/csf.allow /var/backups/csf/water/csf.allow-imperva-${_NOW}
    sed -i "/ # imperva ips$/d" /etc/csf/csf.allow
    wait
  fi
  for _IP in ${_IPS}; do
    for _PORT in 80 443; do
      if ! grep -qF "tcp|in|d=${_PORT}|s=${_IP} # imperva ips" /etc/csf/csf.allow 2>/dev/null; then
        echo "${_IP} not yet listed for d=${_PORT} in /etc/csf/csf.allow"
        echo "tcp|in|d=${_PORT}|s=${_IP} # imperva ips" >> /etc/csf/csf.allow
      else
        echo "${_IP} already listed for d=${_PORT} in /etc/csf/csf.allow"
      fi
    done
  done
}

_whitelist_ip_googlebot() {
  # One fetch feeds both families: ipv4Prefix goes to csf.allow below,
  # ipv6Prefix to the nginx-native v6 allow store (csf cannot hold IPv6).
  # Fetch BEFORE the tagged-line cleanup: an empty fetch (endpoint down,
  # format change) must keep the existing entries — the same fail-safe the
  # v6 store documents — never strip live crawler ranges for a day.
  _JSON=$(curl ${_crlGet} https://developers.google.com/static/search/apis/ipranges/googlebot.json 2>&1)
  _IPS=$(echo "${_JSON}" \
    | grep -o '"ipv4Prefix": *"[^"]*"' \
    | sed 's/"ipv4Prefix": *"//g' \
    | sed 's/"//g' \
    | sort \
    | uniq 2>&1)
  _IPS=$(echo "${_IPS}" | _emit_valid_ips)
  _IPS6=$(echo "${_JSON}" \
    | grep -o '"ipv6Prefix": *"[^"]*"' \
    | sed 's/"ipv6Prefix": *"//g' \
    | sed 's/"//g' \
    | sort \
    | uniq 2>&1)
  _IPS6=$(echo "${_IPS6}" | _emit_valid_ips6)
  echo _IPS6 googlebot list..
  echo ${_IPS6}
  _update_web6_allow googlebot "${_IPS6}"
  echo _IPS googlebot list..
  echo ${_IPS}
  # Heal past bans from csf.deny. Static octets, deliberately BEFORE the
  # empty-fetch guard so healing still runs on a failed fetch.
  sed -i "/^66\.249\./d" /etc/csf/csf.deny
  sed -i "/^192\.178\./d" /etc/csf/csf.deny
  sed -i "/^34\.\(22\|64\|65\|80\|88\|89\|96\|100\|101\|118\|126\|146\|147\|151\|152\|154\|155\|165\|175\|176\)\./d" /etc/csf/csf.deny
  sed -i "/^35\.247\./d" /etc/csf/csf.deny
  wait
  if [ -z "${_IPS}" ]; then
    echo "water: empty googlebot IPv4 list; keeping existing csf.allow entries"
    return 0
  fi
  if [ ! -e "/etc/boa/.whitelist.dont.cleanup.cnf" ]; then
    echo removing googlebot ips from csf.allow
    _NOW=$(date +%y%m%d-%H%M%S)
    cp -a /etc/csf/csf.allow /var/backups/csf/water/csf.allow-googlebot-${_NOW}
    sed -i "/ # googlebot ips$/d" /etc/csf/csf.allow
    wait
  fi
  for _IP in ${_IPS}; do
    for _PORT in 80 443; do
      if ! grep -qF "tcp|in|d=${_PORT}|s=${_IP} # googlebot ips" /etc/csf/csf.allow 2>/dev/null; then
        echo "${_IP} not yet listed for d=${_PORT} in /etc/csf/csf.allow"
        echo "tcp|in|d=${_PORT}|s=${_IP} # googlebot ips" >> /etc/csf/csf.allow
      else
        echo "${_IP} already listed for d=${_PORT} in /etc/csf/csf.allow"
      fi
    done
  done
}

_whitelist_ip_google_special() {
  # Google's special-case crawlers (AdsBot, Mediapartners, the SERP favicon
  # fetcher, ...) operate from their own Google-owned rate-limited-proxy
  # ranges, published separately from googlebot.json — a favicon fetch banned
  # here silently drops the site's icon from search results. One fetch feeds
  # both families: ipv4Prefix goes to csf.allow below, ipv6Prefix to the
  # nginx-native v6 allow store (csf cannot hold IPv6). Fetch BEFORE the
  # tagged-line cleanup: an empty fetch must keep the existing entries (the
  # same fail-safe the v6 store documents), never strip live crawler ranges.
  _JSON=$(curl ${_crlGet} https://developers.google.com/static/search/apis/ipranges/special-crawlers.json 2>&1)
  _IPS=$(echo "${_JSON}" \
    | grep -o '"ipv4Prefix": *"[^"]*"' \
    | sed 's/"ipv4Prefix": *"//g' \
    | sed 's/"//g' \
    | sort \
    | uniq 2>&1)
  _IPS=$(echo "${_IPS}" | _emit_valid_ips)
  _IPS6=$(echo "${_JSON}" \
    | grep -o '"ipv6Prefix": *"[^"]*"' \
    | sed 's/"ipv6Prefix": *"//g' \
    | sed 's/"//g' \
    | sort \
    | uniq 2>&1)
  _IPS6=$(echo "${_IPS6}" | _emit_valid_ips6)
  echo _IPS6 googlespecial list..
  echo ${_IPS6}
  _update_web6_allow googlespecial "${_IPS6}"
  echo _IPS googlespecial list..
  echo ${_IPS}
  # Heal past bans of these ranges from csf.deny. Static octets, deliberately
  # BEFORE the empty-fetch guard so healing still runs on a failed fetch.
  # Third-octet-scoped: the published set covers only slices of wider Google
  # blocks, and the slices in 66.249 and 192.178 are already cleaned by the
  # Googlebot pass above.
  sed -i "/^72\.14\.199\./d" /etc/csf/csf.deny
  sed -i "/^74\.125\.\(148\|149\|150\|151\|216\|217\|218\|219\)\./d" /etc/csf/csf.deny
  sed -i "/^108\.177\.2\./d" /etc/csf/csf.deny
  sed -i "/^209\.85\.238\./d" /etc/csf/csf.deny
  wait
  if [ -z "${_IPS}" ]; then
    echo "water: empty googlespecial IPv4 list; keeping existing csf.allow entries"
    return 0
  fi
  if [ ! -e "/etc/boa/.whitelist.dont.cleanup.cnf" ]; then
    echo removing googlespecial ips from csf.allow
    _NOW=$(date +%y%m%d-%H%M%S)
    cp -a /etc/csf/csf.allow /var/backups/csf/water/csf.allow-googlespecial-${_NOW}
    sed -i "/ # googlespecial ips$/d" /etc/csf/csf.allow
    wait
  fi
  for _IP in ${_IPS}; do
    for _PORT in 80 443; do
      if ! grep -qF "tcp|in|d=${_PORT}|s=${_IP} # googlespecial ips" /etc/csf/csf.allow 2>/dev/null; then
        echo "${_IP} not yet listed for d=${_PORT} in /etc/csf/csf.allow"
        echo "tcp|in|d=${_PORT}|s=${_IP} # googlespecial ips" >> /etc/csf/csf.allow
      else
        echo "${_IP} already listed for d=${_PORT} in /etc/csf/csf.allow"
      fi
    done
  done
}

_whitelist_ip_microsoft() {
  # One fetch feeds both families. bingbot.json publishes no ipv6Prefix
  # entries as of 2026-07 (Bingbot crawls over IPv4 only), so the v6 leg is
  # forward-compatible plumbing: an empty list keeps the store untouched.
  # Fetch BEFORE the tagged-line cleanup: an empty fetch must keep the
  # existing crawler ranges on the csf.allow side too; the static csf.deny
  # healing below runs either way, deliberately before the empty-fetch guard.
  _JSON=$(curl ${_crlGet} https://www.bing.com/toolbox/bingbot.json 2>&1)
  _IPS=$(echo "${_JSON}" \
    | grep -o '"ipv4Prefix": *"[^"]*"' \
    | sed 's/"ipv4Prefix": *"//g' \
    | sed 's/"//g' \
    | sort \
    | uniq 2>&1)
  _IPS=$(echo "${_IPS}" | _emit_valid_ips)
  _IPS6=$(echo "${_JSON}" \
    | grep -o '"ipv6Prefix": *"[^"]*"' \
    | sed 's/"ipv6Prefix": *"//g' \
    | sed 's/"//g' \
    | sort \
    | uniq 2>&1)
  _IPS6=$(echo "${_IPS6}" | _emit_valid_ips6)
  echo _IPS6 microsoft list..
  echo ${_IPS6}
  _update_web6_allow microsoft "${_IPS6}"
  echo _IPS microsoft list..
  echo ${_IPS}
  # Remove all current Bingbot ranges from csf.deny
  # Legacy ranges (no longer in JSON but may be in older deny rules)
  sed -i "/^65\.5[2-5]\./d" /etc/csf/csf.deny
  sed -i "/^199\.30\./d" /etc/csf/csf.deny
  # Current Azure-based Bingbot ranges
  sed -i "/^13\.\(66\|67\|69\|71\)\./d" /etc/csf/csf.deny
  sed -i "/^20\.\(15\|36\|43\|74\|79\|125\)\./d" /etc/csf/csf.deny
  sed -i "/^40\.77\./d" /etc/csf/csf.deny
  sed -i "/^40\.79\./d" /etc/csf/csf.deny
  sed -i "/^51\.105\./d" /etc/csf/csf.deny
  sed -i "/^52\.\(167\|231\)\./d" /etc/csf/csf.deny
  sed -i "/^139\.217\./d" /etc/csf/csf.deny
  sed -i "/^157\.55\./d" /etc/csf/csf.deny
  sed -i "/^191\.233\./d" /etc/csf/csf.deny
  sed -i "/^207\.46\./d" /etc/csf/csf.deny
  wait
  if [ -z "${_IPS}" ]; then
    echo "water: empty microsoft IPv4 list; keeping existing csf.allow entries"
    return 0
  fi
  if [ ! -e "/etc/boa/.whitelist.dont.cleanup.cnf" ]; then
    echo removing microsoft ips from csf.allow
    _NOW=$(date +%y%m%d-%H%M%S)
    cp -a /etc/csf/csf.allow /var/backups/csf/water/csf.allow-microsoft-${_NOW}
    sed -i "/ # microsoft ips$/d" /etc/csf/csf.allow
    wait
  fi
  for _IP in ${_IPS}; do
    for _PORT in 80 443; do
      if ! grep -qF "tcp|in|d=${_PORT}|s=${_IP} # microsoft ips" /etc/csf/csf.allow 2>/dev/null; then
        echo "${_IP} not yet listed for d=${_PORT} in /etc/csf/csf.allow"
        echo "tcp|in|d=${_PORT}|s=${_IP} # microsoft ips" >> /etc/csf/csf.allow
      else
        echo "${_IP} already listed for d=${_PORT} in /etc/csf/csf.allow"
      fi
    done
  done
}

_whitelist_ip_sucuri() {
  # Sucuri does not publish a machine-readable IP list endpoint.
  # IP ranges are maintained as static documentation at:
  # https://docs.sucuri.net/website-firewall/sucuri-firewall-troubleshooting-guide/
  # Review that page periodically and update _IPS below if ranges change.
  if [ ! -e "/etc/boa/.whitelist.dont.cleanup.cnf" ]; then
    echo removing sucuri ips from csf.allow
    _NOW=$(date +%y%m%d-%H%M%S)
    cp -a /etc/csf/csf.allow /var/backups/csf/water/csf.allow-sucuri-${_NOW}
    sed -i "/ # sucuri ips$/d" /etc/csf/csf.allow
    wait
  fi
  _IPS="192.88.134.0/23 185.93.228.0/22 66.248.200.0/22 208.109.0.0/22"
  echo _IPS sucuri list..
  echo ${_IPS}
  for _IP in ${_IPS}; do
    for _PORT in 80 443; do
      if ! grep -qF "tcp|in|d=${_PORT}|s=${_IP} # sucuri ips" /etc/csf/csf.allow 2>/dev/null; then
        echo "${_IP} not yet listed for d=${_PORT} in /etc/csf/csf.allow"
        echo "tcp|in|d=${_PORT}|s=${_IP} # sucuri ips" >> /etc/csf/csf.allow
      else
        echo "${_IP} already listed for d=${_PORT} in /etc/csf/csf.allow"
      fi
    done
  done
  sed -i "/^192\.88\.13[4-5]\./d" /etc/csf/csf.deny
  sed -i "/^185\.93\.22[89]\.\|^185\.93\.23[01]\./d" /etc/csf/csf.deny
  sed -i "/^66\.248\.20[0-3]\./d" /etc/csf/csf.deny
  sed -i "/^208\.109\.[0-3]\./d" /etc/csf/csf.deny
  wait
}

_whitelist_ip_authzero() {
  # Auth0 publishes a machine-readable IP list with region breakdown and changelog at:
  # https://cdn.auth0.com/ip-ranges.json
  # The list is updated ahead of any functional changes; check last_updated_at to detect changes.
  # Only whitelist regions relevant to your Auth0 tenant(s). Currently fetching all regions.
  # Fetch BEFORE the tagged-line cleanup: an empty fetch must keep the
  # existing entries (the csf.deny cleanup below derives from the fetched
  # list, so it is a no-op on a failed fetch either way).
  _IPS=$(curl ${_crlGet} https://cdn.auth0.com/ip-ranges.json \
    | grep -o '"[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*/[0-9]*"' \
    | grep -v ':' \
    | sed 's/"//g' \
    | sort \
    | uniq 2>&1)
  _IPS=$(echo "${_IPS}" | _emit_valid_ips)
  echo _IPS authzero list..
  echo ${_IPS}
  if [ -z "${_IPS}" ]; then
    echo "water: empty authzero list; keeping existing csf.allow entries"
    return 0
  fi
  if [ ! -e "/etc/boa/.whitelist.dont.cleanup.cnf" ]; then
    echo removing authzero ips from csf.allow
    _NOW=$(date +%y%m%d-%H%M%S)
    cp -a /etc/csf/csf.allow /var/backups/csf/water/csf.allow-authzero-${_NOW}
    sed -i "/ # authzero ips$/d" /etc/csf/csf.allow
    wait
  fi
  for _IP in ${_IPS}; do
    for _PORT in 80 443; do
      if ! grep -qF "tcp|in|d=${_PORT}|s=${_IP} # authzero ips" /etc/csf/csf.allow 2>/dev/null; then
        echo "${_IP} not yet listed for d=${_PORT} in /etc/csf/csf.allow"
        echo "tcp|in|d=${_PORT}|s=${_IP} # authzero ips" >> /etc/csf/csf.allow
      else
        echo "${_IP} already listed for d=${_PORT} in /etc/csf/csf.allow"
      fi
    done
  done
  # Clean up any authzero IPs from csf.deny (current + previously known retired IPs)
  # Since all Auth0 IPs are /32 host routes, we match on the specific addresses from
  # the changelog (both active and historically removed entries) to ensure old deny
  # rules don't linger. The fetch above handles csf.allow; deny cleanup is best-effort
  # by known prefix patterns from Auth0's AWS IP space.
  for _DENY_IP in $(echo "${_IPS}" | sed 's|/32||g'); do
    sed -i "/^${_DENY_IP//./\\.}$/d" /etc/csf/csf.deny
    sed -i "/^${_DENY_IP//./\\.}\/32$/d" /etc/csf/csf.deny
  done
  wait
}

_whitelist_ip_site24x7_extra() {
  # These ranges cover Site24x7 backend/infrastructure IPs (not monitoring probes).
  # Monitoring probe IPs are handled dynamically via DNS in _whitelist_ip_site24x7().
  # No machine-readable endpoint exists for these ranges; review periodically at:
  # https://www.site24x7.com/community/filter/announcements/
  _IPS="87.252.213.0/24 89.36.170.0/24 185.172.199.0/27 185.172.199.128/26 185.230.214.0/23"
  echo _IPS site24x7_extra list..
  echo ${_IPS}
  for _IP in ${_IPS}; do
    for _PORT in 80 443; do
      if ! grep -qF "tcp|in|d=${_PORT}|s=${_IP} # site24x7_extra ips" /etc/csf/csf.allow 2>/dev/null; then
        echo "${_IP} not yet listed for d=${_PORT} in /etc/csf/csf.allow"
        echo "tcp|in|d=${_PORT}|s=${_IP} # site24x7_extra ips" >> /etc/csf/csf.allow
      else
        echo "${_IP} already listed for d=${_PORT} in /etc/csf/csf.allow"
      fi
    done
  done
  if [ -e "/etc/boa/.ignore.site24x7.firewall.cnf" ]; then
    for _IP in ${_IPS}; do
      echo checking csf.ignore site24x7_extra ${_IP} now...
      _IP_CHECK=$(cat /etc/csf/csf.ignore \
        | cut -d '#' -f1 \
        | sort \
        | uniq \
        | tr -d "\s" \
        | grep -F "${_IP}" 2>&1)
      if [ -z "${_IP_CHECK}" ]; then
        echo "${_IP} not yet listed in /etc/csf/csf.ignore"
        echo "${_IP} # site24x7_extra ips" >> /etc/csf/csf.ignore
      else
        echo "${_IP} already listed in /etc/csf/csf.ignore"
      fi
    done
  fi
}

_whitelist_ip_site24x7() {
  # Monitoring probes resolved from DNS (host, then dig). Fetch BEFORE the
  # tagged-line cleanup: an empty answer must keep the existing probe entries
  # in csf.allow and csf.ignore -- never strip a monitor for a day.
  _IPS=$(host site24x7.enduserexp.com 1.1.1.1  \
    | grep 'has address' \
    | cut -d ' ' -f4 \
    | sed 's/[^0-9\.]//g' \
    | sort \
    | uniq 2>&1)

  if [ -z "${_IPS}" ] \
    || [[ ! "${_IPS}" =~ "104.236.16.22" ]] \
    || [[ "${_IPS}" =~ "HINFO" ]]; then
    _IPS=$(dig site24x7.enduserexp.com \
      | grep 'IN.*A' \
      | cut -d 'A' -f2 \
      | sed 's/[^0-9\.]//g' \
      | sort \
      | uniq 2>&1)
  fi

  _IPS=$(echo "${_IPS}" | _emit_valid_ips)
  echo _IPS site24x7 list..
  echo ${_IPS}
  if [ -z "${_IPS}" ]; then
    echo "water: empty site24x7 list; keeping existing csf.allow entries"
    return 0
  fi
  if [ ! -e "/etc/boa/.whitelist.dont.cleanup.cnf" ]; then
    echo removing site24x7 ips from csf.allow
    _NOW=$(date +%y%m%d-%H%M%S)
    cp -a /etc/csf/csf.allow /var/backups/csf/water/csf.allow-site24x7-${_NOW}
    sed -i "/ # site24x7 ips$/d" /etc/csf/csf.allow
    wait
    echo removing site24x7 ips from csf.ignore
    sed -i "/ # site24x7 ips$/d" /etc/csf/csf.ignore
    wait
  fi

  for _IP in ${_IPS}; do
    for _PORT in 80 443; do
      if ! grep -qF "tcp|in|d=${_PORT}|s=${_IP} # site24x7 ips" /etc/csf/csf.allow 2>/dev/null; then
        echo "${_IP} not yet listed for d=${_PORT} in /etc/csf/csf.allow"
        echo "tcp|in|d=${_PORT}|s=${_IP} # site24x7 ips" >> /etc/csf/csf.allow
      else
        echo "${_IP} already listed for d=${_PORT} in /etc/csf/csf.allow"
      fi
    done
  done

  if [ -e "/etc/boa/.ignore.site24x7.firewall.cnf" ]; then
    for _IP in ${_IPS}; do
      echo checking csf.ignore site24x7 ${_IP} now...
      _IP_CHECK=$(cat /etc/csf/csf.ignore \
        | cut -d '#' -f1 \
        | sort \
        | uniq \
        | tr -d "\s" \
        | grep -F "${_IP}" 2>&1)
      if [ -z "${_IP_CHECK}" ]; then
        echo "${_IP} not yet listed in /etc/csf/csf.ignore"
        echo "${_IP} # site24x7 ips" >> /etc/csf/csf.ignore
      else
        echo "${_IP} already listed in /etc/csf/csf.ignore"
      fi
    done
  fi

  if [ ! -e "/root/.whitelist.site24x7.cnf" ]; then
    csf -tf
    wait
    csf -df
    wait
    touch /root/.whitelist.site24x7.cnf
    [ -e "/etc/csf/csfpost.d/synproxy.sh" ] && synproxy_reassert -p "443 80" --no-quic -q &> /dev/null
  fi
}

_local_ip_rg() {
  if [ -e "/root/.local.IP.list" ]; then
    echo "the file /root/.local.IP.list already exists"
    for _IP in `hostname -I`; do
      _IP_CHECK=$(cat /root/.local.IP.list \
        | cut -d '#' -f1 \
        | sort \
        | uniq \
        | tr -d "\s" \
        | grep -F "${_IP}" 2>&1)
      if [ -z "${_IP_CHECK}" ]; then
        echo "${_IP} not yet listed in /root/.local.IP.list"
        echo "${_IP} # local IP address" >> /root/.local.IP.list
      else
        echo "${_IP} already listed in /root/.local.IP.list"
      fi
    done
    for _IP in `cat /root/.local.IP.list \
      | cut -d '#' -f1 \
      | sort \
      | uniq \
      | tr -d "\s"`; do
      if [ ! -z "${_IP}" ]; then
        echo removing ${_IP} from d/t firewall rules
        csf -ar ${_IP} &> /dev/null
        csf -dr ${_IP} &> /dev/null
        csf -tr ${_IP} &> /dev/null
      fi
      if [ ! -e "/root/.local.IP.csf.listed" ] && [ ! -z "${_IP}" ]; then
        echo removing ${_IP} from csf.ignore
        sed -i "s/^${_IP} .*//g" /etc/csf/csf.ignore
        wait
        echo removing ${_IP} from csf.allow
        _NOW=$(date +%y%m%d-%H%M%S)
        cp -a /etc/csf/csf.allow /var/backups/csf/water/csf.allow-local-${_NOW}
        sed -i "s/^${_IP} .*//g" /etc/csf/csf.allow
        wait
        echo adding ${_IP} to csf.ignore
        echo "${_IP} # local.IP.list" >> /etc/csf/csf.ignore
        wait
        echo adding ${_IP} to csf.allow
        echo "${_IP} # local.IP.list" >> /etc/csf/csf.allow
        wait
      fi
      [ -e "/etc/csf/csfpost.d/synproxy.sh" ] && synproxy_reassert -p "443 80" --no-quic -q &> /dev/null
    done
    touch /root/.local.IP.csf.listed
  else
    echo "the file /root/.local.IP.list does not exist"
    rm -f /root/.tmp.IP.list*
    rm -f /root/.local.IP.list*
    for _IP in `hostname -I`;do echo ${_IP} >> /root/.tmp.IP.list;done
    for _IP in `cat /root/.tmp.IP.list \
      | sort \
      | uniq`;do echo "${_IP} # local IP address" >> /root/.local.IP.list;done
    rm -f /root/.tmp.IP.list*
  fi
}

# Candidates of one ban archive for the sweep below: the IPs whose field-exact
# line count reaches the rotation threshold (12, the same the per-IP test
# applies), one "IP count" line each. One awk pass replaces a count per unique
# archive IP, so the per-IP allow/deny checks run only on the IPs the sweep
# can act on: with 12,600 unique archive IPs the walk of every IP took minutes
# per pass, and guest-fire.sh and minute.sh hold their enforcement while the
# sweep's /run/water.pid exists.
#
# Only the bans of the last _GUARD_DAYS days count. Without a window every
# address that ever reached 12 bans would stay escalated for good and the
# deny list would only grow; with it, an address is escalated, and stays so,
# while 12 or more of its archived bans are recent (_guard_prune below drops
# the rest), and the archives keep the same days (_guard_trim below). A line
# without the scorers' yymmdd-HHMMSS stamp, or a box whose date cannot count
# back, counts as before.
_GUARD_DAYS=90
_GUARD_SINCE="$(date -d "-${_GUARD_DAYS} days" +%y%m%d 2> /dev/null)"
_guard_candidates() {
  awk -v c="${_GUARD_SINCE}" '
    c != "" && $NF ~ /^[0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]$/ \
      && substr($NF, 1, 6) < c { next }
    { _c[$1]++ }
    END { for (_ip in _c) if (_c[_ip] >= 12) print _ip, _c[_ip] }' "${1}" 2>/dev/null \
    | sort
}

_guard_stats() {
  if [ ! -e "${_HX}" ] && [ -e "${_HA}" ]; then
    mv -f ${_HA} ${_HX}
  fi
  if [ ! -e "${_WX}" ] && [ -e "${_WA}" ]; then
    mv -f ${_WA} ${_WX}
  fi
  if [ ! -e "${_FX}" ] && [ -e "${_FA}" ]; then
    mv -f ${_FA} ${_FX}
  fi
  if [ -e "${_HA}" ]; then
    _FW_MUTATED=
    while read -r _IP _NR_TEST; do
      _IP_RV=
      if ! _is_ipv4_strict "${_IP}"; then
        echo "${_IP} is not a valid public IPv4 address, ignoring ${_HA}"
        continue
      fi
      ### _NR_TEST is the field-exact line count from _guard_candidates — a
      ### substring grep let 1.2.3.4 also count the lines belonging to
      ### 91.2.3.45 and promote on inflated numbers.
      if [ -e "/root/.local.IP.list" ]; then
        _IP_CHECK=$(grep -E "^[[:space:]]*$(_rx "${_IP}")([[:space:]#]|$)" /root/.local.IP.list 2>/dev/null)
        if [ ! -z "${_IP_CHECK}" ]; then
          _NR_TEST="0"
          echo "${_IP} is a local IP address, ignoring ${_HA}"
        fi
      fi
      if [ ! -z "${_NR_TEST}" ] && [ "${_NR_TEST}" -ge 12 ]; then
        echo ${_IP} ${_NR_TEST}
        _FW_TEST=
        ### Permanent block means membership in csf.deny; csf -g cannot be
        ### used for that test because an active TEMP ban also prints DENY
        ### (DENYIN chain), which kept persistent attackers from ever being
        ### promoted to a permanent block. The allow side is tested in-shell
        ### against csf.allow/csf.tempallow (plain, advanced, CIDR, temp) —
        ### the same set the per-IP `csf -g` fork it replaces detected.
        _IP_ESC=$(printf '%s' "${_IP}" | sed 's/\./\\./g')
        _FW_TEST=$(grep -E "^${_IP_ESC}([ #]|$)" /etc/csf/csf.deny 2>/dev/null)
        if _csf_file_matches_ip "${_IP}" /etc/csf/csf.allow; then
          echo "${_IP} already allowed on port 22, cleaning up blocks"
          csf -dr ${_IP}
          csf -tr ${_IP}
          _FW_MUTATED=YES
        elif _is_temp_allowed "${_IP}"; then
          ### Never csf -tr here — that would remove the temp allow itself.
          echo "${_IP} is temporarily allowed on port 22"
        elif [ ! -z "${_FW_TEST}" ]; then
          echo "${_IP} already denied on port 22"
        else
          _IP_RV=$(host -s ${_IP} 2>&1 | tr -d '\n' | tr -cd 'a-zA-Z0-9 ._-' | cut -c1-80)
          if [ "${_NR_TEST}" -ge 24 ]; then
            echo "Deny ${_IP} permanently ${_NR_TEST} ${_IP_RV}"
            csf -d ${_IP} do not delete Brute force SSH Server ${_NR_TEST} attacks ${_IP_RV}
          else
            echo "Deny ${_IP} while it has 12+ bans in ${_GUARD_DAYS} days ${_NR_TEST} ${_IP_RV}"
            csf -d ${_IP} Brute force SSH Server ${_NR_TEST} attacks ${_IP_RV}
          fi
          _FW_MUTATED=YES
        fi
      fi
    done < <(_guard_candidates "${_HA}")
    ### One reassert per archive pass when the rules changed — not one per IP.
    if [ "${_FW_MUTATED}" = "YES" ] && [ -e "/etc/csf/csfpost.d/synproxy.sh" ]; then
      synproxy_reassert -p "443 80" --no-quic -q &> /dev/null
    fi
  fi
  if [ -e "${_WA}" ]; then
    _FW_MUTATED=
    while read -r _IP _NR_TEST; do
      _IP_RV=
      if ! _is_ipv4_strict "${_IP}"; then
        echo "${_IP} is not a valid public IPv4 address, ignoring ${_WA}"
        continue
      fi
      ### _NR_TEST is the field-exact line count from _guard_candidates — a
      ### substring grep let 1.2.3.4 also count the lines belonging to
      ### 91.2.3.45 and promote on inflated numbers.
      if [ -e "/root/.local.IP.list" ]; then
        _IP_CHECK=$(grep -E "^[[:space:]]*$(_rx "${_IP}")([[:space:]#]|$)" /root/.local.IP.list 2>/dev/null)
        if [ ! -z "${_IP_CHECK}" ]; then
          _NR_TEST="0"
          echo "${_IP} is a local IP address, ignoring ${_WA}"
        fi
      fi
      if [ ! -z "${_NR_TEST}" ] && [ "${_NR_TEST}" -ge 12 ]; then
        echo ${_IP} ${_NR_TEST}
        _FW_TEST=
        ### Permanent block means membership in csf.deny; csf -g cannot be
        ### used for that test because an active TEMP ban also prints DENY
        ### (DENYIN chain), which kept persistent attackers from ever being
        ### promoted to a permanent block. The allow side is tested in-shell
        ### against csf.allow/csf.tempallow (plain, advanced, CIDR, temp) —
        ### the same set the per-IP `csf -g` fork it replaces detected.
        _IP_ESC=$(printf '%s' "${_IP}" | sed 's/\./\\./g')
        _FW_TEST=$(grep -E "^${_IP_ESC}([ #]|$)" /etc/csf/csf.deny 2>/dev/null)
        if _csf_file_matches_ip "${_IP}" /etc/csf/csf.allow; then
          echo "${_IP} already allowed on port 80, cleaning up blocks"
          csf -dr ${_IP}
          csf -tr ${_IP}
          _FW_MUTATED=YES
        elif _is_temp_allowed "${_IP}"; then
          ### Never csf -tr here — that would remove the temp allow itself.
          echo "${_IP} is temporarily allowed on port 80"
        elif [ ! -z "${_FW_TEST}" ]; then
          echo "${_IP} already denied on port 80"
        else
          _IP_RV=$(host -s ${_IP} 2>&1 | tr -d '\n' | tr -cd 'a-zA-Z0-9 ._-' | cut -c1-80)
          if [ "${_NR_TEST}" -ge 24 ]; then
            echo "Deny ${_IP} permanently ${_NR_TEST} ${_IP_RV}"
            csf -d ${_IP} do not delete Brute force Web Server ${_NR_TEST} attacks ${_IP_RV}
          else
            echo "Deny ${_IP} while it has 12+ bans in ${_GUARD_DAYS} days ${_NR_TEST} ${_IP_RV}"
            csf -d ${_IP} Brute force Web Server ${_NR_TEST} attacks ${_IP_RV}
          fi
          _FW_MUTATED=YES
        fi
      fi
    done < <(_guard_candidates "${_WA}")
    ### One reassert per archive pass when the rules changed — not one per IP.
    if [ "${_FW_MUTATED}" = "YES" ] && [ -e "/etc/csf/csfpost.d/synproxy.sh" ]; then
      synproxy_reassert -p "443 80" --no-quic -q &> /dev/null
    fi
  fi
  if [ -e "${_FA}" ]; then
    _FW_MUTATED=
    while read -r _IP _NR_TEST; do
      _IP_RV=
      if ! _is_ipv4_strict "${_IP}"; then
        echo "${_IP} is not a valid public IPv4 address, ignoring ${_FA}"
        continue
      fi
      ### _NR_TEST is the field-exact line count from _guard_candidates — a
      ### substring grep let 1.2.3.4 also count the lines belonging to
      ### 91.2.3.45 and promote on inflated numbers.
      if [ -e "/root/.local.IP.list" ]; then
        _IP_CHECK=$(grep -E "^[[:space:]]*$(_rx "${_IP}")([[:space:]#]|$)" /root/.local.IP.list 2>/dev/null)
        if [ ! -z "${_IP_CHECK}" ]; then
          _NR_TEST="0"
          echo "${_IP} is a local IP address, ignoring ${_FA}"
        fi
      fi
      if [ ! -z "${_NR_TEST}" ] && [ "${_NR_TEST}" -ge 12 ]; then
        echo ${_IP} ${_NR_TEST}
        _FW_TEST=
        ### Permanent block means membership in csf.deny; csf -g cannot be
        ### used for that test because an active TEMP ban also prints DENY
        ### (DENYIN chain), which kept persistent attackers from ever being
        ### promoted to a permanent block. The allow side is tested in-shell
        ### against csf.allow/csf.tempallow (plain, advanced, CIDR, temp) —
        ### the same set the per-IP `csf -g` fork it replaces detected.
        _IP_ESC=$(printf '%s' "${_IP}" | sed 's/\./\\./g')
        _FW_TEST=$(grep -E "^${_IP_ESC}([ #]|$)" /etc/csf/csf.deny 2>/dev/null)
        if _csf_file_matches_ip "${_IP}" /etc/csf/csf.allow; then
          echo "${_IP} already allowed on port 21, cleaning up blocks"
          csf -dr ${_IP}
          csf -tr ${_IP}
          _FW_MUTATED=YES
        elif _is_temp_allowed "${_IP}"; then
          ### Never csf -tr here — that would remove the temp allow itself.
          echo "${_IP} is temporarily allowed on port 21"
        elif [ ! -z "${_FW_TEST}" ]; then
          echo "${_IP} already denied on port 21"
        else
          _IP_RV=$(host -s ${_IP} 2>&1 | tr -d '\n' | tr -cd 'a-zA-Z0-9 ._-' | cut -c1-80)
          if [ "${_NR_TEST}" -ge 24 ]; then
            echo "Deny ${_IP} permanently ${_NR_TEST} ${_IP_RV}"
            csf -d ${_IP} do not delete Brute force FTP Server ${_NR_TEST} attacks ${_IP_RV}
          else
            echo "Deny ${_IP} while it has 12+ bans in ${_GUARD_DAYS} days ${_NR_TEST} ${_IP_RV}"
            csf -d ${_IP} Brute force FTP Server ${_NR_TEST} attacks ${_IP_RV}
          fi
          _FW_MUTATED=YES
        fi
      fi
    done < <(_guard_candidates "${_FA}")
    ### One reassert per archive pass when the rules changed — not one per IP.
    if [ "${_FW_MUTATED}" = "YES" ] && [ -e "/etc/csf/csfpost.d/synproxy.sh" ]; then
      synproxy_reassert -p "443 80" --no-quic -q &> /dev/null
    fi
  fi
}

# The other side of the window above: the escalations this script wrote
# without the "do not delete" mark whose address no archive supports any
# more, and lfd's permanent address and network blocks written more than
# _GUARD_DAYS days ago, leave csf.deny, under csf's own lock of the file. The
# reload at the end of the run applies it. Lines marked "do not delete" and
# every line of another shape (an operator's, a list's) stay.
_guard_prune() {
  local _a _keep _tmp _cut _cnt
  [ -s "/etc/csf/csf.deny" ] || return 0
  [ -n "${_GUARD_SINCE}" ] || return 0
  _cut="$(date -d "-${_GUARD_DAYS} days" +%Y%m%d 2> /dev/null)"
  [ -n "${_cut}" ] || return 0
  _keep="$(mktemp /run/.water-keep.XXXXXX 2> /dev/null)" || return 1
  _tmp="$(mktemp /run/.water-deny.XXXXXX 2> /dev/null)" || { rm -f "${_keep}"; return 1; }
  for _a in "${_HA}" "${_WA}" "${_FA}"; do
    [ -e "${_a}" ] && _guard_candidates "${_a}"
  done | awk '{ print $1 }' | sort -u > "${_keep}"
  {
    if flock -w 60 8; then
      _cnt=$(awk -v c="${_cut}" -v o="${_tmp}" '
        BEGIN { split("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec", _m, " ")
          for (i = 1; i <= 12; i++) _mn[_m[i]] = sprintf("%02d", i) }
        FILENAME == ARGV[1] { _k[$1] = 1; next }
        /^[0-9.]+ # Brute force (SSH|Web|FTP) Server [0-9]+ attacks/ && !($1 in _k) { _d++; next }
        /^[0-9A-Fa-f:.]+(\/[0-9]+)? # lfd: \((PERMBLOCK|NETBLOCK)\) / && ($(NF-3) in _mn) \
          && $NF ~ /^[0-9][0-9][0-9][0-9]$/ && $(NF-2) ~ /^[0-9][0-9]?$/ \
          && ($NF _mn[$(NF-3)] sprintf("%02d", $(NF-2))) < c { _d++; next }
        { print > o }
        END { printf "%d\n", _d }' "${_keep}" /etc/csf/csf.deny 2> /dev/null)
      if [ "${_cnt:-0}" -gt 0 ] && [ -s "${_tmp}" ]; then
        cp -a /etc/csf/csf.deny /var/backups/csf/water/csf.deny-prune-$(date +%y%m%d-%H%M%S)
        cat "${_tmp}" > /etc/csf/csf.deny
        echo "pruned ${_cnt} escalations and lfd blocks older than ${_GUARD_DAYS} days"
      fi
    else
      echo "csf.deny stayed locked, nothing pruned"
    fi
  } 8< /etc/csf/csf.deny
  rm -f "${_keep}" "${_tmp}"
}

# The ban archives keep the days the count above reads: a line whose
# yymmdd-HHMMSS stamp is older than _GUARD_DAYS leaves the file, by the same
# test _guard_candidates skips it with, so the escalations stay the same. A
# line without the stamp stays: it counts above, and no scorer writes one
# any more. The scorers append under their own run locks (hackcheck.sh and
# hackftp.sh a pid file, scan_nginx.sh lock.inc's flock), xdr9000.sh reads
# by inode and byte offset under its flock, and clearwebbans removes the web
# archives under its flock: all five are held while the files are rewritten
# in place, the inode kept, and xdr9000's offset moves back by the bytes
# removed before it (a file smaller than its offset reads as a new one, and
# every kept line would be harvested again). The one-time .x3 copies are
# trimmed the same way and never removed: a missing one takes the live
# archive's place at the next run (_guard_stats). _GUARD_XDR_STA, xdr9000's
# offsets, is a seam for the harness only.
_GUARD_XDR_STA="${_GUARD_XDR_STA:-/var/log/boa/xdr9000/.state}"
_guard_pid_lock() {
  local _p="" _i=0
  while [ "${_i}" -lt 60 ]; do
    ( set -o noclobber; echo "$$" > "${1}" ) 2> /dev/null && return 0
    _p="$( { tr -dc '0-9' < "${1}"; } 2> /dev/null )"
    if [ -n "${_p}" ] && ! kill -0 "${_p}" 2> /dev/null; then
      echo "$$" > "${1}" && return 0
    fi
    sleep 1
    _i=$(( _i + 1 ))
  done
  return 1
}

_guard_pid_unlock() {
  [ "$( { tr -dc '0-9' < "${1}"; } 2> /dev/null )" = "$$" ] && rm -f "${1}"
  return 0
}

_guard_trim_file() {
  local _a="${1}" _pf="" _pino="" _poff="-1" _ino="" _tmp="" _r="" _cnt="" _new=""
  [ -s "${_a}" ] || return 0
  _ino="$(stat -c %i "${_a}" 2> /dev/null)"
  if [ -n "${2}" ]; then
    _pf="${_GUARD_XDR_STA}/${2}.pos"
    [ -s "${_pf}" ] && read -r _pino _poff < "${_pf}"
    { [ -n "${_ino}" ] && [ "${_pino}" = "${_ino}" ] && [[ "${_poff}" =~ ^[0-9]+$ ]]; } || _poff="-1"
  fi
  _tmp="$(mktemp /run/.water-trim.XXXXXX 2> /dev/null)" || return 1
  _r=$(LC_ALL=C awk -v c="${_GUARD_SINCE}" -v off="${_poff}" -v o="${_tmp}" '
    { _l = length($0) + 1 }
    $NF ~ /^[0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]$/ \
      && substr($NF, 1, 6) < c { _d++; _p += _l; next }
    { print > o; if (_p < off) _n += _l; _p += _l }
    END { printf "%.0f %.0f\n", _d, _n }' "${_a}" 2> /dev/null)
  read -r _cnt _new <<< "${_r}"
  if [[ "${_cnt}" =~ ^[0-9]+$ ]] && [ "${_cnt}" -gt 0 ]; then
    cat "${_tmp}" > "${_a}"
    [ "${_poff}" != "-1" ] && echo "${_ino} ${_new:-0}" > "${_pf}"
    echo "trimmed ${_cnt} lines older than ${_GUARD_DAYS} days from ${_a##*/}"
  fi
  rm -f "${_tmp}"
}

_guard_trim() {
  [ -n "${_GUARD_SINCE}" ] || return 0
  if [ ! -r "/opt/local/bin/lock.inc" ] && [ ! -r "/opt/local/lib/lock.inc" ]; then
    echo "ban archives not trimmed: without lock.inc scan_nginx.sh and xdr9000.sh take no lock"
    return 0
  fi
  (
    exec 7>> /run/scan_nginx.lock 8>> /run/xdr9000.lock 9>> /run/clearwebbans.lock
    if ! flock -w 60 7 || ! flock -w 60 8 || ! flock -w 60 9; then
      echo "ban archives not trimmed: a scorer, xdr9000.sh or clearwebbans held its lock"
      exit 0
    fi
    if ! _guard_pid_lock /var/run/hackcheck.lock; then
      echo "ban archives not trimmed: hackcheck.sh held its lock"
      exit 0
    fi
    if ! _guard_pid_lock /var/run/hackftp.lock; then
      _guard_pid_unlock /var/run/hackcheck.lock
      echo "ban archives not trimmed: hackftp.sh held its lock"
      exit 0
    fi
    _guard_trim_file "${_HA}" atk_ssh
    _guard_trim_file "${_HX}" ""
    _guard_trim_file "${_WA}" atk_web
    _guard_trim_file "${_WX}" ""
    _guard_trim_file "${_FA}" atk_ftp
    _guard_trim_file "${_FX}" ""
    _guard_pid_unlock /var/run/hackftp.lock
    _guard_pid_unlock /var/run/hackcheck.lock
  )
}

# The diff-guard's rollback used to be silent: one "NO" line in a csf.log
# nobody reads, while the box ran yesterday's provider ranges -- for years,
# on any box with an operator line appended after the resolver lines. A
# rollback is either the guard catching a real mid-pass edit or a defect
# like that one, and both deserve the operator's attention at once, so it is
# announced through the channels the per-minute healers use: the incident
# log the monitor mails from, and a direct ALERT mail to _MY_EMAIL unless
# _INCIDENT_REPORT is OFF. _BOA_CNF is a seam for the harness only.
# The lines the pass owns inside the guarded window, by their EXACT shape:
# " # <tag> ips" at the end of the line for every provider tag the refreshes
# above write (site24x7_extra is a tag of its own) and the migration proxy
# line; the DHCP lease lines are pruned and added after the guard, from the
# lease files, and listed for safety. Exact shapes, not bare words: an
# operator line whose comment merely mentions a provider is foreign to the
# pass, so a change to it is caught by
# the diff-guard and named by the rollback alert instead of being tolerated
# and hidden. A provider added above is added here, once -- left out, its own
# lines would roll every pass back and the alert would name them.
_CSF_ALLOW_OWN_TAGS="pingdom uptimerobot bugbug cloudflare googlebot googlespecial microsoft imperva sucuri authzero site24x7 site24x7_extra"

# One pattern per line, anchored at the end of the line. Basic regular
# expressions (what diff -I reads) that are valid extended ones too, so the
# alert can join them into one alternation.
_csf_allow_own_patterns() {
  local _t
  for _t in ${_CSF_ALLOW_OWN_TAGS}; do
    echo " # ${_t} ips\$"
  done
  echo " # migration proxy\$"
  # xmass's own csf lines (migration source/target/inbound-proxy): written
  # by a peer's pre-mig or a promotion, possibly between this pass's
  # snapshot and its diff -- not a foreign hunk to roll back.
  echo " # xmass migration [a-z-]*\$"
  echo " # Local DHCP out\$"
}

# The difference between a csf.allow copy and its snapshot with every hunk
# made only of the pass's own lines ignored: empty means the pass changed
# nothing but its own lines. Compares SORTED copies: diff -I only tolerates
# hunks made entirely of matching lines, and the pass appends its own lines
# at the end of the file, so on the raw files diff's cheapest edit moved
# whatever operator lines sat after them into a hunk no pattern covers --
# and the whole provider refresh was rolled back, silently, on every pass
# from then on. Sorted, a pure add/remove of own lines is all that can
# differ, wherever the lines sit; a changed operator line still shows, which
# is what the guard exists to catch.
_csf_allow_foreign_diff() {
  local _p _ign=()
  while IFS= read -r _p; do
    _ign+=(-I "${_p}")
  done < <(_csf_allow_own_patterns)
  diff -w -B "${_ign[@]}" <(sort "${1}") <(sort "${2}") 2>&1
}

# The same patterns as one alternation for the alert's filter, joined
# pattern by pattern so a stray line can never yield an empty alternative
# that would match -- and hide -- every line.
_csf_allow_own_rx() {
  local _p _rx=""
  while IFS= read -r _p; do
    _rx="${_rx}${_rx:+|}${_p}"
  done < <(_csf_allow_own_patterns)
  echo "${_rx}"
}

_BOA_CNF="${_BOA_CNF:-/root/.barracuda.cnf}"
_cnf_value() {
  grep -m1 -E "^[[:space:]]*(export[[:space:]]+)?${1}=" "${_BOA_CNF}" 2>/dev/null \
    | sed -e 's/^[^=]*=//' -e 's/[]["'"'"' ]//g'
}
_csf_allow_rollback_alert() {
  local _diff="${1}" _brk="${2}" _pre="${3}" _host _mail _lvl _odd
  local _log="/var/log/boa/system.incident.log"
  _host="$(tr -d '\n' 2>/dev/null < /etc/hostname)"
  [ -n "${_host}" ] || _host="$(hostname -f 2>/dev/null)"
  # The lines the pass does not own are what the operator needs to see; the
  # hunk diff reports carries every provider line sorted next to them, so
  # the offending line would sit buried under thousands of tagged ones.
  # "<" = only in the rejected copy, ">" = only in the snapshot.
  _odd=""
  if [ -s "${_brk}" ] && [ -s "${_pre}" ]; then
    _odd=$(diff <(sort "${_brk}") <(sort "${_pre}") 2>/dev/null \
      | grep '^[<>]' \
      | grep -vE "$(_csf_allow_own_rx)" \
      | head -50)
  fi
  [ -n "${_odd}" ] || _odd="(none isolated; raw diff: ${_diff:0:600})"
  [ -d "${_log%/*}" ] || mkdir -p "${_log%/*}"
  echo "$(date) ALERT: csf.allow provider refresh rolled back on ${_host}; rejected copy ${_brk}, snapshot ${_pre}; lines not the pass's own: $(echo "${_odd}" | tr '\n' ' ' | cut -c1-600)" >> "${_log}"
  _mail="$(_cnf_value _MY_EMAIL)"
  _mail="${_mail//\\@/@}"
  _lvl="$(_cnf_value _INCIDENT_REPORT)"
  _lvl="${_lvl^^}"
  _lvl="${_lvl//[^A-Z]/}"
  [ -n "${_mail}" ] || return 0
  case "${_lvl}" in
    OFF|NO) return 0 ;;
  esac
  command -v s-nail >/dev/null 2>&1 || return 0
  cat <<EOF | s-nail -s "[${_host}] csf.allow provider refresh rolled back" "${_mail}"

 The daily provider whitelist refresh (guest-water.sh) found /etc/csf/csf.allow
 changed in a way it does not own while it was running, and rolled the file back
 to the snapshot it took at the start of the pass. The box keeps yesterday's
 provider ranges until the next pass succeeds.

 Host:          ${_host}
 When:          $(date)
 Rejected copy: ${_brk}
 Snapshot kept: ${_pre}

 Lines that are not the pass's own ("<" only in the rejected copy, ">" only in
 the snapshot; at most 50):
${_odd}

 If the change was yours, re-apply it now that the pass is over -- edits made
 while the pass runs are exactly what this guard reverts. If it was not yours,
 compare the two files: diff <(sort ${_brk}) <(sort ${_pre})

EOF
}

# True for a command line that IS csf or lfd, or was started from a
# ConfigServer path (its first word) -- never for one that merely mentions
# ConfigServer further along (a grep, an ssh -c, an operator's pipeline).
_csf_owned_cmdline() {
  [[ "${1}" =~ ^(/usr/bin/perl\ )?/usr/sbin/(csf|lfd)(\ |$) ]] \
    || [[ "${1}" =~ ^lfd\ - ]] \
    || [[ "${1}" =~ ^[^\ ]*ConfigServer ]]
}

# The hung-csf cleanup before a reload (77fe98cac), scoped to its target:
# the sleeps csf/lfd own and the processes started from a ConfigServer path.
# The former `killall sleep` and bare `pkill -9 -f ConfigServer` matched by
# substring across the whole box, twice per pass: every sleep died --
# second.sh's TERM-then-sleep-then-KILL window (the sleep gone, the -9
# follows the TERM at once), minute.sh, the guards, a watcher or a pass
# mid-wait -- and any command line merely mentioning ConfigServer was
# -9'd. A current csf/lfd spawns no sleep process at all, so this usually
# kills nothing, which is the point.
_csf_kill_own() {
  local _p _pp _cmd
  for _p in $(pgrep -x sleep 2>/dev/null); do
    _pp=$(awk '/^PPid:/ { print $2 }' "/proc/${_p}/status" 2>/dev/null)
    [ -n "${_pp}" ] || continue
    _cmd=$(tr '\0' ' ' 2>/dev/null < "/proc/${_pp}/cmdline")
    _csf_owned_cmdline "${_cmd}" && kill -9 "${_p}" 2>/dev/null
  done
  pkill -9 -f '^[^ ]*ConfigServer' 2>/dev/null
  return 0
}

# The DHCP servers named in root dhclient's lease files, one dotted quad a
# line. Never from log text: any local program can log a "DHCPREQUEST ... to
# <address>" or a "dhclient ... Failed" line.
_dhcp_lease_servers() {
  local _p _lf
  local _oct="(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])"
  for _p in $(pgrep -u root -x dhclient 2> /dev/null); do
    _lf=$(tr '\0' '\n' 2> /dev/null < "/proc/${_p}/cmdline" \
      | sed -n '/^-lf$/{n;p;q;}')
    [ -n "${_lf}" ] || _lf="/var/lib/dhcp/dhclient.leases"
    [ -f "${_lf}" ] && [ ! -L "${_lf}" ] || continue
    [ "$(stat -c %u "${_lf}" 2> /dev/null)" = "0" ] || continue
    sed -n -E 's/^[[:space:]]*option dhcp-server-identifier[[:space:]]+([0-9.]+);.*$/\1/p' "${_lf}"
  done | grep -E "^(${_oct}\.){3}${_oct}$" | sort -u
}

# dhclient renews its lease by unicast to the server that granted it, and
# csf's egress filter drops that unless csf.allow lets udp/67 out to it. Adds
# the allow line of each lease server that has none and prints that server;
# lines already in csf.allow stay, whoever wrote them.
_dhcp_allow_lease_servers() {
  local _srv
  [ -e "/etc/csf/csf.allow" ] || return 0
  for _srv in $(_dhcp_lease_servers); do
    if ! grep -qE "^udp\|out\|d=67\|d=${_srv//./\\.}([[:space:]#]|$)" /etc/csf/csf.allow; then
      echo "udp|out|d=67|d=${_srv} # Local DHCP out" >> /etc/csf/csf.allow
      echo "${_srv}"
    fi
  done
}

# Every server any lease file names: those of the running dhclients, whatever
# their owner, and every lease file in /var/lib/dhcp. Used only to keep lines,
# so a file another user could write can at most keep one; never to add one.
_dhcp_known_servers() {
  local _p _lf
  {
    for _p in $(pgrep -u root -x dhclient 2> /dev/null); do
      tr '\0' '\n' 2> /dev/null < "/proc/${_p}/cmdline" | sed -n '/^-lf$/{n;p;q;}'
    done
    ls -1 /var/lib/dhcp/*.leases 2> /dev/null
  } | sort -u | while IFS= read -r _lf; do
    [ -f "${_lf}" ] || continue
    sed -n -E 's/^[[:space:]]*option dhcp-server-identifier[[:space:]]+([0-9.]+);.*$/\1/p' "${_lf}"
  done | sort -u
}

# BOA's own DHCP allow lines (that exact shape) for a server no lease file
# names any more: a former server, or an address an older BOA took from a
# forged log line. Nothing is pruned unless a running root dhclient holds a
# lease, and a server named in any lease file on disk keeps its line, so a
# dhclient between restarts, or one whose lease file the add step does not
# trust, keeps its line; every other line stays.
_dhcp_prune_stale_lines() {
  local _keep _l _ip
  [ -e "/etc/csf/csf.allow" ] || return 0
  [ -n "$(_dhcp_lease_servers)" ] || return 0
  _keep="$(_dhcp_known_servers)"
  grep -E '^udp\|out\|d=67\|d=[0-9.]+ # Local DHCP out$' /etc/csf/csf.allow \
    | while IFS= read -r _l; do
    _ip="${_l#udp|out|d=67|d=}"
    _ip="${_ip%% *}"
    grep -qxF "${_ip}" <<< "${_keep}" && continue
    sed -i "/^udp|out|d=67|d=${_ip//./\\.} # Local DHCP out$/d" /etc/csf/csf.allow
  done
}

_whitelist_ip_dns() {
  csf -tr 1.1.1.1
  csf -tr 8.8.8.8
  csf -tr 9.9.9.9
  csf -dr 1.1.1.1
  csf -dr 8.8.8.8
  csf -dr 9.9.9.9
  [ -e "/etc/csf/csfpost.d/synproxy.sh" ] && synproxy_reassert -p "443 80" --no-quic -q &> /dev/null
  # Match the resolver lines literally and by their shape only: a bare address
  # at line start (the legacy form) or the d= field of the outbound entry
  # written below. The former wildcard-dot patterns (.*1.1.1.1.*) blanked
  # every line containing 1?1?1?1 -- a live Cloudflare /18, a Pingdom probe
  # and a dozen Site24x7 hosts on every pass -- which the providers' former
  # unconditional re-add masked and the empty-fetch fail-safe would not.
  local _r
  for _r in 1.1.1.1 8.8.8.8 9.9.9.9; do
    _r="${_r//./\\.}"
    sed -i -e "/^${_r}[[:space:]#]/d" -e "/^${_r}$/d" \
      -e "/|d=${_r}[[:space:]#]/d" -e "/|d=${_r}$/d" /etc/csf/csf.allow
    sed -i -e "/^${_r}[[:space:]#]/d" -e "/^${_r}$/d" /etc/csf/csf.ignore
  done
  echo "tcp|out|d=53|d=1.1.1.1 # Cloudflare DNS" >> /etc/csf/csf.allow
  echo "tcp|out|d=53|d=8.8.8.8 # Google DNS" >> /etc/csf/csf.allow
  echo "tcp|out|d=53|d=9.9.9.9 # Cleaner DNS" >> /etc/csf/csf.allow
  sed -i "/^$/d" /etc/csf/csf.ignore
  sed -i "/^$/d" /etc/csf/csf.allow
}

###
### Published crawler ranges: they tell a request from a vendor's own address
### from one that only gives the vendor's name. The AI report (weblogx), the
### harvest detector (scan_nginx.sh) and the search engine check
### (nginx_fleet.sh) read them. One file per vendor, one range per line, in a
### root-only folder no cleanup touches; a file's time is its last good
### download. Nothing here is written to csf, the IPv6 allow store or any nginx
### map: a reader decides what a list means, and each stops trusting one that
### is no longer refreshed.
###
_CRAWL_DIR="/var/lib/boa/crawler-ranges"
_CRAWL_LOCK="/run/boa_crawl_ranges.lock"
_CRAWL_SCAN="/var/xdrago/monitor/check/scan_nginx.sh"
_CRAWL_FLEET="/var/xdrago/nginx_fleet.sh"
# The AI report's vendors, then the ones only the harvest detector and the
# search engine check name; the check's own three.
_CRAWL_AI="openai anthropic perplexity commoncrawl amazon mistral google duckduckgo"
_CRAWL_ALL="${_CRAWL_AI} bing apple"
_CRAWL_SE="google bing apple"
# Not _crlGet: nine retries nine seconds apart would hold the step for minutes
# on a dead endpoint. One try each, all at once, bounded twice (curl's own
# limits and timeout), so the step ends within about a minute.
_crlCrawl="-L --max-redirs 3 -s --fail --proto =https --proto-redir =https --connect-timeout 10 --max-time 40 --max-filesize 1048576 -A iCab"

# Each vendor's own lists, from its crawler documentation. Google's
# user-triggered-fetchers.json carries other parties' traffic, so it is kept
# apart as googleshared and never confirms who sent a request.
_crawl_urls() {
  case "${1}" in
    openai)
      echo "https://openai.com/gptbot.json"
      echo "https://openai.com/searchbot.json"
      echo "https://openai.com/chatgpt-user.json"
      echo "https://openai.com/adsbot.json"
      ;;
    anthropic)
      echo "https://claude.com/crawling/bots.json"
      ;;
    perplexity)
      echo "https://www.perplexity.ai/perplexitybot.json"
      echo "https://www.perplexity.ai/perplexity-user.json"
      ;;
    commoncrawl)
      echo "https://index.commoncrawl.org/ccbot.json"
      ;;
    amazon)
      echo "https://amzndevresources.com/amazonbot/amazonbot-ip-addresses.json"
      echo "https://amzndevresources.com/amazonbot/searchbot-ip-addresses.json"
      echo "https://amzndevresources.com/amazonbot/amznuser-ip-addresses.json"
      ;;
    mistral)
      echo "https://mistral.ai/mistralai-user-ips.json"
      echo "https://mistral.ai/mistralai-index-ips.json"
      ;;
    google)
      echo "https://developers.google.com/static/crawling/ipranges/common-crawlers.json"
      echo "https://developers.google.com/static/crawling/ipranges/special-crawlers.json"
      echo "https://developers.google.com/static/crawling/ipranges/user-triggered-fetchers-google.json"
      echo "https://developers.google.com/static/crawling/ipranges/user-triggered-agents.json"
      ;;
    googleshared)
      # Addresses Google's cloud lends to fetchers its users run: never a
      # confirmation, only so those fetchers' names from there read "not
      # checked" rather than "claimed".
      echo "https://developers.google.com/static/crawling/ipranges/user-triggered-fetchers.json"
      ;;
    duckduckgo)
      echo "https://duckduckgo.com/duckduckbot.json"
      echo "https://duckduckgo.com/duckassistbot.json"
      ;;
    bing)
      echo "https://www.bing.com/toolbox/bingbot.json"
      ;;
    apple)
      echo "https://search.developer.apple.com/applebot.json"
      ;;
  esac
}

# Names each vendor's crawlers give, tried against the harvest detector's
# exemption pattern to learn whose lists its EXEMPT line will read.
_crawl_names() {
  case "${1}" in
    openai) echo "GPTBot|OAI-SearchBot|OAI-AdsBot|ChatGPT-User" ;;
    anthropic) echo "ClaudeBot|Claude-User|Claude-SearchBot|anthropic-ai" ;;
    perplexity) echo "PerplexityBot|Perplexity-User" ;;
    commoncrawl) echo "CCBot" ;;
    amazon) echo "Amazonbot|Amzn-SearchBot|Amzn-User" ;;
    mistral) echo "MistralAI-User|MistralAI-Index" ;;
    google) echo "Googlebot|Googlebot-Image|GoogleOther|Google Favicon|Mediapartners-Google|AdsBot-Google|Storebot-Google|Google-InspectionTool|Google-CloudVertexBot|Google-Agent" ;;
    duckduckgo) echo "DuckDuckBot|DuckAssistBot" ;;
    bing) echo "bingbot|adidxbot|MicrosoftPreview" ;;
    apple) echo "Applebot" ;;
  esac
}

# The vendors whose lists something on this server reads: the AI report's
# when GoAccess and the report are both on, the ones the harvest detector's
# exemption covers when the detector is installed and on, and the search
# engines' when the crawler-fleet guard is installed with its check of them
# and neither is off. The settings are read the way those scripts read them;
# the detector's shipped exemption comes from its installed copy, so the two
# never drift apart.
# Google's shared list goes wherever Google's own lists go.
_crawl_emit() {
  echo "${1}"
  [[ "${1}" == "google" ]] && echo "googleshared"
  return 0
}
_crawl_wanted() {
  local _shipped="" _seHas=0
  if [[ -r "${_CRAWL_SCAN}" ]]; then
    _shipped="$(sed -n 's/^_NGINX_HARVEST_UA_EXEMPT="\(.*\)"$/\1/p' "${_CRAWL_SCAN}" | head -n 1)"
  fi
  grep -q '^_NGINX_FLEET_SE_ACTION=' "${_CRAWL_FLEET}" 2> /dev/null && _seHas=1
  (
    _ENABLE_GOACCESS=""
    _GOACCESS_AI_REPORT=""
    _NGINX_HARVEST_DETECT="YES"
    _NGINX_HARVEST_UA_EXEMPT="${_shipped}"
    _NGINX_FLEET_DETECT="YES"
    _NGINX_FLEET_SE_ACTION=""
    # shellcheck disable=SC1090
    [[ -e "${_BOA_CNF}" ]] && source "${_BOA_CNF}" > /dev/null 2>&1
    _crAi=0
    _crHrv=0
    _crSe=0
    _crEre="${_NGINX_HARVEST_UA_EXEMPT}"
    [[ "${_ENABLE_GOACCESS}" = "YES" && "${_GOACCESS_AI_REPORT}" = "YES" ]] && _crAi=1
    if [[ -n "${_shipped}" && "${_NGINX_HARVEST_DETECT}" = "YES" && -n "${_crEre}" ]]; then
      # An invalid override falls back to the shipped list, as in the detector.
      [[ "probe" =~ ${_crEre} ]] 2> /dev/null
      (( $? > 1 )) && _crEre="${_shipped}"
      _crHrv=1
    fi
    if (( _seHas )) && [[ "${_NGINX_FLEET_DETECT}" != "NO" && "${_NGINX_FLEET_SE_ACTION^^}" != "OFF" ]]; then
      _crSe=1
    fi
    for _crV in ${_CRAWL_ALL}; do
      if { (( _crAi )) && [[ " ${_CRAWL_AI} " == *" ${_crV} "* ]]; } \
        || { (( _crSe )) && [[ " ${_CRAWL_SE} " == *" ${_crV} "* ]]; }; then
        _crawl_emit "${_crV}"
        continue
      fi
      (( _crHrv )) || continue
      IFS='|' read -ra _crNames <<< "$(_crawl_names "${_crV}")"
      for _crN in "${_crNames[@]}"; do
        if [[ "${_crN}" =~ ${_crEre} ]]; then
          _crawl_emit "${_crV}"
          break
        fi
      done
    done
  )
}

# One downloaded list, printed one range per line, or nothing and non-zero.
# Good only whole: a complete JSON document in the vendors' shared shape (a
# "prefixes" array of ipv4Prefix / ipv6Prefix strings), every value passing
# the validators above, none wider than /8 for IPv4 (the validator's floor)
# or /19 for IPv6. A list with one bad value is refused, never filtered.
_crawl_parse() {
  local _f="${1}" _n _m _fam _x
  [[ -s "${_f}" ]] || return 1
  [[ "$(tr -d '[:space:]' < "${_f}" | tail -c 1)" = "}" ]] || return 1
  grep -q '"prefixes"[[:space:]]*:' "${_f}" || return 1
  _n=$(grep -o '"ipv[46]Prefix"' "${_f}" | wc -l)
  _m=$(grep -o '"ipv[46]Prefix"[[:space:]]*:[[:space:]]*"[^"]*"' "${_f}" | wc -l)
  (( _n > 0 && _n == _m )) || return 1
  while read -r _fam _x; do
    if [[ "${_fam}" = "4" ]]; then
      _is_ipv4_or_cidr "${_x}" || return 1
    else
      _is_ipv6_or_cidr "${_x}" || return 1
      [[ "${_x}" != */* ]] || (( ${_x##*/} >= 19 )) || return 1
    fi
    echo "${_x}"
  done < <(grep -o '"ipv[46]Prefix"[[:space:]]*:[[:space:]]*"[^"]*"' "${_f}" \
    | sed 's/^"ipv\([46]\)Prefix"[[:space:]]*:[[:space:]]*"\(.*\)"$/\1 \2/')
}

# A vendor's file is replaced only when every one of its lists came down
# good; otherwise the last good file stays, ageing, and the readers stop
# trusting it: the reports after a week, whatever refuses a request after
# three days. A server that reads none of them asks nobody.
_crawl_ranges_refresh() {
  local _vendors _v _u _i=0 _j _tmp _ok
  local -a _pids=()
  local -A _idx=()
  _vendors="$(_crawl_wanted)"
  if [[ -z "${_vendors}" ]]; then
    echo "crawler ranges: nothing on this server reads them, nothing fetched"
    return 0
  fi
  if [[ -L "${_CRAWL_DIR}" || -L "${_CRAWL_DIR%/*}" ]]; then
    echo "crawler ranges: ${_CRAWL_DIR} is a link, nothing fetched"
    return 0
  fi
  mkdir -p "${_CRAWL_DIR}" \
    && chown root:root "${_CRAWL_DIR}" \
    && chmod 0700 "${_CRAWL_DIR}" || return 0
  # A run killed half way leaves its download folder; the next one clears it.
  find "${_CRAWL_DIR}" -mindepth 1 -maxdepth 1 -type d -name '.fetch.*' -mmin +60 \
    -exec rm -rf {} + 2> /dev/null
  _tmp="$(mktemp -d "${_CRAWL_DIR}/.fetch.XXXXXX")" || return 0
  for _v in ${_vendors}; do
    while IFS= read -r _u; do
      [[ -n "${_u}" ]] || continue
      _i=$((_i + 1))
      _idx["${_v}"]="${_idx["${_v}"]:-} ${_i}"
      # shellcheck disable=SC2086
      ( timeout -k 5 45 curl ${_crlCrawl} "${_u}" > "${_tmp}/${_i}.json" 2> /dev/null
        echo "$?" > "${_tmp}/${_i}.rc" ) &
      _pids+=("$!")
    done < <(_crawl_urls "${_v}")
  done
  (( ${#_pids[@]} )) && wait "${_pids[@]}"
  for _v in ${_vendors}; do
    _ok=1
    : > "${_tmp}/${_v}.all"
    for _j in ${_idx["${_v}"]:-}; do
      if [[ "$(cat "${_tmp}/${_j}.rc" 2> /dev/null)" != "0" ]] \
        || ! _crawl_parse "${_tmp}/${_j}.json" >> "${_tmp}/${_v}.all"; then
        _ok=0
        break
      fi
    done
    [[ -n "${_idx["${_v}"]:-}" ]] || _ok=0
    if (( _ok )) \
      && LC_ALL=C sort -u "${_tmp}/${_v}.all" > "${_tmp}/${_v}.txt" \
      && [[ -s "${_tmp}/${_v}.txt" ]] \
      && chmod 0600 "${_tmp}/${_v}.txt" \
      && mv -f "${_tmp}/${_v}.txt" "${_CRAWL_DIR}/${_v}.txt"; then
      echo "crawler ranges: ${_v} refreshed, $(grep -c . "${_CRAWL_DIR}/${_v}.txt") ranges"
    else
      echo "crawler ranges: ${_v} not refreshed (a download failed or was not a valid list), the last good list stays"
    fi
  done
  rm -rf "${_tmp}"
}

# One refresh at a time: the daily pass, the six-hourly line and the one
# nginx_fleet.sh starts would ask every vendor twice and race to the same file.
_crawl_ranges_run() (
  { exec 9> "${_CRAWL_LOCK}"; } 2> /dev/null
  if command -v flock > /dev/null 2>&1 && ! flock -n 9; then
    echo "crawler ranges: another refresh is running, nothing fetched"
    exit 0
  fi
  _crawl_ranges_refresh
)

###
### What this run does. No argument: the daily pass, then the crawler ranges.
### --crawl-ranges: the crawler ranges alone, nothing of the firewall, after a
### random wait of up to ten minutes that keeps servers from asking all at
### once; no wait on a terminal or with --now, which nginx_fleet.sh adds.
### Anything else stops here, before the pass changes a thing. A caller checks
### that the installed copy knows --crawl-ranges first: one from before it runs
### the daily pass whatever it is given.
###
_waterMode=pass
_waterNow=NO
while [ "$#" -gt 0 ]; do
  case "${1}" in
    --crawl-ranges) _waterMode=ranges ;;
    --now) _waterNow=YES ;;
    *) _waterMode=usage; break ;;
  esac
  shift
done
if [ "${_waterMode}" = "usage" ] \
  || { [ "${_waterMode}" = "pass" ] && [ "${_waterNow}" = "YES" ]; }; then
  echo "usage: guest-water.sh [--crawl-ranges [--now]]" >&2
  exit 1
fi
if [ "${_waterMode}" = "ranges" ]; then
  if [ "${_waterNow}" != "YES" ] && [ ! -t 0 ]; then
    sleep $((RANDOM % 600))
  fi
  _crawl_ranges_run
  exit 0
fi

if [ -x "/usr/sbin/csf" ] && [ -e "/etc/csf/csf.deny" ]; then
  if [ -e "/root/.local.IP.list" ]; then
    echo local dr/tr start $(date)
    for _IP in `cat /root/.local.IP.list \
      | cut -d '#' -f1 \
      | sort \
      | uniq \
      | tr -d "\s"`; do
      csf -dr ${_IP} &> /dev/null
      csf -tr ${_IP} &> /dev/null
      [ -e "/etc/csf/csfpost.d/synproxy.sh" ] && synproxy_reassert -p "443 80" --no-quic -q &> /dev/null
    done
  fi

  _n=$((RANDOM%120+90))
  touch /run/water.pid
  echo Waiting ${_n} seconds...
  sleep ${_n}

  _NOW=$(date +%y%m%d-%H%M%S)
  _NOW=${_NOW//[^0-9-]/}
  _useCnfUpdate=NO
  _vBs="/var/backups"
  _useCnf="/etc/csf/csf.allow"
  _preCnf="${_vBs}/dragon/t/csf.allow.backup-${_NOW}"
  _brkCnf="${_vBs}/dragon/t/csf.allow.broken-${_NOW}"
  # The resolver refresh runs BEFORE the snapshot, outside the guarded window:
  # it deletes the pass's own resolver lines by shape and re-appends them in
  # the outbound form, and no own-line pattern of the guard names a resolver
  # line ("# Cloudflare DNS", a legacy bare address). Snapshotted first, a box
  # whose resolver lines an operator had removed -- or one still carrying the
  # legacy bare form -- saw its own resolver churn as a foreign hunk, rolled
  # the refresh back to the resolver-less snapshot and repeated that daily.
  _whitelist_ip_dns
  if [ -f "${_useCnf}" ]; then
    mkdir -p ${_vBs}/dragon/t/
    cp -af ${_useCnf} ${_preCnf}
  fi

  _whitelist_ip_pingdom
  _whitelist_ip_uptimerobot
  _whitelist_ip_bugbug
  _whitelist_ip_cloudflare
  _whitelist_ip_migration_proxy
  _whitelist_ip_googlebot
  _whitelist_ip_google_special
  _whitelist_ip_microsoft
  [ -e "/root/.extended.firewall.exceptions.cnf" ] && _whitelist_ip_imperva
  [ -e "/root/.extended.firewall.exceptions.cnf" ] && _whitelist_ip_sucuri
  [ -e "/root/.extended.firewall.exceptions.cnf" ] && _whitelist_ip_authzero
  [ -e "/root/.extended.firewall.exceptions.cnf" ] && _whitelist_ip_site24x7_extra
  [ -e "/root/.extended.firewall.exceptions.cnf" ] && _whitelist_ip_site24x7

  if [ -f "${_useCnf}" ]; then
    if [ ! -s "${_preCnf}" ]; then
      # No snapshot: nothing to roll back to, so the live file stays
      # (the sibling in sql.sh.inc takes the same way out).
      _useCnfUpdate=YES
      echo "NO $(date) diff3 no snapshot ${_preCnf}" >> ${_vBs}/dragon/t/csf.log
    else
      # Only the lines the pass does not own count (_csf_allow_foreign_diff:
      # sorted copies, every hunk made of its own lines ignored).
      _diffCnfTest=$(_csf_allow_foreign_diff "${_useCnf}" "${_preCnf}")
      if [ -z "${_diffCnfTest}" ]; then
        _useCnfUpdate=YES
        echo "YES $(date) diff0 empty" >> ${_vBs}/dragon/t/csf.log
      else
        _diffCnfTest=$(echo -n ${_diffCnfTest} | fmt -su -w 2500 2>&1)
        echo "NO $(date) diff1 ${_diffCnfTest}" >> ${_vBs}/dragon/t/csf.log
      fi
    fi
  fi
  if [ "${_useCnfUpdate}" = "NO" ] && [ -s "${_preCnf}" ]; then
    cp -af ${_useCnf} ${_brkCnf}
    cp -af ${_preCnf} ${_useCnf}
    _csf_allow_rollback_alert "${_diffCnfTest}" "${_brkCnf}" "${_preCnf}"
  fi

  if [ -e "/etc/boa/.full.csf.cleanup.cnf" ]; then
    sed -i "s/.*do not delete.*//g" /etc/csf/csf.deny
    wait
    sed -i "/^$/d" /etc/csf/csf.deny
    wait
  fi

  _csf_kill_own
  rm -f /etc/csf/csf.error
  if [ -e "/etc/csf/csfpost.d/synproxy.sh" ]; then
    csf -ra &> /dev/null
    synproxy_reassert -p "443 80" --no-quic -q &> /dev/null
  else
    csf -r &> /dev/null
  fi
  csf -tf
  ### Linux kernel TCP SACK CVEs mitigation
  ### CVE-2019-11477 SACK Panic
  ### CVE-2019-11478 SACK Slowness
  ### CVE-2019-11479 Excess Resource Consumption Due to Low MSS Values
  if [ -x "/usr/sbin/csf" ] && [ -e "/etc/csf/csf.deny" ]; then
    ### Persist the rules via csfpost.sh so csf -r cannot flush them; the
    ### appended lines use POSIX redirects only (csfpost.sh runs under sh).
    ### Gated on -x so the fresh-install csfpost.sh seeding block in
    ### BOA.sh.txt (gated on ! -x) is never preempted.
    if [ -x "/etc/csf/csfpost.sh" ] \
      && ! grep -q "BOA-SACK-MITIGATION" /etc/csf/csfpost.sh; then
      echo "### BOA-SACK-MITIGATION begin (CVE-2019-11477/78/79) do not edit" >> /etc/csf/csfpost.sh
      echo "sysctl net.ipv4.tcp_mtu_probing=0 >/dev/null 2>&1" >> /etc/csf/csfpost.sh
      echo "iptables -C INPUT -p tcp -m tcpmss --mss 1:500 -j DROP >/dev/null 2>&1 || iptables -A INPUT -p tcp -m tcpmss --mss 1:500 -j DROP" >> /etc/csf/csfpost.sh
      echo "ip6tables -C INPUT -p tcp -m tcpmss --mss 1:500 -j DROP >/dev/null 2>&1 || ip6tables -A INPUT -p tcp -m tcpmss --mss 1:500 -j DROP" >> /etc/csf/csfpost.sh
      echo "### BOA-SACK-MITIGATION end" >> /etc/csf/csfpost.sh
    fi
    _SACK_TEST=$(ip6tables --list | grep tcpmss)
    if [[ ! "${_SACK_TEST}" =~ "tcpmss" ]]; then
      sysctl net.ipv4.tcp_mtu_probing=0 &> /dev/null
      iptables -A INPUT -p tcp -m tcpmss --mss 1:500 -j DROP &> /dev/null
      ip6tables -A INPUT -p tcp -m tcpmss --mss 1:500 -j DROP &> /dev/null
      [ -e "/etc/csf/csfpost.d/synproxy.sh" ] && synproxy_reassert -p "443 80" --no-quic -q &> /dev/null
    fi
  fi

  echo local start $(date)
  _local_ip_rg

  _HA=/var/xdrago/monitor/log/hackcheck.archive.log
  _HX=/var/xdrago/monitor/log/hackcheck.archive.x3.log
  _WA=/var/xdrago/monitor/log/scan_nginx.archive.log
  _WX=/var/xdrago/monitor/log/scan_nginx.archive.x3.log
  _FA=/var/xdrago/monitor/log/hackftp.archive.log
  _FX=/var/xdrago/monitor/log/hackftp.archive.x3.log

  echo guard start $(date)
  _guard_stats
  _guard_prune
  _guard_trim
  rm -f /var/xdrago/monitor/log/ssh.log
  rm -f /var/xdrago/monitor/log/web.log
  rm -f /var/xdrago/monitor/log/ftp.log

  _csf_kill_own
  rm -f /etc/csf/csf.error
  service lfd restart
  _NOW=$(date +%y%m%d-%H%M%S)
  cp -a /etc/csf/csf.allow /var/backups/csf/water/csf.allow-dhcp-${_NOW}
  _dhcp_prune_stale_lines
  _NOW=$(date +%y%m%d-%H%M%S)
  cp -a /etc/csf/csf.allow /var/backups/csf/water/csf.allow-clear-${_NOW}
  sed -i "/^$/d" /etc/csf/csf.allow
  wait
  sed -i "/^$/d" /etc/csf/csf.ignore
  wait
  _dhcp_allow_lease_servers > /dev/null
  if [ -e "/etc/csf/csfpost.d/synproxy.sh" ]; then
    csf -ra &> /dev/null
    synproxy_reassert -p "443 80" --no-quic -q &> /dev/null
  else
    csf -r &> /dev/null
  fi
  ### Linux kernel TCP SACK CVEs mitigation
  ### CVE-2019-11477 SACK Panic
  ### CVE-2019-11478 SACK Slowness
  ### CVE-2019-11479 Excess Resource Consumption Due to Low MSS Values
  if [ -x "/usr/sbin/csf" ] && [ -e "/etc/csf/csf.deny" ]; then
    ### Persist the rules via csfpost.sh so csf -r cannot flush them; the
    ### appended lines use POSIX redirects only (csfpost.sh runs under sh).
    ### Gated on -x so the fresh-install csfpost.sh seeding block in
    ### BOA.sh.txt (gated on ! -x) is never preempted.
    if [ -x "/etc/csf/csfpost.sh" ] \
      && ! grep -q "BOA-SACK-MITIGATION" /etc/csf/csfpost.sh; then
      echo "### BOA-SACK-MITIGATION begin (CVE-2019-11477/78/79) do not edit" >> /etc/csf/csfpost.sh
      echo "sysctl net.ipv4.tcp_mtu_probing=0 >/dev/null 2>&1" >> /etc/csf/csfpost.sh
      echo "iptables -C INPUT -p tcp -m tcpmss --mss 1:500 -j DROP >/dev/null 2>&1 || iptables -A INPUT -p tcp -m tcpmss --mss 1:500 -j DROP" >> /etc/csf/csfpost.sh
      echo "ip6tables -C INPUT -p tcp -m tcpmss --mss 1:500 -j DROP >/dev/null 2>&1 || ip6tables -A INPUT -p tcp -m tcpmss --mss 1:500 -j DROP" >> /etc/csf/csfpost.sh
      echo "### BOA-SACK-MITIGATION end" >> /etc/csf/csfpost.sh
    fi
    _SACK_TEST=$(ip6tables --list | grep tcpmss)
    if [[ ! "${_SACK_TEST}" =~ "tcpmss" ]]; then
      sysctl net.ipv4.tcp_mtu_probing=0 &> /dev/null
      iptables -A INPUT -p tcp -m tcpmss --mss 1:500 -j DROP &> /dev/null
      ip6tables -A INPUT -p tcp -m tcpmss --mss 1:500 -j DROP &> /dev/null
      [ -e "/etc/csf/csfpost.d/synproxy.sh" ] && synproxy_reassert -p "443 80" --no-quic -q &> /dev/null
    fi
  fi
  rm -f /run/water.pid
  echo guard fin $(date)
  ntpdate pool.ntp.org > /dev/null 2>&1 &
fi
### After the water.pid window, never inside it: the downloads cannot
### lengthen the time the minute checks stand aside.
_crawl_ranges_run
exit 0
