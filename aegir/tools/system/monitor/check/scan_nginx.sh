#!/bin/bash

# ==============================================================================
# Script to Monitor and Block Suspicious NGINX Activity (DoS and DDoS)
# ==============================================================================

###
### Atomic lock/unlock to prevent TOCTOU race
###
_manage_single_lock() {
  _SELF_NAME="${_SELF_NAME:-$(basename "$0")}"
  for _L in "/opt/local/bin/lock.inc" "/opt/local/lib/lock.inc"; do
    [ -r "${_L}" ] && . "${_L}" && break
  done
  if [ -n "${_SINGLE_INSTANCE_LIB_VER:-}" ] && command -v _single_instance_lock >/dev/null 2>&1; then
    # use shared lock if available
    _single_instance_lock
  else
    # -------- legacy pgrep guard ---------
    # Exit if more than 2 instances of this script are running
    _SCRIPT=$(basename "$0")
    _CNT=$(pgrep -u root -U root -fc "(^|(^| )[^ ]*bash )[^ ]*/${_SCRIPT//./\\.}( |$)")
    if (( _CNT > 2 )); then
      echo "Too many ${_SCRIPT} running $(date) (count=${_CNT})" >> /var/log/boa/too.many.log
      exit 0
    fi
  fi
}
_manage_single_lock

# ==============================
# Configuration and Environment
# ==============================

# Enable verbose mode if debug configuration exists. The cnf is not sourced
# yet at this point, so the variable arm reads the file directly.
if [[ -e "/etc/boa/.debug.monitor.cnf" ]] \
  || grep -qiE "^[[:space:]]*(export[[:space:]]+)?_DEBUG_MONITOR=[\"' ]*YES" /root/.barracuda.cnf 2>/dev/null; then
  set -x
fi

# Enable strict error handling for debugging only
# set -euo pipefail

# Set environment variables
export HOME='/root'
export PATH='/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin'

# Set Internal Field Separator for safe parsing
IFS=$'\n\t'

# Constants
_TIMES=$(date +%y%m%d-%H%M%S)
# Guarded read: this runs every few seconds from the nginx guard, and a
# missing cache file must not spray shell errors into the monitor log.
_MYIP=""
[ -e "/root/.found_correct_ipv4.cnf" ] \
  && _MYIP=$(cat /root/.found_correct_ipv4.cnf 2>/dev/null | tr -d '\n')

# Function to perform rounded division
_inc_round_division() {
  local numerator=$1
  local denominator=$2
  echo $(( (numerator + (denominator / 2)) / denominator ))
}

# A cnf value the scorer drops or replaces stays in /root/.barracuda.cnf until
# the operator fixes it: autoupboa never writes over these keys, and
# nginx_guard runs this script with its output sent to /dev/null. So each such
# notice also goes to the general debug log, whatever _NGINX_DOS_LOG says, once
# per value and once more in each new file after a rotation, so the live log
# holds it while the value is bad. The marker keeps the log's inode and the
# value reported; a good value only removes it. web.log and the archive log
# are parsed for addresses: never here. The path is fixed inside the function,
# so nothing sourced from the cnf can move it.
_config_notice() {
  local _log="/var/log/scan_nginx_debug.log"
  local _mark="$1"
  local _notice="$2"
  local _value="$3"
  local _ino=""
  local _last=""
  if [[ -z "${_notice}" ]]; then
    [[ -e "${_mark}" ]] && rm -f "${_mark}"
    return 0
  fi
  echo "CONFIG: ${_notice}"
  _ino=$(stat -c %i "${_log}" 2> /dev/null)
  [[ -e "${_mark}" ]] && _last=$(< "${_mark}")
  # Both sides go through command substitution, which strips trailing
  # newlines alike, so a value ending in one still matches its marker.
  if [[ -z "${_ino}" || "${_last}" != "$(printf "%s %s" "${_ino}" "${_value}")" ]]; then
    printf "%s %s REASON: %s; the value in /root/.barracuda.cnf is: %s\n" \
      "$(date)" "CONFIG" "${_notice}" "${_value}" >> "${_log}"
    _ino=$(stat -c %i "${_log}" 2> /dev/null)
    printf "%s %s\n" "${_ino}" "${_value}" > "${_mark}"
  fi
}

# ==============================
# Default Configuration Values
# ==============================

# Default number of lines to process from access.log (positive integer)
_NGINX_DOS_LINES=1999

# Default max allowed number for blocking (positive integer)
_NGINX_DOS_LIMIT=399

# Default mode (1 or 2)
_NGINX_DOS_MODE=2

# Default divisor for increments (positive integer)
_NGINX_DOS_DIV_INC_NR=40
_NGINX_DOS_DIV_INC_S_NR=$(( _NGINX_DOS_DIV_INC_NR * 2 ))

# Default min allowed number for increments (positive integer)
_NGINX_DOS_INC_MIN=3

# Default logging mode, can be SILENT (none), NORMAL or VERBOSE
_NGINX_DOS_LOG=VERBOSE

# Debug instrumentation gate; the cnf value wins after the source below.
_DEBUG_MONITOR=NO

# ---- DDoS / Shared-UA flood detection ----
# These thresholds are evaluated against a SHORT window: nginx_guard.sh runs
# this script roughly every 5s and byte-offset tracking means each run scores
# only the log lines appended since the previous run. The original defaults
# (20 IPs / 200 reqs / 3-req block) were far too low for that window: on a
# high-traffic site the single most common mobile-browser UA string is shared
# by well over 20 distinct IPs (and 200 reqs) within 5s, so the detector flagged
# a legitimate popular browser as an "attack fingerprint" and banned every
# visitor that made >=3 requests under it (observed on a busy hosted D7 site:
# dozens of real residential IPs banned at [x3]-[x6] mid-search).
# Note a genuine distributed botnet RANDOMISES its UA per IP, so one UA shared
# by many IPs is the signature of a real browser, not a bot. The values below
# are sized so only an implausibly homogeneous burst trips the detector;
# genuinely abusive single IPs are still caught by the per-IP weighted scorer
# (_handle_blocking, > _NGINX_DOS_LIMIT) and by the path-flood detector. Tune
# per box in /root/.barracuda.cnf.
#
# Minimum number of distinct IPs sharing the same User-Agent string within the
# current scan window before the UA is considered an attack fingerprint.
_NGINX_DDOS_UA_IP_THRESHOLD=100

# Minimum per-UA request count (across all IPs) in the scan window required to
# declare a DDoS. Catches fast floods even when IPs are few but requests are
# extreme. ~1000 reqs in a ~5s window is ~200 req/s of one exact UA string.
_NGINX_DDOS_UA_REQ_THRESHOLD=1000

# When a DDoS UA is confirmed, only block IPs that contributed at least this
# many requests with that UA. A legitimate search session (results page +
# per-keystroke autocomplete + AJAX views + result clicks) easily reaches a
# handful of requests under one UA in a few seconds, so a low value here is
# exactly what banned the real visitors above; 20 sits clear of any single human
# session while still catching one IP hammering a shared UA.
_NGINX_DDOS_IP_MIN_REQS=20

# ---- Distributed UA-burst scanner-fleet detection (on by default, opt-out) ----
# The per-IP scorer and the DDoS-UA scorer above both EXCLUDE 301 redirects and
# both need a high per-IP / per-UA volume, so a distributed auth-probe flood --
# dozens of cloud IPs sharing ONE forged UA, a few requests each, ~half of them
# 301 redirects to non-Drupal CMS paths -- slips through every existing gate.
# (This is the shape that saturated a small VM on 2026-06-29: ~70 IPs, one UA,
# median 3-4 reqs/IP, ~94% of them 3xx/4xx, none near the per-IP threshold.)
#
# This detector groups by UA, counts ALL statuses INCLUDING 301, and trips only
# when a UA is shared by many IPs AND its traffic is overwhelmingly 3xx/4xx to
# nonexistent paths.  That bad-status ratio is the key false-positive guard: a
# real popular-browser UA shared by many legitimate IPs is ~all 200/304, so it
# never trips, which is why the IP threshold can sit far below the DDoS-UA one
# without re-introducing that popular-browser over-ban.  Set DETECT=NO in
# /root/.barracuda.cnf to disable.  Tune tighter, never looser, on real reports.
_NGINX_UA_BURST_DETECT="YES"
# Minimum distinct IPs sharing one exact UA in the scan window.
_NGINX_UA_BURST_IP_MIN=12
# Minimum total requests for that UA (across all its IPs) in the window.
_NGINX_UA_BURST_REQ_MIN=60
# Minimum percentage of that UA's requests that are "bad" (3xx redirect or 4xx)
# before the fleet is declared hostile.  A legitimate browser fleet is mostly
# 200/304 and stays far below this; only a scanner fleet exceeds it.
_NGINX_UA_BURST_BAD_PCT=80
# When the fleet trips, block only IPs that themselves sent at least this many
# bad (3xx/4xx) probes under that UA.  A legitimate visitor sharing the UA sent
# 200s (zero bad) and is therefore never blocked.
_NGINX_UA_BURST_IP_MIN_BAD=3

# ---- Coordinated document-harvest detection ----
# The existing scorers all key on error ratio or per-IP rate. A distributed
# content scraper trips neither: it succeeds (mostly 2xx) and each of its
# addresses stays far below _NGINX_DOS_LIMIT. What it cannot hide is shape --
# many addresses, under one user agent, each pulling a different document and
# almost never re-reading one.
#
# This runs as its own periodic pass, NOT in the per-line loop. nginx_guard.sh
# invokes this script roughly every 5s and the byte-offset reader means a pass
# sees only a few seconds of log; every candidate signal for this attack class
# is dead or inverted at that width. It needs a few minutes of context, so it
# re-reads a bounded tail on its own schedule.
_NGINX_HARVEST_DETECT="YES"
# REPORT logs WOULD-BAN lines and bans nothing. BAN_NAMED bans only cohorts
# that ALSO match _NGINX_HARVEST_BAN_UA, an operator decision about a known
# attacker. BAN arms the heuristic itself and must not be a default.
_NGINX_HARVEST_ACTION="REPORT"
_NGINX_HARVEST_BAN_UA=""
_NGINX_HARVEST_INTERVAL=60
_NGINX_HARVEST_WINDOW=300
# Fail closed: if the bounded tail does not span this many seconds the box is
# too busy for MAX_LINES and the sample is not representative, so no trip.
_NGINX_HARVEST_MIN_SPAN=180
_NGINX_HARVEST_MAX_LINES=20000
# M: documents an address must pull before it counts as a cohort member.
_NGINX_HARVEST_IP_MIN_REQS=10
# K: heavy members needed to call it coordinated.
_NGINX_HARVEST_IP_THRESHOLD=32
_NGINX_HARVEST_IP_MAX=400
# The keystone. A harvest reads each document once, so distinct-URI share runs
# at or near 100%; real audiences re-read popular pages and sit far below.
_NGINX_HARVEST_UNIQ_PCT=85
_NGINX_HARVEST_OK_PCT=70
# Melt guard: under saturation everything degrades, and a degrading box is not
# evidence of a harvest.
_NGINX_HARVEST_BAD_PCT=5
# Collapsed-realip guard: if this share of a cohort sits inside csf.allow the
# vhost is probably reporting CDN edges as clients, so skip it entirely.
_NGINX_HARVEST_ALLOW_PCT=20
# Cost path. A harvest that pulls expensive pages melts the box on a handful
# of requests per address, so no volume floor can see it. Measured on a real
# incident: the attacker held 90-97% of all backend seconds in every 5-minute
# window of the episode that no volume gate caught, while the worst legitimate
# cohort ever measured on the same box held 22.8%.
_NGINX_HARVEST_COST_PCT=50
_NGINX_HARVEST_COST_IP_MIN=16
_NGINX_HARVEST_COST_MEAN=5
_NGINX_HARVEST_IP_MAX_UAS=2
_NGINX_HARVEST_EXCL_PCT=90
_NGINX_HARVEST_MAX_BANS=10
# NB: the SERP favicon fetcher's token is "Google Favicon" -- with a SPACE, so
# it matches neither Googlebot nor Google-. The space is Google's, not a typo,
# and it means a /root/.barracuda.cnf override of this list must be QUOTED.
_NGINX_HARVEST_UA_EXEMPT="Googlebot|Google-|GoogleOther|Google Favicon|Mediapartners-Google|AdsBot|Storebot-Google|bingbot|Applebot|DuckDuckBot|Yandex|Baiduspider|SeznamBot|PetalBot|Qwantbot|coccocbot|Yeti|Sogou|archive\.org_bot|facebookexternalhit|Twitterbot|LinkedInBot|Slackbot|Discordbot|TelegramBot|Pinterest|Site24x7|Pingdom|UptimeRobot|StatusCake"
# Shipped copy, taken before the cnf is sourced, for the invalid-override
# fallback in the pattern validation below.
_HRV_UA_EXEMPT_SHIPPED="${_NGINX_HARVEST_UA_EXEMPT}"
# The crawler-fleet guard's own settings (nginx_fleet.sh), read here because a
# name alone stops exempting once it refuses forged search engines: while the
# action there is BAN, the default, a group or an address that names a crawler
# and is not on the addresses its vendor publishes is judged here like any
# other. An empty value is BAN there and here; any other value keeps the
# exemption by name.
_NGINX_FLEET_DETECT="YES"
_NGINX_FLEET_SE_ACTION="BAN"
_HRV_STAMP="/var/xdrago/monitor/log/.harvest.stamp"
_HRV_LOG="/var/xdrago/monitor/log/harvest.log"

# Minimum raw requests before _handle_blocking can individually block an IP.
# Scoring multipliers can push a 1-request IP well over DOS_LIMIT; this guard
# ensures only genuinely high-volume IPs enter web.log individually.
# The distributed one-request-per-IP botnet is still caught in aggregate by
# _handle_path_flood_blocking.  Set to 1 to disable.
_NGINX_MIN_BLOCK_REQS=3

# ---- Path-flood / search-amplification detection ----
# Distributed botnets send one request per IP so per-IP rate limits never
# fire. This module tracks total 200 and 444 response traffic to expensive path
# prefixes across *all* IPs and blocks every participant once the path is
# declared under flood. Designed specifically for Solr/Elasticsearch search
# amplification attacks that bypass Nginx 444 rules by adding a Referer.

# Minimum distinct IPs hitting the same watched path prefix (200 and 444
# responses) within the scan window before a path flood is DECLARED. The prior
# default of 5 declared a flood on any busy public search page within the ~5s
# window. Declaration alone never bans — the per-IP gate
# (_NGINX_PATH_FLOOD_IP_MIN_REQS) decides who is blocked — but a low value here
# wastes work and widens the blast radius on a legitimate traffic peak, so it is
# raised to 30. Tune upward further if a flood is still declared on legit peaks.
_NGINX_PATH_FLOOD_IP_THRESHOLD=30

# Minimum total 200 and 444 responses to the same watched path prefix in the
# window before a flood is declared. ~100 search responses in a ~5s window is
# ~20 req/s of search traffic site-wide -- above legitimate interactive use on a
# busy site, well below a real Solr / Search-API amplification flood (was 15,
# i.e. ~3 req/s, which any popular search page exceeds at peak).
_NGINX_PATH_FLOOD_REQ_THRESHOLD=100

# Request time (whole seconds) above which a request is considered "slow".
# NOTE: this is nginx's $request_time, NOT $upstream_response_time -- the log
# format carries no upstream field, so this cannot tell an FPM-served request
# from one nginx answered itself. Under saturation $request_time inflates
# uniformly across every status, static files included, so treat this as a
# latency signal and never as proof that backend cycles were consumed.
_NGINX_PATH_FLOOD_SLOW_SECS=3

# Per-(path-prefix, IP) minimum 200-response count before that IP is added to
# the block list during a path-flood event.  Applies to 200-responses only --
# backend-reaching requests counted via _PATH_IP_200_REQS; a prefix's 444-only
# IPs are not counted toward this gate, since Nginx's map already free-blocks
# them at zero backend cost.  This is the real per-IP protector for legitimate
# visitors: a human searcher will not produce 20 backend-200 search hits in a
# ~5s window, but a shared CGNAT / Apple-Private-Relay egress aggregating many
# real users can exceed the old value of 10.  Kept deliberately MODEST (20, not
# higher): under the default _NGINX_DOS_MODE=2 a backend 200 scores only +1 in
# the per-IP weighted scorer, so a single moderately heavy search scraper is
# caught primarily HERE -- raising this much further would let it through.  Set
# to 1 to block every 200-sending participant.
_NGINX_PATH_FLOOD_IP_MIN_REQS=20

# Extra counter weight added for each confirmed 444 on a watched attack path
# (in addition to the standard _INC_NR increment applied for all 4xx/5xx).
# Combined with _INC_NR, an IP accumulates roughly:
#   (_INC_NR + _NGINX_DOS_444_WEIGHT) × N per scan window.
# Setting this to _NGINX_DOS_LIMIT/3 means an IP is blocked after ~3
# confirmed hits rather than waiting for the full limit to accumulate naturally.
#
# Tradeoff: lower = faster blocking, higher false-positive risk.
# Set to 0 to disable (rely on standard accumulation and path-flood detection).
#
# NOTE: the distributed one-request-per-IP botnet still won't be caught
# individually by this — they're caught in aggregate by _handle_path_flood_blocking.
# This setting helps "smarter" bots that make a few repeated requests.
#
# Do not calculate the default here: /root/.barracuda.cnf may override
# _NGINX_DOS_LIMIT later.  The default is calculated after config loading and
# limit validation, unless _NGINX_DOS_444_WEIGHT is explicitly set in config.


# Pipe-separated list of patterns for flood detection.
#
# Each pattern is matched against the FULL log line (URI path + query string +
# all other fields), so both path-based and query-string-based signals work.
#
# Path patterns  — match the URI segment produced by older search modules:
#   apachesolr_search  Drupal 6/7 Apache Solr module (/search/apachesolr_search/TERM)
#   /search/node       Drupal core node search path
#   /search/user       Drupal core user search path
#
# Query-string patterns  — match the parameter names produced by modern modules.
# These cover any URI (/search, /en/search, /views/...) because the search type
# is identified solely by the query string when using Search API / Solr backend:
#   search_api_views_fulltext  Search API Views exposed filter (most common)
#   search_api_fulltext        Search API programmatic fulltext parameter
#   im_taxonomy_vid            Faceted search taxonomy-vocabulary facet param
#                              (present in both apachesolr_search and Search API
#                               facets module; appears in every facet-bearing URL)
#
# Add further site-specific expensive endpoint substrings as needed.
_NGINX_PATH_FLOOD_WATCH="apachesolr_search|search_api_views_fulltext|search_api_fulltext|im_taxonomy_vid|/search/node|/search/user"

# ---- Distributed localized (i18n) translation-flood detection (Tier B) ----
# A distributed scraper crawling localized pages drives each uncached page
# through an expensive synchronous translation backend, holding a PHP-FPM worker
# for tens of seconds.  The source spreads across thousands of IPs at one or two
# requests each, so neither the per-IP scorer nor the Solr-oriented path-flood
# watch list above catches it.  This detector aggregates LOCALIZED requests per
# vhost over a sliding window that spans runs (each run adds one bucket) and
# trips on the COMBINATION of volume + backend stress, or -- the earlier,
# symmetric signal -- a burst of the 444s the inline Tier-A guardrail (Provision
# boa_i18n_anon limit_conn) emits the instant anonymous localized concurrency
# exceeds its per-vhost cap.  It does NOT ban per IP (futile against a
# distributed source): it alerts, snapshots the top talkers/UAs/path-classes for
# forensics, and persists across repeat bursts.  files.* hosts and the webhook
# ignore-list are already skipped at loop scope before this runs.

# Master switch (YES/NO).
_NGINX_I18N_FLOOD_DETECT=YES

# Sliding-window length in seconds across runs.
_NGINX_I18N_FLOOD_WINDOW=120

# Minimum localized requests to ONE vhost within the window before the
# volume+stress path can trip.  Sized above a busy multilingual site's organic
# localized traffic; the reference incident exceeded this within ~60-90s while a
# cache-warm recon phase (high volume, ~0% stress) stays below the stress gate
# and never trips.
_NGINX_I18N_FLOOD_MIN_REQS=400

# Backend-stress gate (percent): share of windowed localized requests that are
# slow (>= _NGINX_I18N_FLOOD_SLOW_SECS), 5xx, or 444 (Tier-A shedding) before the
# volume+stress path trips.  Benign localized peaks run near 0% here.
_NGINX_I18N_FLOOD_STRESS_PCT=15

# Slow threshold (whole seconds) for the stress gate.
_NGINX_I18N_FLOOD_SLOW_SECS=3

# Early-trip: windowed count of localized 444s to ONE vhost (the Tier-A guardrail
# actively shedding the flood) that trips on its own, independent of volume.
# This is the fastest, most symmetric signal -- it lights up ~60-90s before FPM
# saturation, where the lagging stress signal alone can trip only at the ceiling.
# Set well above the handful of incidental localized 444s (banned IP, forged-AI,
# secret-path) seen in normal traffic.
_NGINX_I18N_FLOOD_C444_THRESHOLD=40

# Per-vhost alert cool-down (seconds): suppress repeat alerts/snapshots for the
# same vhost while a flood is ongoing, so a multi-minute burst yields a handful
# of records, not one every scan cycle.
_NGINX_I18N_FLOOD_COOLDOWN=300

# ---- PHP-FPM saturation early trigger (Tier B) ----
# The authoritative, near-real-time "we are saturating" signal the periodic
# fpmreport sampler misses: PHP-FPM writes
#   WARNING: [pool NAME] server reached max_children setting (N), consider raising it
# to its per-version error log the instant a pool cannot spawn a worker.  Both
# this trigger and BOA's php.sh (_fpm_proc_max_detection) byte-offset-tail these
# logs, so only NEW ceiling hits since each one's last run are acted on; php.sh
# stops at a plain capacity NOTE, while this trigger also alerts to
# i18n_flood.log and writes a box-wide forensic snapshot of the access-log tail.
# Mitigation stays with Tier A (already capping) and, for any concentrated
# offender, the per-IP scorer above.
_NGINX_FPM_SAT_DETECT=YES

# Glob of PHP-FPM per-version error logs.
_NGINX_FPM_ERR_GLOB="/var/log/php/php*-fpm-error.log"

# The literal the FPM master logs when a pool hits its pm.max_children ceiling.
_NGINX_FPM_SAT_PATTERN="reached max_children setting"

# ---- HTTP/1.0 registration-spam botnet detection (ON by default, opt-out) ----
# A credential/registration-spam botnet POSTs to Drupal auth paths (/user/register,
# /user/password) over HTTP/1.0 while forging a modern-browser User-Agent. HTTP/1.0
# is the clean transport-layer tell: no browser built in ~15 years speaks HTTP/1.0
# to a public HTTPS host. The bot paces one slow request per IP from a small CIDR
# block, so neither the per-IP weighted scorer (its raw-reqs floor plus the per-run
# counter reset) nor the search-oriented path-flood watch list ever catches it. A
# per-site Nginx guard returns 444 for this traffic; this detector turns the same
# signal into a CSF ban of the source so the firewall drops it before Nginx.
#
# DEFAULT ON, opt out per box. $server_protocol is the protocol on the connection
# to THIS Nginx, not the realip-recovered client's. BOA's own proxy layer
# (proxy.conf / ssl_proxy.conf / pln_proxy.conf / https_proxy_le.conf and the
# wildcard-SSL nginx_wild_ssl.conf) sets `proxy_http_version 1.1`, so a
# correctly-updated BOA front proxy / PX0 tier no longer downgrades to HTTP/1.0 at
# origin and real visitors stay HTTP/1.1 / HTTP/2 there. The residual
# false-positive sources are a NON-BOA front proxy or CDN that talks HTTP/1.0 to
# origin, or a box not yet updated to the HTTP/1.1 proxy confs; opt out THERE by
# setting _NGINX_HTTP10_AUTH_DETECT=NO in /root/.barracuda.cnf (confirm via the
# access log that real clients show HTTP/1.1 / HTTP/2 and only the bot HTTP/1.0).
_NGINX_HTTP10_AUTH_DETECT=YES

# Bash ERE matched against the parsed request URI (query stripped). The optional
# two-letter language prefix mirrors the site's i18n paths. No legitimate HTTP/1.0
# client ever requests these. Must be a valid ERE if overridden.
_NGINX_HTTP10_AUTH_PATHS="^/([a-z]{2}/)?user/(register|password)(/|$)"

# Sliding-window length in seconds across runs. The bot is slow (~1 req/IP every
# few minutes), so a single ~5s scan window never accumulates enough; the window
# persists hits across runs, exactly like the i18n detector's window.state.
_NGINX_HTTP10_AUTH_WINDOW=600

# Ban an individual IP once it reaches this many HTTP/1.0 auth-path hits within
# the window. A lone stray HTTP/1.0 hit (one) stays below it -- the same
# single-hit safety margin the php-probe weight keeps.
_NGINX_HTTP10_AUTH_IP_THRESHOLD=3

# Ban every observed contributing IP of a /24 once that /24's combined HTTP/1.0
# auth-path hits reach this many within the window. The botnet spreads a slow
# trickle across a small CIDR block (a /29 was observed), so the per-IP threshold
# alone reacts too slowly per address; the aggregate trips the whole block
# cleanly. Only IPs actually seen sending HTTP/1.0 to an auth path are banned --
# never an unseen address in the /24. Set very high to rely on the per-IP path
# only.
_NGINX_HTTP10_AUTH_CIDR_THRESHOLD=6

# ---- Guard-404 scraped-interactive-path detection (ON by default, opt-out) ----
# Provision's request-guard family answers a cold GET to an interactive-only
# Drupal path (a Flag toggle, a HybridAuth login window) with a STATIC 404 --
# a real interaction carries a same-origin Referer (and, on the HybridAuth
# path, a session cookie), so the 404 is a per-request bot verdict computed by
# nginx at zero backend cost. A distributed scraper botnet (thousands of
# residential-proxy IPs, median 1 request/IP, rotated real-browser UAs, mixed
# 200/302 statuses) is invisible to every volume- and UA-keyed scorer above,
# and observed IP pools rotate almost completely day to day, so per-IP action
# cannot rely on recurrence. Two things still pay: the multi-hit tail (an IP
# tripping the guard repeatedly inside a short window is a scraper following
# scraped links right now, and stopping it also stops its parallel
# content-crawl 200s that no other scorer counts), and campaign VISIBILITY --
# without it a rotating-IP flood operates in silence for months (the reference
# case ran for over three months before diagnosis).
#
# WHY THE PER-IP ACTION DEFAULTS TO REPORT. Unlike the HTTP/1.0 tell (a
# browser cannot be made to speak HTTP/1.0), this signal is browser-inducible:
# any third-party page can emit `<img referrerpolicy="no-referrer"
# src="https://<hosted-site>/flag/flag/x/1">` and make an innocent visitor's
# browser produce guard 404s on someone else's site -- turning a per-IP ban
# into a remote, box-wide denial of that visitor. Referer-less real traffic
# also exists (sites sending Referrer-Policy: no-referrer, privacy extensions,
# Referer-stripping corporate proxies), and the guard's own 404 is the perfect
# retry amplifier. So the ban is an operator decision on a confirmed campaign,
# exactly like _NGINX_HARVEST_ACTION: REPORT (default) logs GUARD404-WOULD-BAN
# and bans nothing; BAN arms the heuristic. The campaign alert runs in both
# modes because alerting can never mis-ban.
#
# Crawler protection is layered: csf.allow / web6.allow whitelisting exempts
# the providers guest-water.sh publishes (Googlebot, Google's special-case
# crawlers, Bingbot, the CDN and monitoring ranges), the
# _NGINX_HARVEST_UA_EXEMPT list covers the legitimate crawlers and unfurlers
# that whitelisting does NOT reach (Applebot, DuckDuckBot, Yandex, Baiduspider,
# archive.org_bot, the social preview fetchers, the uptime probes, the
# space-tokened Google Favicon fetcher), and the guarded URLs answer 404 so
# crawlers de-index them. That list goes by name; unless _NGINX_FLEET_SE_ACTION
# is set to REPORT or OFF, the names of Google's, Bing's and Apple's crawlers
# exempt only from their published addresses. No /24 aggregation: unlike the
# HTTP/1.0 botnet's tight CIDR, this class rides ISP-dispersed CGNAT space
# where a /24 holds real users. Set to NO in /root/.barracuda.cnf to disable.
_NGINX_GUARD404_DETECT=YES

# REPORT (default) logs GUARD404-WOULD-BAN lines to the Tier-B alert channel
# and bans nothing. BAN arms the per-IP ban. Arm it per box, on a confirmed
# campaign, having read the inducible-signal note above -- never fleet-wide by
# reflex.
_NGINX_GUARD404_ACTION="REPORT"

# Bash ERE matched against the query-stripped request URI. Default covers the
# guard-family paths whose cold GETs nginx already answers 404: Flag toggles
# (machine-name/<numeric id> tail, D7 Flag 2/3 + D8+ Flag 4) and HybridAuth
# windows (single provider segment, optional trailing slash), each with an
# optional language prefix, matched case-insensitively the way the nginx maps
# (~*) do. Print paths are deliberately NOT here: a bookmarked
# printer-friendly page refreshed a few times is a plausible real visitor, so
# print guard 404s stay with the standard weighted scorer only. On a box whose
# sites 404 these paths from Drupal itself (module absent, guard not yet
# deployed) the hits still count -- a cold Referer-less GET to an
# interactive-only path is the same verdict either way. Must be a valid ERE if
# overridden.
_NGINX_GUARD404_PATHS="^/([A-Za-z]{2}(-[A-Za-z]+)?/)?([Ff][Ll][Aa][Gg]/(flag|unflag|FLAG|UNFLAG)/[A-Za-z0-9_]+/[0-9]|[Hh]ybrid[Aa]uth/window/[A-Za-z0-9_.-]+/?$)"

# Sliding-window length in seconds across runs (same persistence shape as the
# HTTP/1.0 detector's window.state).
_NGINX_GUARD404_WINDOW=600

# Windowed guard-404 count at which an IP is reported (or banned, in BAN
# mode). Sized above what a real visitor can produce: the guard answers 404,
# which invites retries, so a Referer-less human clicking a broken control
# several times must stay under it -- while a scraper walking scraped links
# clears it within seconds. Raising it costs little (the tail is fast);
# lowering it is how false positives start.
_NGINX_GUARD404_IP_THRESHOLD=6

# Campaign visibility: once this many DISTINCT IPs carry windowed guard-404
# state at once, log one GUARD404-CAMPAIGN line + forensic snapshot to
# i18n_flood.log (the Tier-B alert channel). Sized far above organic stray
# 404s -- only a distributed campaign reaches it -- and rate-limited by the
# cool-down below so a multi-hour flood yields a handful of records.
_NGINX_GUARD404_CAMPAIGN_IPS=40

# Per-box campaign alert cool-down in seconds.
_NGINX_GUARD404_COOLDOWN=3600

# Default exclude keywords (empty by default; 'doccomment' will be used if not overridden)
_NGINX_DOS_IGNORE="doccomment"

# Built-in injection pattern (blind-timing and encoded SQL-injection probes):
# a log line matching it adds the full _NGINX_DOS_LIMIT to its address. It is
# scored on every box whatever /root/.barracuda.cnf holds, so no old or
# hand-set cnf value can switch it off.
_NGINX_DOS_STOP_BUILTIN="WAITFOR.DELAY|DECLARE.*@x|/\*\*/|%27.*%29.*%3B|0x[0-9a-f]{6}"

# Operator addition to the built-in pattern, an ERE set in /root/.barracuda.cnf
# and scored together with it. Empty, the old placeholder foobar, or a copy of
# the built-in pattern add nothing.
_NGINX_DOS_STOP=""

# Endpoints exempt from ALL IDS scoring (per-IP, UA-aggregate, path-flood).
# Space-separated leading-slash paths. Each matches that exact path and any
# sub-path under it, compared against the REAL request URI only -- parsed from
# the $request log field, query stripped, traversal (..) rejected -- so a token
# placed in a User-Agent, Referer, or query string can NEVER launder an
# exemption. Legit machine webhooks (Shopify-Captain-Hook, QuickBooks, Stripe,
# ...) send bursty signed retries; an occasional backend 4xx/5xx or the
# self-inflicted 444 must never let scan_nginx ban the provider's rotating IP
# pool. Backend HMAC + a per-endpoint nginx limit_req are the right controls for
# these, not the cross-path IDS. The default also exempts the common
# token/HMAC-authenticated API roots (/graphql, /public-api, /oauth2): a
# non-Drupal SaaS on this box drives heavy bursts to these from a single client
# or a rotating pool, and the cross-path IDS must never IP-ban an
# app-authenticated API client. /payment/notify is Drupal Commerce's route for
# a payment gateway's notifications: a gateway's pool, answered with errors,
# reads as a shared-UA flood and was banned whole on a test box. Shipping them
# in the default (not only the per-box override) keeps the exemption working
# even if /root/.barracuda.cnf is regenerated. Add your own site-specific
# routes here per box. Add paths WITHOUT a trailing slash (/shopify/webhook,
# not /shopify/webhook/). Empty disables.
# Override (replaces this list) in /root/.barracuda.cnf.
_NGINX_DOS_IGNORE_PATHS="/shopify/webhook /quickbooks/webhook /stripe/webhook /paypal/webhook /github/webhook /gitlab/webhook /graphql /public-api /oauth2 /payment/notify"

# ---- IPv6 adaptive web-ban (ON by default, opt-out) ----
# BOA disables IPv6 server-side and pins realip to the trusted Cloudflare ranges,
# so the ONLY way an IPv6 address can appear as the recovered client (the last
# token of the logged chain) is via a trusted proxy -- it is CF-controlled and
# not client-spoofable, exactly like the IPv4 realip case. csf is IPv4-only, so
# this detector cannot ban an IPv6 offender through the firewall; instead it feeds
# the same nginx `geo $remote_addr $is_banned` enforcement (which already accepts
# IPv6) via an nginx-native store that /var/xdrago/nginx_deny6.sh mirrors into
# /data/conf/nginx_banned_ips.conf6. All scoring/aggregation below is address-
# family-agnostic (the counters are string-keyed), so an IPv6 client rides the
# same per-IP scorer, UA-burst, and path-flood logic as IPv4; only the ingress
# validation and the ban SINK differ. Set to NO in /root/.barracuda.cnf to
# ignore IPv6 clients entirely (the pre-existing IPv4-only behaviour).
_NGINX_V6_BAN_DETECT=YES
# Seconds an IPv6 web ban lives before it self-expires (nginx_deny6.sh prunes the
# store); a re-offence refreshes it. Mirrors the 900s csf web temp ban.
_NGINX_V6_BAN_TTL=900
# nginx-native IPv6 ban store (append-with-expiry): scan_nginx writes offenders,
# nginx_deny6.sh prunes+mirrors them into the geo set. Not a csf file.
_WEB6_STORE="/var/xdrago/monitor/log/web6.tempban"
# nginx-native IPv6 ALLOW store — the v6 counterpart of csf.allow, which cannot
# hold an IPv6 entry (csf is IPv4-only). guest-water.sh mirrors the published
# Googlebot and Google special-case crawler ipv6Prefix ranges into it daily
# (Bingbot too, once Microsoft publishes any); untagged manual entries survive
# that refresh. One `<ip6>[/bits] # comment` per line. _is_whitelisted_ip
# consults it for every
# IPv6 client, so a legitimate IPv6 crawler is exempt from scoring AND banning
# at the same gates that protect an IPv4 crawler via csf.allow.
_WEB6_ALLOW="/var/xdrago/monitor/log/web6.allow"
# Instant firewall arm for offenders _block_ip has already decided to ban:
# when YES (and csf is installed) the offender also gets an immediate
# `csf -td` temp ban on ports 80/443, ahead of the web.log -> guest-fire
# pipeline. Converted from /etc/boa/.instant.csf.block.cnf (the flag stays
# honoured for one release). Set to YES in /root/.barracuda.cnf to enable.
_INSTANT_CSF_BLOCK=NO

# ==============================
# Load Configuration File
# ==============================

_CONFIG_FILE="/root/.barracuda.cnf"

if [[ -e "${_CONFIG_FILE}" ]]; then
  # shellcheck source=/dev/null
  source "${_CONFIG_FILE}"
fi

# ==============================
# Validate and adjust variables
# ==============================

# Config Constants
_MAX_LIMIT=${_NGINX_DOS_LINES}
_MIN_LIMIT=$(_inc_round_division "${_MAX_LIMIT}" "40")
_DEFAULT_LIMIT=$(_inc_round_division "${_MAX_LIMIT}" "5")

# Validate _NGINX_DOS_INC_MIN: must be a positive integer
if ! [[ "${_NGINX_DOS_INC_MIN}" =~ ^[1-9][0-9]*$ ]]; then
  echo "Warning: Invalid _NGINX_DOS_INC_MIN ('${_NGINX_DOS_INC_MIN}'). Setting to default (3)."
  _NGINX_DOS_INC_MIN=3
fi

# Validate _NGINX_DOS_DIV_INC_NR: must be a positive integer. An empty or
# invalid cnf value would otherwise clobber the built-in default and feed a
# zero divisor into the increment math below. Recompute the doubled
# short-window divisor so a cnf override keeps the x2 relationship.
if ! [[ "${_NGINX_DOS_DIV_INC_NR}" =~ ^[1-9][0-9]*$ ]]; then
  echo "Warning: Invalid _NGINX_DOS_DIV_INC_NR ('${_NGINX_DOS_DIV_INC_NR}'). Setting to default (40)."
  _NGINX_DOS_DIV_INC_NR=40
fi
_NGINX_DOS_DIV_INC_S_NR=$(( _NGINX_DOS_DIV_INC_NR * 2 ))

# Validate _NGINX_DOS_LIMIT: must be a number within the range
if ! [[ "${_NGINX_DOS_LIMIT}" =~ ^[0-9]+$ ]] || (( _NGINX_DOS_LIMIT < _MIN_LIMIT || _NGINX_DOS_LIMIT > _MAX_LIMIT )); then
  echo "Warning: Invalid _NGINX_DOS_LIMIT ('${_NGINX_DOS_LIMIT}'). Setting to default (${_DEFAULT_LIMIT})."
  _NGINX_DOS_LIMIT=${_DEFAULT_LIMIT}
fi

# The scored pattern: the built-in one, plus the cnf's _NGINX_DOS_STOP when
# it adds something. An addition that is no valid ERE is dropped, never the
# built-in pattern: a bad regex fails every match test and would score
# nothing at all. So is one that matches an empty string (a stray |), which
# would score every line and ban ordinary visitors. The probe runs as a bare
# statement (see the harvest pattern checks below for why).
# The first branch lists every value BOA has shipped as the cnf default, each
# written out: autoupboa seeds _NGINX_DOS_STOP only into a cnf without it, so
# a box keeps whichever of them it got. When the built-in pattern changes,
# its old value joins that branch, so it is never scored as an addition.
case "${_NGINX_DOS_STOP}" in
  ""|foobar|"${_NGINX_DOS_STOP_BUILTIN}"|'WAITFOR.DELAY|DECLARE.*@x|/\*\*/|%27.*%29.*%3B|0x[0-9a-f]{6}')
    _NGINX_DOS_STOP_RE="${_NGINX_DOS_STOP_BUILTIN}"
    ;;
  "${_NGINX_DOS_STOP_BUILTIN}|"*)
    _NGINX_DOS_STOP_RE="${_NGINX_DOS_STOP}"
    ;;
  *)
    _NGINX_DOS_STOP_RE="${_NGINX_DOS_STOP_BUILTIN}|${_NGINX_DOS_STOP}"
    ;;
esac
_STOP_NOTICE=""
[[ "" =~ (${_NGINX_DOS_STOP_RE}) ]] 2> /dev/null
case "$?" in
  1) : ;;
  0)
    _STOP_NOTICE="_NGINX_DOS_STOP matches every line, scoring the built-in pattern alone"
    _NGINX_DOS_STOP_RE="${_NGINX_DOS_STOP_BUILTIN}"
    ;;
  *)
    _STOP_NOTICE="_NGINX_DOS_STOP is not a valid ERE, scoring the built-in pattern alone"
    _NGINX_DOS_STOP_RE="${_NGINX_DOS_STOP_BUILTIN}"
    ;;
esac
# A dropped addition is reported by _config_notice (see there).
_config_notice "/var/log/scan_nginx_stop_notice" "${_STOP_NOTICE}" "${_NGINX_DOS_STOP}"

# Calculate increments with rounded division
_INC_NR=$(_inc_round_division "${_NGINX_DOS_LIMIT}" "${_NGINX_DOS_DIV_INC_NR}")
_INC_S_NR=$(_inc_round_division "${_NGINX_DOS_LIMIT}" "${_NGINX_DOS_DIV_INC_S_NR}")

# Ensure increments are at least _NGINX_DOS_INC_MIN
_INC_NR=$(( _INC_NR < _NGINX_DOS_INC_MIN ? _NGINX_DOS_INC_MIN : _INC_NR ))
_INC_S_NR=$(( _INC_S_NR < _NGINX_DOS_INC_MIN ? _NGINX_DOS_INC_MIN : _INC_S_NR ))

# Calculate default watched-444 weight after config override and limit validation.
# This preserves an explicit _NGINX_DOS_444_WEIGHT=0 or custom numeric value
# from /root/.barracuda.cnf, but prevents stale defaults based on the built-in
# _NGINX_DOS_LIMIT=399 when config later changes the limit to e.g. 99.
if ! [[ "${_NGINX_DOS_444_WEIGHT:-}" =~ ^[0-9]+$ ]]; then
  _NGINX_DOS_444_WEIGHT=$(( _NGINX_DOS_LIMIT / 3 ))
fi

# Weight added for a *.php request-path that 404s on a Drupal docroot. Drupal
# (and Backdrop) routes everything through index.php; the vhost catch-all
# returns 404 for any non-entry *.php, so a *.php 404 is never a real page,
# only a webshell / arbitrary-PHP probe (shell.php, c99.php, wp-load.php).
# LIMIT/3 bans an IP after ~3 probe hits, while a single stale .php link from a
# real visitor (one hit) stays below _MININUMBER and never bans. Preserves an
# explicit override (including 0 to disable) from /root/.barracuda.cnf.
if ! [[ "${_NGINX_PHP_PROBE_WEIGHT:-}" =~ ^[0-9]+$ ]]; then
  _NGINX_PHP_PROBE_WEIGHT=$(( _NGINX_DOS_LIMIT / 3 ))
fi

# Validate the opt-in HTTP/1.0 auth-spam detector numerics; fall back to defaults
# on any non-positive-integer override so userland config cannot break arithmetic.
[[ "${_NGINX_HTTP10_AUTH_WINDOW}" =~ ^[1-9][0-9]*$ ]] || _NGINX_HTTP10_AUTH_WINDOW=600
[[ "${_NGINX_HTTP10_AUTH_IP_THRESHOLD}" =~ ^[1-9][0-9]*$ ]] || _NGINX_HTTP10_AUTH_IP_THRESHOLD=3
[[ "${_NGINX_HTTP10_AUTH_CIDR_THRESHOLD}" =~ ^[1-9][0-9]*$ ]] || _NGINX_HTTP10_AUTH_CIDR_THRESHOLD=6
# Validate the auth-path ERE: a malformed override makes every [[ =~ ]] test
# error (rc>1), which silently counts nothing (fail-closed). Revert to the
# default so a typo does not quietly disable the detector, mirroring the numeric
# fallbacks above. rc 0/1 = valid (match/no-match); rc>1 = bad regex.
[[ "/probe" =~ ${_NGINX_HTTP10_AUTH_PATHS} ]] 2>/dev/null
if (( $? > 1 )); then
  echo "Warning: Invalid _NGINX_HTTP10_AUTH_PATHS regex -- reverting to default."
  _NGINX_HTTP10_AUTH_PATHS="^/([a-z]{2}/)?user/(register|password)(/|$)"
fi

# Validate the guard-404 detector numerics and ERE the same way: numeric
# fallbacks keep arithmetic safe, the regex probe keeps a typo'd override from
# silently counting nothing (rc 0/1 = valid; rc>1 = bad regex).
[[ "${_NGINX_GUARD404_WINDOW}" =~ ^[1-9][0-9]*$ ]]       || _NGINX_GUARD404_WINDOW=600
[[ "${_NGINX_GUARD404_IP_THRESHOLD}" =~ ^[1-9][0-9]*$ ]] || _NGINX_GUARD404_IP_THRESHOLD=6
[[ "${_NGINX_GUARD404_CAMPAIGN_IPS}" =~ ^[1-9][0-9]*$ ]] || _NGINX_GUARD404_CAMPAIGN_IPS=40
[[ "${_NGINX_GUARD404_COOLDOWN}" =~ ^[1-9][0-9]*$ ]]     || _NGINX_GUARD404_COOLDOWN=3600
# Only REPORT and BAN are meaningful; anything else falls back to REPORT so a
# typo can never silently arm the ban.
[[ "${_NGINX_GUARD404_ACTION}" == "BAN" ]] || _NGINX_GUARD404_ACTION="REPORT"
[[ "/probe" =~ ${_NGINX_GUARD404_PATHS} ]] 2>/dev/null
if (( $? > 1 )); then
  echo "Warning: Invalid _NGINX_GUARD404_PATHS regex -- reverting to default."
  _NGINX_GUARD404_PATHS="^/([A-Za-z]{2}(-[A-Za-z]+)?/)?([Ff][Ll][Aa][Gg]/(flag|unflag|FLAG|UNFLAG)/[A-Za-z0-9_]+/[0-9]|[Hh]ybrid[Aa]uth/window/[A-Za-z0-9_.-]+/?$)"
fi

# Validate the UA-burst detector numerics; fall back to defaults on any
# non-positive-integer override so userland config cannot break arithmetic
# (the bad-ratio division in particular requires REQ_MIN >= 1).
[[ "${_NGINX_UA_BURST_IP_MIN}" =~ ^[1-9][0-9]*$ ]]      || _NGINX_UA_BURST_IP_MIN=12
[[ "${_NGINX_UA_BURST_REQ_MIN}" =~ ^[1-9][0-9]*$ ]]     || _NGINX_UA_BURST_REQ_MIN=60
[[ "${_NGINX_UA_BURST_BAD_PCT}" =~ ^[1-9][0-9]*$ ]]     || _NGINX_UA_BURST_BAD_PCT=80
[[ "${_NGINX_UA_BURST_IP_MIN_BAD}" =~ ^[1-9][0-9]*$ ]]  || _NGINX_UA_BURST_IP_MIN_BAD=3

[[ "${_NGINX_HARVEST_INTERVAL}" =~ ^[1-9][0-9]*$ ]]     || _NGINX_HARVEST_INTERVAL=60
[[ "${_NGINX_HARVEST_WINDOW}" =~ ^[1-9][0-9]*$ ]]       || _NGINX_HARVEST_WINDOW=300
[[ "${_NGINX_HARVEST_MIN_SPAN}" =~ ^[1-9][0-9]*$ ]]     || _NGINX_HARVEST_MIN_SPAN=180
[[ "${_NGINX_HARVEST_MAX_LINES}" =~ ^[1-9][0-9]*$ ]]    || _NGINX_HARVEST_MAX_LINES=20000
[[ "${_NGINX_HARVEST_IP_MIN_REQS}" =~ ^[1-9][0-9]*$ ]]  || _NGINX_HARVEST_IP_MIN_REQS=10
[[ "${_NGINX_HARVEST_IP_THRESHOLD}" =~ ^[1-9][0-9]*$ ]] || _NGINX_HARVEST_IP_THRESHOLD=32
[[ "${_NGINX_HARVEST_IP_MAX}" =~ ^[1-9][0-9]*$ ]]       || _NGINX_HARVEST_IP_MAX=400
[[ "${_NGINX_HARVEST_UNIQ_PCT}" =~ ^[1-9][0-9]*$ ]]     || _NGINX_HARVEST_UNIQ_PCT=85
[[ "${_NGINX_HARVEST_OK_PCT}" =~ ^[1-9][0-9]*$ ]]       || _NGINX_HARVEST_OK_PCT=70
[[ "${_NGINX_HARVEST_BAD_PCT}" =~ ^[0-9]+$ ]]           || _NGINX_HARVEST_BAD_PCT=5
[[ "${_NGINX_HARVEST_ALLOW_PCT}" =~ ^[1-9][0-9]*$ ]]    || _NGINX_HARVEST_ALLOW_PCT=20
[[ "${_NGINX_HARVEST_COST_PCT}" =~ ^[1-9][0-9]*$ ]]     || _NGINX_HARVEST_COST_PCT=50
[[ "${_NGINX_HARVEST_COST_IP_MIN}" =~ ^[1-9][0-9]*$ ]]  || _NGINX_HARVEST_COST_IP_MIN=16
[[ "${_NGINX_HARVEST_COST_MEAN}" =~ ^[1-9][0-9]*$ ]]    || _NGINX_HARVEST_COST_MEAN=5
[[ "${_NGINX_HARVEST_IP_MAX_UAS}" =~ ^[1-9][0-9]*$ ]]   || _NGINX_HARVEST_IP_MAX_UAS=2
[[ "${_NGINX_HARVEST_EXCL_PCT}" =~ ^[1-9][0-9]*$ ]]     || _NGINX_HARVEST_EXCL_PCT=90
[[ "${_NGINX_HARVEST_MAX_BANS}" =~ ^[1-9][0-9]*$ ]]     || _NGINX_HARVEST_MAX_BANS=10
# Forged search engines are held to their lists only where nginx_fleet.sh
# refuses them; anything but BAN or an empty value, which is BAN there, keeps
# every exemption by name here.
_SE_BAN=0
[[ "${_NGINX_FLEET_SE_ACTION^^}" =~ ^(BAN)?$ && "${_NGINX_FLEET_DETECT}" != "NO" ]] && _SE_BAN=1
### Operator-supplied patterns are the only regexes here; log-derived text is
### never used as a pattern. Probe both so a malformed one cannot abort a scan.
### The probe must run as a bare statement (the _NGINX_GUARD404_PATHS shape
### above): wrapped in `if ! [[ ... ]]`, $? reports the negated compound (0),
### never the regex-error status 2, so the guard can never fire and a typo'd
### override silently voids every exemption instead of reverting.
### An invalid exemption override reverts to the shipped list, never to an
### empty one: voiding every exemption fails toward banning the very crawlers
### and monitors the list protects.
### Each notice is reported by _config_notice (see there), with its own marker.
_HRV_NOTICE=""
_HRV_VALUE="${_NGINX_HARVEST_UA_EXEMPT}"
if [[ -n "${_NGINX_HARVEST_UA_EXEMPT}" ]]; then
  [[ "probe" =~ ${_NGINX_HARVEST_UA_EXEMPT} ]] 2> /dev/null
  if (( $? > 1 )); then
    _HRV_NOTICE="_NGINX_HARVEST_UA_EXEMPT is not a valid ERE, using the shipped list"
    _NGINX_HARVEST_UA_EXEMPT="${_HRV_UA_EXEMPT_SHIPPED}"
  fi
fi
_config_notice "/var/log/scan_nginx_harvest_exempt_notice" "${_HRV_NOTICE}" "${_HRV_VALUE}"
_HRV_NOTICE=""
_HRV_VALUE="${_NGINX_HARVEST_BAN_UA}"
if [[ -n "${_NGINX_HARVEST_BAN_UA}" ]]; then
  [[ "probe" =~ ${_NGINX_HARVEST_BAN_UA} ]] 2> /dev/null
  if (( $? > 1 )); then
    _HRV_NOTICE="_NGINX_HARVEST_BAN_UA is not a valid ERE, named bans disabled"
    _NGINX_HARVEST_BAN_UA=""
  fi
fi
_config_notice "/var/log/scan_nginx_harvest_ban_ua_notice" "${_HRV_NOTICE}" "${_HRV_VALUE}"
case "${_NGINX_HARVEST_ACTION}" in
  REPORT|BAN_NAMED|BAN) : ;;
  *) _NGINX_HARVEST_ACTION="REPORT" ;;
esac
### BAN_NAMED without a pattern would ban nothing; say so rather than pretend.
_HRV_NOTICE=""
if [[ "${_NGINX_HARVEST_ACTION}" = "BAN_NAMED" ]] && [[ -z "${_NGINX_HARVEST_BAN_UA}" ]]; then
  _HRV_NOTICE="_NGINX_HARVEST_ACTION=BAN_NAMED needs _NGINX_HARVEST_BAN_UA, falling back to REPORT"
  _NGINX_HARVEST_ACTION="REPORT"
fi
_config_notice "/var/log/scan_nginx_harvest_action_notice" "${_HRV_NOTICE}" "BAN_NAMED"
_HRV_ON=0
[[ "${_NGINX_HARVEST_DETECT}" = "YES" ]] && _HRV_ON=1

echo "CONFIG: _NGINX_DOS_LIMIT is ${_NGINX_DOS_LIMIT}"
echo "CONFIG: _NGINX_DOS_LINES is ${_NGINX_DOS_LINES}"
echo "CONFIG: _INC_NR is ${_INC_NR}"
echo "CONFIG: _INC_S_NR is ${_INC_S_NR}"
echo "CONFIG: _NGINX_DOS_444_WEIGHT is ${_NGINX_DOS_444_WEIGHT}"
echo "CONFIG: _NGINX_PHP_PROBE_WEIGHT is ${_NGINX_PHP_PROBE_WEIGHT}"
echo "CONFIG: _NGINX_HTTP10_AUTH_DETECT is ${_NGINX_HTTP10_AUTH_DETECT}"
echo "CONFIG: _NGINX_GUARD404_DETECT is ${_NGINX_GUARD404_DETECT}"
echo "CONFIG: _NGINX_GUARD404_ACTION is ${_NGINX_GUARD404_ACTION}"

# IPv6 adaptive-ban: derive the on/off flag and validate the TTL. A non-positive
# override falls back to the default so userland config cannot break arithmetic.
_V6_ON=0
[[ "${_NGINX_V6_BAN_DETECT}" == "YES" ]] && _V6_ON=1
[[ "${_NGINX_V6_BAN_TTL}" =~ ^[1-9][0-9]*$ ]] || _NGINX_V6_BAN_TTL=900
echo "CONFIG: _NGINX_V6_BAN_DETECT is ${_NGINX_V6_BAN_DETECT}"
echo "CONFIG: _INSTANT_CSF_BLOCK is ${_INSTANT_CSF_BLOCK}"

# ==============================
# Declare Associative Arrays
# ==============================

declare -A _WL_CACHE
declare -A _BANNED_IPS
declare -A _ALLOWED_IPS
declare -A _LOGGED_IN_IPS
declare -A _COUNTERS
declare -A _LI_CNT
declare -A _PX_CNT
declare -A _LI_REQ_CNT   # raw request counts for _LI_CNT IPs (unweighted, +1/req)
declare -A _PX_REQ_CNT   # raw request counts for _PX_CNT IPs (unweighted, +1/req)

# DDoS / Shared-UA detection arrays
# _UA_IP_COUNT[ua]    = number of distinct real IPs seen with this UA
# _UA_REQ_COUNT[ua]   = total requests seen with this UA
# _UA_IP_SET[ua:ip]   = sentinel: marks that IP 'ip' was seen with UA 'ua'
# _UA_IP_LIST[ua]     = space-separated list of real IPs using this UA
# _UA_IP_REQS[ua:ip]  = request count per (UA, IP) pair
declare -A _UA_IP_COUNT
declare -A _UA_REQ_COUNT
declare -A _UA_IP_SET
declare -A _UA_IP_LIST
declare -A _UA_IP_REQS

# UA-burst scanner-fleet detector (separate from the arrays above so feeding it
# 301 lines never perturbs the existing 301-excluding DDoS-UA scorer).
declare -A _UAB_REQ
declare -A _UAB_BAD
declare -A _UAB_IP_SET
declare -A _UAB_IP_COUNT
declare -A _UAB_IP_LIST
declare -A _UAB_IP_BAD

# Path-flood / search-amplification detection arrays
# Tracks 200 and 444 response traffic to expensive path prefixes across all IPs.
# Catches distributed botnets where no single IP exceeds per-IP rate limits.
#
# _PATH_REQ_COUNT[prefix]    = total 200 and 444 responses to this path prefix
# _PATH_IP_COUNT[prefix]     = distinct real IPs hitting this path prefix (200 and 444)
# _PATH_IP_SET[prefix:ip]    = sentinel: IP seen on this path prefix with 200 or 444
# _PATH_IP_LIST[prefix]      = space-separated list of contributing IPs
# _PATH_IP_REQS[prefix:ip]   = per-(prefix, IP) request count (200 and 444)
# _PATH_SLOW_COUNT[prefix]   = requests with request_time >= _NGINX_PATH_FLOOD_SLOW_SECS
declare -A _PATH_REQ_COUNT
declare -A _PATH_IP_COUNT
declare -A _PATH_IP_SET
declare -A _PATH_IP_LIST
# Per-(path,IP) count of 200 responses only — used to gate individual IP blocking.
# IPs that only received 444 responses are already handled by Nginx at zero
# backend cost; writing them to web.log for csf -td is redundant and causes
# web.log to accumulate thousands of entries during distributed botnet attacks.
declare -A _PATH_IP_200_REQS
declare -A _PATH_IP_REQS
declare -A _PATH_SLOW_COUNT

# Tier-B distributed-i18n-flood per-run tallies (vhost -> count this run).
declare -A _I18N_REQ      # localized requests seen
declare -A _I18N_SLOW     # localized requests with request_time >= SLOW_SECS
declare -A _I18N_ERR      # localized 5xx responses
declare -A _I18N_C444     # localized 444 responses (Tier-A guardrail shedding)

# HTTP/1.0 auth-spam: per-run tally of HTTP/1.0 hits to auth paths, keyed by the
# real client IP. Merged into a cross-run sliding window after the loop.
declare -A _H10_AUTH

# Guard-404 scraped-interactive-path: per-run tally of guard-family 404s,
# keyed by the real client IP. Merged into a cross-run sliding window after
# the loop.
declare -A _G404

# Debugging: Confirm associative arrays are declared
if [[ -e "/etc/boa/.debug.monitor.cnf" || "${_DEBUG_MONITOR}" = "YES" ]]; then
  declare -p _BANNED_IPS _ALLOWED_IPS _LOGGED_IN_IPS _COUNTERS _LI_CNT _PX_CNT
  declare -p _UA_IP_COUNT _UA_REQ_COUNT _UA_IP_SET _UA_IP_LIST _UA_IP_REQS
  declare -p _PATH_REQ_COUNT _PATH_IP_COUNT _PATH_IP_SET _PATH_IP_LIST _PATH_IP_REQS _PATH_IP_200_REQS _PATH_SLOW_COUNT
  declare -p _H10_AUTH
  echo "DEBUG: Associative arrays declared (DoS + DDoS + path-flood sets)."
fi

# ==============================
# Helper Functions
# ==============================

# Function for logging in verbose mode
_verbose_log() {
  local _reason="${1}"
  local _message="${2}"
  local _log_file="/dev/null"

  # Define log file paths
  local _general_log="/var/log/scan_nginx_debug.log"
  local _flood_log="/var/log/scan_nginx_flood_debug.log"
  local _admin_log="/var/log/scan_nginx_admin_debug.log"
  local _other_log="/var/log/scan_nginx_other_debug.log"

  # Check if logging is enabled
  if [[ -e "/etc/boa/.debug.monitor.log.cnf" || "${_NGINX_DOS_LOG}" =~ ^(NORMAL|VERBOSE)$ ]]; then
    if [[ "${_reason}" =~ Counter && "${_NGINX_DOS_LOG}" =~ VERBOSE ]]; then
      _log_file="${_flood_log}"
    elif [[ "${_reason}" =~ "Admin URI To Ignore" && "${_NGINX_DOS_LOG}" =~ VERBOSE ]]; then
      _log_file="${_admin_log}"
    elif [[ "${_reason}" =~ "Other URI To Ignore" && "${_NGINX_DOS_LOG}" =~ VERBOSE ]]; then
      _log_file="${_other_log}"
    else
      _log_file="${_general_log}"
    fi

    # Generate timestamp: one date(1) a second, as a flood writes hundreds of
    # lines in it and a process for each cost a quarter of the pass
    printf -v _stamp_now '%(%s)T' -1
    if [[ "${_stamp_now}" != "${_stamp_sec:-}" ]]; then
      _timestamp=$(date)
      _stamp_sec="${_stamp_now}"
    fi

    # Write to the appropriate log file using printf
    printf "%s %s REASON: %s\n" "${_timestamp}" "${_reason}" "${_message}" >> "${_log_file}"
  fi
}

# Function to validate IP format
_validate_ip() {
  # The octets are local: the harvest pass calls this between reading its own
  # _a/_b and using them.
  local _IP="$1" _a _b _c _d
  # Remove any trailing punctuation (comma, period)
  _IP="${_IP%,}"
  _IP="${_IP%.}"
  if [[ "${_IP}" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]]; then
    # Further validate each octet is between 0 and 255
    _a="${BASH_REMATCH[1]}"; _b="${BASH_REMATCH[2]}"
    _c="${BASH_REMATCH[3]}"; _d="${BASH_REMATCH[4]}"
    if (( _a <= 255 && _b <= 255 && _c <= 255 && _d <= 255 )); then
      return 0
    fi
  fi
  return 1
}

# Strict IPv6 (address-only) validator, built once. Same grammar as the
# ip_access / user_admin_access generators' IPv6 matcher — a strict subset of what
# nginx accepts, so a validated address never breaks the box-wide configtest when
# nginx_deny6.sh emits it into the geo set. Only ever exercised for the recovered
# (realip, trusted-proxy) client, never a spoofable chain entry.
_V6RE_H="[0-9A-Fa-f]{1,4}"
_V6RE_V4O="(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])"
_V6RE_V4="(${_V6RE_V4O}\.){3}${_V6RE_V4O}"
_V6_RE="^((${_V6RE_H}:){7}${_V6RE_H}|(${_V6RE_H}:){1,7}:|(${_V6RE_H}:){1,6}:${_V6RE_H}|(${_V6RE_H}:){1,5}(:${_V6RE_H}){1,2}|(${_V6RE_H}:){1,4}(:${_V6RE_H}){1,3}|(${_V6RE_H}:){1,3}(:${_V6RE_H}){1,4}|(${_V6RE_H}:){1,2}(:${_V6RE_H}){1,5}|${_V6RE_H}:((:${_V6RE_H}){1,6})|:((:${_V6RE_H}){1,7}|:)|::(ffff(:0{1,4})?:)?(${_V6RE_V4})|(${_V6RE_H}:){1,4}:(${_V6RE_V4}))$"

# Return 0 if $1 is a syntactically valid IPv6 address (no CIDR — a client is a
# single address). Cheap `:`-prescreen before the full ERE keeps the IPv4 hot
# path (no colon) free.
_validate_ip6() {
  [[ "$1" == *:* ]] || return 1
  [[ "$1" =~ ${_V6_RE} ]]
}

# Return 0 if $1 is an IPv6 address in a non-routable / non-CF-client range
# (loopback ::1, unspecified ::, link-local fe80::/10, ULA fc00::/7). A
# realip-recovered CF client is never one of these; this is defence-in-depth so
# such a token can never be scored or written to the ban store.
_is_private_ip6() {
  [[ "$1" =~ ^(::1|::|[Ff][CcDd][0-9A-Fa-f][0-9A-Fa-f]:|[Ff][Ee][89AaBb][0-9A-Fa-f]:) ]]
}

# Expand a syntactically valid IPv6 address into 8 decimal hextet values in
# _V6_HEX[0..7] (assigned in the caller's scope). Handles :: compression and a
# trailing embedded IPv4 (converted to two hextets). Returns non-zero unless the
# expansion yields exactly 8 groups of clean hex — inputs are pre-validated with
# _validate_ip6 everywhere, so a failure here is defence-in-depth only. Pure
# builtins: no subshells, printf -v for the v4 conversion.
_expand_ip6() {
  local _in="$1" _v4 _a _b _c _d _h _i _n IFS=$' \t\n'
  local -a _LP=() _RP=()
  _V6_HEX=()
  if [[ "${_in}" == *.* ]]; then
    _v4="${_in##*:}"
    IFS=. read -r _a _b _c _d <<< "${_v4}"
    [[ "${_d:-}" =~ ^[0-9]+$ ]] || return 1
    printf -v _h '%x:%x' $(( (_a << 8) + _b )) $(( (_c << 8) + _d ))
    _in="${_in%"${_v4}"}${_h}"
  fi
  if [[ "${_in}" == *::* ]]; then
    [[ -n "${_in%%::*}" ]] && IFS=: read -ra _LP <<< "${_in%%::*}"
    [[ -n "${_in#*::}" ]] && IFS=: read -ra _RP <<< "${_in#*::}"
    _n=$(( 8 - ${#_LP[@]} - ${#_RP[@]} ))
    (( _n >= 1 )) || return 1
  else
    IFS=: read -ra _LP <<< "${_in}"
    _n=0
  fi
  for _h in "${_LP[@]}" "${_RP[@]}"; do
    [[ "${_h}" =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
  done
  _i=0
  for _h in "${_LP[@]}"; do _V6_HEX[_i]=$(( 16#${_h} )); (( _i++ )); done
  while (( _n-- > 0 )); do _V6_HEX[_i]=0; (( _i++ )); done
  for _h in "${_RP[@]}"; do _V6_HEX[_i]=$(( 16#${_h} )); (( _i++ )); done
  (( _i == 8 ))
}

# NOTE: Removed _resolve_real_ip_traversal function (its logic is inlined in the main loop for performance)

# Function to check if an IP is banned using associative array
_is_banned_or_allowed() {
  local _IP="$1"
  if [[ -n "${_BANNED_IPS["${_IP}"]}" ]]; then
    _verbose_log "${_IP}" "_is_banned_or_allowed"
    echo "=== _is_banned_or_allowed ${_IP} ==="
    return 0
  fi
  return 1
}

# Function to check if an IP is allowed (local) using associative array
_is_allowed_local() {
  local _IP="$1"
  if [[ -n "${_ALLOWED_IPS["${_IP}"]}" ]]; then
    _verbose_log "${_IP}" "_is_allowed_local"
    echo "=== _is_allowed_local ${_IP} ==="
    return 0
  fi
  return 1
}

# Return 0 if IPv6 $1 lies inside any prefix loaded from the nginx-native v6
# allow store (guest-water-maintained crawler ranges + manual entries). The
# store entries are pre-expanded at load time to 8 decimal hextets + prefix
# bits, so the walk is pure integer arithmetic: full hextets compare exactly,
# a non-hextet-aligned boundary compares under a partial mask. The verdict is
# cached per address — the same client repeats across many log lines in a scan
# window, so each unique IPv6 pays for one expansion + one prefix walk per run.
_is_whitelisted_ip6() {
  local _ip="$1" _e _bits _full _rem _msk _i _hit IFS=$' \t\n'
  local -a _V6_HEX _P
  (( ${#_V6_ALLOW[@]} )) || return 1
  case "${_V6_WL_CACHE["${_ip}"]:-}" in
    1) return 0 ;;
    0) return 1 ;;
  esac
  if ! _expand_ip6 "${_ip}"; then
    _V6_WL_CACHE["${_ip}"]=0
    return 1
  fi
  for _e in "${_V6_ALLOW[@]}"; do
    read -r -a _P <<< "${_e}"
    _bits="${_P[8]}"
    _full=$(( _bits / 16 ))
    _rem=$(( _bits % 16 ))
    _hit=1
    for (( _i = 0; _i < _full; _i++ )); do
      (( _V6_HEX[_i] == _P[_i] )) || { _hit=0; break; }
    done
    if (( _hit && _rem )); then
      _msk=$(( (0xFFFF << (16 - _rem)) & 0xFFFF ))
      (( (_V6_HEX[_full] & _msk) == (_P[_full] & _msk) )) || _hit=0
    fi
    if (( _hit )); then
      _V6_WL_CACHE["${_ip}"]=1
      return 0
    fi
  done
  _V6_WL_CACHE["${_ip}"]=0
  return 1
}

# Return 0 if $1 is whitelisted — IPv4 in csf.allow (exact host or CIDR), IPv6
# in the nginx-native v6 allow store (csf.allow cannot hold an IPv6 entry, so
# guest-water.sh mirrors the published crawler ipv6Prefix ranges into
# _WEB6_ALLOW instead; see _is_whitelisted_ip6). The family dispatch here is
# the single point that makes EVERY scoring gate and the _block_ip keystone
# v6-aware at once.
#
# guest-water.sh maintains /etc/csf/csf.allow daily with every provider
# range the firewall trusts: Cloudflare, Googlebot, Google's special-case
# crawlers, Bingbot, Pingdom, UptimeRobot, BugBug, Imperva, Sucuri, Auth0,
# Site24x7, and local addresses. The monitor must honour that single source
# of truth rather than maintain its own list.
#
# The loader (below) parses csf.allow once at startup, or reads the tables it
# kept from an unchanged list, into:
#   _CSF_ALLOW_IPS          -- exact host  -> 1  (O(1) lookup), 2 when
#                              guest-water.sh lists it as a search engine's
#   _CSF_ALLOW_CIDR_OCTET1  -- first octet -> the places of its ranges in the
#                              arrays below, one a line (cheap prescreen)
#   _CIDR_NET / _CIDR_MASK / _CIDR_O1 / _CIDR_BOT (parallel indexed arrays)
#
# At call time: pure integer arithmetic, no subshells, no external processes.
# Non-whitelisted-octet IPs cost one associative-array lookup and return 1
# immediately; only IPs whose first octet matches a loaded CIDR run the loop,
# and that over the ranges written with this octet alone.
#
# Honours the allow regardless of the iptables port scope of the csf.allow
# entry: an s= record expresses "trusted source" and must gate the monitor's
# block decision on every port, including 443.
# Memoised, mirroring _V6_WL_CACHE: _CSF_ALLOW_IPS and the _CIDR_* tables are
# loaded once at startup and never re-read, so a verdict cannot go stale within
# a run. Four existing trackers ask about the same IPs repeatedly and each miss
# costs a here-string plus a CIDR walk; the harvest cohort sweep asks about
# every cohort member.
_is_whitelisted_ip() {
  # The caller's IFS is not this function's: the places are split on newlines.
  local _ip="$1" _a _b _c _d _ipi _k IFS=$'\n'
  # IPv6 client (only ever scored when _V6_ON): consult the v6 allow store.
  if [[ "${_ip}" == *:* ]]; then
    _is_whitelisted_ip6 "${_ip}"
    return
  fi
  case "${_WL_CACHE["${_ip}"]:-}" in
    1) return 0 ;;
    0) return 1 ;;
  esac
  if [[ -n "${_CSF_ALLOW_IPS["${_ip}"]:-}" ]]; then
    _WL_CACHE["${_ip}"]=1
    return 0
  fi
  _a="${_ip%%.*}"
  if [[ -z "${_CSF_ALLOW_CIDR_OCTET1["${_a}"]:-}" ]]; then
    _WL_CACHE["${_ip}"]=0
    return 1
  fi
  IFS=. read -r _a _b _c _d <<< "${_ip}"
  _ipi=$(( (_a<<24)+(_b<<16)+(_c<<8)+_d ))
  for _k in ${_CSF_ALLOW_CIDR_OCTET1["${_a}"]}; do
    if (( (_ipi & _CIDR_MASK[_k]) == _CIDR_NET[_k] )); then
      _WL_CACHE["${_ip}"]=1
      return 0
    fi
  done
  _WL_CACHE["${_ip}"]=0
  return 1
}

# True when every csf.allow entry that holds an address is one guest-water.sh
# wrote for a search engine (its googlebot, googlespecial and microsoft
# lines): a crawler, not a proxy's edge. Asked of an address
# _is_whitelisted_ip holds; IPv4 only, as csf.allow is.
_is_crawler_allow() {
  local _ip="$1" _a _b _c _d _ipi _k _bot=1
  case "${_CSF_ALLOW_IPS["${_ip}"]:-}" in
    1) return 1 ;;
    2) _bot=0 ;;
  esac
  IFS=. read -r _a _b _c _d <<< "${_ip}"
  [[ "${_a}.${_b}.${_c}.${_d}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  _ipi=$(( (_a<<24)+(_b<<16)+(_c<<8)+_d ))
  for _k in "${!_CIDR_NET[@]}"; do
    [[ "${_CIDR_O1[_k]}" == "${_a}" ]] || continue
    (( (_ipi & _CIDR_MASK[_k]) == _CIDR_NET[_k] )) || continue
    (( _CIDR_BOT[_k] )) || return 1
    _bot=0
  done
  return "${_bot}"
}

# Function to check if an IP is logged in using associative array
_is_logged_in() {
  local _IP="$1"
  if [[ -n "${_LOGGED_IN_IPS["${_IP}"]}" ]]; then
    _verbose_log "${_IP}" "_is_logged_in"
    echo "=== _is_logged_in ${_IP} ==="
    return 0
  fi
  return 1
}

# Function to log and block an IP
# Optional second argument: "silent" suppresses terminal echo (used for bulk path-flood blocking)
_block_ip() {
  local _IP="$1"
  local _SILENT="${2:-}"
  # Keystone safety net: never block any whitelisted IP — IPv4 via csf.allow
  # (exact host or CIDR), IPv6 via the nginx-native v6 allow store; both are
  # maintained daily by guest-water.sh. Blocking one of those entries would
  # drop an entire CDN PoP, monitoring network, or search-engine crawler and
  # surface as origin 502/520 errors. This guard covers every call path to
  # _block_ip, including bulk passes from _handle_ddos_blocking and
  # _handle_path_flood_blocking.
  if _is_whitelisted_ip "${_IP}"; then
    _verbose_log "Whitelisted IP ${_IP} -- refusing to block" "_block_ip"
    return
  fi
  # IPv6 sink: csf is IPv4-only and web.log's loader strips non-[0-9.] (mangling an
  # IPv6), so an IPv6 offender goes to the nginx-native store instead. It is
  # written as `<ip>|<expiry-epoch>`; nginx_deny6.sh prunes+mirrors it into
  # /data/conf/nginx_banned_ips.conf6, which the existing `geo $remote_addr
  # $is_banned` set already includes and 444s. A re-offence appends a fresh
  # expiry (the mirror keeps the max), so a persistent attacker stays banned.
  if [[ "${_IP}" == *:* ]]; then
    if [[ -z "${_BANNED_IPS["${_IP}"]}" ]]; then
      local _v6_exp=$(( $(date +%s) + _NGINX_V6_BAN_TTL ))
      echo "${_IP}|${_v6_exp}" >> "${_WEB6_STORE}"
      echo "${_IP} # [x${_sumar}] ${_TIMES}" >> /var/xdrago/monitor/log/scan_nginx.archive.log
      [[ "${_SILENT}" != "silent" ]] && echo "===[${_sumar}] ${_IP} ADDED TO IPv6 nginx ban store (${_WEB6_STORE}) ==="
    else
      [[ "${_SILENT}" != "silent" ]] && echo "===[${_sumar}] ${_IP} ALREADY IN IPv6 nginx ban store ==="
    fi
    _BANNED_IPS["${_IP}"]=1
    return
  fi
  # Append to web.log if not already present (use in-memory cache to avoid grep each time)
  if [[ -z "${_BANNED_IPS["${_IP}"]}" ]]; then
    _verbose_log "${_IP} # [x${_sumar}] ${_TIMES}" "_block_ip"
    echo "${_IP} # [x${_sumar}] ${_TIMES}" >> /var/xdrago/monitor/log/web.log
    echo "${_IP} # [x${_sumar}] ${_TIMES}" >> /var/xdrago/monitor/log/scan_nginx.archive.log
    [[ "${_SILENT}" != "silent" ]] && echo "===[${_sumar}] ${_IP} ADDED TO BLOCK LIST monitor/log/web.log ==="
  else
    [[ "${_SILENT}" != "silent" ]] && echo "===[${_sumar}] ${_IP} ALREADY LISTED IN monitor/log/web.log ==="
  fi
  # Mark IP as banned in this run to prevent duplicate processing
  _BANNED_IPS["${_IP}"]=1

  # Block the IP using csf instantly (temporary block for 15 minutes)
  if [[ -x "/usr/sbin/csf" ]] \
    && { [[ "${_INSTANT_CSF_BLOCK}" == "YES" ]] \
      || [[ -e "/etc/boa/.instant.csf.block.cnf" ]]; }; then
    /usr/sbin/csf -td "${_IP}" 900 -p 80
    /usr/sbin/csf -td "${_IP}" 900 -p 443
    [ -e "/etc/csf/csfpost.d/synproxy.sh" ] && synproxy_reassert -p "443 80" --no-quic -q &> /dev/null
  fi
}

# Function to increment counters based on specific suspicious log patterns
_if_increment_counters() {
  if [[ "${_IP}" = "unknown" ]]; then
    (( _COUNTERS["${_IP}"] += _INC_NR ))
    _verbose_log "Counter++ ${_INC_NR} for IP ${_IP}: ${_COUNTERS["${_IP}"]}" "unknown"
  fi
  # Combine checks for HTTP status 400, 404, 403, 410, 444, 500 to increment counters in one go
  if [[ "${_line}" =~ \"\ (400|404|403|410|444|500) ]]; then
    local _code="${BASH_REMATCH[1]}"
    (( _COUNTERS["${_IP}"] += _INC_NR ))
    _verbose_log "Counter++ ${_INC_NR} for IP ${_IP}: ${_COUNTERS["${_IP}"]}" "${_code} flood protection"
  fi
  # Extra weight for a confirmed 444 on a watched attack path.
  # Unlike the removed immediate-push approach, this accumulates over multiple
  # hits rather than triggering on the very first request — faster than natural
  # accumulation, but no single hit saturates the counter.  An IP receiving
  # _NGINX_DOS_LIMIT/3 extra per hit is blocked after roughly 3 such requests.
  # The distributed one-request-per-IP botnet is still handled by the aggregate
  # path-flood detection in _handle_path_flood_blocking.
  if [[ ${_NGINX_DOS_444_WEIGHT:-0} -gt 0 && "${_line}" =~ \"\ 444 \
      && ${#_WATCH_PATTERNS[@]} -gt 0 ]]; then
    local _444_PAT
    for _444_PAT in "${_WATCH_PATTERNS[@]}"; do
      if [[ -n "${_444_PAT}" && "${_line}" =~ ${_444_PAT} ]]; then
        (( _COUNTERS["${_IP}"] += _NGINX_DOS_444_WEIGHT ))
        _verbose_log "Counter+=${_NGINX_DOS_444_WEIGHT} for IP ${_IP}: ${_COUNTERS["${_IP}"]} (444 on watched path '${_444_PAT}')" "444 extra weight"
        break
      fi
    done
  fi
  if [[ "${_line}" =~ wp-(content|admin|includes|json) ]]; then
    (( _COUNTERS["${_IP}"] += _INC_NR ))
    _verbose_log "Counter++ ${_INC_NR} for IP ${_IP}: ${_COUNTERS["${_IP}"]}" "wp-x flood protection"
  fi
  # Webshell / arbitrary-PHP probe: a *.php request PATH that 404s on a Drupal
  # docroot is never a real page (Drupal/Backdrop route via index.php; the vhost
  # catch-all returns 404 for any non-entry *.php). Weight heavily (~LIMIT/3) so a
  # scanner bans in ~3 hits, but a single stale .php link from a real visitor (one
  # hit) scores below _MININUMBER and never bans. The .php must be in the request
  # path (char class stops at ? and whitespace) so query-string/referer/UA .php do
  # not match. Genuine entry points are excluded: index/update/install/cron/
  # xmlrpc/authorize/restore/rebuild plus boost_stats/rtoc/js (the last three can
  # legitimately 404 for bots via the is_bot guard in their vhost location).
  if [[ ${_NGINX_PHP_PROBE_WEIGHT:-0} -gt 0 \
      && "${_line}" =~ \"\ 404\  \
      && "${_line}" =~ (GET|HEAD|POST)\ /[^\"?[:space:]]*\.php([?/\ ]|\") \
      && ! "${_line}" =~ /(index|update|install|cron|xmlrpc|authorize|restore|rebuild|boost_stats|rtoc|js)\.php ]]; then
    (( _COUNTERS["${_IP}"] += _NGINX_PHP_PROBE_WEIGHT ))
    _verbose_log "Counter+=${_NGINX_PHP_PROBE_WEIGHT} for IP ${_IP}: ${_COUNTERS["${_IP}"]}" "php-probe flood protection"
  fi
  # the control panel's new sign-in page (/app/sign-in) as the old one
  if [[ "${_line}" =~ (POST|GET)\ /(user/login|app/sign-in) ]]; then
    (( _COUNTERS["${_IP}"] += _INC_S_NR ))
    _verbose_log "Counter++ ${_INC_S_NR} for IP ${_IP}: ${_COUNTERS["${_IP}"]}" "/user/login flood protection"
  fi
}

# Return 0 if a log line targets a configured _NGINX_DOS_IGNORE_PATHS endpoint.
# The match is against the REAL request URI parsed out of the line's $request
# field only -- NOT a substring search over the whole line -- so a webhook/API
# token smuggled into a User-Agent, Referer, or query string cannot launder an
# exemption (that was the fatal flaw of a naive whole-line match). The query
# string is stripped and any URI containing ".." is refused, so a sub-path
# prefix can't smuggle a traversal target (e.g. /shopify/webhook/../wp-login.php
# is scored, not exempted). Called at loop scope so it skips ALL three scorers.
_is_ignored_request() {
  [[ -n "${_NGINX_DOS_IGNORE_PATHS}" ]] || return 1
  # Force a whitespace IFS locally. This script runs under a global IFS=$'\n\t'
  # (top of file), which has NO space -- so the space-separated
  # _NGINX_DOS_IGNORE_PATHS loop below would not split, collapse to a single
  # token, match nothing, and silently exempt nothing (every request scored).
  local _line="$1" _after _req _uri _p IFS=$' \t\n'
  _after="${_line#*\"*\"}"        # drop the leading "IP-chain" quoted field
  _req="${_after#*\"}"            # advance to the opening quote of $request
  _req="${_req%%\"*}"            # _req = METHOD URI PROTO
  # Require a full "METHOD /path HTTP/x" shape -- not just "METHOD /...". This is
  # defence-in-depth for the positional parse: it self-validates that field 2 is
  # a genuine request line rather than relying solely on the (true) invariant
  # that nginx escapes literal quotes in the $host/header fields ahead of it, so
  # a forged "POST /shopify/webhook ..." in any earlier field can't impersonate
  # the request token.
  case "${_req}" in [A-Z]*" /"*" HTTP/"[0-9]*) : ;; *) return 1 ;; esac
  _uri="${_req#* }"              # strip METHOD
  _uri="${_uri%% *}"            # strip PROTO
  _uri="${_uri%%\?*}"          # strip query string
  # Absolute path, no literal traversal, and no percent-encoding: $request is the
  # RAW (un-normalized) request line, so an encoded traversal like
  # /shopify/webhook/%2e%2e/wp-login.php would prefix-match an exempt path yet
  # nginx serves it as /wp-login.php. Exempt endpoints never need %-encoding, so
  # refuse any so a clean glob match is the only way in.
  [[ "${_uri}" == /* && "${_uri}" != *".."* && "${_uri}" != *%* ]] || return 1
  for _p in ${_NGINX_DOS_IGNORE_PATHS}; do
    [[ "${_uri}" == "${_p}" || "${_uri}" == "${_p}"/* ]] && return 0
  done
  return 1
}

# Return 0 if the log line's $host vhost field is an internal Ægir file server
# (*.files.{boa.io,o8.io,host8.biz,aegir.cc,aegir.biz,aoboshi.com}). The vhost is
# field 2 -- the first
# whitespace token AFTER the leading quoted IP-chain field -- parsed positionally
# so a "files.*" token smuggled into the request URI, Referer or User-Agent
# cannot launder the exemption (that was the flaw of the whole-line match this
# replaces). Parameter expansion only; forces a whitespace IFS locally because
# the script runs under the global IFS=$'\n\t'.
_is_internal_fileserver() {
  local _after _host IFS=$' \t\n'
  _after="${1#*\"*\"}"                            # drop the "IP-chain" field
  _after="${_after#"${_after%%[![:space:]]*}"}"  # ltrim leading whitespace
  _host="${_after%% *}"                          # $host = first token
  case "${_host}" in
    *.files.boa.io|files.boa.io)             return 0 ;;
    *.files.o8.io|files.o8.io)               return 0 ;;
    *.files.host8.biz|files.host8.biz)       return 0 ;;
    *.files.aegir.cc|files.aegir.cc)         return 0 ;;
    *.files.aegir.biz|files.aegir.biz)       return 0 ;;
    *.files.aoboshi.com|files.aoboshi.com)   return 0 ;;
  esac
  return 1
}

# Set _REQ_PATH to the request URI path (query string stripped) parsed out of the
# line's "$request" field only -- same positional model as _is_ignored_request
# (field 2 = $host, then [time], then "$request" = METHOD URI PROTO). Asset path
# tokens in the Referer/User-Agent/vhost therefore cannot be mistaken for the real
# request path. Literal ".." and the encoded-traversal / double-encoding sequences
# %2e (.) / %2f (/) / %25 (%) are refused: the raw $request is un-normalized, so an
# encoded traversal could prefix-match an asset path yet resolve elsewhere. Other
# %-encoding is allowed so legit image-style filenames (e.g. %20 spaces, UTF-8) stay
# exemptable. Sets _REQ_PATH="" on any malformed/suspicious line so callers fail
# closed (score the request). Assigns to the caller's local _REQ_PATH via dynamic
# scope; parameter expansion only.
_set_request_path() {
  local _after _req IFS=$' \t\n'
  _REQ_PATH=""
  _after="${1#*\"*\"}"        # drop the "IP-chain" field
  _req="${_after#*\"}"        # advance to the opening quote of $request
  _req="${_req%%\"*}"         # _req = METHOD URI PROTO
  case "${_req}" in [A-Z]*" /"*" HTTP/"[0-9]*) : ;; *) return 1 ;; esac
  _req="${_req#* }"           # strip METHOD
  _req="${_req%% *}"          # strip PROTO
  _req="${_req%%\?*}"         # strip query string
  [[ "${_req}" == /* && "${_req}" != *".."* ]] || return 1
  case "${_req}" in *%2[eEfF]*|*%25*) return 1 ;; esac
  _REQ_PATH="${_req}"
  return 0
}

# Function to process each IP
_process_ip() {
  local _IP="$1"
  local _COUNT_REF="$2"
  local _line="$3"
  local _IGNORE_ADMIN=0
  local _IGNORE_OTHER=0
  local _ANSWERED=0
  local _REQ_PATH=""

  # Validate that _COUNT_REF is a recognized associative array
  if [[ "${_COUNT_REF}" != "_LI_CNT" && "${_COUNT_REF}" != "_PX_CNT" ]]; then
    _verbose_log "Error: _COUNT_REF '${_COUNT_REF}' is not a recognized associative array" "_process_ip"
    echo "Error: _COUNT_REF '${_COUNT_REF}' is not a recognized associative array."
    return
  fi

  # Reference the appropriate counter array
  local -n _COUNTERS=${_COUNT_REF}

  # Validate IP format (IPv4, or IPv6 when the v6 adaptive-ban is enabled). A v6
  # client only reaches here via the trusted realip last token (main-loop gate).
  if ! _validate_ip "${_IP}" && ! { (( _V6_ON )) && _validate_ip6 "${_IP}"; }; then
    _verbose_log "Invalid IP format: ${_IP} -- Skipping" "_validate_ip"
    echo "Invalid IP format: ${_IP} -- Skipping."
    return
  fi

  # Skip private network and localhost IPs immediately (both families).
  if [[ "${_IP}" =~ ^(10\.|127\.|169\.254\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.) ]] \
      || _is_private_ip6 "${_IP}"; then
    _verbose_log "Private IP ${_IP} -- Skipping" "_process_ip"
    echo "Private IP ${_IP} -- Skipping."
    return
  fi

  # Only examine lines that are GET/HEAD/POST (ignore lines with " 301" redirect)
  if [[ "${_line}" =~ (GET|HEAD|POST) && ! "${_line}" =~ \"\ 301 ]]; then

    # A pattern below that ends in " 200 or " 302 can match only a line that
    # holds one of the two, so a line without either is not asked.
    [[ "${_line}" == *'" 200'* || "${_line}" == *'" 302'* ]] && _ANSWERED=1

    # Define admin URIs to ignore (combine multiple patterns into one regex for efficiency)
    if (( _ANSWERED )) && [[ "${_line}" =~ (GET|POST)\ /([a-z]{2}/)?(admin/content|quickedit|node/add|node/[0-9]+/edit|entity_reference_autocomplete|(hosting|system|admin|app|ckeditor)/|entity-browser|contextual/render|views-bulk-operations|civicrm|batch|media/browser).*\"\ (200|302) ]]; then
      _IGNORE_ADMIN=1
    fi
    # If an admin request resulted in a 403 or contains typical WP paths, do not ignore (these might be attacks)
    if [[ "${_line}" =~ (GET|HEAD|POST)\ /.*\"\ 403 ]] || [[ "${_line}" =~ wp-(content|admin|includes|json) ]]; then
      _IGNORE_ADMIN=0
    fi
    if [[ "${_IGNORE_ADMIN}" -eq 1 ]]; then
      _verbose_log "Admin URI To Ignore" "${_line}"
      return
    fi

    # Static aggregated-asset paths: match the parsed request URI path only, not
    # the whole line. These are Drupal aggregate/preprocessed file paths served
    # statically, so an attacker cannot launder the exemption by putting the token
    # in a spoofed Referer/User-Agent, and a real asset-path request cannot carry
    # an effective app-layer attack (static files ignore the query string).
    _set_request_path "${_line}"
    if [[ -n "${_REQ_PATH}" ]] && [[ "${_REQ_PATH}" =~ /files/css/css_ || "${_REQ_PATH}" =~ /files/js/js_ || "${_REQ_PATH}" =~ /files/advagg_ || "${_REQ_PATH}" =~ /files/(imagecache|styles) ]]; then
      _IGNORE_OTHER=1
    fi
    # Define other patterns to skip (combined multiple checks into one conditional with OR)
    if (( _ANSWERED )) && [[ "${_line}" =~ (GET|POST)\ /([a-z]{2}/)?advagg.*\"\ (200|302) || "${_line}" =~ (ajax|autocomplete|shs).*\"\ (200|302) || "${_line}" =~ (plupload|json|api/rest).*\"\ (200|302) || "${_line}" =~ GET\ /(filefield/progress|files/progress|file/progress|elfinder/connector).*\"\ (200|302) || "${_line}" =~ POST\ /js/.*\"\ (200|302) || "${_line}" =~ /files/media.*\"\ (200|302) || "${_line}" =~ GET\ /.*\.(mp4|m4a|flv|avi|mpeg|mov|wmv|mp3|ogg|ogv|wav|midi|zip|tar|tgz|rar|dmg|exe|apk|pxl|ipa|jpe?g|gif|png|ico).*\"\ (200|302) || "${_line}" =~ GET\ /timemachine/[0-9]{4}/.*\"\ (200|302) || "${_line}" =~ POST\ /.*/(cart/checkout|embed/preview).*\"\ (200|302) ]]; then
      _IGNORE_OTHER=1
    fi
    # Exclude lines containing configured ignore keywords or default 'doccomment'
    if [[ -n "${_NGINX_DOS_IGNORE}" ]]; then
      if [[ "${_line}" =~ (${_NGINX_DOS_IGNORE}).*\"\ (200|302) ]]; then
        _IGNORE_OTHER=1
      fi
    else
      if [[ "${_line}" =~ doccomment.*\"\ (200|302) ]]; then
        _IGNORE_OTHER=1
      fi
    fi
    # If the request resulted in a 403 or contains WP paths, do not ignore (likely malicious traffic)
    if [[ "${_line}" =~ (GET|HEAD|POST)\ /.*\"\ 403 ]] || [[ "${_line}" =~ wp-(content|admin|includes|json) ]]; then
      _IGNORE_OTHER=0
    fi
    if [[ "${_IGNORE_OTHER}" -eq 1 ]]; then
      _verbose_log "Other URI To Ignore" "${_line}"
      return
    fi

    # Skip processing if IP is whitelisted in CSF allow list (exact host or CIDR)
    if _is_whitelisted_ip "${_IP}"; then
      return
    fi

    # Initialize or increment the counter safely for this IP.
    # Avoid [[ -v assoc[key] ]] for compatibility with older Bash 4.x.
    (( _COUNTERS["${_IP}"] += 1 ))

    # Track raw request count (+1 per qualifying request, unweighted).
    # Uses plain (( arr[key]++ )) — bash treats an unset element as 0 before
    # the increment, so no [[ -v ]] check is needed.  The [[ -v arr[key] ]]
    # form is unreliable for associative arrays in bash 4.x, causing the
    # counter to reset to 1 on every call instead of accumulating.
    if [[ "${_COUNT_REF}" == "_LI_CNT" ]]; then
      (( _LI_REQ_CNT["${_IP}"]++ ))
    elif [[ "${_COUNT_REF}" == "_PX_CNT" ]]; then
      (( _PX_REQ_CNT["${_IP}"]++ ))
    fi
  fi

  # Additional counting based on mode (only if not ignored by above filters)
  if [[ "${_IGNORE_OTHER}" -eq 0 && "${_IGNORE_ADMIN}" -eq 0 ]]; then
    _if_increment_counters
    if [[ "${_NGINX_DOS_MODE}" -eq 1 ]]; then
      if [[ "${_line}" =~ POST\ /([a-z]{2}/)?(user|user/(register|pass|login)|node/add|app/sign-in) ]]; then
        (( _COUNTERS["${_IP}"] += 5 ))
        _verbose_log "Counter++ 5 for IP ${_IP}: ${_COUNTERS["${_IP}"]}" "/user/ and /node/add POST flood protection"
      fi
      if [[ "${_line}" =~ GET\ /([a-z]{2}/)?node/add ]]; then
        (( _COUNTERS["${_IP}"] += 5 ))
        _verbose_log "Counter++ 5 for IP ${_IP}: ${_COUNTERS["${_IP}"]}" "/node/add GET flood protection"
      fi
      if [[ "${_line}" =~ GET\ /([a-z]{2}/)?search ]]; then
        (( _COUNTERS["${_IP}"] += 5 ))
        _verbose_log "Counter++ 5 for IP ${_IP}: ${_COUNTERS["${_IP}"]}" "/search GET flood protection"
      fi
    fi
    # Every mode: the built-in injection pattern and the cnf's addition.
    if [[ "${_line}" =~ (${_NGINX_DOS_STOP_RE}) ]]; then
      (( _COUNTERS["${_IP}"] += _NGINX_DOS_LIMIT ))
      _verbose_log "Counter++ ${_NGINX_DOS_LIMIT} for IP ${_IP}: ${_COUNTERS["${_IP}"]}" "_NGINX_DOS_STOP protection"
    fi
  fi
}

# Function to handle blocking actions
_handle_blocking() {
  local -n _COUNTERS=$1
  local _TYPE=$2
  local _IP _COUNT _CRITNUMBER _MININUMBER _raw_reqs

  # Debug: confirm that _COUNTERS is referencing the intended array
  if [[ -n "${1}" && ( -e "/etc/boa/.debug.monitor.cnf" || "${_DEBUG_MONITOR}" = "YES" ) ]]; then
    declare -p _COUNTERS
    echo "DEBUG: _COUNTERS in _handle_blocking is referencing '${1}'"
  fi

  for _IP in "${!_COUNTERS[@]}"; do
    local _COUNT="${_COUNTERS["${_IP}"]}"
    local _CRITNUMBER="${_NGINX_DOS_LIMIT}"
    local _MININUMBER=$(( (_CRITNUMBER + 1) / 2 ))  # handle integer division rounding

    if (( _COUNT > _MININUMBER )); then
      # Raw-reqs gate: silently skip before any output.
      # DOS_STOP and scoring multipliers can push low-volume IPs over _MININUMBER
      # without them making enough requests to warrant individual blocking.
      # Path-flood aggregate handles them; no output needed here.
      local _raw_reqs=0
      if [[ "$1" == "_LI_CNT" ]]; then
        _raw_reqs="${_LI_REQ_CNT["${_IP}"]:-0}"
      elif [[ "$1" == "_PX_CNT" ]]; then
        _raw_reqs="${_PX_REQ_CNT["${_IP}"]:-0}"
      fi
      (( _raw_reqs < _NGINX_MIN_BLOCK_REQS )) && continue

      if _is_logged_in "${_IP}"; then
        _CRITNUMBER=9999
      fi
      if [[ "${_IP}" == "${_MYIP}" ]]; then
        _CRITNUMBER=9998
      fi

      echo "===[${_CRITNUMBER}] MAX ${_TYPE} critnumber for ${_IP} ==="
      echo "===[${_COUNT}] COUNTER ${_TYPE} counter for ${_IP} ==="

      # Skip blocking if IP is in local allow list
      if _is_allowed_local "${_IP}"; then
        continue
      fi
      # Skip if IP was already banned/processed
      if _is_banned_or_allowed "${_IP}"; then
        continue
      fi

      if (( _COUNT > _CRITNUMBER )); then
        _sumar="${_COUNT}"
        echo "=== block_ip ${_IP} ${_COUNT}/${_CRITNUMBER} [${_raw_reqs} raw reqs] ==="
        _block_ip "${_IP}"
      fi
    fi
  done
}

# ==============================
# DDoS / Shared-UA Detection
# ==============================

# _track_ua_ip IP UA
# Called for every non-ignored request line during the main scan loop.
# Builds per-UA statistics: distinct IP count, total request count, and
# per-(UA,IP) request count. All work is done in-memory using associative
# arrays; no subshells or external processes are spawned.
_track_ua_ip() {
  local _IP="$1"
  local _UA="$2"

  # Skip private/localhost IPs (they cannot be blocked anyway)
  if [[ "${_IP}" =~ ^(10\.|127\.|169\.254\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.) ]]; then
    return
  fi
  # Skip already-banned IPs to avoid inflating counts needlessly
  if [[ -n "${_BANNED_IPS["${_IP}"]}" ]]; then
    return
  fi
  # Skip whitelisted IPs
  if [[ -n "${_ALLOWED_IPS["${_IP}"]}" ]] || _is_whitelisted_ip "${_IP}"; then
    return
  fi

  local _UA_IP_KEY="${_UA}:${_IP}"

  # Increment total-request counter for this UA.
  # Avoid [[ -v assoc[key] ]] for compatibility with older Bash 4.x.
  (( _UA_REQ_COUNT["${_UA}"] += 1 ))

  # Increment per-(UA,IP) request counter.
  (( _UA_IP_REQS["${_UA_IP_KEY}"] += 1 ))

  # Track distinct IPs per UA (use sentinel key to avoid duplicates)
  if [[ -z "${_UA_IP_SET["${_UA_IP_KEY}"]}" ]]; then
    _UA_IP_SET["${_UA_IP_KEY}"]=1
    (( _UA_IP_COUNT["${_UA}"] += 1 ))
    # Append IP to the list for this UA (space-separated; used during blocking phase)
    _UA_IP_LIST["${_UA}"]="${_UA_IP_LIST["${_UA}"]:-}${_UA_IP_LIST["${_UA}"]:+ }${_IP}"
  fi
}

# _handle_ddos_blocking
# Iterates over all tracked User-Agents. When a UA meets either the distinct-IP
# threshold or the total-request threshold it is declared a DDoS fingerprint
# and every contributing IP (that sent at least _NGINX_DDOS_IP_MIN_REQS
# requests with that UA) is individually blocked via _block_ip.
_handle_ddos_blocking() {
  local _UA _IP _ip_count _req_count _ip_reqs _UA_IP_KEY

  for _UA in "${!_UA_REQ_COUNT[@]}"; do
    _ip_count="${_UA_IP_COUNT["${_UA}"]:-0}"
    _req_count="${_UA_REQ_COUNT["${_UA}"]:-0}"

    # Skip only if neither threshold is met.  Using OR for detection is
    # deliberate: many-IP low-rate floods and fewer-IP high-rate floods should
    # both be detected.
    if (( _ip_count < _NGINX_DDOS_UA_IP_THRESHOLD && _req_count < _NGINX_DDOS_UA_REQ_THRESHOLD )); then
      continue
    fi

    # Strip non-printable characters from the UA before any echo / verbose-log
    # call. The UA comes from an attacker-controlled HTTP header and may carry
    # terminal escape sequences; rendering them in cron output or in a tail -f
    # view of the verbose log would confuse an operator. No RCE path (printf
    # in _verbose_log already protects against format-string injection), this
    # is cosmetic hardening.
    local _UA_SAFE="${_UA//[^[:print:][:space:]]/?}"
    _verbose_log "DDoS UA detected [${_ip_count} IPs / ${_req_count} reqs]: ${_UA_SAFE}" "_handle_ddos_blocking"
    echo "=== DDoS UA DETECTED [${_ip_count} distinct IPs | ${_req_count} total reqs] ==="
    echo "=== UA fingerprint: ${_UA_SAFE:0:120} ==="

    # Walk the IP list for this UA and block qualifying IPs.
    # Global IFS is newline+tab, so force space splitting for this list.
    local _SAVE_IFS="${IFS}"
    IFS=' '
    for _IP in ${_UA_IP_LIST["${_UA}"]}; do
      IFS="${_SAVE_IFS}"
      _UA_IP_KEY="${_UA}:${_IP}"
      _ip_reqs="${_UA_IP_REQS["${_UA_IP_KEY}"]:-0}"

      if (( _ip_reqs < _NGINX_DDOS_IP_MIN_REQS )); then
        continue
      fi

      # Skip already-banned, whitelisted, and logged-in IPs
      if [[ -n "${_BANNED_IPS["${_IP}"]}" ]]; then
        echo "===[${_ip_reqs}req] DDoS IP ${_IP} already banned -- skipping ==="
        continue
      fi
      if [[ -n "${_ALLOWED_IPS["${_IP}"]}" ]] || _is_whitelisted_ip "${_IP}"; then
        echo "===[${_ip_reqs}req] DDoS IP ${_IP} is whitelisted -- skipping ==="
        continue
      fi
      if _is_logged_in "${_IP}"; then
        echo "===[${_ip_reqs}req] DDoS IP ${_IP} is logged-in session -- skipping ==="
        continue
      fi
      if [[ "${_IP}" == "${_MYIP}" ]]; then
        echo "===[${_ip_reqs}req] DDoS IP ${_IP} is local server IP -- skipping ==="
        continue
      fi

      _sumar="${_ip_reqs}"
      _block_ip "${_IP}" "silent"
    done
    IFS="${_SAVE_IFS}"
  done
}

# _track_ua_burst IP UA STATUS
# Per-UA tally for the distributed scanner-fleet detector.  Unlike _track_ua_ip
# this is fed EVERY line including 301 redirects, because a distributed
# auth-probe fleet's redirect-heavy traffic is exactly what the 301-excluding
# scorers miss.  Maintains its own arrays so it never perturbs the existing
# DDoS-UA detector.  All in-memory; no subshells.
_track_ua_burst() {
  local _IP="$1"
  local _UA="$2"
  local _ST="$3"

  # Skip private/localhost, already-banned and whitelisted IPs (same as
  # _track_ua_ip -- they cannot or must not be blocked, so do not inflate counts)
  if [[ "${_IP}" =~ ^(10\.|127\.|169\.254\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.) ]]; then
    return
  fi
  if [[ -n "${_BANNED_IPS["${_IP}"]}" ]]; then
    return
  fi
  if [[ -n "${_ALLOWED_IPS["${_IP}"]}" ]] || _is_whitelisted_ip "${_IP}"; then
    return
  fi

  local _K="${_UA}:${_IP}"
  (( _UAB_REQ["${_UA}"] += 1 ))
  if [[ -z "${_UAB_IP_SET["${_K}"]}" ]]; then
    _UAB_IP_SET["${_K}"]=1
    (( _UAB_IP_COUNT["${_UA}"] += 1 ))
    _UAB_IP_LIST["${_UA}"]="${_UAB_IP_LIST["${_UA}"]:-}${_UAB_IP_LIST["${_UA}"]:+ }${_IP}"
  fi

  # "bad" = a response a real browsing session does not accumulate: 3xx
  # redirects (301/302/307/308) and client-error 4xx (400/403/404/410).
  # Excluded: 444 (already blocked, would double-count), 401 (auth challenge),
  # 2xx/3xx-304 (success/cache), 5xx (server fault, not the client's doing).
  case "${_ST}" in
    301|302|307|308|400|403|404|410)
      (( _UAB_BAD["${_UA}"] += 1 ))
      (( _UAB_IP_BAD["${_K}"] += 1 ))
      ;;
  esac
}

# _handle_ua_burst_blocking
# Declares a UA a distributed scanner fleet when it is shared by enough distinct
# IPs, carries enough total volume, AND is overwhelmingly bad-status traffic
# (the ratio gate that keeps a legitimate shared-UA browser fleet, which is
# ~all 200/304, from ever tripping).  Then blocks only the IPs that themselves
# sent enough bad probes under that UA, so a real visitor sharing the UA (0 bad)
# is never caught.  Mirrors _handle_ddos_blocking's whitelist/logged-in/self
# guards and IFS handling.
_handle_ua_burst_blocking() {
  (( _UAB_ON )) || return 0
  local _UA _IP _ip_count _req_count _bad_count _pct _K _ip_bad _UA_SAFE _SAVE_IFS

  for _UA in "${!_UAB_REQ[@]}"; do
    _ip_count="${_UAB_IP_COUNT["${_UA}"]:-0}"
    _req_count="${_UAB_REQ["${_UA}"]:-0}"
    _bad_count="${_UAB_BAD["${_UA}"]:-0}"

    # Need a distributed fleet AND enough total volume to call it an attack.
    (( _ip_count < _NGINX_UA_BURST_IP_MIN )) && continue
    (( _req_count < _NGINX_UA_BURST_REQ_MIN )) && continue
    (( _req_count <= 0 )) && continue

    # Bad-status ratio gate -- the false-positive keystone.
    _pct=$(( (_bad_count * 100) / _req_count ))
    (( _pct < _NGINX_UA_BURST_BAD_PCT )) && continue

    _UA_SAFE="${_UA//[^[:print:][:space:]]/?}"
    _verbose_log "UA-burst fleet [${_ip_count} IPs/${_req_count} reqs/${_pct}% bad]: ${_UA_SAFE}" "_handle_ua_burst_blocking"
    echo "=== UA-BURST SCANNER FLEET [${_ip_count} distinct IPs | ${_req_count} reqs | ${_pct}% bad-status] ==="
    echo "=== UA fingerprint: ${_UA_SAFE:0:120} ==="

    # Global IFS is newline+tab; force space splitting for this list.
    _SAVE_IFS="${IFS}"
    IFS=' '
    for _IP in ${_UAB_IP_LIST["${_UA}"]}; do
      IFS="${_SAVE_IFS}"
      _K="${_UA}:${_IP}"
      _ip_bad="${_UAB_IP_BAD["${_K}"]:-0}"

      # Block only IPs that themselves sent enough bad probes under this UA.
      (( _ip_bad < _NGINX_UA_BURST_IP_MIN_BAD )) && continue

      if [[ -n "${_BANNED_IPS["${_IP}"]}" ]]; then
        continue
      fi
      if [[ -n "${_ALLOWED_IPS["${_IP}"]}" ]] || _is_whitelisted_ip "${_IP}"; then
        echo "===[${_ip_bad}bad] UA-burst IP ${_IP} is whitelisted -- skipping ==="
        continue
      fi
      if _is_logged_in "${_IP}"; then
        echo "===[${_ip_bad}bad] UA-burst IP ${_IP} is logged-in session -- skipping ==="
        continue
      fi
      if [[ "${_IP}" == "${_MYIP}" ]]; then
        continue
      fi

      _sumar="${_ip_bad}"
      _block_ip "${_IP}" "silent"
    done
    IFS="${_SAVE_IFS}"
  done
}

# ==============================
# Path-Flood / Search-Amplification Detection
# ==============================

# ==============================
# Coordinated document-harvest detector
# ==============================
#
# SECURITY: everything below the first quote of a log line is attacker
# controlled. The analyser is a quoted here-doc, so the shell interpolates
# nothing into it; log text reaches perl only on stdin; the only arguments are
# integers this script validated; user agents and hosts are compared with eq
# and returned base64-encoded, so no log-derived byte is ever used as a regex,
# a file path, or a shell word. The stamp file is a fixed path for the same
# reason -- a per-agent marker would hand a UA of ../../../etc/csf/csf.allow a
# root-owned truncate.
read -r -d '' _HRV_PL <<'_HRV_PERL_EOF'
use strict;
use warnings;
use Time::Local ();
use MIME::Base64 ();
my ($cut, $m_min, $k_min, $c_pct, $c_ips, $c_mean) = @ARGV;
$cut ||= 0; $m_min ||= 10; $k_min ||= 32;
$c_pct ||= 50; $c_ips ||= 16; $c_mean ||= 5;
my %mon = (Jan=>0,Feb=>1,Mar=>2,Apr=>3,May=>4,Jun=>5,
           Jul=>6,Aug=>7,Sep=>8,Oct=>9,Nov=>10,Dec=>11);
my (%tc, %docs, %uris, %ok, %bad, %tot, %ipd, %ipu, %ipuri, %iptot, %cost);
my $costall = 0;
my ($lo, $hi) = (0, 0);
my $re = qr{^"([^"]*)" (\S+) \[(\d+/\w+/\d+:\d+:\d+:\d+) [^\]]*\] "\S+ ([^ "]+)[^"]*" (\d{3}) \d+ \d+ \d+ "[^"]*" "([^"]*)" ([0-9.]+)};
while (my $l = <STDIN>) {
  my ($ipf, $host, $ts, $path, $st, $ua, $rt) = $l =~ $re or next;
  # Cost: prefer the real upstream field when the log carries it (ut="..."),
  # which is authoritative for backend time and reads "-" whenever nginx
  # answered the request itself. Fall back to $request_time, which on BOA is a
  # close proxy because access_log is off for every static location, so a
  # logged line is almost always a backend request.
  my $c_r = $rt;
  if ($l =~ / ut="([^"]*)"/) {
    my $u = $1;
    if ($u eq '-') { $c_r = 0; }
    else { $c_r = 0; $c_r += $_ for ($u =~ /([0-9]+\.[0-9]+)/g); }
  }
  my $e = $tc{$ts};
  unless (defined $e) {
    my ($d,$mo,$y,$H,$M,$S) = $ts =~ m{^(\d+)/(\w+)/(\d+):(\d+):(\d+):(\d+)$};
    $e = 0;
    if (defined $mo && exists $mon{$mo}) {
      $e = eval { Time::Local::timelocal($S,$M,$H,$d,$mon{$mo},$y) } || 0;
    }
    $tc{$ts} = $e;
  }
  next unless $e;
  $lo = $e if !$lo || $e < $lo;
  $hi = $e if $e > $hi;
  next if $e < $cut;
  # The client is the last token of the first field and only a public address
  # counts, the rule of the main loop. A request riding the local 443 front
  # logs twice, the second copy on the port-80 backend as 127.0.0.1 (three
  # lines for a refusal the front retries), so counting that copy would double
  # every proxied request and halve the cohort's distinct-URI share.
  my $ip = (split /,/, $ipf)[-1] // '';
  $ip =~ s/^\s+|\s+$//g;
  next unless $ip =~ /^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}$/;
  next if $ip =~ /^(?:10\.|127\.|169\.254\.|192\.168\.|172\.(?:1[6-9]|2[0-9]|3[01])\.)/;
  # Strip the query string: cache-busting parameters would make every human
  # ajax call look like a distinct document and invert the keystone.
  $path =~ s/\?.*$//;
  my $c = $host . "\x1f" . $ua;
  $tot{$c}++;
  $cost{$c} += $c_r;
  $costall  += $c_r;
  $ok{$c}++  if $st =~ /^2/;
  $bad{$c}++ if $st =~ /^5/ || $st eq '444';
  $docs{$c}{$ip}++;
  $uris{$c}{$path} = 1;
  $ipuri{$c}{$ip}{$path} = 1;
  $ipd{$c}{$ip}++;
  $ipu{$ip}{$ua} = 1;
  $iptot{$ip}++;
}
printf "SPAN %d %d\n", $lo, $hi;
my $id = 0;
for my $c (keys %tot) {
  my @heavy = grep { $docs{$c}{$_} >= $m_min } keys %{$docs{$c}};
  my $nip   = scalar(keys %{$docs{$c}});
  my $share = $costall ? int(100 * $cost{$c} / $costall) : 0;
  my $mean  = $tot{$c} ? $cost{$c} / $tot{$c} : 0;
  # Two independent ways in. VOLUME catches a fast harvest. COST catches the
  # slow one that melts the box on a handful of requests per address, which no
  # volume floor can ever see.
  my $why = '';
  $why = 'VOLUME' if scalar(@heavy) >= $k_min;
  if (!$why && $share >= $c_pct && $nip >= $c_ips && $mean >= $c_mean) {
    $why = 'COST';
    @heavy = keys %{$docs{$c}};
  }
  next unless $why;
  $id++;
  my ($host, $ua) = split /\x1f/, $c, 2;
  my $t = $tot{$c} || 1;
  printf "COHORT %d %d %d %d %d %d %s %s %s %d %d\n", $id, scalar(@heavy),
    int(100 * scalar(keys %{$uris{$c}}) / $t),
    int(100 * ($ok{$c}  || 0) / $t),
    int(100 * ($bad{$c} || 0) / $t),
    $t, _b64($ua), _b64($host), $why, $share, int($mean);
  for my $ip (@heavy) {
    my $d = $ipd{$c}{$ip} || 1;
    printf "IP %d %s %d %d %d %d\n", $id, $ip, $d,
      int(100 * scalar(keys %{$ipuri{$c}{$ip}}) / $d),
      scalar(keys %{$ipu{$ip}}),
      int(100 * $d / ($iptot{$ip} || $d));
  }
}
sub _b64 {
  my $x = shift;
  $x = '' unless defined $x;
  my $t = MIME::Base64::encode_base64($x, '');
  return $t eq '' ? '-' : $t;
}
_HRV_PERL_EOF

# One pass per _NGINX_HARVEST_INTERVAL, claimed by mtime on a FIXED path.
_harvest_due() {
  local _now="$1"
  local _last=0
  [[ -f "${_HRV_STAMP}" ]] && _last=$(stat -c %Y "${_HRV_STAMP}" 2> /dev/null)
  [[ "${_last}" =~ ^[0-9]+$ ]] || _last=0
  (( _now - _last < _NGINX_HARVEST_INTERVAL )) && return 1
  : > "${_HRV_STAMP}" 2> /dev/null || return 1
  return 0
}

_harvest_log() {
  echo "$1"
  echo "$(date 2> /dev/null) $1" >> "${_HRV_LOG}"
}

# Decode a base64 field for display only. Never used as a path or a pattern.
_harvest_show() {
  local _b="$1"
  [[ "${_b}" =~ ^[A-Za-z0-9+/=]+$ ]] || { echo "(unprintable)"; return; }
  printf '%s' "${_b}" | base64 -d 2> /dev/null | tr -cd '[:print:]' | cut -c1-160
}

### Published crawler ranges (guest-water.sh downloads them every six hours,
### one file per vendor, into a folder only root can write): the EXEMPT line
### says how many of a passed-over group's addresses the vendor whose name it
### gives publishes. With _NGINX_FLEET_SE_ACTION=BAN a group of which fewer
### than half are on a list under three days old is no longer passed over, and
### the guard-404 count takes a forged search engine; an address on the list
### is still skipped. Nothing here is ever read as an allow list.
_CRAWL_DIR="/var/lib/boa/crawler-ranges"
_CRAWL_MAX_AGE=604800
_CRAWL_BAN_AGE=259200
# What nginx_fleet.sh and nginx judge claims by: the three patterns in the
# installed zones file, the ranges fragment, whose IPv4 line names the engines
# armed on this server, and the addresses reverse DNS cleared.
_SE_ZONES="/etc/nginx/conf.d/limit-req-zones-boa.conf"
_SE_FRAG="/data/conf/nginx_fleet_se.conf"
_SE_RDNS="/var/xdrago/monitor/log/se.rdns"
# The user-triggered fetchers Google lists on its page, by the token each
# sends (read in December 2026):
# https://developers.google.com/crawling/docs/crawlers-fetchers/google-user-triggered-fetchers
_CRAWL_GSHARED="APIs-Google|Google-CWS|FeedFetcher-Google|Google-GeminiNotebook|Google-NotebookLM|Google-Agent|AppEngine-Google|Google-Apps-Script|Google-Cloud-Tasks|GoogleImageProxy|Google-Lens|GoogleMessages|Google-Pinpoint|GoogleProducer|Google-Read-Aloud|google-speakr|Google-Site-Verification|Google Web Preview|Chrome-Lighthouse"
_CRAWL_O4="(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])"
declare -A _CRV_STATE=() _CRV_NETS=() _CRV_AGE=()
_CRV_NOTE=""
_CRV_CLAIM=""
declare -A _SE_RE=() _SE_OK=()
_SE_READ=0
_SE_ARMED=""
_SE_ENG=""

# The vendor whose name a user agent gives, among those that publish ranges;
# nothing and non-zero when no vendor's list covers the name.
_crawl_vendor() {
  local _u="$1" _e
  for _e in \
    "openai=GPTBot|OAI-SearchBot|OAI-AdsBot|ChatGPT-User" \
    "anthropic=ClaudeBot|Claude-User|Claude-SearchBot|Claude-Web|anthropic-ai" \
    "perplexity=PerplexityBot|Perplexity-User" \
    "commoncrawl=CCBot" \
    "amazon=Amazonbot|Amzn-SearchBot|Amzn-User" \
    "mistral=MistralAI-User|MistralAI-Index" \
    "google=Googlebot|Google-|GoogleOther|Google Favicon|Mediapartners-Google|AdsBot-Google|Storebot-Google|FeedFetcher-Google" \
    "duckduckgo=DuckDuckBot|DuckAssistBot" \
    "bing=bingbot|adidxbot|MicrosoftPreview" \
    "apple=Applebot"; do
    if [[ "${_u}" =~ ${_e#*=} ]]; then
      echo "${_e%%=*}"
      return 0
    fi
  done
  return 1
}

# Reads one vendor's file once a run. It is used only when the folder belongs
# to the user running this and nobody else may write to it, and the file is
# there, under a week old and valid on every line; anything else leaves the
# vendor "unchecked", never read as an empty list.
_crawl_load() {
  local _v="$1" _f _st _m _now _line _a _p _o1 _o2 _o3 _o4 _ipi _mask _k
  [[ -n "${_CRV_STATE["${_v}"]:-}" ]] && return 0
  _CRV_STATE["${_v}"]="unchecked"
  _f="${_CRAWL_DIR}/${_v}.txt"
  [[ -d "${_CRAWL_DIR}" && ! -L "${_CRAWL_DIR}" ]] || return 0
  [[ -f "${_f}" && ! -L "${_f}" && -s "${_f}" ]] || return 0
  _st=$(stat -c '%u %a' "${_CRAWL_DIR}" 2> /dev/null)
  [[ "${_st}" =~ ^([0-9]+)\ ([0-7]+)$ ]] || return 0
  [[ "${BASH_REMATCH[1]}" = "${EUID}" ]] || return 0
  (( (8#${BASH_REMATCH[2]} & 8#022) == 0 )) || return 0
  _m=$(stat -c %Y "${_f}" 2> /dev/null)
  _now=$(date +%s 2> /dev/null)
  [[ "${_m}" =~ ^[0-9]+$ && "${_now}" =~ ^[0-9]+$ ]] || return 0
  (( _now - _m <= _CRAWL_MAX_AGE )) || return 0
  _CRV_AGE["${_v}"]=$(( _now - _m ))
  local -A _nets=()
  while IFS= read -r _line || [[ -n "${_line}" ]]; do
    _a="${_line%/*}"
    _p=""
    [[ "${_line}" == */* ]] && _p="${_line##*/}"
    if [[ "${_a}" == *:* ]]; then
      # IPv6 lines are checked, not kept: the detector groups IPv4 only.
      _validate_ip6 "${_a}" || return 0
      [[ -z "${_p}" ]] && continue
      [[ "${_p}" =~ ^(12[0-8]|1[01][0-9]|[1-9][0-9])$ ]] && (( _p >= 19 )) || return 0
      continue
    fi
    [[ "${_a}" =~ ^${_CRAWL_O4}\.${_CRAWL_O4}\.${_CRAWL_O4}\.${_CRAWL_O4}$ ]] || return 0
    _o1="${BASH_REMATCH[1]}"
    _o2="${BASH_REMATCH[2]}"
    _o3="${BASH_REMATCH[3]}"
    _o4="${BASH_REMATCH[4]}"
    [[ -z "${_p}" ]] && _p=32
    [[ "${_p}" =~ ^(3[0-2]|[12][0-9]|[89])$ ]] || return 0
    _ipi=$(( (_o1 << 24) + (_o2 << 16) + (_o3 << 8) + _o4 ))
    _mask=$(( (0xFFFFFFFF << (32 - _p)) & 0xFFFFFFFF ))
    _nets["${_o1}"]+="$(( _ipi & _mask )):${_mask} "
  done < "${_f}"
  for _k in "${!_nets[@]}"; do
    _CRV_NETS["${_v}|${_k}"]="${_nets["${_k}"]}"
  done
  _CRV_STATE["${_v}"]="ok"
}

# Sets _CRV_NOTE to the words the EXEMPT line adds: "37/40 in google list",
# with CLAIMED when fewer than half of the group's addresses are on it; "no
# list" when no vendor's list covers the name; "google list unchecked" when
# that list cannot be trusted today. Set, not printed: the cache of loaded
# lists must outlive the call.
# _crawl_in <vendor> <address as a number> <first octet>: on that list or not
_crawl_in() {
  local _e
  for _e in ${_CRV_NETS["${1}|${3}"]:-}; do
    (( (${2} & ${_e#*:}) == ${_e%%:*} )) && return 0
  done
  return 1
}
_crawl_note() {
  local _ua="$1" _recs="$2" _v _rec _o1 _o2 _o3 _o4 _ipi _net _n=0 _in=0 _sh=0 _gs=0 _lc=0
  local IFS=$' \t\n'
  if ! _v=$(_crawl_vendor "${_ua}"); then
    _CRV_NOTE="no list"
    return 0
  fi
  _crawl_load "${_v}"
  if [[ "${_CRV_STATE["${_v}"]}" != "ok" ]]; then
    _CRV_NOTE="${_v} list unchecked"
    return 0
  fi
  # Google's user-triggered fetchers can come from addresses its cloud lends
  # to its users; those confirm nothing and leave the count.
  if [[ "${_v}" == "google" && "${_ua}" =~ ${_CRAWL_GSHARED} ]]; then
    _crawl_load googleshared
    if [[ "${_CRV_STATE["googleshared"]}" != "ok" ]]; then
      _CRV_NOTE="google shared list unchecked"
      return 0
    fi
    _gs=1
  fi
  for _rec in ${_recs}; do
    IFS=. read -r _o1 _o2 _o3 _o4 <<< "${_rec%%:*}"
    [[ "${_o1}.${_o2}.${_o3}.${_o4}" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
    _ipi=$(( (10#${_o1} << 24) + (10#${_o2} << 16) + (10#${_o3} << 8) + 10#${_o4} ))
    # The probes the server runs on itself (loopback, and the documentation
    # addresses only its own tests send) never count against a vendor.
    _net=$(( _ipi >> 8 ))
    if (( (_ipi >> 24) == 127 || _net == (192 << 16 | 2) || _net == (198 << 16 | 51 << 8 | 100) || _net == (203 << 16 | 113) )); then
      _lc=$((_lc + 1))
      continue
    fi
    if _crawl_in "${_v}" "${_ipi}" "$((10#${_o1}))"; then
      _in=$((_in + 1))
    elif (( _gs )) && _crawl_in googleshared "${_ipi}" "$((10#${_o1}))"; then
      _sh=$((_sh + 1))
      continue
    fi
    _n=$((_n + 1))
  done
  _CRV_NOTE="${_in}/${_n} in ${_v} list"
  (( _sh )) && _CRV_NOTE="${_CRV_NOTE}, ${_sh} shared"
  (( _lc )) && _CRV_NOTE="${_CRV_NOTE}, ${_lc} local"
  (( _in * 2 < _n )) && _CRV_NOTE="${_CRV_NOTE} CLAIMED"
  return 0
}

# Read once a run, and only when a claim has to be judged: the zones file's
# claim patterns, the armed engines and the cleared addresses. All three
# patterns or none: with no map in the file, or one this shell cannot compile,
# nothing is a claim and every name exempts as before.
_se_read() {
  local _l _in=0 _re _t _exp _e _a _x _now
  (( _SE_READ )) && return 0
  _SE_READ=1
  [[ -r "${_SE_ZONES}" ]] || return 0
  while IFS= read -r _l; do
    if [[ "${_l}" == 'map $http_user_agent $boa_se_claim {' ]]; then
      _in=1
      continue
    fi
    (( _in )) || continue
    [[ "${_l}" == "}" ]] && break
    [[ "${_l}" =~ ^[[:space:]]+\"~\*(.+)\"[[:space:]]+([gba])\;$ ]] || continue
    _re="${BASH_REMATCH[1]}"
    _e="${BASH_REMATCH[2]}"
    [[ "probe" =~ ${_re} ]] 2> /dev/null
    (( $? > 1 )) && continue
    _SE_RE["${_e}"]="${_re}"
  done < "${_SE_ZONES}"
  if [[ -z "${_SE_RE["g"]:-}" || -z "${_SE_RE["b"]:-}" || -z "${_SE_RE["a"]:-}" ]]; then
    _SE_RE=()
    return 0
  fi
  if [[ -r "${_SE_FRAG}" ]]; then
    while IFS= read -r _l; do
      [[ "${_l}" =~ ^[[:space:]]*0\.0\.0\.0/0[[:space:]]+([gba]+)\;$ ]] || continue
      _SE_ARMED="${BASH_REMATCH[1]}"
      break
    done < "${_SE_FRAG}"
  fi
  if [[ -r "${_SE_RDNS}" && ! -L "${_SE_RDNS}" ]]; then
    _now=$(date +%s 2> /dev/null)
    [[ "${_now}" =~ ^[0-9]+$ ]] || _now=0
    while IFS='|' read -r _t _exp _e _a _x; do
      [[ "${_t}" == "V" && "${_exp}" =~ ^[0-9]{1,12}$ && "${_e}" =~ ^[gba]$ && -n "${_a}" ]] || continue
      (( 10#${_exp} > _now )) && _SE_OK["${_e}|${_a}"]=1
    done < "${_SE_RDNS}"
  fi
  return 0
}

# The engine a user agent claims to be, by nginx's own patterns, in _SE_ENG
# (google, bing, apple or nothing). They are lower case, as is the copy of
# the agent they are tried on; the first that matches wins, as in nginx.
_se_engine() {
  local _u="${1,,}"
  _se_read
  _SE_ENG=""
  [[ -n "${_SE_RE["g"]:-}" ]] || return 0
  if [[ "${_u}" =~ ${_SE_RE["g"]} ]]; then
    _SE_ENG="google"
  elif [[ "${_u}" =~ ${_SE_RE["b"]} ]]; then
    _SE_ENG="bing"
  elif [[ "${_u}" =~ ${_SE_RE["a"]} ]]; then
    _SE_ENG="apple"
  fi
  return 0
}

# Whether a vendor's list may be held against a claim: loaded whole and under
# three days old, and for a search engine armed by nginx_fleet.sh too, whose
# floors and shrink check a list must pass.
_crawl_fresh() {
  _crawl_load "${1}"
  [[ "${_CRV_STATE["${1}"]:-}" == "ok" ]] || return 1
  (( ${_CRV_AGE["${1}"]:-999999999} <= _CRAWL_BAN_AGE )) || return 1
  case "${1}" in
    google|bing|apple)
      (( _SE_BAN )) || return 0
      [[ "${_SE_ARMED}" == *"${1:0:1}"* ]] || return 1
      ;;
  esac
  return 0
}

# The vendor a user agent claims, where the claim can be checked today, in
# _CRV_CLAIM; nothing otherwise. Google, Bing and Apple only by nginx's
# patterns, so an agent that merely carries one of their names (Bing's ad
# crawler, a library that calls itself Google-something) keeps its exemption.
_crawl_claim() {
  local _v
  _CRV_CLAIM=""
  _v=$(_crawl_vendor "${1}") || return 1
  _se_engine "${1}"
  case "${_v}" in
    google|bing|apple) [[ "${_SE_ENG}" == "${_v}" ]] || return 1 ;;
    *) [[ -z "${_SE_ENG}" ]] || return 1 ;;
  esac
  _crawl_fresh "${_v}" || return 1
  _CRV_CLAIM="${_v}"
}

# True when an address is known to be the claimed vendor's: on its list, or
# cleared by reverse DNS.
_crawl_confirmed() {
  local _v="$1" _ip="$2" _o1 _o2 _o3 _o4 _ipi
  [[ "${_ip}" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
  _o1="${BASH_REMATCH[1]}"; _o2="${BASH_REMATCH[2]}"; _o3="${BASH_REMATCH[3]}"; _o4="${BASH_REMATCH[4]}"
  _ipi=$(( (10#${_o1} << 24) + (10#${_o2} << 16) + (10#${_o3} << 8) + 10#${_o4} ))
  local IFS=$' \t\n'
  _crawl_in "${_v}" "${_ipi}" "$((10#${_o1}))" && return 0
  # Reverse DNS clears addresses for these three alone, by a letter that
  # other vendors' names begin with too.
  [[ "${_v}" =~ ^(google|bing|apple)$ ]] || return 1
  [[ -n "${_SE_OK["${_v:0:1}|${_ip}"]:-}" ]]
}

# True when a request names Google's, Bing's or Apple's crawler from an
# address that is not that engine's, on a server that refuses such claims.
# Every doubt is no: an IPv6 address, one that cannot be a real client's own
# (shared and reserved space, the 240/4 Cloudflare gives IPv6 visitors), a
# list not fresh or not armed.
_se_forged() {
  local _ip="$1" _o1 _o2
  (( _SE_BAN )) || return 1
  [[ "${_ip}" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.[0-9]{1,3}\.[0-9]{1,3}$ ]] || return 1
  _o1=$((10#${BASH_REMATCH[1]})); _o2=$((10#${BASH_REMATCH[2]}))
  (( _o1 == 0 || _o1 == 10 || _o1 == 127 || _o1 >= 224 )) && return 1
  (( _o1 == 100 && _o2 >= 64 && _o2 <= 127 )) && return 1
  (( _o1 == 169 && _o2 == 254 || _o1 == 172 && _o2 >= 16 && _o2 <= 31 || _o1 == 192 && _o2 == 168 )) && return 1
  _se_engine "$2"
  [[ -n "${_SE_ENG}" ]] || return 1
  _crawl_fresh "${_SE_ENG}" || return 1
  _crawl_confirmed "${_SE_ENG}" "${_ip}" && return 1
  return 0
}

_handle_harvest_blocking() {
  (( _HRV_ON )) || return 0
  local _now
  _now=$(date +%s 2> /dev/null)
  [[ "${_now}" =~ ^[0-9]+$ ]] || return 0
  _harvest_due "${_now}" || return 0

  local _SAVE_IFS="${IFS}"
  local _kind _a _b _c _d _e _f _g _h _i _j _k
  local _lo=0 _hi=0 _span=0 _ncoh=0
  local -A _C_HV _C_UNIQ _C_OK _C_BAD _C_TOT _C_UA _C_HOST _C_IPS _C_WHY _C_SHARE _C_MEAN
  IFS=$' \t\n'
  while read -r _kind _a _b _c _d _e _f _g _h _i _j _k; do
    case "${_kind}" in
      SPAN)
        [[ "${_a}" =~ ^[0-9]+$ ]] && _lo="${_a}"
        [[ "${_b}" =~ ^[0-9]+$ ]] && _hi="${_b}"
        ;;
      COHORT)
        [[ "${_a}" =~ ^[0-9]+$ ]] || continue
        _C_HV["${_a}"]="${_b}"; _C_UNIQ["${_a}"]="${_c}"
        _C_OK["${_a}"]="${_d}";  _C_BAD["${_a}"]="${_e}"
        _C_TOT["${_a}"]="${_f}"; _C_UA["${_a}"]="${_g}"
        _C_HOST["${_a}"]="${_h}"
        case "${_i}" in VOLUME|COST) _C_WHY["${_a}"]="${_i}" ;; *) continue ;; esac
        [[ "${_j}" =~ ^[0-9]+$ ]] && _C_SHARE["${_a}"]="${_j}" || _C_SHARE["${_a}"]=0
        [[ "${_k}" =~ ^[0-9]+$ ]] && _C_MEAN["${_a}"]="${_k}" || _C_MEAN["${_a}"]=0
        (( _ncoh++ ))
        ;;
      IP)
        [[ "${_a}" =~ ^[0-9]+$ ]] || continue
        _validate_ip "${_b}" || continue
        _C_IPS["${_a}"]="${_C_IPS["${_a}"]:-}${_C_IPS["${_a}"]:+ }${_b}:${_c}:${_d}:${_e}:${_f}"
        ;;
    esac
  done < <(tail -n "${_NGINX_HARVEST_MAX_LINES}" "${_log_file}" 2> /dev/null \
    | perl -e "${_HRV_PL}" -- \
        "$(( _now - _NGINX_HARVEST_WINDOW ))" \
        "${_NGINX_HARVEST_IP_MIN_REQS}" \
        "${_NGINX_HARVEST_IP_THRESHOLD}" \
        "${_NGINX_HARVEST_COST_PCT}" \
        "${_NGINX_HARVEST_COST_IP_MIN}" \
        "${_NGINX_HARVEST_COST_MEAN}" 2> /dev/null)

  ### IFS deliberately stays $' \t\n' for the rest of this function: the
  ### script's global IFS has no space in it, and the per-cohort records below
  ### are space-joined, so restoring it here would collapse each cohort's whole
  ### IP list into a single word.
  ### Counted, not probed: ${#arr[@]} on a never-populated associative array
  ### is an unbound-variable error under set -u.
  if (( _ncoh == 0 )); then
    IFS="${_SAVE_IFS}"
    return 0
  fi
  _span=$(( _hi - _lo ))
  if (( _span < _NGINX_HARVEST_MIN_SPAN )); then
    _harvest_log "NOTE: harvest scan span ${_span}s below ${_NGINX_HARVEST_MIN_SPAN}s -- sample not representative, skipping"
    IFS="${_SAVE_IFS}"
    return 0
  fi

  local _id _ua _host _rec _ip _docs _uniq _uas _excl _wl _tot _elig _banned _clm
  for _id in "${!_C_HV[@]}"; do
    _clm=""
    _ua=$(_harvest_show "${_C_UA["${_id}"]}")
    _host=$(_harvest_show "${_C_HOST["${_id}"]}")
    (( _C_HV["${_id}"] > _NGINX_HARVEST_IP_MAX )) && continue
    (( _C_UNIQ["${_id}"] < _NGINX_HARVEST_UNIQ_PCT )) && continue
    if [[ "${_C_WHY["${_id}"]}" = "VOLUME" ]]; then
      (( _C_OK["${_id}"] < _NGINX_HARVEST_OK_PCT )) && continue
    else
      ### Cost path: re-check its own floors here too, so a malformed analyser
      ### line can never promote a cohort past them.
      (( _C_SHARE["${_id}"] < _NGINX_HARVEST_COST_PCT )) && continue
      (( _C_MEAN["${_id}"] < _NGINX_HARVEST_COST_MEAN )) && continue
      (( _C_HV["${_id}"] < _NGINX_HARVEST_COST_IP_MIN )) && continue
    fi
    (( _C_BAD["${_id}"] > _NGINX_HARVEST_BAD_PCT )) && continue
    if [[ -n "${_NGINX_HARVEST_UA_EXEMPT}" ]] \
      && [[ "${_ua}" =~ ${_NGINX_HARVEST_UA_EXEMPT} ]]; then
      ### Log the exemption: it outranks even BAN_NAMED, and a silent continue
      ### leaves the operator unable to tell "no cohort" from "exempted".
      ### The note after [N IPs] says how many of them the named vendor
      ### publishes. CLAIMED on a list that can be held against the name, the
      ### group goes on to the gates below where forged crawlers are refused
      ### (BAN), and is passed over with a word on it everywhere else.
      _crawl_note "${_ua}" "${_C_IPS["${_id}"]:-}"
      if [[ "${_CRV_NOTE}" == *" CLAIMED" ]] && _crawl_claim "${_ua}"; then
        if (( ! _SE_BAN )); then
          _harvest_log "EXEMPT ${_host} [${_C_HV["${_id}"]} IPs] ${_CRV_NOTE} ua=${_ua} (would not be exempt)"
          continue
        fi
        _clm="${_CRV_CLAIM}"
        _harvest_log "CLAIMED ${_host} [${_C_HV["${_id}"]} IPs] ${_CRV_NOTE} ua=${_ua}"
      else
        _harvest_log "EXEMPT ${_host} [${_C_HV["${_id}"]} IPs] ${_CRV_NOTE} ua=${_ua}"
        continue
      fi
    fi
    ### Collapsed realip: if much of the cohort is inside csf.allow we are
    ### looking at CDN edges, not clients. Skip the whole vhost. A search
    ### engine's own addresses are in csf.allow too and are no edges: they
    ### leave the count.
    _wl=0; _tot=0
    for _rec in ${_C_IPS["${_id}"]}; do
      _ip="${_rec%%:*}"
      if _is_whitelisted_ip "${_ip}"; then
        _is_crawler_allow "${_ip}" && continue
        (( _wl++ ))
      fi
      (( _tot++ ))
    done
    (( _tot )) || continue
    if (( 100 * _wl / _tot >= _NGINX_HARVEST_ALLOW_PCT )); then
      _harvest_log "REALIP-SUSPECT ${_host} [${_wl}/${_tot} cohort IPs whitelisted] ua=${_ua}"
      continue
    fi
    _harvest_log "=== HARVEST COHORT via ${_C_WHY["${_id}"]} [${_C_HV["${_id}"]} IPs | ${_C_TOT["${_id}"]} docs | uniq ${_C_UNIQ["${_id}"]}% | ok ${_C_OK["${_id}"]}% | bad ${_C_BAD["${_id}"]}% | cost ${_C_SHARE["${_id}"]}% | mean ${_C_MEAN["${_id}"]}s | span ${_span}s] ==="
    _harvest_log "=== host=${_host} ua=${_ua} action=${_NGINX_HARVEST_ACTION} ==="
    _banned=0
    for _rec in ${_C_IPS["${_id}"]}; do
      IFS=':' read -r _ip _docs _uniq _uas _excl <<< "${_rec}"
      _elig="yes"
      (( _uniq < _NGINX_HARVEST_UNIQ_PCT )) && _elig="uniq"
      (( _uas > _NGINX_HARVEST_IP_MAX_UAS )) && _elig="multi-ua"
      (( _excl < _NGINX_HARVEST_EXCL_PCT )) && _elig="shared-ip"
      [[ -n "${_BANNED_IPS["${_ip}"]:-}" ]] && _elig="already-banned"
      [[ -n "${_ALLOWED_IPS["${_ip}"]:-}" ]] && _elig="allowed"
      ### csf.allow is refreshed once a day, the lists every six hours: a real
      ### crawler can be on its vendor's list and not in csf.allow yet.
      [[ -n "${_clm}" ]] && _crawl_confirmed "${_clm}" "${_ip}" && _elig="listed"
      _is_whitelisted_ip "${_ip}" && _elig="whitelisted"
      _is_logged_in "${_ip}" > /dev/null 2>&1 && _elig="logged-in"
      [[ "${_ip}" = "${_MYIP}" ]] && _elig="local"
      if [[ "${_elig}" != "yes" ]]; then
        _harvest_log "SKIP ${_ip} docs=${_docs} uniq=${_uniq} uas=${_uas} excl=${_excl} gate=${_elig}"
        continue
      fi
      if [[ "${_NGINX_HARVEST_ACTION}" = "BAN" ]] \
        || { [[ "${_NGINX_HARVEST_ACTION}" = "BAN_NAMED" ]] \
             && [[ "${_ua}" =~ ${_NGINX_HARVEST_BAN_UA} ]]; }; then
        if (( _banned >= _NGINX_HARVEST_MAX_BANS )); then
          _harvest_log "CAP ${_ip} docs=${_docs} -- per-pass ban cap ${_NGINX_HARVEST_MAX_BANS} reached"
          continue
        fi
        _block_ip "${_ip}" "silent"
        (( _banned++ ))
        _harvest_log "BAN ${_ip} docs=${_docs} uniq=${_uniq} uas=${_uas} excl=${_excl}"
      else
        _harvest_log "WOULD-BAN ${_ip} docs=${_docs} uniq=${_uniq} uas=${_uas} excl=${_excl}"
      fi
    done
  done
  IFS="${_SAVE_IFS}"
}

# _track_path_flood IP PATH_KEY STATUS REQUEST_TIME
#
# Called for every non-ignored request line whose URI matches one of the
# watched path prefixes defined in _NGINX_PATH_FLOOD_WATCH.
#
# Tracks two response classes:
#   200 — request reached the backend (Solr/PHP-FPM) and consumed real resources.
#         Slow responses (request_time >= _NGINX_PATH_FLOOD_SLOW_SECS) are
#         counted separately so the flood report shows backend load generated.
#   444 — Nginx blocked the request before it touched the backend.
#         Passing them here populates aggregate path/IP counts so
#         _handle_path_flood_blocking can emit a flood report and block any
#         distributed IPs the per-IP counter threshold alone would miss.
#
# All work is done in-memory using associative arrays; no subshells spawned.
_track_path_flood() {
  local _IP="$1"
  local _PATH_KEY="$2"
  local _STATUS="$3"
  local _REQ_TIME="$4"

  # Accept confirmed-attack (444) and resource-consuming (200) responses only
  [[ "${_STATUS}" != "200" && "${_STATUS}" != "444" ]] && return

  # Skip private/localhost IPs (they cannot be blocked anyway)
  if [[ "${_IP}" =~ ^(10\.|127\.|169\.254\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.) ]]; then
    return
  fi
  # Skip already-banned IPs to avoid inflating counts needlessly
  if [[ -n "${_BANNED_IPS["${_IP}"]}" ]]; then
    return
  fi
  # Skip whitelisted IPs
  if [[ -n "${_ALLOWED_IPS["${_IP}"]}" ]] || _is_whitelisted_ip "${_IP}"; then
    return
  fi

  local _PATH_IP_KEY="${_PATH_KEY}:${_IP}"

  # Increment total request counter for this path prefix.
  # Avoid [[ -v assoc[key] ]] for compatibility with older Bash 4.x.
  (( _PATH_REQ_COUNT["${_PATH_KEY}"] += 1 ))

  # Track slow responses (request_time as whole-second integer comparison;
  # avoids bc/awk dependency by stripping the fractional part via parameter
  # expansion before the arithmetic test).
  local _REQ_INT="${_REQ_TIME%%.*}"
  if [[ "${_REQ_INT}" =~ ^[0-9]+$ ]] && (( _REQ_INT >= _NGINX_PATH_FLOOD_SLOW_SECS )); then
    (( _PATH_SLOW_COUNT["${_PATH_KEY}"] += 1 ))
  fi

  # Increment per-(path,IP) request counter.
  (( _PATH_IP_REQS["${_PATH_IP_KEY}"] += 1 ))

  # Count 200 responses per IP separately — only 200s warrant csf -td since
  # 444 responses are already free-blocked by Nginx's own map rules.
  if [[ "${_STATUS}" == "200" ]]; then
    (( _PATH_IP_200_REQS["${_PATH_IP_KEY}"] += 1 ))
  fi

  # Track distinct IPs per path prefix (sentinel pattern identical to _track_ua_ip)
  if [[ -z "${_PATH_IP_SET["${_PATH_IP_KEY}"]}" ]]; then
    _PATH_IP_SET["${_PATH_IP_KEY}"]=1
    (( _PATH_IP_COUNT["${_PATH_KEY}"] += 1 ))
    # Append IP to the space-separated list for this path prefix
    _PATH_IP_LIST["${_PATH_KEY}"]="${_PATH_IP_LIST["${_PATH_KEY}"]:-}${_PATH_IP_LIST["${_PATH_KEY}"]:+ }${_IP}"
  fi
}

# _handle_path_flood_blocking
#
# Iterates over all tracked path prefixes. When a prefix meets either the
# distinct-IP threshold OR the total-request threshold, it is declared a
# search-amplification flood and every contributing IP (that sent at least
# _NGINX_PATH_FLOOD_IP_MIN_REQS requests with that path) is blocked.
#
# Using OR (not AND) here is deliberate: a single path receiving 15+ real
# backend hits from 10+ IPs within one scan window is already anomalous
# regardless of which threshold is crossed first. Tune thresholds higher on
# genuinely high-traffic search pages.
#
# Runs after _handle_ddos_blocking so _BANNED_IPS is already fully populated
# and double-blocking IPs already caught by earlier passes is avoided.
_handle_path_flood_blocking() {
  local _PREFIX _IP _ip_count _req_count _slow_count _ip_reqs _PATH_IP_KEY

  for _PREFIX in "${!_PATH_REQ_COUNT[@]}"; do
    _ip_count="${_PATH_IP_COUNT["${_PREFIX}"]:-0}"
    _req_count="${_PATH_REQ_COUNT["${_PREFIX}"]:-0}"
    _slow_count="${_PATH_SLOW_COUNT["${_PREFIX}"]:-0}"

    # Skip if neither threshold is met
    if (( _ip_count < _NGINX_PATH_FLOOD_IP_THRESHOLD && _req_count < _NGINX_PATH_FLOOD_REQ_THRESHOLD )); then
      continue
    fi

    _verbose_log "Path flood [${_ip_count} IPs / ${_req_count} reqs / ${_slow_count} slow]: ${_PREFIX}" "_handle_path_flood_blocking"
    echo "=== PATH FLOOD DETECTED [${_ip_count} distinct IPs | ${_req_count} total reqs | ${_slow_count} slow 200s] ==="
    echo "=== Path prefix: ${_PREFIX} ==="

    # Walk the IP list for this path prefix and block qualifying IPs.
    # Global IFS is newline+tab, so force space splitting for this list.
    local _SAVE_IFS="${IFS}"
    IFS=' '
    for _IP in ${_PATH_IP_LIST["${_PREFIX}"]}; do
      IFS="${_SAVE_IFS}"
      _PATH_IP_KEY="${_PREFIX}:${_IP}"
      # Gate on backend-reaching 200s only (_PATH_IP_200_REQS): an IP that
      # received only 444s is already free-blocked by Nginx's map at zero
      # backend cost, so csf -td'ing it is redundant and would only bloat
      # web.log during distributed floods. The flood is still detected and
      # reported in aggregate above (200 and 444 both count toward that).
      _ip_reqs="${_PATH_IP_200_REQS["${_PATH_IP_KEY}"]:-0}"

      if (( _ip_reqs < _NGINX_PATH_FLOOD_IP_MIN_REQS )); then
        continue
      fi

      # Skip already-banned, whitelisted, and logged-in IPs
      if [[ -n "${_BANNED_IPS["${_IP}"]}" ]]; then
        echo "===[${_ip_reqs}req] Path-flood IP ${_IP} already banned -- skipping ==="
        continue
      fi
      if [[ -n "${_ALLOWED_IPS["${_IP}"]}" ]] || _is_whitelisted_ip "${_IP}"; then
        echo "===[${_ip_reqs}req] Path-flood IP ${_IP} is whitelisted -- skipping ==="
        continue
      fi
      if _is_logged_in "${_IP}"; then
        echo "===[${_ip_reqs}req] Path-flood IP ${_IP} is logged-in session -- skipping ==="
        continue
      fi
      if [[ "${_IP}" == "${_MYIP}" ]]; then
        echo "===[${_ip_reqs}req] Path-flood IP ${_IP} is local server IP -- skipping ==="
        continue
      fi

      _sumar="${_ip_reqs}"
      _block_ip "${_IP}" "silent"
    done
    IFS="${_SAVE_IFS}"
  done
}

# ==============================
# Load Banned / Allowed IPs
# ==============================

# Load banned IPs from web.log into associative array (cache already blocked IPs)
_WEB_LOG="/var/xdrago/monitor/log/web.log"
if [[ -e "${_WEB_LOG}" ]]; then
  while IFS= read -r _line; do
    _ip="${_line%% *}"               # extract IP (before first space or comment)
    _ip="${_ip//[^0-9.]/}"           # clean any non-numeric characters from IP
    if [[ -n "${_ip}" ]]; then
      _BANNED_IPS["${_ip}"]=1
    fi
  done < "${_WEB_LOG}"
fi

# Load currently-active IPv6 web bans from the nginx-native store so an already
# banned v6 client is not re-scored and re-appended each run (which would spam the
# archive + bloat the store between mirror passes). Format `<ip6>|<expiry-epoch>`;
# only still-valid (future-expiry) entries are treated as banned. Expired ones are
# pruned by nginx_deny6.sh, not here (this loop only reads).
if (( _V6_ON )) && [[ -e "${_WEB6_STORE}" ]]; then
  _v6_now="$(date +%s)"
  while IFS='|' read -r _v6_ip _v6_exp; do
    [[ "${_v6_ip}" == *:* ]] || continue
    [[ "${_v6_exp}" =~ ^[0-9]+$ ]] || continue
    (( _v6_exp > _v6_now )) && _BANNED_IPS["${_v6_ip}"]=1
  done < "${_WEB6_STORE}"
fi

# Load allowed local IPs into associative array (IPs that should not be blocked)
_LOCAL_IP_LIST="/root/.local.IP.list"
if [[ -e "${_LOCAL_IP_LIST}" ]]; then
  while IFS= read -r _line; do
    _ip="${_line%% *}"
    _ip="${_ip//[^0-9.]/}"
    if [[ -n "${_ip}" ]]; then
      _ALLOWED_IPS["${_ip}"]=1
    fi
  done < "${_LOCAL_IP_LIST}"
fi

# Load the CSF allow list into memory — the single source of truth for all
# provider ranges, maintained daily by guest-water.sh (Cloudflare, Googlebot,
# Google's special-case crawlers, Bingbot, Pingdom, UptimeRobot, BugBug,
# Imperva, Sucuri, Auth0, Site24x7, local addresses, ...).
#
# The previous loader only matched exact hosts (s=A.B.C.D), so every provider
# whitelisted as a CIDR (Cloudflare, Googlebot, Bingbot, Imperva, Sucuri, ...)
# was silently ignored: the regex captured the network address from s=A.B.C.D/N
# and filed it as a host key that no real edge IP ever matched. Only Pingdom
# (whitelisted as individual hosts) was actually protected.
#
# This loader separates exact hosts (O(1) assoc lookup) from CIDRs (precomputed
# integer network+mask, bucketed by first octet so _is_whitelisted_ip can do a
# fork-free containment test with a single array lookup as the common-case
# early exit). A plain first-field entry (A.B.C.D or A.B.C.D/N, csf's full
# allow for every port and direction, the form operators write by hand) is
# trusted too, as guest-fire's ban step trusts it. Destination-only rules
# (DNS/DHCP use d=<ip>, not s=) stay out: they name a server this box calls.
declare -A _CSF_ALLOW_IPS            # exact host -> 1, or 2: a crawler's only
declare -A _CSF_ALLOW_SEEN           # address/bits already parsed, and as what
declare -A _CSF_ALLOW_CIDR_OCTET1    # first octet -> its ranges' places below
_CIDR_NET=()                         # masked network as 32-bit int  (indexed)
_CIDR_MASK=()                        # 32-bit subnet mask             (indexed)
_CIDR_O1=()                          # first octet, parallel to above (indexed)
_CIDR_BOT=()                         # 1: a crawler's only, else 0    (indexed)
_CSF_ALLOW_FILE="/etc/csf/csf.allow"
_CSF_ALLOW_CACHE="/var/xdrago/monitor/log/csf.allow.parsed"
# A plain entry is the line's first field (csf strips leading whitespace) and
# ends at whitespace or the line's end (the comment is cut off before the match).
_CSF_PLAIN_RE='^[[:space:]]*([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)(/([0-9]+))?([[:space:]]|$)'
# The comment guest-water.sh ends a search engine's lines with. An address
# listed without it as well is not a crawler's only.
_CSF_BOT_RE='#[[:space:]]*(googlebot|googlespecial|microsoft) ips[[:space:]]*$'
if [[ -f "${_CSF_ALLOW_FILE}" ]]; then
  # The parsed tables are kept as data, keyed by the list's checksum and
  # length, so a pass re-parses the list only after it changed (a restore of
  # an older copy included). The tag names this parser: bump it whenever the
  # parsing below changes.
  _CSF_ALLOW_KEY="v2 $(cksum 2>/dev/null < "${_CSF_ALLOW_FILE}")"
  _CSF_ALLOW_HIT=0
  if [[ -f "${_CSF_ALLOW_CACHE}" && ! -L "${_CSF_ALLOW_CACHE}" ]] \
    && IFS= read -r _aline < "${_CSF_ALLOW_CACHE}" \
    && [[ "${_aline}" == "# ${_CSF_ALLOW_KEY}" ]]; then
    _ca_rows=0
    _ca_end=""
    # Only digits and dots are taken: the numbers reach (( )) later, where a
    # subscript in a value would run as a command. Fields split on the space
    # the writer puts there, not on the script's IFS.
    while IFS=' ' read -r _ca_t _ca_x _ca_y _ca_z _ca_w; do
      case "${_ca_t}" in
        I) [[ -n "${_ca_x}" && "${_ca_x}" != *[!0-9.]* && "${_ca_y}" == [12] ]] || continue
           _CSF_ALLOW_IPS["${_ca_x}"]="${_ca_y}"
           _ca_rows=$(( _ca_rows + 1 )) ;;
        C) [[ -n "${_ca_x}" && -n "${_ca_y}" && -n "${_ca_z}" \
              && "${_ca_x}${_ca_y}${_ca_z}" != *[!0-9]* && "${_ca_w}" == [01] ]] || continue
           _CSF_ALLOW_CIDR_OCTET1["${_ca_z}"]+="${#_CIDR_NET[@]}"$'\n'
           _CIDR_NET+=( "${_ca_x}" ); _CIDR_MASK+=( "${_ca_y}" ); _CIDR_O1+=( "${_ca_z}" )
           _CIDR_BOT+=( "${_ca_w}" )
           _ca_rows=$(( _ca_rows + 1 )) ;;
        "#") [[ "${_ca_x}" == "end" ]] && _ca_end="${_ca_y}" ;;
      esac
    done < "${_CSF_ALLOW_CACHE}"
    if [[ "${_ca_end}" == "${_ca_rows}" ]]; then
      _CSF_ALLOW_HIT=1
    else
      # A cache cut short, or with a row that is not plain numbers, would drop
      # allowed addresses: parse the list afresh instead of trusting part of it.
      _CSF_ALLOW_IPS=(); _CSF_ALLOW_CIDR_OCTET1=()
      _CIDR_NET=(); _CIDR_MASK=(); _CIDR_O1=(); _CIDR_BOT=()
    fi
  fi
  if (( ! _CSF_ALLOW_HIT )); then
    # The last line counts even without a trailing newline, as csf reads it.
    while IFS= read -r _aline || [[ -n "${_aline}" ]]; do
      # Skip full-line comments; an address named only in a comment is not an
      # allow.
      [[ "${_aline}" =~ ^[[:space:]]*# ]] && continue
      _abot=0
      [[ "${_aline}" =~ ${_CSF_BOT_RE} ]] && _abot=1
      _aline="${_aline%%#*}"
      # Match any s=A.B.C.D or s=A.B.C.D/N (port/direction-agnostic), else a
      # plain first-field A.B.C.D or A.B.C.D/N.
      [[ "${_aline}" =~ s=([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)(/([0-9]+))? ]] \
        || [[ "${_aline}" =~ ${_CSF_PLAIN_RE} ]] || continue
      _addr="${BASH_REMATCH[1]}"
      _bits="${BASH_REMATCH[3]}"
      # A provider entry repeats once per web port: parse each address once,
      # but for the word that it is not a crawler's only.
      _aseen="${_CSF_ALLOW_SEEN["${_addr}/${_bits}"]:-}"
      if [[ -n "${_aseen}" ]]; then
        if (( ! _abot )); then
          case "${_aseen}" in
            host) _CSF_ALLOW_IPS["${_addr}"]=1 ;;
            cidr*) _CIDR_BOT[${_aseen#cidr}]=0 ;;
          esac
        fi
        continue
      fi
      _CSF_ALLOW_SEEN["${_addr}/${_bits}"]="none"
      # Split by expansion, not a here-string: the regex leaves exactly four
      # digit groups, and a here-string costs a pipe read byte by byte.
      _a="${_addr%%.*}"; _d="${_addr##*.}"; _b="${_addr#*.}"; _c="${_b#*.}"
      _b="${_b%%.*}"; _c="${_c%%.*}"
      # Skip malformed octets
      (( _a<=255 && _b<=255 && _c<=255 && _d<=255 )) || continue
      if [[ -z "${_bits}" || "${_bits}" == "32" ]]; then
        # Bare host or explicit /32 — exact lookup is sufficient
        _CSF_ALLOW_SEEN["${_addr}/${_bits}"]="host"
        if (( _abot )); then
          _CSF_ALLOW_IPS["${_addr}"]="${_CSF_ALLOW_IPS["${_addr}"]:-2}"
        else
          _CSF_ALLOW_IPS["${_addr}"]=1
        fi
      else
        # CIDR — precompute masked network int and mask once at load time so
        # _is_whitelisted_ip never needs subshells or external tools at runtime
        (( _bits < 1 || _bits > 31 )) && continue
        _ni=$(( (_a<<24)+(_b<<16)+(_c<<8)+_d ))
        _mk=$(( (0xFFFFFFFF << (32 - _bits)) & 0xFFFFFFFF ))
        _CIDR_NET+=( $(( _ni & _mk )) )
        _CIDR_MASK+=( "${_mk}" )
        _CIDR_O1+=( "${_a}" )
        _CIDR_BOT+=( "${_abot}" )
        _CSF_ALLOW_SEEN["${_addr}/${_bits}"]="cidr$(( ${#_CIDR_NET[@]} - 1 ))"
        _CSF_ALLOW_CIDR_OCTET1["${_a}"]+="$(( ${#_CIDR_NET[@]} - 1 ))"$'\n'
      fi
    done < "${_CSF_ALLOW_FILE}"
    # Kept only when the list still has the key it was read under:
    # guest-water rebuilds it in steps (a sed -i, then one append per
    # address), and tables parsed from one state filed under another's key
    # would be served whenever that other state comes back.
    if [[ "${_CSF_ALLOW_KEY}" == "v2 "[0-9]*" "[0-9]* ]] \
      && [[ "v2 $(cksum 2>/dev/null < "${_CSF_ALLOW_FILE}")" == "${_CSF_ALLOW_KEY}" ]]; then
      # Mode 0600, like the list it is parsed from; replaced whole by a rename.
      # One fixed temp name: the lock keeps one scorer at a time, and a run
      # stopped mid-write leaves nothing the next one does not overwrite.
      ( umask 077
        {
          printf '# %s\n' "${_CSF_ALLOW_KEY}"
          for _addr in "${!_CSF_ALLOW_IPS[@]}"; do printf 'I %s %s\n' "${_addr}" "${_CSF_ALLOW_IPS["${_addr}"]}"; done
          for _ca_i in "${!_CIDR_NET[@]}"; do
            printf 'C %s %s %s %s\n' "${_CIDR_NET[_ca_i]}" "${_CIDR_MASK[_ca_i]}" "${_CIDR_O1[_ca_i]}" "${_CIDR_BOT[_ca_i]}"
          done
          printf '# end %s\n' "$(( ${#_CSF_ALLOW_IPS[@]} + ${#_CIDR_NET[@]} ))"
        } > "${_CSF_ALLOW_CACHE}.new" ) 2>/dev/null \
        && mv -f "${_CSF_ALLOW_CACHE}.new" "${_CSF_ALLOW_CACHE}" 2>/dev/null \
        || rm -f "${_CSF_ALLOW_CACHE}.new" 2>/dev/null
    fi
  fi
fi

# Load the nginx-native IPv6 allow store — the v6 counterpart of the csf.allow
# loader above, closing the gap where a legitimate IPv6 crawler tripping the
# scoring thresholds had no whitelist to save it. guest-water.sh maintains the
# store daily from the published Googlebot / Google special-case crawler /
# Bingbot ipv6Prefix ranges; untagged manual entries survive its refresh.
# Each `<ip6>[/bits]` entry is strictly
# validated (comment-stripped, bits 1-128, _validate_ip6 grammar) and
# pre-expanded to "8 hextets + bits" so _is_whitelisted_ip6 runs on pure
# integer arithmetic; a malformed line is skipped, never fatal. Gated on
# _V6_ON: with the v6 arm opted out no IPv6 client is ever scored, so there is
# nothing to whitelist and behaviour stays byte-identical to v4-only.
_V6_ALLOW=()
declare -A _V6_WL_CACHE
_WEB6_ALLOW_CACHE="/var/xdrago/monitor/log/web6.allow.parsed"
if (( _V6_ON )) && [[ -f "${_WEB6_ALLOW}" ]]; then
  # Parsing the store cost a pass most of its CPU (the address grammar and the
  # expansion run per entry, some hundreds of them, and the guard starts ten
  # passes a minute), so the expanded entries are kept as data like the
  # csf.allow tables above: keyed by the store's checksum and length, read
  # back only when whole. The tag names this parser: bump it whenever the
  # parsing below changes.
  _WEB6_ALLOW_KEY="v1 $(cksum 2>/dev/null < "${_WEB6_ALLOW}")"
  _w6_hit=0
  if [[ -f "${_WEB6_ALLOW_CACHE}" && ! -L "${_WEB6_ALLOW_CACHE}" ]] \
    && IFS= read -r _aline < "${_WEB6_ALLOW_CACHE}" \
    && [[ "${_aline}" == "# ${_WEB6_ALLOW_KEY}" ]]; then
    _w6_rows=0
    _w6_end=""
    # Eight hextets and the prefix length, plain digits only: they reach (( ))
    # in _is_whitelisted_ip6, where a subscript in a value would run as a
    # command.
    while IFS=' ' read -r _w6_t _w6_1 _w6_2 _w6_3 _w6_4 _w6_5 _w6_6 _w6_7 _w6_8 _w6_b _w6_x; do
      case "${_w6_t}" in
        A) [[ -n "${_w6_1}" && -n "${_w6_2}" && -n "${_w6_3}" && -n "${_w6_4}" \
              && -n "${_w6_5}" && -n "${_w6_6}" && -n "${_w6_7}" && -n "${_w6_8}" \
              && -n "${_w6_b}" && -z "${_w6_x}" \
              && "${_w6_1}${_w6_2}${_w6_3}${_w6_4}${_w6_5}${_w6_6}${_w6_7}${_w6_8}${_w6_b}" != *[!0-9]* ]] \
             || continue
           _V6_ALLOW+=( "${_w6_1} ${_w6_2} ${_w6_3} ${_w6_4} ${_w6_5} ${_w6_6} ${_w6_7} ${_w6_8} ${_w6_b}" )
           _w6_rows=$(( _w6_rows + 1 )) ;;
        "#") [[ "${_w6_1}" == "end" ]] && _w6_end="${_w6_2}" ;;
      esac
    done < "${_WEB6_ALLOW_CACHE}"
    if [[ "${_w6_end}" == "${_w6_rows}" ]]; then
      _w6_hit=1
    else
      # Cut short or with a row that is not plain numbers: an allowed crawler
      # range could be missing, so parse the store afresh.
      _V6_ALLOW=()
    fi
  fi
  if (( ! _w6_hit )); then
    while IFS= read -r _aline; do
      _entry="${_aline%%#*}"
      _entry="${_entry//[[:space:]]/}"
      [[ -n "${_entry}" ]] || continue
      _addr6="${_entry%%/*}"
      _bits6=128
      if [[ "${_entry}" == */* ]]; then
        _bits6="${_entry##*/}"
        [[ "${_bits6}" =~ ^[0-9]+$ ]] || continue
        (( _bits6 >= 1 && _bits6 <= 128 )) || continue
      fi
      _validate_ip6 "${_addr6}" || continue
      _expand_ip6 "${_addr6}" || continue
      _V6_ALLOW+=( "${_V6_HEX[0]} ${_V6_HEX[1]} ${_V6_HEX[2]} ${_V6_HEX[3]} ${_V6_HEX[4]} ${_V6_HEX[5]} ${_V6_HEX[6]} ${_V6_HEX[7]} ${_bits6}" )
    done < "${_WEB6_ALLOW}"
    # Kept only when the store still has the key it was read under:
    # guest-water rewrites it while a pass may be reading it.
    if [[ "${_WEB6_ALLOW_KEY}" == "v1 "[0-9]*" "[0-9]* ]] \
      && [[ "v1 $(cksum 2>/dev/null < "${_WEB6_ALLOW}")" == "${_WEB6_ALLOW_KEY}" ]]; then
      # Replaced whole by a rename; the lock keeps one scorer at a time.
      ( umask 077
        {
          printf '# %s\n' "${_WEB6_ALLOW_KEY}"
          for _w6_r in "${_V6_ALLOW[@]}"; do printf 'A %s\n' "${_w6_r}"; done
          printf '# end %s\n' "${#_V6_ALLOW[@]}"
        } > "${_WEB6_ALLOW_CACHE}.new" ) 2>/dev/null \
        && mv -f "${_WEB6_ALLOW_CACHE}.new" "${_WEB6_ALLOW_CACHE}" 2>/dev/null \
        || rm -f "${_WEB6_ALLOW_CACHE}.new" 2>/dev/null
    fi
  fi
fi

# ==============================
# Load Logged-In IPs
# ==============================

_get_ssh_ips() {
  # The addresses of the logged-in SSH sessions, as ip_access.sh reads them.
  # A bare connection to sshd (a scanner, a login still being refused) is no
  # session: counted, anyone could shield a flood from its ban by holding one
  # open. sshd titles a session's processes `<user>@<tty>` (`sshd:
  # root@pts/0`, `sshd-session: root@notty`) or, once its login succeeded,
  # `<user> [postauth]` (before OpenSSH 10.5 a login with no shell or command
  # yet, a tunnel, is `<user>` alone); a connection before its login shows
  # `[accepted]`, `[net]`, `[preauth]`, `<user> [priv]`, `unknown [priv]` or
  # `sshd-auth: ...`. The sockets
  # those session processes hold, by inode, are the established connections
  # that count: only their descriptors are read, never every process's as
  # `ss -p` would (this runs every few seconds). Where ss or pgrep is
  # missing or fails, or ss gives a connection no inode, the peer counts, as
  # every established peer did before. Same port resolution ip_access.sh
  # uses: sshd may serve a custom _SSH_PORT, and the declared cnf value is
  # not always the effective one (hosted boxes and a failed sshd -t
  # validation force 22). Match the union of 22, the cnf value (inline
  # comments stripped, never sourced) and every port the live sshd config
  # serves, so the logged-in shield can never go dark on a default-port box.
  # The caller's IFS is not this function's: scan_nginx.sh splits on
  # newlines and tabs alone, which would leave every ss line unsplit.
  local IFS=$' \t\n'
  local _p _ports="22" _cnf_port _sshd_ports
  _cnf_port=$(sed -n 's/^_SSH_PORT=//p' /root/.barracuda.cnf 2>/dev/null \
    | tail -n 1 | sed 's/[[:space:]]*#.*$//' | tr -d '" ')
  # The keyword's case varies by build (OpenSSH 10.5 prints "Port 22").
  _sshd_ports=$(/usr/sbin/sshd -T 2>/dev/null | awk 'tolower($1) == "port" {print $2}')
  for _p in ${_cnf_port} ${_sshd_ports}; do
    if [[ "${_p}" =~ ^[0-9]+$ ]] && [[ ! " ${_ports} " =~ " ${_p} " ]]; then
      _ports="${_ports} ${_p}"
    fi
  done
  local _f="" _out="" _line _peer _ino _x _pid _pids _rpids _rc _rrc
  local _re='^sshd(-session)?: [^][:space:]@[]+(@|[[:space:]]*$| \[postauth\])'
  local -a _fds=() _rfds=()
  local -A _held=() _rheld=()
  for _p in ${_ports}; do
    _f="${_f:+${_f} or }sport = :${_p}"
  done
  if command -v ss > /dev/null 2>&1 && command -v pgrep > /dev/null 2>&1 \
    && _out=$(unset COLUMNS; ss -tneH state established "( ${_f} )" 2>/dev/null); then
    [[ -n "${_out}" ]] || return 0
    # A session's process runs as its user before OpenSSH 10.5, so the
    # titles are read whoever owns them; any account can title its own
    # process so, and hold a socket on a port sshd does not serve (a cnf
    # port sshd has not taken up yet). A connection counts only when root's
    # own sshd, the session's privileged monitor, holds its socket too.
    # owner-any: every user's sessions, told by the sockets root's sshd holds
    _pids=$(pgrep -f "${_re}" 2>/dev/null)
    _rc=$?
    _rpids=$(pgrep -u 0 -U 0 -f '^sshd(-session)?: ' 2>/dev/null)
    _rrc=$?
    if (( _rc <= 1 && _rrc <= 1 )); then
      for _pid in ${_pids}; do
        _fds+=("/proc/${_pid}/fd")
      done
      for _pid in ${_rpids}; do
        _rfds+=("/proc/${_pid}/fd")
      done
      if (( ${#_fds[@]} > 0 && ${#_rfds[@]} > 0 )); then
        while IFS= read -r _x; do
          _x="${_x#socket:[}"
          _x="${_x%]}"
          [[ "${_x}" =~ ^[0-9]+$ ]] && _held["${_x}"]=1
        done < <(find "${_fds[@]}" -lname 'socket:*' -printf '%l\n' 2>/dev/null)
        while IFS= read -r _x; do
          _x="${_x#socket:[}"
          _x="${_x%]}"
          [[ "${_x}" =~ ^[0-9]+$ ]] && _rheld["${_x}"]=1
        done < <(find "${_rfds[@]}" -lname 'socket:*' -printf '%l\n' 2>/dev/null)
      fi
      while IFS= read -r _line; do
        read -r _ _ _ _peer _ <<< "${_line}"
        _peer="${_peer%:*}"
        _peer="${_peer#[}"
        _peer="${_peer%]}"
        [[ "${_peer}" =~ ^::ffff:[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] && _peer="${_peer#::ffff:}"
        [[ -n "${_peer}" ]] || continue
        # A loopback peer counts for nothing: any account can open one, the
        # lists always allow 127.0.0.1 and ::1, and the abuse guard scores
        # only public addresses.
        case "${_peer}" in
          127.*|::1|::ffff:127.*) continue ;;
        esac
        # ino:0 is a connection sshd has not accepted yet, no session; a
        # line with no inode at all cannot be told, so it counts.
        if [[ "${_line}" =~ [[:space:]]ino:([0-9]+) ]]; then
          _ino="${BASH_REMATCH[1]}"
          [[ "${_ino}" != 0 && -n "${_held[${_ino}]:-}" && -n "${_rheld[${_ino}]:-}" ]] \
            || continue
        fi
        echo "${_peer}"
      done <<< "${_out}" | sort -u
      return 0
    fi
  fi
  netstat -tn | awk -v p=":(${_ports// /|})$" '$4 ~ p && $6 == "ESTABLISHED" { split($5, a, ":"); if (a[1] !~ /^127\./) print a[1] }' | sort | uniq
}

if command -v ss &>/dev/null || command -v netstat &>/dev/null; then
  while IFS= read -r _logged_ip; do
    if _validate_ip "${_logged_ip}"; then
      _LOGGED_IN_IPS["${_logged_ip}"]=1
    fi
  done < <(_get_ssh_ips)
fi

# ==============================
# Pre-process Path-Flood Watch Patterns
# ==============================

# Split _NGINX_PATH_FLOOD_WATCH on '|' once before the main loop to avoid
# repeated string manipulation inside the hot path. The resulting array is
# used during per-line path matching below.
_WATCH_PATTERNS=()
if [[ -n "${_NGINX_PATH_FLOOD_WATCH:-}" ]]; then
  _SAVE_IFS="${IFS}"
  IFS='|' read -ra _WATCH_PATTERNS <<< "${_NGINX_PATH_FLOOD_WATCH}"
  IFS="${_SAVE_IFS}"
fi

# ==============================
# Tier-B: distributed i18n-flood detector + FPM saturation trigger
# ==============================

# Gate the per-line tracking on a single flag and pre-build the line regex once,
# so the hot loop pays nothing when the detector is disabled.  The regex pulls
# the vhost, request path and status from one match (field 1 is the realip
# $remote_addr, field 2 the vhost, then [time] "METHOD path ..." status).
_I18N_ON=0
[[ "${_NGINX_I18N_FLOOD_DETECT}" == "YES" ]] && _I18N_ON=1
_I18N_LINE_RE='^"[^"]*" ([^ ]+) \[[^]]*\] "[A-Z]+ ([^ ]+) [^"]*" ([0-9]{3}) '
_I18N_DIR="/var/xdrago/monitor/log/i18n_flood"
_I18N_LOG="/var/xdrago/monitor/log/i18n_flood.log"

# Gate the HTTP/1.0 auth-spam tracker on a single flag so the hot loop pays
# nothing when the (on-by-default) detector is opted out. State persists the
# cross-run sliding window, like the i18n window.state above.
_H10_ON=0
[[ "${_NGINX_HTTP10_AUTH_DETECT}" == "YES" ]] && _H10_ON=1
_H10_STATE="/var/xdrago/monitor/log/http10_auth.window"

# Gate the guard-404 scraped-interactive-path tracker the same way. State
# persists the cross-run sliding window; the stamp rate-limits campaign alerts.
_G404_ON=0
[[ "${_NGINX_GUARD404_DETECT}" == "YES" ]] && _G404_ON=1
_G404_STATE="/var/xdrago/monitor/log/guard404.window"
_G404_CAMP_STAMP="/var/xdrago/monitor/log/.guard404.campaign.stamp"

# Gate the UA-burst scanner-fleet tracker on a single flag so the hot loop pays
# nothing when the (on-by-default) detector is opted out.
_UAB_ON=0
[[ "${_NGINX_UA_BURST_DETECT}" == "YES" ]] && _UAB_ON=1

# Per-line tally for the windowed detector.  $1 vhost, $2 status, $3 request_time.
_track_i18n_flood() {
  local _h="$1" _st="$2" _ut="$3" _uti
  [[ -n "${_h}" ]] || return 0
  _I18N_REQ["${_h}"]=$(( ${_I18N_REQ["${_h}"]:-0} + 1 ))
  _uti="${_ut%%.*}"
  [[ "${_uti}" =~ ^[0-9]+$ ]] || _uti=0
  if (( _uti >= _NGINX_I18N_FLOOD_SLOW_SECS )); then
    _I18N_SLOW["${_h}"]=$(( ${_I18N_SLOW["${_h}"]:-0} + 1 ))
  fi
  case "${_st}" in
    500|502|503|504) _I18N_ERR["${_h}"]=$(( ${_I18N_ERR["${_h}"]:-0} + 1 )) ;;
    444)             _I18N_C444["${_h}"]=$(( ${_I18N_C444["${_h}"]:-0} + 1 )) ;;
  esac
}

# Per-vhost alert cool-down via a marker file's mtime.  Return 0 (alert) when no
# alert fired for this vhost within _NGINX_I18N_FLOOD_COOLDOWN seconds, else 1.
_i18n_cooldown_ok() {
  local _h="$1" _now="$2" _cd _m
  _cd="${_I18N_DIR}/.cd-${_h//[^a-zA-Z0-9._-]/_}"
  if [[ -f "${_cd}" ]]; then
    _m="$(stat -c %Y "${_cd}" 2>/dev/null)"
    if [[ "${_m}" =~ ^[0-9]+$ ]] && (( _now - _m < _NGINX_I18N_FLOOD_COOLDOWN )); then
      return 1
    fi
  fi
  : > "${_cd}" 2>/dev/null
  return 0
}

# Forensic snapshot of the heaviest talkers/UAs/path-classes for a vhost (or "*"
# for box-wide) from the recent access log.  Echoes the snapshot file path.
# Runs only on a trip, so a perl pass over the tail is acceptable here.
_i18n_snapshot() {
  local _h="$1" _why="$2" _f
  [[ -d "${_I18N_DIR}" ]] || mkdir -p "${_I18N_DIR}" 2>/dev/null
  _f="${_I18N_DIR}/$(date +%y%m%d-%H%M%S)-${_h//[^a-zA-Z0-9._-]/_}.txt"
  {
    echo "# i18n-flood snapshot  vhost=${_h}  reason=${_why}  at=$(date)"
    tail -n "${_NGINX_DOS_LINES}" "${_log_file}" 2>/dev/null \
      | perl -ne '
          BEGIN { $h = shift @ARGV; }
          if (/^"([^"]*)" (\S+) \[[^\]]*\] "(\S+) (\S+)[^"]*" (\d{3}) .* "([^"]*)" ([\d.]+) /) {
            my ($ip,$vh,$path,$st,$ua,$rt) = ($1,$2,$4,$5,$6,$7);
            next if $h ne "*" && $vh ne $h;
            $n++; $rts += $rt; $rtmax = $rt if $rt > $rtmax;
            $ipc{$ip}++; $uac{$ua}++; $stc{$st}++; $vhc{$vh}++;
            $langc{lc($1)}++ if $path =~ m{^/([A-Za-z][A-Za-z](?:-[A-Za-z]+)?)/};
          }
          END {
            printf "total=%d mean_rt=%.2f max_rt=%.2f\n", $n, ($n ? $rts/$n : 0), $rtmax;
            sub top { my ($t,$r,$k)=@_; print "# top $t:\n";
              my @s = sort { $r->{$b} <=> $r->{$a} } keys %$r;
              for (my $i=0; $i<@s && $i<$k; $i++){ printf "  %6d  %s\n", $r->{$s[$i]}, $s[$i] } }
            top("vhosts",\%vhc,10); top("client IPs",\%ipc,15);
            top("User-Agents",\%uac,10); top("status",\%stc,10);
            top("lang-prefixes",\%langc,15);
          }
        ' "${_h}"
  } >> "${_f}" 2>/dev/null
  echo "${_f}"
}

# Merge this run's per-vhost localized tallies into the cross-run sliding window,
# prune expired buckets, and trip on the guardrail-shedding or volume+stress
# condition.  Mitigation is detection + forensics + alert (Tier A does the
# real-time capping); no per-IP bans are issued here.
_handle_i18n_flood() {
  [[ "${_NGINX_I18N_FLOOD_DETECT}" == "YES" ]] || return 0
  local _state="${_I18N_DIR}/window.state" _tmp _now _cut
  local _h _e _r _s _er _c4 _vol _bad _badp _trip _snap
  _now="$(date +%s)"
  [[ "${_now}" =~ ^[0-9]+$ ]] || return 0
  _cut=$(( _now - _NGINX_I18N_FLOOD_WINDOW ))
  [[ -d "${_I18N_DIR}" ]] || mkdir -p "${_I18N_DIR}" 2>/dev/null
  declare -A _W_REQ _W_SLOW _W_ERR _W_C444
  _tmp="${_state}.$$"
  : > "${_tmp}" 2>/dev/null || return 0
  # Carry forward unexpired buckets.
  if [[ -f "${_state}" ]]; then
    while IFS='|' read -r _h _e _r _s _er _c4; do
      [[ -n "${_h}" && "${_e}" =~ ^[0-9]+$ ]] || continue
      (( _e > _cut )) || continue
      printf '%s|%s|%s|%s|%s|%s\n' "${_h}" "${_e}" "${_r:-0}" "${_s:-0}" "${_er:-0}" "${_c4:-0}" >> "${_tmp}"
      _W_REQ["${_h}"]=$(( ${_W_REQ["${_h}"]:-0} + ${_r:-0} ))
      _W_SLOW["${_h}"]=$(( ${_W_SLOW["${_h}"]:-0} + ${_s:-0} ))
      _W_ERR["${_h}"]=$(( ${_W_ERR["${_h}"]:-0} + ${_er:-0} ))
      _W_C444["${_h}"]=$(( ${_W_C444["${_h}"]:-0} + ${_c4:-0} ))
    done < "${_state}"
  fi
  # Add this run's buckets.
  for _h in "${!_I18N_REQ[@]}"; do
    _r=${_I18N_REQ["${_h}"]:-0}; _s=${_I18N_SLOW["${_h}"]:-0}
    _er=${_I18N_ERR["${_h}"]:-0}; _c4=${_I18N_C444["${_h}"]:-0}
    printf '%s|%s|%s|%s|%s|%s\n' "${_h}" "${_now}" "${_r}" "${_s}" "${_er}" "${_c4}" >> "${_tmp}"
    _W_REQ["${_h}"]=$(( ${_W_REQ["${_h}"]:-0} + _r ))
    _W_SLOW["${_h}"]=$(( ${_W_SLOW["${_h}"]:-0} + _s ))
    _W_ERR["${_h}"]=$(( ${_W_ERR["${_h}"]:-0} + _er ))
    _W_C444["${_h}"]=$(( ${_W_C444["${_h}"]:-0} + _c4 ))
  done
  mv -f "${_tmp}" "${_state}" 2>/dev/null
  # Evaluate trips per vhost.
  for _h in "${!_W_REQ[@]}"; do
    _vol=${_W_REQ["${_h}"]:-0}
    _bad=$(( ${_W_SLOW["${_h}"]:-0} + ${_W_ERR["${_h}"]:-0} + ${_W_C444["${_h}"]:-0} ))
    _badp=0
    (( _vol > 0 )) && _badp=$(( 100 * _bad / _vol ))
    _trip=""
    if (( ${_W_C444["${_h}"]:-0} >= _NGINX_I18N_FLOOD_C444_THRESHOLD )); then
      _trip="guardrail-shedding (${_W_C444["${_h}"]} x 444 / ${_NGINX_I18N_FLOOD_WINDOW}s)"
    elif (( _vol >= _NGINX_I18N_FLOOD_MIN_REQS && _badp >= _NGINX_I18N_FLOOD_STRESS_PCT )); then
      _trip="volume+stress (${_vol} localized, ${_badp}% slow/5xx/444 / ${_NGINX_I18N_FLOOD_WINDOW}s)"
    fi
    [[ -n "${_trip}" ]] || continue
    _i18n_cooldown_ok "${_h}" "${_now}" || continue
    _snap="$(_i18n_snapshot "${_h}" "${_trip}")"
    printf '%s I18N-FLOOD vhost=%s %s -> %s\n' "$(date)" "${_h}" "${_trip}" "${_snap}" >> "${_I18N_LOG}"
    echo "=== I18N-FLOOD ${_h}: ${_trip} (snapshot ${_snap}) ==="
  done
}

# Tail the PHP-FPM per-version error logs for NEW "reached max_children setting"
# lines (byte-offset tracked) -- the authoritative pool-saturation signal.  On a
# hit, alert and snapshot the box-wide top talkers for forensics.
_check_fpm_saturation() {
  [[ "${_NGINX_FPM_SAT_DETECT}" == "YES" ]] || return 0
  local _posfile="${_I18N_DIR}/fpm_maxchildren.pos" _tmp _f _sz _off _new _hits _hitf _snap
  # Worker output in the same logs (catch_workers_output), tagged by the master
  #   WARNING: [pool NAME] child PID said into stderr: "..."
  # is the site's own text: it is dropped before the pattern is matched. Not a
  # setting, so no cnf can turn the filter off.
  local _wl=' child [0-9]+ said into std(err|out): '
  # A cron-only pool (<account>.c<ver>) has two workers by design and serves
  # BOA's own scheduled cron calls alone: its lines are no visitor pool's.
  # Nor are those of the new panel's pool (<account>.u<ver>), two to four
  # workers by design.
  local _cl='\[pool [a-z0-9][a-z0-9_-]*\.[cu][0-9]+\] '
  [[ -d "${_I18N_DIR}" ]] || mkdir -p "${_I18N_DIR}" 2>/dev/null
  declare -A _POS
  if [[ -f "${_posfile}" ]]; then
    while IFS='|' read -r _f _off; do
      [[ -n "${_f}" && "${_off}" =~ ^[0-9]+$ ]] && _POS["${_f}"]="${_off}"
    done < "${_posfile}"
  fi
  _tmp="${_posfile}.$$"
  : > "${_tmp}" 2>/dev/null || return 0
  _hits=0; _hitf=""
  # One stat for every log: a log still at its recorded offset (an idle pass,
  # nearly every pass) needs nothing more; one that changed is stat'ed alone
  # right before it is read, as each log was on every pass.
  local -A _SZ=()
  local _l
  while IFS= read -r _l; do
    _SZ["${_l#* }"]="${_l%% *}"
  done < <(stat -c '%s %n' -- ${_NGINX_FPM_ERR_GLOB} 2>/dev/null)
  for _f in ${_NGINX_FPM_ERR_GLOB}; do
    [[ -f "${_f}" ]] || continue
    _sz="${_SZ["${_f}"]:-}"
    _off="${_POS["${_f}"]:-0}"
    if [[ ! "${_sz}" =~ ^[0-9]+$ ]] || (( _sz != _off )); then
      _sz="$(stat -c %s "${_f}" 2>/dev/null)"
    fi
    [[ "${_sz}" =~ ^[0-9]+$ ]] || _sz=0
    (( _sz < _off )) && _off=0
    if (( _sz > _off )); then
      _new="$(tail -c +$(( _off + 1 )) "${_f}" 2>/dev/null \
        | LC_ALL=C grep -a -v -E "${_wl}" | LC_ALL=C grep -a -v -E "${_cl}" \
        | LC_ALL=C grep -a -c -- "${_NGINX_FPM_SAT_PATTERN}")"
      [[ "${_new}" =~ ^[0-9]+$ ]] || _new=0
      if (( _new > 0 )); then
        _hits=$(( _hits + _new ))
        _hitf="${_hitf} ${_f##*/}(${_new})"
      fi
    fi
    printf '%s|%s\n' "${_f}" "${_sz}" >> "${_tmp}"
  done
  mv -f "${_tmp}" "${_posfile}" 2>/dev/null
  if (( _hits > 0 )); then
    _snap="$(_i18n_snapshot "*" "fpm-max-children${_hitf}")"
    printf '%s FPM-SATURATION new max_children hits:%s -> %s\n' "$(date)" "${_hitf}" "${_snap}" >> "${_I18N_LOG}"
    echo "=== FPM-SATURATION: ${_hits} new max_children hit(s):${_hitf} (snapshot ${_snap}) ==="
  fi
}

# ==============================
# HTTP/1.0 Registration-Spam Detection (opt-in)
# ==============================

# _track_http10_auth IP LINE
# Per-line tally for the opt-in HTTP/1.0 auth-spam detector. Counts a hit only
# when the request line is HTTP/1.0 AND its URI matches an auth path. The
# protocol and URI are taken from the request line ($request log field) via the
# same positional, traversal-rejecting parse as _is_ignored_request -- a token
# smuggled into a User-Agent, Referer, or query string can never fake either
# signal. Whitelisted / locally-allowed / already-banned / private IPs are
# skipped here so they never accumulate window state.
_track_http10_auth() {
  local _IP="$1" _line="$2" _after _req _uri IFS=$' \t\n'
  if [[ "${_IP}" =~ ^(10\.|127\.|169\.254\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.) ]]; then
    return
  fi
  [[ -n "${_BANNED_IPS["${_IP}"]}" ]] && return
  [[ -n "${_ALLOWED_IPS["${_IP}"]}" ]] && return
  _is_whitelisted_ip "${_IP}" && return
  # Isolate field 2's quoted "METHOD URI PROTO" request line.
  _after="${_line#*\"*\"}"        # drop the leading "remote_addr" quoted field
  _req="${_after#*\"}"            # advance to the opening quote of $request
  _req="${_req%%\"*}"            # _req = METHOD URI PROTO
  # Require a full "METHOD /path HTTP/1.0" shape. The trailing literal both
  # validates the request-line shape and selects HTTP/1.0 in one step (HTTP/1.1
  # and HTTP/2.0 never match), and the "METHOD /" head guards the positional
  # parse against a forged request token in an earlier field.
  case "${_req}" in [A-Z]*" /"*" HTTP/1.0") : ;; *) return ;; esac
  _uri="${_req#* }"              # strip METHOD
  _uri="${_uri%% *}"            # strip PROTO
  _uri="${_uri%%\?*}"          # strip query string
  [[ "${_uri}" == /* && "${_uri}" != *".."* ]] || return
  [[ "${_uri}" =~ ${_NGINX_HTTP10_AUTH_PATHS} ]] || return
  (( _H10_AUTH["${_IP}"] += 1 ))
}

# _handle_http10_auth_flood
# Merge this run's per-IP HTTP/1.0 auth-path tallies into a cross-run sliding
# window (same persistence shape as _handle_i18n_flood), prune expired buckets,
# then ban each observed IP whose own windowed count crosses the per-IP threshold
# OR whose /24 aggregate crosses the CIDR threshold. The CIDR path escalates a
# slow distributed block cleanly; only IPs actually seen are banned. Runs after
# the DoS/DDoS/path-flood passes so _BANNED_IPS is fully populated, and _block_ip
# re-checks the csf.allow whitelist on every call as the keystone safety net.
_handle_http10_auth_flood() {
  (( _H10_ON )) || return 0
  local _state="${_H10_STATE}" _tmp _now _cut _ip _e _c _net
  _now="$(date +%s)"
  [[ "${_now}" =~ ^[0-9]+$ ]] || return 0
  _cut=$(( _now - _NGINX_HTTP10_AUTH_WINDOW ))
  declare -A _W_IP _W_NET
  _tmp="${_state}.$$"
  : > "${_tmp}" 2>/dev/null || return 0
  # Carry forward unexpired per-IP buckets from prior runs.
  if [[ -f "${_state}" ]]; then
    while IFS='|' read -r _ip _e _c; do
      [[ -n "${_ip}" && "${_e}" =~ ^[0-9]+$ ]] || continue
      (( _e > _cut )) || continue
      printf '%s|%s|%s\n' "${_ip}" "${_e}" "${_c:-0}" >> "${_tmp}"
      _W_IP["${_ip}"]=$(( ${_W_IP["${_ip}"]:-0} + ${_c:-0} ))
    done < "${_state}"
  fi
  # Add this run's per-IP tallies.
  for _ip in "${!_H10_AUTH[@]}"; do
    _c=${_H10_AUTH["${_ip}"]:-0}
    (( _c > 0 )) || continue
    printf '%s|%s|%s\n' "${_ip}" "${_now}" "${_c}" >> "${_tmp}"
    _W_IP["${_ip}"]=$(( ${_W_IP["${_ip}"]:-0} + _c ))
  done
  mv -f "${_tmp}" "${_state}" 2>/dev/null
  # Aggregate the windowed per-IP counts per /24.
  for _ip in "${!_W_IP[@]}"; do
    _net="${_ip%.*}"
    _W_NET["${_net}"]=$(( ${_W_NET["${_net}"]:-0} + ${_W_IP["${_ip}"]} ))
  done
  # Ban qualifying IPs (per-IP OR /24 aggregate threshold).
  for _ip in "${!_W_IP[@]}"; do
    _net="${_ip%.*}"
    if (( ${_W_IP["${_ip}"]:-0} >= _NGINX_HTTP10_AUTH_IP_THRESHOLD \
       || ${_W_NET["${_net}"]:-0} >= _NGINX_HTTP10_AUTH_CIDR_THRESHOLD )); then
      [[ -n "${_BANNED_IPS["${_ip}"]}" ]] && continue
      [[ -n "${_ALLOWED_IPS["${_ip}"]}" ]] && continue
      _is_logged_in "${_ip}" && continue
      [[ "${_ip}" == "${_MYIP}" ]] && continue
      _sumar="${_W_IP["${_ip}"]}"
      echo "=== HTTP/1.0 AUTH-SPAM ban ${_ip} [ip=${_W_IP["${_ip}"]}/${_NGINX_HTTP10_AUTH_IP_THRESHOLD} ${_net}.0/24=${_W_NET["${_net}"]}/${_NGINX_HTTP10_AUTH_CIDR_THRESHOLD} win=${_NGINX_HTTP10_AUTH_WINDOW}s] ==="
      _verbose_log "HTTP/1.0 auth-spam ban ${_ip} [ip=${_W_IP["${_ip}"]} net=${_net}.0/24=${_W_NET["${_net}"]}]" "_handle_http10_auth_flood"
      _block_ip "${_ip}" "silent"
    fi
  done
}

# ==============================
# Guard-404 Scraped-Interactive-Path Detection (opt-out)
# ==============================

# _track_guard404 IP LINE
# Per-line tally for the guard-404 repeat-offender detector. Counts a hit only
# when ALL of these hold, which together reproduce exactly what the nginx
# guards themselves block -- never a request they deliberately let through:
#   * method GET or HEAD (the guards' composed maps are keyed the same way),
#   * status 404,
#   * the logged Referer is absent ("-"): a guard verdict is by definition
#     Referer-less, so counting a Referer-carrying 404 on the same path would
#     tally Drupal's own not-found and real visitors along with the botnet,
#   * the User-Agent is not a known-legitimate crawler (_NGINX_HARVEST_UA_EXEMPT
#     -- csf.allow whitelisting covers only the handful of providers
#     guest-water.sh publishes, so the UA list is what protects Applebot,
#     DuckDuckBot, Yandex, Baiduspider, archive.org_bot, the social unfurlers,
#     the uptime probes and the space-tokened Google Favicon fetcher, exactly
#     as it does for the harvest detector; where forged search engines are
#     refused, _se_forged takes the exemption from one),
#   * the query-stripped URI matches the guard-family path class (tried first:
#     the claim check reads files, and few lines get that far).
# Status, method, URI, Referer and UA are all read positionally from the log
# line's quoted fields via the same traversal-rejecting parse as
# _track_http10_auth, so a token smuggled into any single field can never fake
# a signal. Whitelisted / locally-allowed / already-banned / private IPs are
# skipped here so they never accumulate window state.
#
# The URI is compared as logged, i.e. the RAW request target, while nginx
# matched its normalised $uri: percent-encoded, doubled-slash and dot-segment
# forms therefore go uncounted even though the guard 404'd them. That
# divergence only ever UNDER-counts (it can never manufacture a hit), which is
# the safe direction for a ban input; duplicate slashes are collapsed below
# because they cost nothing to normalise.
_track_guard404() {
  local _IP="$1" _line="$2" _after _req _rest _st _uri _ref _ua IFS=$' \t\n'
  if [[ "${_IP}" =~ ^(10\.|127\.|169\.254\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.) ]]; then
    return
  fi
  [[ -n "${_BANNED_IPS["${_IP}"]}" ]] && return
  [[ -n "${_ALLOWED_IPS["${_IP}"]}" ]] && return
  _is_whitelisted_ip "${_IP}" && return
  # Isolate field 2's quoted "METHOD URI PROTO" request line and the text
  # after its closing quote (which starts with the status code).
  _after="${_line#*\"*\"}"        # drop the leading "remote_addr" quoted field
  _req="${_after#*\"}"            # advance past the opening quote of $request
  _rest="${_req#*\"}"            # text after $request's closing quote: " 404 ..."
  _req="${_req%%\"*}"            # _req = METHOD URI PROTO
  # Require a full "GET|HEAD /path HTTP/x.y" shape; the "METHOD /" head also
  # guards the positional parse against a forged request token in an earlier
  # field.
  case "${_req}" in "GET /"*" HTTP/"*|"HEAD /"*" HTTP/"*) : ;; *) return ;; esac
  _st="${_rest# }"
  _st="${_st%% *}"
  [[ "${_st}" == "404" ]] || return
  # Referer is the next quoted field after the status block, the UA the one
  # after that: ... 404 0 196 122 "$http_referer" "$http_user_agent" ...
  _ref="${_rest#*\"}"
  _ref="${_ref%%\"*}"
  [[ -z "${_ref}" || "${_ref}" == "-" ]] || return
  _ua="${_rest#*\"}"             # advance past the referer's opening quote
  _ua="${_ua#*\"}"              # past the referer's closing quote
  _ua="${_ua#*\"}"              # past the UA's opening quote
  _ua="${_ua%%\"*}"
  _uri="${_req#* }"              # strip METHOD
  _uri="${_uri%% *}"            # strip PROTO
  _uri="${_uri%%\?*}"          # strip query string
  [[ "${_uri}" == /* && "${_uri}" != *".."* ]] || return
  while [[ "${_uri}" == *//* ]]; do _uri="${_uri//\/\//\/}"; done
  [[ "${_uri}" =~ ${_NGINX_GUARD404_PATHS} ]] || return
  if [[ -n "${_NGINX_HARVEST_UA_EXEMPT}" && -n "${_ua}" ]] \
    && [[ "${_ua}" =~ ${_NGINX_HARVEST_UA_EXEMPT} ]]; then
    _se_forged "${_IP}" "${_ua}" || return
  fi
  (( _G404["${_IP}"] += 1 ))
}

# _handle_guard404_flood
# Merge this run's per-IP guard-404 tallies into a cross-run sliding window
# (same persistence shape as _handle_http10_auth_flood), prune expired
# buckets, then act on each observed IP whose windowed count crosses the
# per-IP threshold -- WOULD-BAN reporting or a real ban, per
# _NGINX_GUARD404_ACTION. Deliberately NO /24 aggregation: this botnet class
# rides ISP-dispersed CGNAT space where a /24 holds real users. After that
# pass, surface the campaign itself: once enough DISTINCT IPs carry windowed
# state at the same time, write one GUARD404-CAMPAIGN line + forensic
# snapshot to the Tier-B alert channel (rate-limited by the cool-down stamp)
# -- per-IP action alone leaves a rotating-IP flood invisible to the operator,
# and the campaign alert is the part that is always safe to run. Runs after
# the other passes so _BANNED_IPS is fully populated, and _block_ip re-checks
# the csf.allow whitelist on every call as the keystone safety net.
_handle_guard404_flood() {
  (( _G404_ON )) || return 0
  local _state="${_G404_STATE}" _tmp _now _cut _ip _e _c _campc _last _snap
  _now="$(date +%s)"
  [[ "${_now}" =~ ^[0-9]+$ ]] || return 0
  _cut=$(( _now - _NGINX_GUARD404_WINDOW ))
  declare -A _W_IP
  _tmp="${_state}.$$"
  : > "${_tmp}" 2>/dev/null || return 0
  # Carry forward unexpired per-IP buckets from prior runs.
  if [[ -f "${_state}" ]]; then
    while IFS='|' read -r _ip _e _c; do
      [[ -n "${_ip}" && "${_e}" =~ ^[0-9]+$ ]] || continue
      (( _e > _cut )) || continue
      printf '%s|%s|%s\n' "${_ip}" "${_e}" "${_c:-0}" >> "${_tmp}"
      _W_IP["${_ip}"]=$(( ${_W_IP["${_ip}"]:-0} + ${_c:-0} ))
    done < "${_state}"
  fi
  # Add this run's per-IP tallies.
  for _ip in "${!_G404[@]}"; do
    _c=${_G404["${_ip}"]:-0}
    (( _c > 0 )) || continue
    printf '%s|%s|%s\n' "${_ip}" "${_now}" "${_c}" >> "${_tmp}"
    _W_IP["${_ip}"]=$(( ${_W_IP["${_ip}"]:-0} + _c ))
  done
  mv -f "${_tmp}" "${_state}" 2>/dev/null
  # Act on qualifying IPs (per-IP threshold only; no CIDR escalation).
  # REPORT logs the decision and bans nothing; BAN arms the heuristic.
  for _ip in "${!_W_IP[@]}"; do
    if (( ${_W_IP["${_ip}"]:-0} >= _NGINX_GUARD404_IP_THRESHOLD )); then
      [[ -n "${_BANNED_IPS["${_ip}"]}" ]] && continue
      [[ -n "${_ALLOWED_IPS["${_ip}"]}" ]] && continue
      _is_logged_in "${_ip}" && continue
      [[ "${_ip}" == "${_MYIP}" ]] && continue
      if [[ "${_NGINX_GUARD404_ACTION}" != "BAN" ]]; then
        printf '%s GUARD404-WOULD-BAN %s [x%s win=%ss]\n' \
          "$(date)" "${_ip}" "${_W_IP["${_ip}"]}" "${_NGINX_GUARD404_WINDOW}" >> "${_I18N_LOG}"
        echo "=== GUARD-404 SCRAPER would-ban ${_ip} [ip=${_W_IP["${_ip}"]}/${_NGINX_GUARD404_IP_THRESHOLD} win=${_NGINX_GUARD404_WINDOW}s] (REPORT mode) ==="
        continue
      fi
      _sumar="${_W_IP["${_ip}"]}"
      echo "=== GUARD-404 SCRAPER ban ${_ip} [ip=${_W_IP["${_ip}"]}/${_NGINX_GUARD404_IP_THRESHOLD} win=${_NGINX_GUARD404_WINDOW}s] ==="
      _verbose_log "guard-404 scraper ban ${_ip} [x${_W_IP["${_ip}"]}]" "_handle_guard404_flood"
      _block_ip "${_ip}" "silent"
    fi
  done
  # Campaign visibility (alert-only; never bans by itself).
  _campc=${#_W_IP[@]}
  if (( _campc >= _NGINX_GUARD404_CAMPAIGN_IPS )); then
    _last=0
    [[ -f "${_G404_CAMP_STAMP}" ]] && _last="$(< "${_G404_CAMP_STAMP}")"
    [[ "${_last}" =~ ^[0-9]+$ ]] || _last=0
    if (( _now - _last >= _NGINX_GUARD404_COOLDOWN )); then
      echo "${_now}" > "${_G404_CAMP_STAMP}"
      _snap="$(_i18n_snapshot "*" "guard404-campaign-${_campc}-ips")"
      printf '%s GUARD404-CAMPAIGN distinct_ips=%s window=%ss -> %s\n' \
        "$(date)" "${_campc}" "${_NGINX_GUARD404_WINDOW}" "${_snap}" >> "${_I18N_LOG}"
      echo "=== GUARD404-CAMPAIGN: ${_campc} distinct IPs hit guarded interactive paths in ${_NGINX_GUARD404_WINDOW}s (snapshot ${_snap}) ==="
    fi
  fi
}

# ==============================
# Processing the Access Log
# ==============================

# How far behind a pass may start before it writes a line about it.
_BACKLOG_NOTE_BYTES=10485760

# Use byte offset tracking to read only new lines since last run (reduces redundant I/O)
_OFFSET_FILE="/var/log/scan_nginx_lastpos"
_last_offset=0
if [[ -f "${_OFFSET_FILE}" ]]; then
  _last_offset=$(< "${_OFFSET_FILE}")
fi
_log_file="/var/log/nginx/access.log"
_current_size=0
if [[ -f "${_log_file}" ]]; then
  _current_size=$(stat -c %s "${_log_file}")
fi
[[ "${_last_offset}" =~ ^[0-9]+$ ]] || _last_offset=0
if (( _current_size < _last_offset )); then
  # Log file was rotated or truncated; reset offset to start from beginning
  _last_offset=0
fi

# The place the file descriptor $1 has in its file, in _FD_PLACE; empty where
# the kernel does not tell.
_FD_PLACE=""
_fd_place() {
  local _key _val IFS=$' \t\n'
  _FD_PLACE=""
  [[ -r "/proc/self/fdinfo/$1" ]] || return 1
  while read -r _key _val; do
    [[ "${_key}" == "pos:" ]] && _FD_PLACE="${_val}"
  done < "/proc/self/fdinfo/$1"
  [[ "${_FD_PLACE}" =~ ^[0-9]+$ ]]
}

# The bytes the pass has still to read. A pipe ends by itself.
_left=4611686018427387904
_part=""
_LOG_DIRECT=NO
if (( _last_offset == 0 )); then
  # First run or reset: process the last $_NGINX_DOS_LINES lines as a baseline
  exec 3< <(tail -n "${_NGINX_DOS_LINES}" "${_log_file}")
else
  # Process only the bytes appended between the last recorded offset and the
  # size taken above.  The pass records that same size as its new offset, so
  # lines nginx appends while the loop runs are left for the next pass; a
  # post-loop stat would jump the offset past them and they would never be
  # scored.
  #
  # The log itself is read, from the recorded place on: bash reads a file in
  # blocks but a pipe one byte at a time, which cost a third of the pass. dd
  # only moves the place, which it shares with this descriptor.
  if [[ -r "${_log_file}" ]] && exec 3< "${_log_file}"; then
    dd bs=1 skip="${_last_offset}" count=0 <&3 > /dev/null 2>&1
    if _fd_place 3 && [[ "${_FD_PLACE}" == "${_last_offset}" ]]; then
      _LOG_DIRECT=YES
      _left=$(( _current_size - _last_offset ))
    fi
  fi
  if [[ "${_LOG_DIRECT}" != "YES" ]]; then
    exec 3< <(tail -c +$(( _last_offset + 1 )) "${_log_file}" \
      | head -c $(( _current_size - _last_offset )))
  fi
  # A pass that starts far behind says so: then bans come late.
  if (( _current_size - _last_offset > _BACKLOG_NOTE_BYTES )); then
    printf "%s %s REASON: %s\n" "$(date)" \
      "Backlog: this pass starts $(( (_current_size - _last_offset) / 1048576 )) MB behind the end of the web log" \
      "scan_nginx" >> /var/log/scan_nginx_debug.log
  fi
fi

while (( _left > 0 )); do
  IFS= read -r _line <&3 || { _part="${_line}"; break; }
  (( _left -= ${#_line} + 1 ))

  # Extract the first quoted string from the log line (which contains the comma-separated IPs)
  if [[ "${_line}" =~ \"([^\"]*)\" ]]; then
    _ip_str="${BASH_REMATCH[1]}"
  else
    _ip_str=""
  fi

  # Split the IP string by commas and trim spaces
  if [[ "${_ip_str}" == *,* ]]; then
    IFS=',' read -ra _ip_array <<< "${_ip_str}"
  else
    _ip_array=( "${_ip_str}" )
  fi
  for i in "${!_ip_array[@]}"; do
    _ip_array[i]="${_ip_array[i]## }"
    _ip_array[i]="${_ip_array[i]% }"
  done

  # Collect only valid IPv4 addresses from the IP list.
  # _validate_ip applies both the regex and the per-octet 0..255 range check,
  # so off-spec values like 999.999.999.999 are filtered out here at the
  # collection step rather than relying on csf to reject them downstream.
  # This also keeps the _track_ua_ip / _track_path_flood handlers (which do
  # not call _validate_ip themselves) from accumulating junk keys.
  _IP_LIST=()
  for _ip_candidate in "${_ip_array[@]}"; do
    if _validate_ip "${_ip_candidate}"; then
      _IP_LIST+=("${_ip_candidate}")
    fi
  done

  # Debug: Print extracted IPs if debug mode is enabled
  if [[ -e "/etc/boa/.debug.monitor.cnf" || "${_DEBUG_MONITOR}" = "YES" ]]; then
    echo "DEBUG: Extracted IPs: ${_IP_LIST[*]}"
  fi

  # Resolve the real client as the LAST token of the logged field. The current
  # 'main' format logs a single realip-resolved $remote_addr as field 1 (the
  # spoofable X-Forwarded-For chain is relegated to a trailing xff= field this
  # parser never reads), so the array has one element; the last-token rule is
  # kept because it also stays correct on boxes still logging the older
  # chain-style first field ($proxy_add_x_forwarded_for = client-supplied,
  # spoofable entries with the trustworthy $remote_addr appended last).
  # realip rewrites $remote_addr to the CF-Connecting-IP value only for peers
  # inside the trusted Cloudflare ranges (CF-controlled, NOT client-spoofable)
  # and leaves it as the direct peer otherwise.
  # Act only on a valid, public client. An IPv4 last token bans via csf (IPv4).
  # An IPv6 last token can ONLY be a realip-recovered client from a trusted proxy
  # (BOA disables IPv6 server-side and pins realip to the CF ranges, so no direct
  # IPv6 peer and no spoofable chain entry can appear here) -- so it is scored the
  # same way and banned via the nginx-native IPv6 store (see _block_ip). Gated on
  # _V6_ON so opting out restores the pre-existing IPv4-only behaviour.
  _last_raw="${_ip_array[$(( ${#_ip_array[@]} - 1 ))]:-}"
  if _validate_ip "${_last_raw}" \
    && [[ ! "${_last_raw}" =~ ^(10\.|127\.|169\.254\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.) ]]; then
    _REAL_IP="${_last_raw}"
  elif (( _V6_ON )) && _validate_ip6 "${_last_raw}" && ! _is_private_ip6 "${_last_raw}"; then
    _REAL_IP="${_last_raw}"
  else
    _REAL_IP=""
  fi
  # The X-Forwarded-For chain entries ahead of $remote_addr are spoofable
  # upstream values; never treat them as ban candidates.
  _PROXIES_ARRAY=()

  # Debug: Echo the determined real visitor IP and proxy IPs if debug mode is enabled
  if [[ -n "${_REAL_IP}" && ( -e "/etc/boa/.debug.monitor.cnf" || "${_DEBUG_MONITOR}" = "YES" ) ]]; then
    echo "=== checking ${_REAL_IP} / _LI_CNT ==="
  fi
  if [[ -e "/etc/boa/.debug.monitor.cnf" || "${_DEBUG_MONITOR}" = "YES" ]]; then
    for _proxy_ip in "${_PROXIES_ARRAY[@]}"; do
      [[ -n "${_proxy_ip}" ]] && echo "=== checking ${_proxy_ip} / _PX_CNT ==="
    done
  fi

  # Skip internal Ægir file server requests — *.files.{boa.io,o8.io,host8.biz,
  # aegir.cc} hostnames appear in the log's vhost field and must not feed counters,
  # UA tracking, or path-flood detection. Matched on the parsed $host vhost field
  # only (not the whole line), so a "files.*" token in a spoofed URI/Referer/UA
  # cannot launder the full-bypass exemption. At loop scope so it exempts all three
  # scorers (_process_ip, _track_ua_ip, _track_path_flood).
  _is_internal_fileserver "${_line}" && continue

  # Skip configured webhook / API endpoints (_NGINX_DOS_IGNORE_PATHS). Parsed
  # from the real $request URI, not the whole line, so it cannot be laundered via
  # a spoofed UA/Referer/query. At loop scope so it exempts ALL three scorers
  # (per-IP _process_ip, UA-aggregate _track_ua_ip, path-flood _track_path_flood)
  # -- a per-IP-only skip would miss the UA-aggregate ban on a provider's
  # rotating IP pool.
  _is_ignored_request "${_line}" && continue

  # Process the real visitor IP (if determined)
  if [[ -n "${_REAL_IP}" ]]; then
    _process_ip "${_REAL_IP}" "_LI_CNT" "${_line}"
  fi
  # Process each proxy IP (if any were identified as needing blocking)
  for _proxy_ip in "${_PROXIES_ARRAY[@]}"; do
    if [[ -n "${_proxy_ip}" ]]; then
      _process_ip "${_proxy_ip}" "_PX_CNT" "${_line}"
    fi
  done

  # ---- DDoS / Shared-UA tracking + upstream time extraction ----
  # The log format ends: ..."UA" $request_time "$gzip_ratio" proto=...
  # We capture the final quoted UA token and the decimal REQUEST time that
  # follows it -- not upstream time; the log has no upstream field at all.
  # Both values are reused by the path-flood tracker below,
  # so extracting them once here avoids a second regex match per line.
  _DDOS_UA=""
  _REQ_TIME="0"
  if [[ -n "${_REAL_IP}" && "${_line}" =~ \"([^\"]+)\"\ ([0-9]+\.[0-9]+) ]]; then
    _DDOS_UA="${BASH_REMATCH[1]}"
    _REQ_TIME="${BASH_REMATCH[2]}"
    # Only track if UA is non-trivial (longer than 10 chars) and the line is
    # not a redirect (301) so we stay consistent with _process_ip filtering.
    if [[ ${#_DDOS_UA} -gt 10 && ! "${_line}" =~ \"\ 301 ]]; then
      _track_ua_ip "${_REAL_IP}" "${_DDOS_UA}"
    fi
    # UA-burst scanner-fleet tracker.  Unlike the line above this INCLUDES 301
    # redirects, since the distributed probe fleet's redirect-heavy traffic is
    # the very signal the 301-excluding scorers miss.  Gated on _UAB_ON so the
    # hot loop pays nothing when the detector is opted out.
    if (( _UAB_ON )) && [[ ${#_DDOS_UA} -gt 10 ]]; then
      _UAB_ST=""
      _UAB_ST_RE='"\ ([0-9]{3}) '
      if [[ "${_line}" =~ ${_UAB_ST_RE} ]]; then
        _UAB_ST="${BASH_REMATCH[1]}"
        _track_ua_burst "${_REAL_IP}" "${_DDOS_UA}" "${_UAB_ST}"
      fi
    fi
  fi

  # ---- Path-flood / search-amplification tracking ----
  # Extract the HTTP status code for this line and feed matching requests to
  # _track_path_flood for aggregate flood detection and reporting.
  #
  # 200s: consumed real backend resources -- tracked for resource-exhaustion
  #       flood detection via _PATH_SLOW_COUNT and IP/req thresholds.
  # 444s: Nginx blocked the request before it touched the backend.
  #       Passing them here populates aggregate path/IP counts so the flood
  #       report is accurate and _handle_path_flood_blocking catches distributed
  #       IPs that the per-IP counter threshold alone would miss.
  if [[ -n "${_REAL_IP}" && ${#_WATCH_PATTERNS[@]} -gt 0 ]]; then
    _LINE_STATUS=""
    _STATUS_RE='"\ ([0-9]{3}) '
    if [[ "${_line}" =~ ${_STATUS_RE} ]]; then
      _LINE_STATUS="${BASH_REMATCH[1]}"
    fi
    if [[ "${_LINE_STATUS}" == "200" || "${_LINE_STATUS}" == "444" ]]; then
      for _WPFX in "${_WATCH_PATTERNS[@]}"; do
        if [[ -n "${_WPFX}" && "${_line}" =~ ${_WPFX} ]]; then
          _track_path_flood "${_REAL_IP}" "${_WPFX}" "${_LINE_STATUS}" "${_REQ_TIME}"
          # Stop after the first matching prefix to avoid double-counting a
          # single request against multiple overlapping patterns.
          break
        fi
      done
    fi
  fi

  # ---- Distributed localized (i18n) translation-flood tracking (Tier B) ----
  # Aggregate localized requests per vhost (a non-IP key) for the cross-run
  # windowed detector evaluated after the loop.  files.* hosts and the webhook
  # ignore-list are already skipped at loop scope above, so they never reach
  # here.  Matches a leading two-letter language prefix on the
  # request path (optionally with a script/region suffix, e.g. /pt-br/,
  # /zh-hans/) and the D7 ?q=<lang>/ form, mirroring the Tier-A guardrail class.
  # Lines whose client field is exactly 127.0.0.1 are skipped: a request riding
  # a local 443 front (wild-ssl proxy) logs twice -- once at the front with the
  # real visitor and once at the port-80 backend as loopback -- and counting
  # both would halve the detector's effective per-vhost thresholds.
  if (( _I18N_ON )) && [[ "${_line}" != '"127.0.0.1" '* ]] \
    && [[ "${_line}" =~ ${_I18N_LINE_RE} ]]; then
    _LH="${BASH_REMATCH[1]}"
    _LP="${BASH_REMATCH[2]}"
    _LS="${BASH_REMATCH[3]}"
    if [[ "${_LP}" =~ ^/[A-Za-z][A-Za-z](-[A-Za-z]+)?/ \
       || "${_LP}" =~ [?\&]q=/?[A-Za-z][A-Za-z](-[A-Za-z]+)?/ ]]; then
      _track_i18n_flood "${_LH}" "${_LS}" "${_REQ_TIME}"
    fi
  fi

  # ---- HTTP/1.0 registration-spam botnet tracking (on by default, opt-out) ----
  # Counts HTTP/1.0 requests to auth paths per real client IP for the cross-run
  # windowed ban below. files.* hosts and the webhook ignore-list are already
  # skipped at loop scope above, so they never reach here.
  if (( _H10_ON )) && [[ -n "${_REAL_IP}" ]]; then
    _track_http10_auth "${_REAL_IP}" "${_line}"
  fi

  # ---- Guard-404 scraped-interactive-path tracking (on by default, opt-out) ----
  # Counts guard-family 404s per real client IP for the cross-run windowed ban
  # below. files.* hosts and the webhook ignore-list are already skipped at
  # loop scope above, so they never reach here.
  if (( _G404_ON )) && [[ -n "${_REAL_IP}" ]]; then
    _track_guard404 "${_REAL_IP}" "${_line}"
  fi

done

# A size taken while nginx wrote a line lies inside that line. Read from the
# log itself, the pass has gone on to the line's end, or, where the line has
# none yet, leaves the whole of it to the next pass. A log cut short meanwhile
# ends before the size taken, which then stands, so the next pass sees the cut.
if [[ "${_LOG_DIRECT}" == "YES" ]] && _fd_place 3 && (( _FD_PLACE >= _current_size )); then
  _current_size="${_FD_PLACE}"
  [[ -n "${_part}" ]] && _current_size=$(( _FD_PLACE - $(LC_ALL=C; echo "${#_part}") ))
fi

# Close the file descriptor for the log input
exec 3<&-

# Record the offset this pass read up to: the size taken before the loop, so the
# bytes appended while it ran are read by the next pass instead of skipped
if [[ -f "${_log_file}" ]]; then
  printf '%s\n' "${_current_size}" > "${_OFFSET_FILE}"
fi

# ==============================
# Sites Answering Only 500
# ==============================

# A site whose PHP answers over five minutes number at least five and are
# all 500 within half a second, while the database and Valkey answer, holds
# something in its cache that makes every request fail at once (a request
# served while the database was down cached it; container_guard.sh heals the
# one case it can see, a service container with no modules). A site is the
# one its requests name, MAIN_SITE_NAME (the site's own name, which every
# server block of its vhost file passes to PHP, whatever names the block
# serves), and every name its vhost file serves: the scope its window is made
# of, judged, healed and watched as one, its names' answers added up. A name
# two vhost files list is the first one's, as nginx serves it. Such a site
# gets BOA's own outage window of its site opened in its flag folder, as a
# request opens one (global-if-valkey.inc): its next request clears the
# site's keys in Valkey. Nothing is restarted and no other site's keys are
# touched. A site whose requests never act on such a window gets none, and is
# reported with the cache rebuild it needs: one whose INI sets
# redis_cache_disable, one whose requests could not use Valkey in those five
# minutes (its window's seen file, stamped by a pool with no Valkey login or
# no phpredis), a Backdrop site (a window nobody named a prefix for clears
# only md5(name)_, which Backdrop's module never uses), and a site that is
# not a Drupal site of the panel (no site name passed, or no settings.php of
# it in its root: Grav, Textpattern, a tool's own vhost). If ten
# minutes after a heal the site still answers only 500, that is reported
# once at the ALERT level, with what became of its window: cleared by its next
# request (healing did not help: its own code fails), or not cleared. No
# site is healed or reported twice within the hour. This scanner already
# reads every new line of the access log within seconds, and the log is read
# here, in the same pass, by the same byte range: each pass adds its lines to
# per-name counts by minute, and the first pass of each minute judges the
# last five minutes.
#
# PHP's answer is a line whose upstream answered: a static file, a redirect
# and a cached page have none. The SSL front logs its own copy of a request
# after the site's line (the same host, path and status, in the same second
# or the next), with the site's whole answer as its upstream, so that copy is
# left out. The site's line of a request the front relayed is the one whose
# connection came from the front (peer, the address that opened it, is
# loopback), whatever a CDN's real-IP headers made of the visitor; a log
# without the peer field names the front, loopback, as its last forwarder and
# its address. The last two seconds of such lines are carried to the next
# pass, for a copy that lands in it, by a time that runs on across midnight
# (the log's own, with its offset).
_S500_DIR="/var/log/boa/site500"
_S500_LOG="/var/log/boa/site500.incident.log"
_S500_AWK='
function jdn(y, m, d,   a) {
  a = int((14 - m) / 12)
  y = y + 4800 - a
  m = m + 12 * a - 3
  return d + int((153 * m + 2) / 5) + 365 * y + int(y / 4) - int(y / 100) + int(y / 400) - 32045
}
BEGIN {
  split("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec", mn, " ")
  for (i = 1; i <= 12; i++) mo[mn[i]] = sprintf("%02d", i)
  while ((getline l < bf) > 0) {
    j = split(l, w, " ")
    if (j == 4 && w[4] ~ /^[0-9]+$/ && w[4] + 0 > 86400) { bk[w[1] " " w[2] " " w[3]] = w[4] + 0; if (w[4] + 0 > ms) ms = w[4] + 0 }
  }
}
{
  h = $2
  if (h !~ /^[A-Za-z0-9][A-Za-z0-9.-]*$/) next
  t = $3
  if (t !~ /^\[[0-9][0-9]\/[A-Z][a-z][a-z]\/[0-9][0-9][0-9][0-9]:[0-9][0-9]:[0-9][0-9]:[0-9][0-9]$/) next
  if (!(substr(t, 5, 3) in mo)) next
  mk = substr(t, 9, 4) mo[substr(t, 5, 3)] substr(t, 2, 2) substr(t, 14, 2) substr(t, 17, 2)
  sd = jdn(substr(t, 9, 4) + 0, mo[substr(t, 5, 3)] + 0, substr(t, 2, 2) + 0) * 86400 \
    + substr(t, 14, 2) * 3600 + substr(t, 17, 2) * 60 + substr(t, 20, 2)
  if ($4 ~ /^[+-][0-9][0-9][0-9][0-9]\]$/) {
    z = substr($4, 2, 2) * 3600 + substr($4, 4, 2) * 60
    if (substr($4, 1, 1) == "+") sd -= z
    else sd += z
  }
  if (sd > ms) ms = sd
  u = ""; if (match($0, / ups="[^"]*"/)) u = substr($0, RSTART + 6, RLENGTH - 7)
  ut = ""; if (match($0, / ut="[^"]*"/)) ut = substr($0, RSTART + 5, RLENGTH - 6)
  r = $1; gsub(/"/, "", r)
  if (match($0, / peer="[^"]*"/)) {
    p = substr($0, RSTART + 7, RLENGTH - 8)
    own = (p == "127.0.0.1" || p == "::1")
  }
  else {
    x = ""; if (match($0, / xff="[^"]*"/)) x = substr($0, RSTART + 6, RLENGTH - 7)
    c = split(x, xs, /, */)
    own = (c > 1 && xs[c] == r && (r == "127.0.0.1" || r == "::1"))
  }
  k = h " " $6 " " $8
  if (own) bk[k] = sd
  else if ((k in bk) && sd - bk[k] >= 0 && sd - bk[k] <= 1) next
  if (u !~ /[0-9][0-9][0-9]/) next
  q = mk " " h
  n[q]++
  if (u == "500") {
    e[q]++
    if (ut ~ /^[0-9]+(\.[0-9]+)?$/ && ut + 0 < 0.5) f[q]++
  }
}
END {
  for (q in n) print q, n[q], f[q] + 0, e[q] + 0
  printf "" > bo
  for (k in bk) if (bk[k] >= ms - 1 && k !~ /[^ -~]/) printf "%s %.0f\n", k, bk[k] > bo
}'

# The database and Valkey answer (any reply from the database, a refusal
# included, as BOA's database watchdog reads it; PONG from Valkey).
_s500_services_up() {
  local _pass _r
  case "$(timeout 5 mysqladmin -u root --connect-timeout=2 ping 2>&1)" in
    *"is alive"*|*"denied"*|*"Too many connections"*|*"max_user_connections"*) ;;
    *) return 1 ;;
  esac
  [[ -x /usr/bin/valkey-cli ]] || return 1
  _pass="$(head -n 1 /root/.valkey.pass.txt 2> /dev/null | tr -d '\r\n')"
  if [[ -n "${_pass}" ]]; then
    _r="$(REDISCLI_AUTH="${_pass}" timeout 5 /usr/bin/valkey-cli -s /run/valkey/valkey.sock --no-auth-warning ping 2> /dev/null)"
  else
    _r="$(timeout 5 /usr/bin/valkey-cli -s /run/valkey/valkey.sock ping 2> /dev/null)"
  fi
  [[ "${_r}" = "PONG" ]]
}

# The sites the hosts given belong to, one line each: the scope (md5 of the
# site's name without www.: the MAIN_SITE_NAME its vhost file passes to PHP,
# which global-main.inc makes SERVER_NAME for every server block of the
# file, whatever names the block serves; the block's first name where the
# file passes none), that name, the account, whether its requests can act on
# a window of that scope (valkey: a Drupal site of that name in its root;
# ini: its platform's or its own INI sets redis_cache_disable, as
# global-ini-parse.inc merges them; backdrop: a Backdrop platform; other:
# anything else), its core (d8 for Drupal 8 and later, d7 for Drupal 6 and
# 7, bd, or -), then every name its vhost file serves. A name is the first
# vhost's that lists it, in the order nginx reads them, as nginx serves it
# from that one only. The
# account writes its vhosts and its platforms, so they are read the way root
# reads its flag folders: each vhost folder on the path entered as the
# folder it was found to be, never a link, each file opened first
# (O_NOFOLLOW, O_NONBLOCK) and read only when it turned out a regular file of
# at most 1 MB, at most 20000 entries a folder and 32 MB an account.
_S500_SITES_PL='
use strict;
use Fcntl qw(O_RDONLY O_NOFOLLOW O_NONBLOCK S_ISREG S_ISDIR);
use Digest::MD5 qw(md5_hex);
my %want;
for (@ARGV) { $want{lc($_)} = 1 if length($_) <= 253 && /\A[A-Za-z0-9][A-Za-z0-9.-]*\z/; }
exit 1 unless %want;
sub rd {
  my ($p, $max) = @_;
  my $f;
  sysopen($f, $p, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or return;
  my @s = stat($f);
  unless (@s && S_ISREG($s[2]) && $s[7] <= $max) { close($f); return; }
  my $b = "";
  sysread($f, $b, $max);
  close($f);
  return $b;
}
sub into {
  my ($n) = @_;
  my @l = lstat($n);
  return 0 unless @l && S_ISDIR($l[2]) && chdir($n);
  my @s = stat(".");
  return (@s && $s[0] == $l[0] && $s[1] == $l[1]) ? 1 : 0;
}
# redis_cache_disable as parse_ini_file reads it: 1 set, 0 unset, undef
# when the file does not name it
sub ini_off {
  my ($b) = @_;
  return unless defined $b;
  my $v;
  for my $l (split(/\n/, $b)) {
    next unless $l =~ /\A[ \t]*redis_cache_disable[ \t]*=[ \t]*(.*?)[ \t\r]*\z/;
    my $x = $1;
    if ($x =~ /\A"([^"]*)"/ || $x =~ /\A\x27([^\x27]*)\x27/) { $x = $1; }
    else { $x =~ s/[ \t]*;.*\z//; }
    $v = lc($x);
  }
  return unless defined $v;
  $v =~ s/\A\s+|\s+\z//g;
  return ($v eq "" || $v eq "0" || $v eq "false" || $v eq "off" || $v eq "no"
    || $v eq "none" || $v eq "null") ? 0 : 1;
}
my @v = (["/var", "aegir"]);
if (opendir(my $dd, "/data/disk")) {
  push @v, map { ["/data/disk", $_] } sort grep { /\A[A-Za-z0-9_-][A-Za-z0-9._-]*\z/ } readdir($dd);
  closedir($dd);
}
my (%claimed, %site, @order);
for my $x (@v) {
  my ($top, $a) = @$x;
  next unless chdir($top) && into($a) && into("config") && into("server_master")
    && into("nginx") && into("vhost.d");
  my $vh;
  next unless opendir($vh, ".");
  my @n;
  my $k = 0;
  while (defined(my $n = readdir($vh))) {
    last if ++$k > 20000;
    next if $n =~ /\A\./;
    push @n, $n;
  }
  closedir($vh);
  my $sz = 0;
  for my $n (sort @n) {
    last if $sz > 33554432;
    my $b = rd($n, 1048576);
    next unless defined $b;
    $sz += length($b);
    my ($main) = ($b =~ /^[ \t]*fastcgi_param[ \t]+MAIN_SITE_NAME[ \t]+([^\s;]+)/m);
    $main = undef unless defined $main && $main =~ /\A[A-Za-z0-9][A-Za-z0-9._-]*\z/;
    my ($root) = ($b =~ /^[ \t]*root[ \t]+([^\s;]+)/m);
    while ($b =~ /^[ \t]*server_name[ \t]+([^\n]*)/mg) {
      my @t = map { lc } split(" ", $1);
      s/;\z// for @t;
      @t = grep { /\A[a-z0-9][a-z0-9.-]*\z/ } @t;
      next unless @t;
      my $nm = defined $main ? $main : $t[0];
      (my $sc = $nm) =~ s/\Awww\.//;
      $sc = md5_hex($sc);
      for my $t (@t) {
        next if $claimed{$t}++;
        unless ($site{$sc}) {
          $site{$sc} = [$nm, $a, $root, defined $main ? 1 : 0, [], 0];
          push @order, $sc;
        }
        push @{$site{$sc}[4]}, $t;
        $site{$sc}[5] = 1 if $want{$t};
      }
    }
  }
}
for my $sc (@order) {
  my ($nm, $a, $root, $isMain, $names, $hit) = @{$site{$sc}};
  next unless $hit;
  my ($can, $core) = ("other", "-");
  if ($isMain && defined $root && $root =~ m{\A/}) {
    if (-f "$root/core/misc/backdrop.js") {
      ($can, $core) = ("backdrop", "bd");
    }
    elsif (-f "$root/sites/$nm/settings.php") {
      $can = "valkey";
      $core = (-f "$root/core/lib/Drupal.php") ? "d8" : "d7";
      my $off = ini_off(rd("$root/sites/all/modules/boa_platform_control.ini", 1048576));
      my $o = ini_off(rd("$root/sites/$nm/modules/boa_site_control.ini", 1048576));
      $off = $o if defined $o;
      $can = "ini" if $off;
    }
  }
  print join(" ", $sc, $nm, $a, $can, $core, @$names), "\n";
}
'

# Root's read of a flag folder the way the sites' requests read it
# (global-if-valkey.inc), never following a link and never waiting on a
# pipe: each file is opened first (O_NOFOLLOW, O_NONBLOCK) and judged by what
# it turned out to be: a regular file, small, of an owner that counts there
# (root, or in an account's own folder one of the users its owners file
# lists, the account's name first). Prints the window open, the one closed,
# the recovering marker's id, state and age in seconds, the age of the
# closed window's file and of the site's seen file (stamped by a request of
# the site that could not use Valkey) of scope $2 in folder $1, "-" for each
# one missing.
_S500_WIN_PL='
use strict;
use Fcntl qw(O_RDONLY O_NOFOLLOW O_NONBLOCK S_ISREG);
my ($d, $sc) = @ARGV;
exit 1 unless defined $sc && $sc =~ /\A[0-9a-f]{32}\z/;
sub rd {
  my ($p, $max) = @_;
  my $f;
  sysopen($f, $p, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) or return;
  my @s = stat($f);
  unless (@s && S_ISREG($s[2]) && $s[7] <= $max) { close($f); return; }
  my $b = "";
  sysread($f, $b, $max);
  close($f);
  return ($s[4], $s[9], $b);
}
my $acct = ($d =~ m{/valkey\.([^/]+)\z}) ? $1 : "";
my %ok = (0 => 1);
if ($acct ne "") {
  my ($u, $m, $b) = rd("$d/owners", 4096);
  if (defined $u && $u == 0) {
    my @t = split(" ", $b);
    if (@t && shift(@t) eq $acct) {
      for (@t) { $ok{$_ + 0} = 1 if /\A[0-9]{1,10}\z/; }
    }
  }
}
sub win {
  my ($p, $max) = @_;
  my ($u, $m, $b) = rd($p, $max);
  return unless defined $u;
  return if $acct ne "" && !$ok{$u};
  return unless $b =~ /\A([0-9]{9,11}\.[0-9]{6}-[0-9a-f]{32})(?: (deciding|selective|full|failed))?\s*\z/;
  return ($1, defined $2 ? $2 : "", time() - $m);
}
my ($o, $os) = win("$d/win.$sc.open", 64);
my ($c, $cs, $ca) = win("$d/win.$sc.closed", 64);
my ($r, $rs, $ra) = win("$d/win.$sc.recovering", 128);
my @l = lstat("$d/win.$sc.seen");
my $sa = (@l && S_ISREG($l[2]) && ($acct eq "" || $ok{$l[4]})) ? time() - $l[9] : "-";
$o = "-" unless defined $o && $os eq "";
($c, $ca) = ("-", "-") unless defined $c && $cs eq "";
print join(" ", $o, $c, (defined $r && $rs ne "") ? ($r, $rs, $ra) : ("-", "-", "-"), $ca, $sa), "\n";
'

# The flag folder of an account's sites, as their requests choose it: the
# account's own where account logins are armed, else the shared one. It
# must be root's own directory inside root's sticky /var/tmp/fpm; else the
# sites' requests use the fallback folder, where no request can clear a
# window, and there is no heal (2, the folder still printed).
_s500_flag_dir() {
  local _sub="valkey"
  if [[ -e "/data/conf/valkey/acct/armed" ]]; then
    [[ "$1" =~ ^[A-Za-z0-9._-]+$ ]] || return 1
    _sub="valkey.$1"
  fi
  echo "/var/tmp/fpm/${_sub}"
  if [[ -d /var/tmp/fpm ]] && [[ ! -L /var/tmp/fpm ]] \
    && [[ "$(stat -c '%u %A' /var/tmp/fpm 2> /dev/null)" =~ ^0\ d........[tT]$ ]] \
    && [[ -d "/var/tmp/fpm/${_sub}" ]] && [[ ! -L "/var/tmp/fpm/${_sub}" ]] \
    && [[ "$(stat -c %u "/var/tmp/fpm/${_sub}" 2> /dev/null)" = "0" ]]; then
    return 0
  fi
  return 2
}

# Opens a window of the site's scope in its flag folder, or joins the one
# pending, the way a request does (global-if-valkey.inc). A site window's
# pass always clears the site's own prefix, so a pending window whose pass
# has not begun (deciding, failed, or its marker silent for 20 s, longer
# than its 15 s lease and the seconds a renewal takes to rewrite it, when the
# next request scans again from the start) is joined; one whose pass is
# under way is waited for, and the site's next window opened after it. The
# waits of one judgement share 30 s: a marker that stays fresh past them, or
# whose time is in the future, counts as silent, so no folder can hold the
# scanner. A new window is a new id in win.<scope>.open and in .selective,
# each written to a new file of a random name and renamed over the name
# (mv -T: a link there is replaced, never followed; a folder there makes it
# fail). Only in a flag folder in /var/tmp/fpm. Sets _S500_WIN_ID, and
# _S500_WIN_HOW to opened or joined.
_s500_open_window() {
  local _scope="$1" _dir="$2" _id _k _t _o _c _r _rs _ra _x
  _S500_WIN_ID=""
  _S500_WIN_HOW=""
  [[ "${_scope}" =~ ^[0-9a-f]{32}$ ]] || return 1
  [[ "${_dir}" =~ ^/var/tmp/fpm/valkey(\.[A-Za-z0-9._-]+)?$ ]] || return 1
  [[ -d "${_dir}" ]] && [[ ! -L "${_dir}" ]] || return 1
  while :; do
    _o=""
    read -r _o _c _r _rs _ra _x < <(perl -e "${_S500_WIN_PL}" "${_dir}" "${_scope}" 2> /dev/null)
    [[ -n "${_o}" ]] || return 1
    [[ "${_o}" != "-" ]] && [[ "${_o}" != "${_c}" ]] || break
    if [[ "${_r}" != "${_o}" ]] || [[ "${_rs}" = "deciding" ]] || [[ "${_rs}" = "failed" ]] \
      || ! [[ "${_ra}" =~ ^[0-9]+$ ]] || (( _ra > 20 )) || (( SECONDS >= _S500_WAIT_END )); then
      _S500_WIN_ID="${_o}"
      _S500_WIN_HOW="joined"
      return 0
    fi
    sleep 0.2
  done
  _id="$(date +%s.%6N)-$(head -c 32 /dev/urandom | md5sum | cut -c1-32)"
  [[ "${_id}" =~ ^[0-9]{9,11}\.[0-9]{6}-[0-9a-f]{32}$ ]] || return 1
  for _k in open selective; do
    _t="${_dir}/win.${_scope}.${_k}.$(head -c 32 /dev/urandom | md5sum | cut -c1-32)"
    if ! ( umask 022; set -o noclobber; printf '%s\n' "${_id}" > "${_t}" ) 2> /dev/null \
      || ! mv -fT -- "${_t}" "${_dir}/win.${_scope}.${_k}" 2> /dev/null; then
      rm -f -- "${_t}" 2> /dev/null
      return 1
    fi
  done
  _S500_WIN_ID="${_id}"
  _S500_WIN_HOW="opened"
  return 0
}

# How this judgement's mail of level $1 goes: send, held (a fresh boot, a BOA
# pass, the cooldown of key $2: tried again at the next judgement) or off
# (never at this reporting level, or on this box: the waiting lines are
# dropped). MINI mails at the MINI and ALL levels, ALERT at CRIT too. It runs
# in a subshell: the grace check turns the reporting level off for the rest
# of a run it holds, and that must not reach the next mail's level.
_s500_way() {
  local _lvl="$1" _key="$2" _ir="${_S500_IR}"
  _ir="${_ir^^}"
  _ir="${_ir//[^A-Z]/}"
  case "${_ir}" in
    NO) _ir="OFF" ;;
    YES) _ir="MINI" ;;
    OFF|ALL|MINI|CRIT) : ;;
    *) _ir="MINI" ;;
  esac
  if [[ -z "${_MY_EMAIL}" ]] || [[ "${_ir}" = "OFF" ]] \
    || { [[ "${_lvl}" != "ALERT" ]] && [[ "${_ir}" = "CRIT" ]]; }; then
    echo off
    return
  fi
  if command -v _check_uptime_grace_period > /dev/null 2>&1 \
    && ! _check_uptime_grace_period > /dev/null; then
    if [[ ! -x "/usr/sbin/csf" ]] || [[ ! -e "/var/aegir/.drush/hm.alias.drushrc.php" ]]; then
      echo off
    else
      echo held
    fi
    return
  fi
  if command -v _incident_email_ratelimit > /dev/null 2>&1 \
    && ! _incident_email_ratelimit "${_key}"; then
    echo held
    return
  fi
  echo send
}

# One mail for the lines waiting in file $1.
_s500_mail() {
  local _pend="$1" _lvl="$2" _key="$3" _subj="$4" _lead="$5" _tail="$6" _host _way
  [[ -s "${_pend}" ]] || return 0
  _way="$(_s500_way "${_lvl}" "${_key}")"
  case "${_way}" in
    off) : > "${_pend}"; return 0 ;;
    held) return 0 ;;
  esac
  _host="$(tr -d '\n' 2> /dev/null < /etc/hostname)"
  [[ -n "${_host}" ]] || _host="$(hostname -f 2> /dev/null)"
  echo "Sending Incident Report Email on $(date)" >> "${_S500_LOG}"
  if { echo "${_lead}"; echo; cat "${_pend}"; echo; echo "${_tail}"; } \
    | s-nail -s "${_subj} on ${_host} at $(date)" ${_MY_EMAIL}; then
    : > "${_pend}"
  else
    echo "$(date) INFO: the alert mail failed; the next judgement tries again" >> "${_S500_LOG}"
  fi
}

# What a site needs when BOA cannot clear its cache, said in its lines: $1
# is its core, d8 (Drupal 8 and later), d7 (Drupal 6 and 7), bd (Backdrop)
# or - (not a Drupal site of the panel). Drush's cache-rebuild is Drupal 8
# and later only.
_s500_rebuild() {
  case "$1" in
    d8) echo "run the panel's Flush all caches task on it, or drush cr in it" ;;
    d7|bd) echo "run the panel's Flush all caches task on it, or drush cc all in it" ;;
    *) echo "clear its cache the way its own software does" ;;
  esac
}

_site500_watch() {
  local IFS=$' \t\n'
  local _d="${_S500_DIR}" _now _cur _from _fromS _rows _need _sites _sums _t _st _n _f _e _scope _name
  local _acct _can _core _names _dir _fdRc _id _how _o _c _r _rs _ra _ca _sa _why _what _up=""
  local _S500_IR="${_INCIDENT_REPORT:-MINI}" _S500_WAIT_END
  mkdir -p "${_d}" 2> /dev/null && chmod 0700 "${_d}" 2> /dev/null || return 0
  touch "${_d}/minutes" "${_d}/healed" "${_d}/pending" "${_d}/report" "${_d}/alerts" "${_d}/carry"
  # this pass's lines, by minute and name, added to the last fifteen minutes'
  { if (( _last_offset == 0 )); then
      tail -n "${_NGINX_DOS_LINES}" "${_log_file}"
    else
      tail -c +$(( _last_offset + 1 )) "${_log_file}" | head -c $(( _current_size - _last_offset ))
    fi; } 2> /dev/null \
    | LC_ALL=C awk -v bf="${_d}/carry" -v bo="${_d}/carry.new" "${_S500_AWK}" > "${_d}/.pass"
  [[ -f "${_d}/carry.new" ]] && mv -f "${_d}/carry.new" "${_d}/carry"
  LC_ALL=C awk -v o="$(date -d '-15 min' +%Y%m%d%H%M)" '
    $1 >= o && NF == 5 { k = $1 " " $2; n[k] += $3; f[k] += $4; e[k] += $5 }
    END { for (k in n) print k, n[k], f[k], e[k] }' \
    "${_d}/minutes" "${_d}/.pass" > "${_d}/minutes.new" && mv -f "${_d}/minutes.new" "${_d}/minutes"
  rm -f "${_d}/.pass"
  # the first pass of each minute judges the five whole minutes before it
  _now="$(date +%s)"
  _cur="$(date -d "@${_now}" +%Y%m%d%H%M)"
  [[ "$(cat "${_d}/.judged" 2> /dev/null)" != "${_cur}" ]] || return 0
  echo "${_cur}" > "${_d}/.judged"
  _S500_WAIT_END=$(( SECONDS + 30 ))
  _fromS=$(( (_now - 300) / 60 * 60 ))
  _from="$(date -d "@${_fromS}" +%Y%m%d%H%M)"
  _rows="$(LC_ALL=C awk -v a="${_from}" -v c="${_cur}" '$1 >= a && $1 < c { n[$2] += $3; f[$2] += $4; e[$2] += $5 }
    END { for (h in n) print h, n[h], f[h], e[h] }' "${_d}/minutes")"

  # The sites wanted: those of a name with a fast 500 in the five minutes,
  # and those whose heal is due to be judged (a heal line names the site by
  # its name). Each site's answers are its names' answers added up.
  _need="$( { LC_ALL=C awk '$3 > 0 { print $1 }' <<< "${_rows}"
    LC_ALL=C awk '$1 ~ /^[0-9a-f]+$/ && length($1) == 32 && $3 == "healed" && $4 ~ /^[a-z0-9][a-z0-9.-]*$/ { print $4 }
      NF == 3 && $1 !~ /^[0-9a-f]+$/ && $1 ~ /^[a-z0-9][a-z0-9.-]*$/ { print $1 }' \
      "${_d}/healed"; } | LC_ALL=C sort -u | head -n 5000)"
  _sites=""
  _sums=""
  if [[ -n "${_need}" ]]; then
    # shellcheck disable=SC2086 # names checked by the awk above: one word each
    _sites="$(perl -e "${_S500_SITES_PL}" ${_need} 2> /dev/null)"
    _sums="$(LC_ALL=C awk 'FNR == NR { n[$1] = $2; f[$1] = $3; e[$1] = $4; next }
      NF >= 6 { a = b = c = 0; for (i = 6; i <= NF; i++) { a += n[$i]; b += f[$i]; c += e[$i] }
        print $1, $2, $3, $4, $5, a, b, c }' <(echo "${_rows}") <(echo "${_sites}"))"
  fi

  # Ten minutes after a heal: a site with answers, every one a 500, was not
  # helped; one with any other answer was. An hour without answers ends the
  # watch. A site stays in the list a day, so it is never healed or reported
  # twice within the hour. Lines: scope, time, state, site name, account,
  # window id and folder (- for none).
  : > "${_d}/healed.new"
  while read -r _scope _t _st _name _acct _id _dir; do
    [[ "${_t}" =~ ^[0-9]+$ ]] || continue
    # a line written before sites were judged as one names the host it
    # healed: it keeps its hour, under the scope of the site that serves
    # that name (its ten-minute look is not taken: it named no window)
    if [[ ! "${_scope}" =~ ^[0-9a-f]{32}$ ]] && [[ "${_scope}" =~ ^[a-z0-9][a-z0-9.-]*$ ]] \
      && [[ -z "${_name}" ]]; then
      _name="${_scope}"
      _scope="$(LC_ALL=C awk -v h="${_name}" '{ for (i = 6; i <= NF; i++) if ($i == h) { print $1; exit } }' <<< "${_sites}")"
      [[ -n "${_scope}" ]] || _scope="$(printf '%s' "${_name#www.}" | md5sum | cut -c1-32)"
      _st="ok"; _acct="-"; _id="-"; _dir="-"
    fi
    [[ "${_scope}" =~ ^[0-9a-f]{32}$ ]] || continue
    if [[ "${_st}" = "healed" ]] && (( _now - _t >= 600 )); then
      _n=""; _e=""; _core=""
      read -r _core _n _f _e <<< "$(awk -v s="${_scope}" '$1 == s { print $5, $6, $7, $8 }' <<< "${_sums}")"
      if [[ "${_n:-0}" -ge 1 ]] && [[ "${_e:-0}" -eq "${_n}" ]]; then
        _st="alerted"
        _o=""; _c="-"; _ca="-"
        [[ "${_dir}" =~ ^/var/tmp/fpm/valkey(\.[A-Za-z0-9._-]+)?$ ]] \
          && read -r _o _c _r _rs _ra _ca _sa < <(perl -e "${_S500_WIN_PL}" "${_dir}" "${_scope}" 2> /dev/null)
        if [[ "${_c}" =~ ^([0-9]+\.[0-9]+)- ]] && [[ "${_id}" =~ ^([0-9]+\.[0-9]+)- ]] \
          && awk -v a="${_c%%-*}" -v b="${_id%%-*}" 'BEGIN { exit !(a + 0 >= b + 0) }' \
          && [[ "${_ca}" =~ ^[0-9]+$ ]]; then
          _what="its next request cleared its cache in Valkey at $(date -d "@$(( _now - _ca ))" '+%F %T'), and it still fails: healing did not help, its own code or data fails"
        else
          _what="no request of it has cleared its outage window, so its cache was not cleared: $(_s500_rebuild "${_core}")"
        fi
        echo "$(date) ALERT: ${_name} (account ${_acct}) still answers only 500 ten minutes after BOA set its cache to be cleared (its outage window is in ${_dir}; ${_n} answers in five minutes): ${_what}; not healed again within the hour" >> "${_S500_LOG}"
        echo "  ${_name} (account ${_acct}): ${_n} answers in the last five minutes, all 500; BOA set its cache to be cleared at $(date -d "@${_t}" '+%F %T'), and ${_what}" >> "${_d}/alerts"
      elif [[ "${_n:-0}" -ge 1 ]] || (( _now - _t >= 3600 )); then
        _st="ok"
      fi
    fi
    (( _now - _t < 86400 )) && echo "${_scope} ${_t} ${_st} ${_name:--} ${_acct:--} ${_id:--} ${_dir:--}" >> "${_d}/healed.new"
  done < "${_d}/healed"
  mv -f "${_d}/healed.new" "${_d}/healed"

  # The sites to heal: five answers or more, every one a 500 within half a
  # second, from a site of this box. One whose requests do not act on its
  # window is reported instead, with the rebuild it needs.
  while read -r _scope _name _acct _can _core _n _f _e; do
    [[ "${_scope}" =~ ^[0-9a-f]{32}$ ]] && [[ "${_n}" =~ ^[0-9]+$ ]] && [[ "${_n}" -ge 5 ]] && [[ "${_f}" -eq "${_n}" ]] || continue
    _t="$(awk -v s="${_scope}" '$1 == s { t = $2 } END { print t }' "${_d}/healed")"
    [[ "${_t}" =~ ^[0-9]+$ ]] && (( _now - _t < 3600 )) && continue
    if [[ -z "${_up}" ]]; then
      _up="no"
      _s500_services_up && _up="yes"
    fi
    [[ "${_up}" = "yes" ]] || break
    _what="answered only 500 within half a second (${_n} answers in five minutes) while the database and Valkey answered"
    _why=""
    case "${_can}" in
      ini) _why="it does not keep its cache in Valkey: its INI sets redis_cache_disable" ;;
      backdrop) _why="it is a Backdrop site, whose cache keys a window BOA opens does not name" ;;
      valkey) : ;;
      *) _why="it is not a Drupal site of the control panel, so no request of it acts on such a window" ;;
    esac
    _dir=""
    _fdRc=0
    if [[ -z "${_why}" ]]; then
      _dir="$(_s500_flag_dir "${_acct}")"
      _fdRc=$?
      (( _fdRc == 1 )) && continue
      if (( _fdRc == 2 )); then
        _why="its flag folder ${_dir} is missing or not root's own, so no request of it can clear a window"
      else
        _sa=""
        read -r _o _c _r _rs _ra _ca _sa < <(perl -e "${_S500_WIN_PL}" "${_dir}" "${_scope}" 2> /dev/null)
        # seen alone is no lasting state: a request whose own connection failed
        # once stamps it too, and the next one that can use Valkey closes the window
        if [[ "${_sa}" =~ ^-?[0-9]+$ ]] && (( _sa <= _now - _fromS )) \
          && [[ "${_o}" != "-" ]] && [[ "${_o}" != "${_c}" ]]; then
          _why="its requests could not use Valkey in those five minutes (its pool has no Valkey login of its own, no phpredis, or its own connection to Valkey fails), so they keep its cache in its database"
        fi
      fi
    fi
    if [[ -n "${_why}" ]]; then
      echo "${_scope} ${_now} reported ${_name} ${_acct} - -" >> "${_d}/healed"
      echo "$(date) REPORT: ${_name} (account ${_acct}) ${_what}, but BOA cannot clear its cache: ${_why}. Nothing was changed; $(_s500_rebuild "${_core}")" >> "${_S500_LOG}"
      echo "  ${_name} (account ${_acct}): ${_n} answers in five minutes, all 500 within half a second; ${_why}; $(_s500_rebuild "${_core}")" >> "${_d}/report"
    elif _s500_open_window "${_scope}" "${_dir}"; then
      echo "${_scope} ${_now} healed ${_name} ${_acct} ${_S500_WIN_ID} ${_dir}" >> "${_d}/healed"
      if [[ "${_S500_WIN_HOW}" = "joined" ]]; then
        echo "$(date) HEAL: ${_name} (account ${_acct}) ${_what}: the outage window pending in ${_dir} was joined, so its next request clears its cache in Valkey" >> "${_S500_LOG}"
      else
        echo "$(date) HEAL: ${_name} (account ${_acct}) ${_what}: its outage window was opened in ${_dir}, so its next request clears its cache in Valkey" >> "${_S500_LOG}"
      fi
      echo "  ${_name} (account ${_acct}): ${_n} answers in five minutes, all 500 within half a second; its outage window is open, so its next request clears its cache in Valkey" >> "${_d}/pending"
    else
      echo "${_scope} ${_now} ok ${_name} ${_acct} - -" >> "${_d}/healed"
      echo "$(date) HEAL: ${_name} (account ${_acct}) ${_what}, but its outage window could not be opened in ${_dir}: not healed; $(_s500_rebuild "${_core}")" >> "${_S500_LOG}"
    fi
  done <<< "${_sums}"

  _s500_mail "${_d}/pending" MINI site500-mini "Incident Report: site cache set to be cleared after only 500 answers" \
    "BOA set the cache of these sites to be cleared, so the next request of each clears it in Valkey: every PHP answer each gave over five minutes was a 500 within half a second, while the database and Valkey answered." \
    "Such a site holds in its cache something that makes each request fail at once, most often written by a request served while the database was down (a restart, the first seconds after a boot). Its outage window is the one a request opens when it finds Valkey down: the site's next request clears its keys in Valkey, and they are built again. Nothing else was changed: no service was restarted and no other site's cache was touched. Ten minutes later BOA looks at the site again: one that still answers only 500 is reported at the ALERT level, and it is not cleared again within the hour. Each site's line is also in ${_S500_LOG}."
  _s500_mail "${_d}/report" MINI site500-report "Incident Report: sites answer only 500 and need a cache rebuild" \
    "These sites gave only 500 answers within half a second over five minutes, while the database and Valkey answered, and BOA cannot clear their cache:" \
    "Such a site often holds in its cache something that makes each request fail at once, written by a request served while the database was down (a restart, the first seconds after a boot), and a cache rebuild clears it, as each site's line says. If it still answers only 500 after that, the fault is in its own code (an error every request meets) or in data it keeps outside its cache: look at its own log (Reports, Recent log messages, where its Database Logging module is on) and at its recent changes. BOA changed nothing: no service was restarted and no cache was touched. A site is reported again at most once an hour. Each site's line is also in ${_S500_LOG}."
  _s500_mail "${_d}/alerts" ALERT site500-alert "Incident Report: ALERT: sites still answer only 500 after their cache was set to be cleared" \
    "These sites still answer only 500 ten minutes after BOA set their cache to be cleared:" \
    "Where the site's next request cleared its cache, healing did not help: the fault is most likely in the site's own code (an error every request meets) or in data it keeps outside its cache. Look at its own log (Reports, Recent log messages, where its Database Logging module is on) and at its recent changes. Where no request cleared it, its cache was not cleared: rebuild it as the site's line says. BOA does not clear them again within the hour. Each site's line is also in ${_S500_LOG}."
  return 0
}

# ==============================
# Execute Blocking Logic
# ==============================

_handle_blocking _LI_CNT "li_cnt"
_handle_blocking _PX_CNT "px_cnt"

# DDoS / Shared-UA flood blocking (runs after per-IP counters so _BANNED_IPS
# is already populated and we avoid double-blocking IPs caught by the DoS pass)
_handle_ddos_blocking

# Distributed UA-burst scanner-fleet blocking (on by default, opt-out).  Runs
# after the per-IP and DDoS-UA passes so _BANNED_IPS is populated and we avoid
# re-processing IPs already caught; this pass adds the redirect-heavy
# distributed fleets the 301-excluding scorers above cannot see.
_handle_ua_burst_blocking

# Path-flood / search-amplification blocking (runs last so _BANNED_IPS reflects
# everything caught by the DoS and DDoS passes above; distributed bots that
# slipped through per-IP rate checks are caught here by the aggregate path count)
_handle_path_flood_blocking

# HTTP/1.0 registration-spam blocking (on by default, opt-out). Cross-run
# windowed; runs after the passes above so _BANNED_IPS is fully populated and
# double-blocking avoided.
_handle_http10_auth_flood

# Guard-404 scraped-interactive-path blocking + campaign surfacing (on by
# default, opt-out). Cross-run windowed; runs after the passes above so
# _BANNED_IPS is fully populated and double-blocking avoided.
_handle_guard404_flood

### Runs last: the four existing scorers have already populated _BANNED_IPS,
### so this layer never double-bans and never changes their authority.
_handle_harvest_blocking

# Tier B: evaluate the cross-run distributed-i18n-flood window and tail the
# PHP-FPM error logs for new pool-saturation events.  These detect, alert and
# snapshot only -- the inline Tier-A guardrail does the real-time capping.
_handle_i18n_flood
_check_fpm_saturation

# Sites answering only 500: healed once through their outage window, or
# reported with the cache rebuild they need where BOA cannot clear their
# cache, and reported again if a heal did not help.
_site500_watch

echo "CONTROL complete for ${_MYIP}"
exit 0
