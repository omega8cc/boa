#!/bin/bash

# nginx_fleet.sh -- detect distributed crawler fleets by the fingerprint they
# share, and refuse them at nginx with 429.
#
# A fleet rotates hundreds of addresses, so no per-address scorer ever sees
# more than a few dozen requests from one of them. What it cannot rotate is
# the thing it shares: one exact user agent, walking one route class of one
# vhost, from many addresses at once, without a Referer and with a different
# URL on almost every request. Each run reads the last few minutes of the
# access log, declares a (vhost, user agent) fingerprint when one route class
# passes every gate, records each route class that passed and the addresses
# seen acting as members, and renders six exact-match include fragments
# consumed by the $boa_fleet_* maps in
# /etc/nginx/conf.d/limit-req-zones-boa.conf. No scope counts or lists the
# server's own addresses (every interface address and the found one) or an
# address in csf.allow, csf.ignore or web6.allow.
#
# The block is deliberately narrow. A browser-shaped (or any non-crawler)
# agent is refused only with that exact agent, only without a Referer and
# only when no session cookie is present, so a real visitor sharing the
# string passes by following any link or by logging in. Only an agent that
# names itself a crawler and is not browser-shaped is refused per /16 of its
# observed members with any Referer or cookie, because no human browses with
# it. Keys are exact strings (nginx compares them case insensitively), never
# regexes built from a user agent.
#
# A residential-proxy fleet sends about one request per address, so an
# address is almost never seen twice and a member list alone refuses only the
# rare repeat. So the fingerprint itself is refused, from any address, on
# each route class it was declared on: a real visitor seldom opens that one
# class of that site with neither a Referer nor a session while the fleet is
# live, and passes by following a link. The front page, in any language, is
# never such a class: a visitor who types the site's address lands there with
# neither. There, and on a class no exact key can carry, the refusal stays
# per member address, so a current browser never loses a first page view
# site-wide.
#
# When the declared agent is a stale browser -- a plain Chrome or Edge whose
# major reached stable more than a year ago and is not the last release of
# any old system, a desktop Firefox whose major came out more than a year
# ago and is neither an extended-support release nor the last one of an old
# system, one before 100 other than 52 and 78, any Internet Explorer, or
# anything on Windows XP or Server 2003 -- the fingerprint is refused on the
# whole vhost from any address, under the same Referer and cookie
# conditions: a real visitor does not run that exact stale string in volume,
# and one who does still passes by following a link. Such an agent is also
# declared over all its routes on the vhost, not only per route class,
# because these fleets spread one agent over every route. iOS browsers,
# webviews, Chromebooks, TVs and Chromium-based browsers other than Chrome
# and Edge are never stale here: their versions follow their device, not the
# user.
#
# A fleet that sends many versions of one browser, a few requests with each,
# keeps every exact agent under the gates. So the browser agents that differ
# only in their version of Chrome, Edge, Firefox, Opera or Safari are one shape
# and are also tested together on each route class, the refused requests
# included. When the shape passes every gate, its members are declared there
# (DECLARE ... via=shape, and one SHAPE line with the figures of the group; a
# shape with no member a key can refuse is not reported): each exact agent with
# _NGINX_FLEET_SHAPE_MIN_REQS requests on the class that looks like the fleet by
# itself, without a Referer, from two addresses or more for every three
# requests, on almost as many URLs as requests. What is refused is always an
# exact agent, in the scope it would have alone: a current version on its
# declared classes, an outdated one on the whole vhost. A shape declares nothing
# unless one of them is an outdated version, and is only reported then (SHAPE
# ... reported only): the visitors of a site whose pages send no Referer are a
# shape too, on the versions of the day. An agent on the exemption roster, with
# a crawler's word or with a URL in it is in no shape: the browser agents of
# search engines change their versions as well.
#
# A member has too few requests to hold itself, so its shape renews it on the
# classes it is refused on, on each pass in which the shape passes the gates but
# those for distinct URLs and for requests without a Referer: a refused fleet
# asks for the same pages again, and visitors on the versions of the day send
# Referers. The member itself is asked for as many requests as a new one, nearly
# all without a Referer, for addresses for two thirds of that least number, and
# for one distinct page in four requests; the stored ones that still come are
# asked for one in four together too. So a monitor of a page or two, or a crowd
# that asks for each page more than four times in the window, is refused no
# longer than the fleet before it. A crowd that never sends a Referer and reads
# more pages than that cannot be told from it: so once a day, for the first
# _NGINX_FLEET_TTL after midnight UTC, no shape renews any. They lapse, and what
# still comes must pass as new. A member that stops coming lapses, and so does
# one that visitors send with Referers in more than one request of twenty. On
# another class it is a new member. A current version that its own requests
# neither declare nor hold lists only the addresses that asked for a class it is
# refused on (one stored without a class, for the front page alone, lists them
# all).
#
# An agent that names itself a crawler is declared over all its routes too,
# when it passed on no single one: a crawl spread over many routes can keep
# each of them under the share gate while its sum keeps PHP busy. The test
# asks no no-Referer share, because the network scope refuses the agent with a
# Referer as well. It asks a cost instead: the agent's requests on the vhost
# in the window must add up to _NGINX_FLEET_HEAVY_PHP_S seconds of upstream
# time, one request counting for a tenth of that at most. So a crawler nginx
# answers from its cache is not declared here, not even when a few of its
# requests ran into the time limit. Such a declaration (DECLARE ... scope=N
# class=* ... php=) refuses the member networks and stores no route class. An
# agent known only by a URL in it is not tested so: an app or a service often
# names itself with one. Nor does a crawler's word count in the host of that
# URL, or in names such as Abbott, Talbot, Cubot or Scrapbook.
#
# A crawler with no network to list and no route class a key can carry (each
# address alone in its /16, over many routes or on the front page) would be
# refused nowhere, so it is only reported (UNBANNABLE) and takes no slot.
#
# A crawl that walks paged listings fetches some pages again from other
# addresses, so its distinct-URL share can stay under _NGINX_FLEET_UNIQ_PCT
# while it asks for hundreds of different pages. For a stale browser agent
# the distinct-URL gate also passes at _NGINX_FLEET_UNIQ_MIN distinct URLs,
# whatever their share. Never for a current agent: every user of one app
# sends its one exact string with no Referer, rereading the same listings
# while opening many items. The heavy scope keeps its own gate.
#
# A large fleet comes back the minute its refusal lapses, so a refusal is kept
# while it lasts. A declaration never shortens an expiry already stored (a
# fingerprint, a class, a member or a heavy address), so a longer entry put in
# by hand stands; only an agent put on the exemption roster since is released
# at once, by the first pass that sees a request of it (RELEASE). A refused
# fleet reaches no PHP and must not lapse while it keeps coming. Its refused
# (429) requests count towards a declaration too; and when they alone pass the
# gates that need no PHP (requests, addresses, share of all the vhost's
# requests, distinct URLs), the stored fingerprint and the stored classes
# those requests reached are renewed, logged HOLD when the pass does not
# declare it anyway. The no-Referer share of that test is taken over all its
# requests on the vhost, not over the refused ones alone (always without a
# Referer in the browser scopes), so visitors who browse with that string and
# follow links stop the hold; the users of an app that never sends a Referer
# do not. A self-declared crawler in the network scope is held by all its
# requests on the vhost, refused or not, once some are refused: no visitor
# sends its name, and its addresses alone in their /16 are not refused. It is
# asked no no-Referer share (it is refused with a Referer too, and the images
# and scripts it fetches carry one) and no distinct-URL share (many a crawler
# asks again for what was refused). Refused, it costs no PHP that could
# declare it again, so nothing else would keep it. A
# declaration or a hold of a stale agent (stale scope, armed) or of
# a self-declared crawler (network scope) that counts at least
# _NGINX_FLEET_LARGE_IPS addresses keeps the fingerprint and those classes for
# _NGINX_FLEET_LARGE_TTL instead of _NGINX_FLEET_TTL (members keep
# _NGINX_FLEET_MEMBER_TTL). A current agent never gets the long expiry,
# whatever the fleet's size: real visitors send that string too, and one who
# opens a bookmark would be refused long after the fleet had stopped. It is
# renewed an hour at a time while the fleet comes. A declaration on one class
# also counts the addresses over all routes: of a stale agent when its
# requests over all of them pass the gates (vhost_ips=), of a stored
# fingerprint when the requests that would hold it do (held_ips=). Each
# DECLARE and HOLD line gives its ttl=.
#
# At most _NGINX_FLEET_MAX_FP fingerprints are stored. Each weighs, in a
# pass, the addresses of the window its refusal covers: those that sent its
# agent without a Referer to the route classes it is refused on (to the
# vhost when the agent is stale), and in the network scope those in the
# networks listed for it too, with a Referer or not, whatever they were
# answered. A stored one neither declared nor refusing a request in the window
# weighs nothing, it is idle. The stored
# ones keep their slots, and the new ones of the pass are placed largest
# first, each in a free slot, else in place of the idle one last seen
# longest ago, else in place of the smallest live one when the new one has
# at least one and a half times its addresses (CAP ... replaced), else not
# at all (CAP ... not stored). The factor keeps fleets of about one size
# from trading slots as their counts move from minute to minute, since each
# change of the stored set reloads nginx. A fleet left out still reaches
# PHP, so the next pass declares it again, and it takes a slot as soon as
# one is free or idle or it outgrows a stored one. With more stored than the
# cap allows (the setting lowered, or lines put in by hand) the idle ones go
# first, the one last seen longest ago before the others, then the smallest
# live ones (CAP ... dropped). So at a full cap an entry put in by hand that
# refuses nothing can lose its slot, and it does not come back by itself:
# raise _NGINX_FLEET_MAX_FP to keep it. The members of a shape are placed after
# the agents that passed alone. A shape gets no new member while its agents hold
# half the slots, over all vhosts, those that passed alone counted, unless one
# of them is idle or sends less than a third of the requests of the new one (ten
# at least), which then takes its slot. Below that half a new member takes a
# slot like any other, but from a live one of its own shape only with three
# times its addresses.
#
# One address can keep PHP busy on its own: a crawler on a hosting network
# pulling an uncached page every second, any agent, any Referer. The per-
# address scorer weighs a plain 200 at a fraction by design, and a fleet is
# never one address, so neither refuses it. The heavy scope does: an address
# whose PHP requests on one vhost in the window add up to at least
# _NGINX_FLEET_HEAVY_PHP_S seconds of upstream time, number at least
# _NGINX_FLEET_HEAVY_REQS, hit distinct URLs on at least
# _NGINX_FLEET_HEAVY_UNIQ_PCT percent of them, and span at least
# _NGINX_FLEET_MIN_SPAN, is refused on that vhost for a request without a
# session cookie, whatever its agent or Referer. A PHP request is a logged line
# whose ut field holds an upstream time; a line without one is never counted,
# so a log format older than the field lists nothing. Never declared: the
# server's own addresses, an address in csf.allow, csf.ignore or web6.allow,
# an agent on the exemption roster, and every address of a vhost where
# listed addresses carry _NGINX_FLEET_ALLOW_PCT percent or more of the PHP
# requests (an edge network whose real-client header is not trusted). Nor an
# address that sent that vhost more than _NGINX_FLEET_HEAVY_MAX_UAS distinct
# agent strings in the window: a shared address (an office, a campus or a
# carrier NAT) whose people browse together, logged HEAVY-SHARED. The key
# lives _NGINX_FLEET_TTL and is renewed while the address still passes, or,
# once refused, while its refused requests alone still pass the request and
# distinct-URL gates. The refusal needs the zones file's heavy map: with an
# older zones file the address is listed and logged but not refused.
#
# The cookie pass holds for one listing only. A listed address whose requests
# still reach PHP once its listing is live (from the first fleet reload after
# both its listing and the zones file's install) can only be sending a session
# cookie, such as the anonymous session a Drupal site hands every visitor.
# When its PHP requests logged after that moment alone pass the request,
# PHP-second and distinct-URL gates again (the span is not asked twice), it is
# stored as 2, logged HEAVY-SESSION, and refused on that vhost whatever its
# cookie. Every exemption above holds for it, and it is renewed and expires as
# a listed address is. A zones file whose heavy map has no line for 2 still
# refuses it only without a session cookie, with a NOTE, until the new zones
# file is installed.
#
# A crawler that takes one address after another is refused by neither key: no
# minute holds the addresses of a fleet, and each address is gone before its
# own listing goes live. Its agent stays the same. So when the busiest agent
# of an address the heavy scope declares is stale, that agent is declared too,
# on the whole vhost, as a stale fleet of it would be, for _NGINX_FLEET_TTL
# (DECLARE ... class=* ... via=heavy), under the stale scope's action. It is
# declared again while an address with it is, and, once refused, held (HOLD
# ... via=heavy) while its refused requests, over all addresses together,
# number _NGINX_FLEET_HEAVY_REQS, the middle four fifths of them spanning
# _NGINX_FLEET_MIN_SPAN, and pass the distinct-URL gate of the heavy scope and
# the no-Referer gate of the hold above: refused, no later address reaches PHP
# to be listed. A stored stale agent is held so whichever scope declared it.
# The exemptions of the heavy scope hold for both. Never for a current agent,
# which visitors send too.
#
# A crawler that calls itself Googlebot, Bingbot or Applebot passes every
# scope above by its name, and any client can send that name. So each run also
# reads the address ranges those engines publish (guest-water.sh keeps them in
# /var/lib/boa/crawler-ranges) and renders them for the zones file's search
# engine maps: nginx then answers 429 to a request that claims an engine from
# an address outside its ranges, unless it carries a session cookie
# (SE-FORGED). With _NGINX_FLEET_SE_ACTION set to REPORT nothing is refused
# and both fragments stay empty: the log says what would have been
# (SE-WOULD-REFUSE). A 429 counts as a server error with Google, slows the
# crawl of that host and, kept up, drops its pages, so every doubt lets a
# request pass: a list that is missing, over three days old, not whole, too
# short or half gone judges nobody (SE-LISTS names each engine's state), and
# neither does an address that says nothing about its client (private, shared
# and reserved networks, the server's own, a trusted proxy's, an operator's
# allow entry) nor a request a proxy this server does not know passed on. The
# dates the ranges may be used on are rendered with them, so nginx stops
# judging on its own three days after the last pass. An engine can crawl from
# an address its list does not carry yet: each run looks up the reverse name of
# up to eight refused addresses, and one whose name is the engine's own and
# leads back to it is cleared (SE-RDNS-VERIFIED). Until then, a run or two, or
# up to the reload gap, that crawler is refused: the accepted cost of the check.
#
# A forged name also loses the heavy scope's exemption while the action is BAN,
# as does another vendor's crawler name from an address off that vendor's
# published list. The fleet scopes keep theirs by the name alone, whoever
# sends it, and a search engine's name in any spelling: a fingerprint refuses
# its exact agent from every address, capitals or not, so one declared from
# forged requests would refuse the real crawler. No 429 of this check so
# declares or holds a fingerprint.
#
# 429 because no scan_nginx scorer counts it: a fleet refusal must never feed
# the per-address ban score, the UA-burst csf ban or the i18n shedding signal.
#
# On by default on every box. One action per scope, so either can be loosened
# alone after a confirmed false positive (/root/.barracuda.cnf):
#   _NGINX_FLEET_ACTION          address scope: browser-shaped agents and
#                                every agent that does not name itself a
#                                crawler, refused per member address and on
#                                their declared route classes (BAN or
#                                REPORT, default BAN)
#   _NGINX_FLEET_CRAWLER_ACTION  network scope: self-declared crawler names,
#                                refused per member /16 and on their declared
#                                route classes (BAN or REPORT; empty inherits
#                                the above)
#   _NGINX_FLEET_STALE_ACTION    stale scope: the fingerprint-wide refusal of
#                                a stale browser agent (BAN or REPORT; empty
#                                inherits the address scope). It only narrows:
#                                with the address scope in REPORT the stale
#                                scope refuses nothing either.
#   _NGINX_FLEET_HEAVY_ACTION    heavy scope: one address that keeps PHP busy
#                                on one vhost (BAN or REPORT, default BAN; it
#                                inherits nothing)
#   _NGINX_FLEET_HEAVY_MAX_UAS   heavy scope: the most distinct agent strings
#                                an address may send a vhost in the window
#                                and still be declared (default 4; 0 turns
#                                the shared-address exemption off)
#   _NGINX_FLEET_HEAVY_SESSION   heavy scope: REFUSE (default) refuses a listed
#                                address whose PHP requests pass the gates
#                                again with a session cookie; PASS keeps the
#                                cookie pass for good and lists no 2
#   _NGINX_FLEET_SHAPE           YES (default) also tests the versions of one
#                                browser together; NO tests each agent alone,
#                                and members stored before lapse in their time
#   _NGINX_FLEET_SHAPE_MIN_REQS  the requests on a class in the window that make
#                                one of those versions a member (default 10)
#   _NGINX_FLEET_SE_ACTION       a search engine's name from an address that is
#                                not that engine's (BAN, REPORT or OFF, default
#                                BAN; an invalid value reports)
#   _NGINX_FLEET_SE_RDNS         clear such an address when its reverse name
#                                proves it the engine's own (YES or NO, default
#                                YES)
# A scope in REPORT logs WOULD-BAN and neither stores nor renders its
# fingerprints or members; a scope in BAN stores and renders them. Moving a
# scope from BAN to REPORT releases it on the next run. A stale fingerprint
# whose scope is in REPORT falls back to the address scope. The heavy scope
# logs HEAVY in either action, with action=BAN or action=REPORT.
#
# Sole writer of the store and the fragments. Runs every minute from root cron.
#
# Store /var/xdrago/monitor/log/fleet.tempban (pruned on every run):
#   F|<expiry>|<host>|<A, N or S>|<b64 lower-cased agent>  fingerprint + scope
#   L|<expiry>|<host>|<epoch>|<b64 agent>                when a pass last
#                                                        found it declared or
#                                                        refusing
#   A|<expiry>|<host>|<address>|<b64 agent>              member address
#   N|<expiry>|<host>|<a.b or IPv6>|<b64 agent>          member network
#   C|<expiry>|<host>|<route class>|<b64 agent>          declared route class
#   H|<expiry>|<host>|<address>|<b64 agent>              heavy address (its
#                                                        busiest agent, for
#                                                        the log only)
#   S|<expiry>|<host>|<address>|<listed>|<live>|<1|2>    its listing time, the
#                                                        moment its listing
#                                                        went live (0 until
#                                                        seen) and 2 once it
#                                                        is refused whatever
#                                                        its cookie
# A stale (S) fingerprint keeps recording address members as well, so a box
# whose zones file predates the stale map still refuses them as before. Only a
# hand stores an agent of the network scope as S, to refuse it from any
# address, or as A: it keeps that scope until it expires, except that a crawler
# stored as A becomes N when it is declared over all its routes.
# Members and classes are rendered only while their fingerprint is live, so a
# fingerprint expiry releases all of them in one reload. A class is rendered
# for the address and network scopes; the stale scope already covers the
# whole vhost.
#
# Store /var/xdrago/monitor/log/se.rdns, the search engine check's own:
#   V|<expiry>|<g, b or a>|<address>|<name>  cleared by reverse DNS, a week
#   R|<expiry>|<g, b or a>|<address>|<name>  refuted, a day
#   U|<expiry>|<g, b or a>|<address>|-       no answer, ten minutes
#   N|<expiry>|<g, b or a>|<ranges>          its list's length when last used
#   C|<epoch>                                requests counted up to here
#   T|<epoch>|<text>                         the last SE-LISTS line
#
# Usage:
#   nginx_fleet.sh             one detection + render pass
#   nginx_fleet.sh --replay [--action REPORT|BAN] [--crawler-action REPORT|BAN]
#                  [--stale-action REPORT|BAN] [--heavy-action REPORT|BAN]
#                  [--flags FILE] [--allow CSF] [--ignore CSF] [--dump DIR]
#                  [--se-dir DIR] [--se-action REPORT|BAN] LOG...
#       read-only chronological replay of saved logs: prints what would have
#       been declared, held and refused, per fingerprint, per heavy address
#       and per scope. Every scope replays as BAN unless --action /
#       --crawler-action / --stale-action / --heavy-action say otherwise (an
#       empty --crawler-action or --stale-action inherits --action); the action
#       knobs in the cnf are not applied, so a replay on a loosened box still
#       shows what BAN would refuse. Staleness is judged at each replayed
#       minute, not today. --allow and --ignore stand in for csf.allow and
#       csf.ignore; the server's own addresses are the replaying host's.
#       --flags writes one 0/1 line per input line, --dump writes the peak
#       map fragments.
#       --se-dir judges search engine names by the lists in DIR, whatever
#       their age, as --se-action says (default BAN); without it no such name
#       is judged. The reverse name of an address is never looked up.
#   nginx_fleet.sh --proxies
#       only brings BOA's own proxies in pre.d in step with the installed zones
#       file (see _fleet_proxies), without a reload: a barracuda pass runs it
#       and reloads by itself. A plain run does the same first, every minute.
#   nginx_fleet.sh -h | --help

export HOME='/root'
export PATH='/usr/local/bin:/usr/local/sbin:/opt/local/bin:/usr/bin:/usr/sbin:/bin:/sbin'
export LC_ALL=C

_CONFIG_FILE="/root/.barracuda.cnf"

# Defaults, overridden in /root/.barracuda.cnf. Every value is validated below.
_NGINX_FLEET_DETECT="YES"
_NGINX_FLEET_ACTION="BAN"
_NGINX_FLEET_CRAWLER_ACTION=""
_NGINX_FLEET_STALE_ACTION=""
_NGINX_FLEET_HEAVY_ACTION="BAN"
_NGINX_FLEET_WINDOW=300
_NGINX_FLEET_MIN_SPAN=180
_NGINX_FLEET_TAIL_MB=64
_NGINX_FLEET_IP_MIN=32
_NGINX_FLEET_REQ_MIN=48
_NGINX_FLEET_SHARE_PCT=8
_NGINX_FLEET_NOREF_PCT=95
_NGINX_FLEET_UNIQ_PCT=80
_NGINX_FLEET_UNIQ_MIN=200
_NGINX_FLEET_BAD_PCT=90
_NGINX_FLEET_ALLOW_PCT=20
_NGINX_FLEET_CAND_IPS=16
_NGINX_FLEET_NET_MIN_IPS=2
_NGINX_FLEET_TTL=3600
_NGINX_FLEET_MEMBER_TTL=21600
_NGINX_FLEET_LARGE_IPS=200
_NGINX_FLEET_LARGE_TTL=2592000
_NGINX_FLEET_RELOAD_GAP=600
_NGINX_FLEET_MAX_FP=16
_NGINX_FLEET_MAX_ENTRIES=20000
_NGINX_FLEET_HEAVY_PHP_S=180
_NGINX_FLEET_HEAVY_REQS=60
_NGINX_FLEET_HEAVY_UNIQ_PCT=80
_NGINX_FLEET_HEAVY_MAX_UAS=4
_NGINX_FLEET_HEAVY_SESSION="REFUSE"
_NGINX_FLEET_SHAPE="YES"
_NGINX_FLEET_SHAPE_MIN_REQS=10
_NGINX_FLEET_UA_EXEMPT=""
# guest-water.sh looks for the next line to know the check is here.
_NGINX_FLEET_SE_ACTION="BAN"
_NGINX_FLEET_SE_RDNS="YES"

if [[ -e "${_CONFIG_FILE}" ]]; then
  # shellcheck source=/dev/null
  source "${_CONFIG_FILE}"
fi

# Paths and internals are set after the cnf is sourced, so no cnf variable can
# redirect what this script reads or writes.
_ACCESS_LOG="/var/log/nginx/access.log"
_LOG_DIR="/var/xdrago/monitor/log"
_STORE="${_LOG_DIR}/fleet.tempban"
_FLEET_LOG="${_LOG_DIR}/fleet.log"
_CLEAR_STAMP="${_LOG_DIR}/.fleet.clear.stamp"
_RELOAD_STAMP="${_LOG_DIR}/.fleet.reload.stamp"
_ZONES_TRIED="${_LOG_DIR}/.fleet.zones.tried"
_CSF_ALLOW="/etc/csf/csf.allow"
_CSF_IGNORE="/etc/csf/csf.ignore"
_WEB6_ALLOW="${_LOG_DIR}/web6.allow"
_MYIP_FILE="/root/.found_correct_ipv4.cnf"
_ZONES_FILE="/etc/nginx/conf.d/limit-req-zones-boa.conf"
_SE_DIR="/var/lib/boa/crawler-ranges"
_SE_STORE="${_LOG_DIR}/se.rdns"
_SE_FETCH_STAMP="${_LOG_DIR}/.se.fetch.stamp"
_SE_FETCHER="/var/xdrago/guest-water.sh"
_OUT_DIR="/data/conf"
_PRE_D="/var/aegir/config/server_master/nginx/pre.d"
_PROXY_LEFT="${_LOG_DIR}/.fleet.proxy.left"
_PROXY_HELD="${_LOG_DIR}/.fleet.proxy.held"
_PROXY_OWED="${_LOG_DIR}/.fleet.proxy.reload"
_PROXY_STUCK="${_LOG_DIR}/.fleet.proxy.stuck"
_PROXY_BACK="${_LOG_DIR}/.fleet.proxy.back"
_PROXY_TRY="${_LOG_DIR}/.fleet.proxy.try"
_NGX_ETC="/etc/nginx"
_PROXY_HOLD=0
_SELF_LOCK="/run/boa_nginx_fleet.lock"
_NGX_LOCK="/run/boa_nginx_config.lock"
_MODE="pass"

# The shipped exemption roster: the harvest detector's crawler and monitor list
# plus the allow-by-default AI classes and user-driven link previewers, which
# the AI policy governs with its own per-vendor aggregate limits. Set after the
# cnf is sourced so it cannot be clobbered. An operator _NGINX_FLEET_UA_EXEMPT
# ADDS to it and can never remove a shipped exemption; an invalid addition is
# dropped and the shipped roster alone applies.
_FLT_UA_EXEMPT_DEFAULT="Googlebot|Google-|GoogleOther|Google Favicon|Mediapartners-Google|AdsBot|Storebot-Google|bingbot|Applebot|DuckDuckBot|Yandex|Baiduspider|SeznamBot|PetalBot|Qwantbot|coccocbot|Yeti|Sogou|archive\.org_bot|facebookexternalhit|Twitterbot|LinkedInBot|Slackbot|Discordbot|TelegramBot|Pinterest|Site24x7|Pingdom|UptimeRobot|StatusCake|OAI-SearchBot|Claude-SearchBot|PerplexityBot|MistralAI-Index|YouBot|Google-CloudVertexBot|Kimi-SearchBot|ExaSearchBot|Amzn-SearchBot|meta-webindexer|LinkupBot|KeenableBot|ShapBot|ChatGPT-User|Claude-User|MistralAI-User|Meta-ExternalFetcher|Google-?Agent|Kimi-User|Amzn-User|OAI-AdsBot|DuckAssistBot|Google-Read-Aloud|Google-NotebookLM|Chrome Privacy Preserving Prefetch Proxy|WhatsApp|SkypeUriPreview|kakaotalk-scrap"
if [[ -n "${_NGINX_FLEET_UA_EXEMPT}" ]]; then
  _NGINX_FLEET_UA_EXEMPT="${_FLT_UA_EXEMPT_DEFAULT}|${_NGINX_FLEET_UA_EXEMPT}"
else
  _NGINX_FLEET_UA_EXEMPT="${_FLT_UA_EXEMPT_DEFAULT}"
fi

_fleet_usage() {
  sed -n '3,/^$/p' "$0" | sed 's/^# \{0,1\}//'
}

# Printable, short copy of an operator value for a CONFIG line.
_fleet_show() {
  printf '%s' "$1" | tr -cd '[:alnum:]._-' | cut -c1-24
}

_fleet_note() {
  echo "$*"
  if [[ "${_MODE}" != "replay" ]]; then
    echo "$(date '+%Y-%m-%d %H:%M:%S' 2> /dev/null) $*" >> "${_FLEET_LOG}" 2> /dev/null
  fi
}

_REPLAY_FLAGS=""
_REPLAY_ALLOW="${_CSF_ALLOW}"
_REPLAY_IGNORE="${_CSF_IGNORE}"
_REPLAY_DUMP=""
_REPLAY_ACTION="BAN"
_REPLAY_CRAWLER_ACTION=""
_REPLAY_STALE_ACTION=""
_REPLAY_HEAVY_ACTION="BAN"
_REPLAY_SE_DIR=""
_REPLAY_SE_ACTION="BAN"
_REPLAY_OPTS=0
_REPLAY_FILES=()
while (( $# )); do
  case "$1" in
    --replay)
      _MODE="replay"
      shift
      ;;
    --proxies)
      if (( $# > 1 )) || [[ "${_MODE}" != "pass" ]]; then
        echo "ERROR: --proxies takes no other option" >&2
        exit 1
      fi
      _MODE="proxies"
      shift
      ;;
    --flags|--allow|--ignore|--dump|--action|--crawler-action|--stale-action|--heavy-action|--se-dir|--se-action)
      if (( $# < 2 )); then
        echo "ERROR: $1 needs a value" >&2
        exit 1
      fi
      case "$1" in
        --flags)          _REPLAY_FLAGS="$2" ;;
        --allow)          _REPLAY_ALLOW="$2" ;;
        --ignore)         _REPLAY_IGNORE="$2" ;;
        --dump)           _REPLAY_DUMP="$2" ;;
        --action)         _REPLAY_ACTION="$2" ;;
        --crawler-action) _REPLAY_CRAWLER_ACTION="$2" ;;
        --stale-action)   _REPLAY_STALE_ACTION="$2" ;;
        --heavy-action)   _REPLAY_HEAVY_ACTION="$2" ;;
        --se-dir)         _REPLAY_SE_DIR="$2" ;;
        --se-action)      _REPLAY_SE_ACTION="$2" ;;
      esac
      _REPLAY_OPTS=1
      shift 2
      ;;
    -h|--help)
      _fleet_usage
      exit 0
      ;;
    *)
      if [[ "${_MODE}" != "replay" ]]; then
        echo "ERROR: unknown option: $1" >&2
        exit 1
      fi
      _REPLAY_FILES+=("$1")
      shift
      ;;
  esac
done
if [[ "${_MODE}" != "replay" ]] && (( _REPLAY_OPTS )); then
  echo "ERROR: --flags, --allow, --ignore, --dump, --action, --crawler-action, --stale-action, --heavy-action, --se-dir and --se-action need --replay" >&2
  exit 1
fi

# A bad override only discards the custom value; the job always runs on the
# shipped default, and an out-of-range value is as invalid as a non-number, so
# a typo can never turn the gates into a hair trigger.
_fleet_int() {
  local _name="$1" _def="$2" _min="$3" _max="$4" _val
  _val="${!_name}"
  if [[ ! "${_val}" =~ ^[0-9]{1,9}$ ]] || (( 10#${_val} < _min || 10#${_val} > _max )); then
    _fleet_note "CONFIG: ${_name}=$(_fleet_show "${_val}") is invalid, using ${_def}"
    printf -v "${_name}" '%s' "${_def}"
    return 0
  fi
  printf -v "${_name}" '%d' "$(( 10#${_val} ))"
}

_fleet_knobs() {
  _fleet_int _NGINX_FLEET_WINDOW 300 180 900
  _fleet_int _NGINX_FLEET_MIN_SPAN 180 60 900
  _fleet_int _NGINX_FLEET_TAIL_MB 64 8 512
  _fleet_int _NGINX_FLEET_IP_MIN 32 12 100000
  _fleet_int _NGINX_FLEET_REQ_MIN 48 24 1000000
  _fleet_int _NGINX_FLEET_SHARE_PCT 8 2 100
  _fleet_int _NGINX_FLEET_NOREF_PCT 95 50 100
  _fleet_int _NGINX_FLEET_UNIQ_PCT 80 50 100
  _fleet_int _NGINX_FLEET_UNIQ_MIN 200 100 1000000
  _fleet_int _NGINX_FLEET_BAD_PCT 90 0 100
  _fleet_int _NGINX_FLEET_ALLOW_PCT 20 1 100
  _fleet_int _NGINX_FLEET_CAND_IPS 16 4 100000
  _fleet_int _NGINX_FLEET_NET_MIN_IPS 2 2 1000
  _fleet_int _NGINX_FLEET_TTL 3600 600 86400
  _fleet_int _NGINX_FLEET_MEMBER_TTL 21600 600 604800
  _fleet_int _NGINX_FLEET_LARGE_IPS 200 100 100000
  _fleet_int _NGINX_FLEET_LARGE_TTL 2592000 3600 7776000
  _fleet_int _NGINX_FLEET_RELOAD_GAP 600 0 3600
  _fleet_int _NGINX_FLEET_MAX_FP 16 1 64
  _fleet_int _NGINX_FLEET_MAX_ENTRIES 20000 100 100000
  _fleet_int _NGINX_FLEET_HEAVY_PHP_S 180 60 100000
  _fleet_int _NGINX_FLEET_HEAVY_REQS 60 20 1000000
  _fleet_int _NGINX_FLEET_HEAVY_UNIQ_PCT 80 50 100
  _fleet_int _NGINX_FLEET_HEAVY_MAX_UAS 4 0 1000
  _fleet_int _NGINX_FLEET_SHAPE_MIN_REQS 10 5 1000
  if (( _NGINX_FLEET_MIN_SPAN > _NGINX_FLEET_WINDOW )); then
    _fleet_note "CONFIG: _NGINX_FLEET_MIN_SPAN exceeds _NGINX_FLEET_WINDOW, using 180"
    _NGINX_FLEET_MIN_SPAN=180
  fi
  case "${_NGINX_FLEET_DETECT}" in
    YES|NO) : ;;
    *)
      _fleet_note "CONFIG: _NGINX_FLEET_DETECT=$(_fleet_show "${_NGINX_FLEET_DETECT}") must be YES or NO, using YES"
      _NGINX_FLEET_DETECT="YES"
      ;;
  esac
  local _shp="${_NGINX_FLEET_SHAPE^^}"
  case "${_shp}" in
    YES|NO) _NGINX_FLEET_SHAPE="${_shp}" ;;
    *)
      _fleet_note "CONFIG: _NGINX_FLEET_SHAPE=$(_fleet_show "${_NGINX_FLEET_SHAPE}") must be YES or NO, using YES"
      _NGINX_FLEET_SHAPE="YES"
      ;;
  esac
  # The refusal ships on everywhere, so a typo must never switch it off
  # silently. Case is not significant; any other invalid address action falls
  # back to the shipped BAN with a CONFIG line, and an invalid crawler action
  # inherits the (already validated) address action.
  local _act="${_NGINX_FLEET_ACTION^^}" _cract="${_NGINX_FLEET_CRAWLER_ACTION^^}"
  local _stact="${_NGINX_FLEET_STALE_ACTION^^}" _hvact="${_NGINX_FLEET_HEAVY_ACTION^^}"
  case "${_act}" in
    REPORT|BAN) _NGINX_FLEET_ACTION="${_act}" ;;
    *)
      _fleet_note "CONFIG: _NGINX_FLEET_ACTION=$(_fleet_show "${_NGINX_FLEET_ACTION}") must be BAN or REPORT, using BAN"
      _NGINX_FLEET_ACTION="BAN"
      ;;
  esac
  case "${_cract}" in
    REPORT|BAN) _NGINX_FLEET_CRAWLER_ACTION="${_cract}" ;;
    "")
      _NGINX_FLEET_CRAWLER_ACTION="${_NGINX_FLEET_ACTION}"
      ;;
    *)
      _fleet_note "CONFIG: _NGINX_FLEET_CRAWLER_ACTION=$(_fleet_show "${_NGINX_FLEET_CRAWLER_ACTION}") must be BAN, REPORT or empty, inheriting _NGINX_FLEET_ACTION=${_NGINX_FLEET_ACTION}"
      _NGINX_FLEET_CRAWLER_ACTION="${_NGINX_FLEET_ACTION}"
      ;;
  esac
  case "${_stact}" in
    REPORT|BAN) _NGINX_FLEET_STALE_ACTION="${_stact}" ;;
    "")
      _NGINX_FLEET_STALE_ACTION="${_NGINX_FLEET_ACTION}"
      ;;
    *)
      _fleet_note "CONFIG: _NGINX_FLEET_STALE_ACTION=$(_fleet_show "${_NGINX_FLEET_STALE_ACTION}") must be BAN, REPORT or empty, inheriting _NGINX_FLEET_ACTION=${_NGINX_FLEET_ACTION}"
      _NGINX_FLEET_STALE_ACTION="${_NGINX_FLEET_ACTION}"
      ;;
  esac
  # The heavy scope inherits nothing: empty is the shipped BAN, and so is an
  # invalid value, with a CONFIG line.
  case "${_hvact}" in
    REPORT|BAN) _NGINX_FLEET_HEAVY_ACTION="${_hvact}" ;;
    "") _NGINX_FLEET_HEAVY_ACTION="BAN" ;;
    *)
      _fleet_note "CONFIG: _NGINX_FLEET_HEAVY_ACTION=$(_fleet_show "${_NGINX_FLEET_HEAVY_ACTION}") must be BAN or REPORT, using BAN"
      _NGINX_FLEET_HEAVY_ACTION="BAN"
      ;;
  esac
  # The second heavy stage ships on: empty is REFUSE, and so is an invalid
  # value, with a CONFIG line.
  local _hvses="${_NGINX_FLEET_HEAVY_SESSION^^}"
  case "${_hvses}" in
    REFUSE|PASS) _NGINX_FLEET_HEAVY_SESSION="${_hvses}" ;;
    "") _NGINX_FLEET_HEAVY_SESSION="REFUSE" ;;
    *)
      _fleet_note "CONFIG: _NGINX_FLEET_HEAVY_SESSION=$(_fleet_show "${_NGINX_FLEET_HEAVY_SESSION}") must be REFUSE or PASS, using REFUSE"
      _NGINX_FLEET_HEAVY_SESSION="REFUSE"
      ;;
  esac
  # The search engine check ships on: empty is BAN. An invalid value reports,
  # with a CONFIG line: whoever writes one wants something other than the
  # default, and a 429 to a real search engine is the one mistake this check
  # must not make. scan_nginx.sh reads the setting the same way.
  local _seact="${_NGINX_FLEET_SE_ACTION^^}" _serdns="${_NGINX_FLEET_SE_RDNS^^}"
  case "${_seact}" in
    BAN|REPORT|OFF) _NGINX_FLEET_SE_ACTION="${_seact}" ;;
    "") _NGINX_FLEET_SE_ACTION="BAN" ;;
    *)
      _fleet_note "CONFIG: _NGINX_FLEET_SE_ACTION=$(_fleet_show "${_NGINX_FLEET_SE_ACTION}") must be BAN, REPORT or OFF, using REPORT"
      _NGINX_FLEET_SE_ACTION="REPORT"
      ;;
  esac
  case "${_serdns}" in
    YES|NO) _NGINX_FLEET_SE_RDNS="${_serdns}" ;;
    "") _NGINX_FLEET_SE_RDNS="YES" ;;
    *)
      _fleet_note "CONFIG: _NGINX_FLEET_SE_RDNS=$(_fleet_show "${_NGINX_FLEET_SE_RDNS}") must be YES or NO, using YES"
      _NGINX_FLEET_SE_RDNS="YES"
      ;;
  esac
  # The stale scope widens the address scope's own refusal, so it is never
  # armed while the address scope is loosened to REPORT.
  if [[ "${_NGINX_FLEET_ACTION}" != "BAN" ]]; then
    _NGINX_FLEET_STALE_ACTION="REPORT"
  fi
}

# SECURITY: every byte after the first quote of a log line is attacker
# controlled. The program is a quoted here-doc, so the shell interpolates
# nothing into it; it opens the log and the store itself; its arguments are
# integers validated above, paths this script built and the operator pattern
# as base64. Agents travel base64 in the store, are compared with eq, and reach
# a fragment only after a strict printable-ASCII grammar check. Nothing derived
# from the log is ever used as a regex, a path or a shell word.
read -r -d '' _FLT_PL <<'_FLT_PERL_EOF'
use strict;
use warnings;
use MIME::Base64 ();
use Digest::MD5 ();
use Socket ();

my (%A, @FILES);
for my $arg (@ARGV) {
  my ($k, $v) = split /=/, $arg, 2;
  next unless defined $v;
  if ($k eq 'file') { push @FILES, $v; next; }
  $A{$k} = $v;
}
my $MODE = $A{mode} // 'pass';
my %K;
for my $k (qw(now window min_span tail_bytes ip_min req_min share_pct noref_pct uniq_pct
              uniq_min large_ips large_ttl
              bad_pct allow_pct cand_ips net_min_ips ttl member_ttl reload_gap max_fp
              max_entries since ban_a ban_n ban_s ban_h detect heavy_php_s heavy_reqs
              heavy_uniq_pct heavy_max_uas hv_session hv_map hv_two reload_at zones_at
              shape shape_min_reqs se_action se_map)) {
  my $v = $A{$k} // '0';
  $K{$k} = ($v =~ /\A[0-9]{1,12}\z/) ? $v + 0 : 0;
}
# Internal bounds, not knobs. KEY_MAX: nginx hashes an exact map key only when
# pointer + align8(len + 2) fits in map_hash_bucket_size minus a pointer. An
# older master render sets 192, so 174 bytes on x86_64, and a longer key fails
# the box-wide configtest there. MEM_MAX bounds one pass.
my $KEY_MAX = 174;
my $MEM_MAX = 2000;
my $MYIP = $A{myip} // '';
my @LOG;
# The stored fingerprints whose slot analyse gave to a busier one of their
# shape in this pass, for cap_fingerprints.
my %GIVE;
# The live heavy fragment's keys and their level, read by heavy_live, and the
# stored keys it left waiting for a reload.
my (%LIVEHV, %HVWAIT);

my $EXEMPT;
{
  my $src = MIME::Base64::decode_base64($A{exempt_b64} // '');
  my $def = MIME::Base64::decode_base64($A{exempt_default_b64} // '');
  $EXEMPT = eval { qr/$src/ } if length $src;
  unless (defined $EXEMPT) {
    push @LOG, 'CONFIG: _NGINX_FLEET_UA_EXEMPT is not a valid pattern, using the shipped roster' if length $src;
    $EXEMPT = eval { qr/$def/ };
  }
}

# A canonical base64 text (whole groups of four): an agent of one or two bytes,
# "-" for a heavy address that sent none, is two or three characters before
# its padding.
my $B64RE  = qr/\A(?=(?:.{4})+\z)[A-Za-z0-9+\/]{2,260}={0,2}\z/;
my $OCT    = qr/(?:25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])/;
my $V4RE   = qr/\A$OCT\.$OCT\.$OCT\.$OCT\z/;
my $NETRE  = qr/\A$OCT\.$OCT\z/;
my $HOSTRE = qr/\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*\z/;
# Map-safe agent grammar, applied to the lower-cased agent: printable ASCII,
# no double quote, apostrophe, backslash, dollar, brace, hash, pipe or angle
# bracket, first byte alphanumeric (never ~regex or \escape), no trailing
# space (nginx trims header values, so such a key could never match).
my $UARE   = qr/\A[a-z0-9][a-z0-9 ()\/;:.,_+=*!?~\@%&\[\]-]{0,173}(?<! )\z/;
# Map-safe route class: plain path text only, so a class with a space, a quote
# or a byte outside ASCII stays on the address refusal. A class that is only a
# language code is a front page (route_class shifts the code off any longer
# path), and the front page itself has no class text at all.
my $CLSRE  = qr/\A[a-z0-9_][a-z0-9._~+-]{0,63}\z/;
my $LANGRE = qr/\A[a-z]{2}(?:-[a-z]+)?\z/;
# The most route classes one fingerprint keeps, newest first.
my $CLS_MAX = 16;
my $LRE    = qr/\A"([^"]*)" (\S+) \[([^\]]+)\] "(\S+) (\S+)[^"]*" (\d{3}) \d+ \d+ \d+ "([^"]*)" "([^"]*)"/;
my %MON = (Jan=>1,Feb=>2,Mar=>3,Apr=>4,May=>5,Jun=>6,Jul=>7,Aug=>8,Sep=>9,Oct=>10,Nov=>11,Dec=>12);

sub show {
  my $x = shift // '';
  $x =~ tr/\x20-\x7e//cd;
  return substr($x, 0, 180);
}
sub b64 { return MIME::Base64::encode_base64($_[0], ''); }

# A = address scope, N = network scope, S = stale scope; each follows its own
# action knob.
sub scope_ban {
  my $s = shift;
  return ($s eq 'N' ? $K{ban_n} : $s eq 'S' ? $K{ban_s} : $K{ban_a}) ? 1 : 0;
}

sub days_from_civil {
  my ($y, $m, $d) = @_;
  $y -= 1 if $m <= 2;
  my $era = int($y / 400);
  my $yoe = $y - $era * 400;
  my $doy = int((153 * ($m > 2 ? $m - 3 : $m + 9) + 2) / 5) + $d - 1;
  my $doe = $yoe * 365 + int($yoe / 4) - int($yoe / 100) + $doy;
  return $era * 146097 + $doe - 719468;
}
my %TC;
sub ts_epoch {
  my $ts = shift;
  my $e = $TC{$ts};
  return $e if defined $e;
  $e = 0;
  if ($ts =~ m{\A(\d{2})/([A-Z][a-z]{2})/(\d{4}):(\d{2}):(\d{2}):(\d{2}) ([+-])(\d{2})(\d{2})\z} && $MON{$2}) {
    $e = days_from_civil($3, $MON{$2}, $1) * 86400 + $4 * 3600 + $5 * 60 + $6
       - ($7 eq '+' ? 1 : -1) * ($8 * 3600 + $9 * 60);
  }
  %TC = () if scalar(keys %TC) > 200000;
  return $TC{$ts} = $e;
}

# Where to read the log from: the last offset, found to within 64 KB and never
# before $lo, whose next line was written before $t. nginx writes this log
# unbuffered as each request ends, so its times rise but for the second its
# workers may disagree on. A line with no time read is passed over, and no time
# within 64 lines counts as late, so a doubt starts the read earlier.
sub log_from {
  my ($fh, $lo, $hi, $t) = @_;
  while ($hi - $lo > 65536) {
    my $mid = $lo + int(($hi - $lo) / 2);
    seek $fh, $mid, 0;
    <$fh>;
    my $e;
    for (1 .. 64) {
      my $l = <$fh>;
      last unless defined $l && substr($l, -1) eq "\n";
      my ($ts) = $l =~ /\[([^\]]+)\]/ or next;
      last if ($e = ts_epoch($ts));
    }
    if ($e && $e < $t) { $lo = $mid; } else { $hi = $mid; }
  }
  return $lo;
}

sub v6bin {
  my $a = shift;
  return undef unless defined $a && $a =~ /\A[0-9A-Fa-f:.]{2,45}\z/ && $a =~ /:/;
  return Socket::inet_pton(Socket::AF_INET6(), $a);
}
sub prefix_eq {
  my ($x, $y, $bits) = @_;
  my $full = int($bits / 8);
  return 0 if substr($x, 0, $full) ne substr($y, 0, $full);
  my $rem = $bits % 8;
  return 1 unless $rem;
  my $m = (0xFF << (8 - $rem)) & 0xFF;
  return ((ord(substr($x, $full, 1)) & $m) == (ord(substr($y, $full, 1)) & $m)) ? 1 : 0;
}
# Client address: the last token of the first field, the scan_nginx rule. Only
# a valid public address is returned; loopback is the wild-ssl backend's copy
# of a request already logged at the front with the real client.
sub client_ip {
  my @t = split /[,\s]+/, shift;
  my $ip = $t[-1] // return undef;
  if ($ip =~ $V4RE) {
    return undef if $ip =~ /\A(?:0\.|10\.|127\.|169\.254\.|192\.168\.|172\.(?:1[6-9]|2[0-9]|3[01])\.)/;
    return $ip;
  }
  my $b = v6bin($ip) // return undef;
  my $f = ord(substr($b, 0, 1));
  my $s = ord(substr($b, 1, 1));
  return undef if ($f & 0xFE) == 0xFC || ($f == 0xFE && ($s & 0xC0) == 0x80)
    || $b eq ("\0" x 15) . "\1" || $b eq "\0" x 16;
  return lc $ip;
}

# The server's own addresses: the found address and every address an
# interface holds, as the bash side listed them.
my (%OWN4, %OWN6);
sub load_own {
  for my $t ($MYIP, split /,/, shift // '') {
    next unless defined $t && length $t;
    if ($t =~ $V4RE) { $OWN4{$t} = 1; next; }
    my $b = v6bin($t);
    $OWN6{$b} = 1 if defined $b;
  }
}
sub is_own {
  my $ip = shift;
  return 1 if $OWN4{$ip};
  return 0 unless %OWN6 && $ip =~ /:/;
  my $b = v6bin($ip);
  return (defined $b && $OWN6{$b}) ? 1 : 0;
}

# Entries guest-water.sh writes for a search engine's crawlers carry its tag.
# They exempt like any other, but such an address is a crawler, not an edge
# network, so it never counts towards the edge share, and it clears its own
# engine's name alone. The value is that engine's letter, or 1.
my %WLTAG = (googlebot => 'g', googlespecial => 'g', microsoft => 'b');
sub wl_kind { return $_[0] =~ /#\s*(googlebot|googlespecial|microsoft) ips\s*\z/ ? $WLTAG{$1} : 1; }
sub wl_both { return ($_[0] // $_[1]) eq $_[1] ? $_[1] : $_[0] eq '1' || $_[1] eq '1' ? 1 : 'gb'; }
my (%WL4, %WL16, @WLC4, @WL6, %WLC);
sub load_allow {
  my ($csf, $w6, $ign) = @_;
  # csf.ignore lists the addresses lfd never blocks, one address or CIDR a
  # line: the same first-field form, trusted alike.
  for my $list ($csf, $ign) {
    next unless defined $list && length $list;
    open my $fh, '<', $list or next;
    while (my $l = <$fh>) {
      next if $l =~ /\A\s*#/;
      # An address named only in a comment is not an allow.
      my $wk = wl_kind($l);
      $l =~ s/#.*//s;
      # s=A.B.C.D[/N] anywhere, else a plain first-field A.B.C.D[/N]: csf's full
      # allow for every port and direction, trusted as guest-fire trusts it.
      # Destination-only d= rules name a server this box calls and stay out.
      my ($ad, $bits);
      if ($l =~ /s=([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)(?:\/([0-9]+))?/) {
        ($ad, $bits) = ($1, $2);
      } elsif ($l =~ /\A\s*([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)(?:\/([0-9]+))?(?:\s|\z)/) {
        ($ad, $bits) = ($1, $2);
      } else {
        next;
      }
      my @o = split /\./, $ad;
      next if grep { $_ > 255 } @o;
      my $n = ($o[0] << 24) + ($o[1] << 16) + ($o[2] << 8) + $o[3];
      if (!defined $bits || $bits == 32) {
        my $w4 = "$o[0].$o[1].$o[2].$o[3]";
        $WL4{$w4} = wl_both($WL4{$w4}, $wk);
        $WL16{"$o[0].$o[1]"} = 1;
        next;
      }
      next if $bits < 1 || $bits > 31;
      my $m = (0xFFFFFFFF << (32 - $bits)) & 0xFFFFFFFF;
      push @WLC4, [$n & $m, $m, $wk];
    }
    close $fh;
  }
  if (defined $w6 && length $w6 && open my $fh, '<', $w6) {
    while (my $l = <$fh>) {
      my $wk = wl_kind($l);
      $l =~ s/#.*//s;
      $l =~ s/\s+//g;
      next unless length $l;
      my ($ad, $bits) = split m{/}, $l, 2;
      $bits = 128 unless defined $bits;
      next unless $bits =~ /\A[0-9]{1,3}\z/ && $bits >= 1 && $bits <= 128;
      my $p = v6bin($ad) // next;
      push @WL6, [$p, $bits, $wk];
    }
    close $fh;
  }
}
# An address listed in csf.allow, csf.ignore or web6.allow: 1, or 2 when every
# entry that covers it is a search engine's.
sub is_listed {
  my $ip = shift;
  return $WLC{$ip} if exists $WLC{$ip};
  my $r = 0;
  if ($ip =~ /:/) {
    my $b = v6bin($ip);
    if (defined $b) {
      for my $e (@WL6) {
        next unless prefix_eq($b, $e->[0], $e->[1]);
        $r = $e->[2] eq '1' ? 1 : 2;
        last if $r == 1;
      }
    }
  } else {
    $r = $WL4{$ip} eq '1' ? 1 : 2 if $WL4{$ip};
    if ($r != 1) {
      my @o = split /\./, $ip;
      my $n = ($o[0] << 24) + ($o[1] << 16) + ($o[2] << 8) + $o[3];
      for my $e (@WLC4) {
        next unless ($n & $e->[1]) == $e->[0];
        $r = $e->[2] eq '1' ? 1 : 2;
        last if $r == 1;
      }
    }
  }
  %WLC = () if scalar(keys %WLC) > 500000;
  return $WLC{$ip} = $r;
}
sub is_wl {
  my $ip = shift;
  return is_own($ip) ? 1 : is_listed($ip);
}
# A /16 that holds any trusted entry is never banned as a network.
sub net_trusted {
  my $nt = shift;
  return 1 if $WL16{$nt};
  my ($a, $b) = split /\./, $nt;
  my $n16 = ($a << 24) + ($b << 16);
  for my $e (@WLC4) {
    my $m = $e->[1] & 0xFFFF0000;
    return 1 if ($e->[0] & $m) == ($n16 & $m);
  }
  if ($MYIP =~ /\A(\d+\.\d+)\./) { return 1 if $1 eq $nt; }
  return 0;
}

sub internal_host {
  return $_[0] =~ /(?:\A|\.)files\.(?:boa\.io|o8\.io|host8\.biz|aegir\.cc|aegir\.biz|aoboshi\.com)\z/ ? 1 : 0;
}
# Route class: the first path segment after an optional language prefix, on
# the path nginx itself would route (percent-decoded, slashes merged, dot
# segments resolved, lower-cased), so case or encoding games on the first
# segment cannot split one crawl into many small classes. The zones file's
# $boa_fleet_cls map takes the same class from $uri, nginx's own normalised
# path, to refuse a fingerprint by class: keep the two in step.
sub route_class {
  my $p = shift;
  $p =~ s/[?#].*\z//s;
  $p =~ s{\A[A-Za-z][A-Za-z0-9+.-]*://[^/]*}{};
  $p = '/' if $p eq '';
  return undef unless substr($p, 0, 1) eq '/';
  $p =~ s/%([0-9A-Fa-f]{2})/chr(hex($1))/ge;
  $p = lc $p;
  my $trail = $p =~ m{/\z} ? 1 : 0;
  my @out;
  for my $s (split m{/+}, $p) {
    next if $s eq '' || $s eq '.';
    if ($s eq '..') { pop @out; next; }
    push @out, $s;
  }
  shift @out if @out && $out[0] =~ $LANGRE && (@out > 1 || $trail);
  my $c = substr($out[0] // '', 0, 64);
  # Dot names and machine-standard files belong to other controls.
  return undef if $c =~ /\A\./ || $c =~ /\A(?:robots\.txt|sitemap\.xml|favicon\.ico|ads\.txt|apple-app-site-association)\z/;
  return $c;
}
my %EXC;
sub exempt_ua {
  my $u = shift;
  return $EXC{$u} if exists $EXC{$u};
  %EXC = () if scalar(keys %EXC) > 100000;
  return $EXC{$u} = (defined $EXEMPT && $u =~ $EXEMPT) ? 1 : 0;
}
# Record: [epoch, ip, host, ua_lc, ua, class, noref, status, target, exempt,
# php, php_s, heavy, heavy_exempt, forged]
# ip is '' and class undef when the line may be enforced but never counted.
# heavy is 1 when the line may count toward the heavy scope: a public client
# on a valid vhost, any agent, even none.
# exempt and heavy_exempt go by the agent's name alone; forged names the
# crawler it claims to be from an address that is not its own (se_forged),
# and only the heavy scope reads it.
# php and php_s: an upstream time in ut makes a PHP request costing the sum of
# its times; "-" (nginx answered it itself) none, and so does a line without
# the field, whose request time cannot tell a refusal or a 404 from PHP.
# Both are read only after the agent field: every earlier byte is the
# client's, and a value is taken only in the form nginx writes it.
my $UTRE = qr/ ut="([0-9.,: -]*)"/;
sub build_rec {
  my $l = shift;
  my ($ipf, $host, $ts, undef, $target, $st, $ref, $ua) = $l =~ $LRE or return undef;
  my $rest = substr($l, $+[0]);
  my $e = ts_epoch($ts) or return undef;
  $host = lc $host;
  my $ip = client_ip($ipf) // '';
  my $hv = ($ip ne '' && length($host) <= 120 && $host =~ $HOSTRE && !internal_host($host)) ? 1 : 0;
  my $cls;
  if ($hv && $ua ne '' && $ua ne '-') {
    $cls = route_class($target);
  }
  my ($php, $sec) = (0, 0);
  if ($hv) {
    if ($rest =~ $UTRE) {
      my $u = $1;
      for my $t ($u =~ /([0-9]{1,6}\.[0-9]{1,6})/g) { $sec += $t; $php = 1; }
    }
  }
  return [$e, $ip, $host, lc $ua, $ua, $cls, ($ref eq '-' || $ref eq '') ? 1 : 0, $st, $target,
          defined $cls ? exempt_ua($ua) : 0, $php, $sec, $hv, $hv ? exempt_ua($ua) : 0,
          $hv ? se_forged($ua, $ip, $rest) : ''];
}
# Scope from the lower-cased agent. Anything browser-shaped, and anything that
# does not name itself a crawler, gets the per-address scope; only a
# self-declared crawler that is not browser-shaped gets the /16 scope.
my $CRAWLRE = qr/bot|crawl|spider|slurp|scrap|headless/;
sub scope_of {
  my $u = shift;
  return 'A' if $u =~ m{\Amozilla/5\.0 \([^()]+\) (?:applewebkit/[0-9.]+ \(khtml, like gecko\)|gecko/[0-9]+ )};
  return 'N' if $u =~ $CRAWLRE || $u =~ /https?:/;
  return 'A';
}
# In the network scope by a crawler's name, not only by a URL in the agent: an
# app or a service often names itself with one. The word counts in a URL's path
# (/bot.html) but not in its host or a mail domain (robotics.example), nor
# inside the other words apps are named with (abbott, talbot, cubot,
# skyscraper, scrapbook).
my $CRAWLNAME = qr/(?<!\bcu)(?<!\bab)(?<!\btal)bots?(?![a-z])|\bbotify|crawl|spider|slurp|(?<!\bsky)scrap(?!book)|headless/;
sub names_crawler {
  my $u = shift;
  return 0 unless scope_of($u) eq 'N';
  $u =~ s{(?:https?://|\@)[^/\s;,()]*}{ }g;
  return $u =~ $CRAWLNAME ? 1 : 0;
}
# The shape of a lower-cased browser agent: the agent with N for its version
# of Chrome, Edge, Firefox, Opera or Safari and all else as sent, above all the
# system it names. None ('') for an agent that is not browser-shaped, and none
# for one with a crawler's word or a URL in it: the browser-shaped agent of a
# search engine (Googlebot's for phones) rotates its version too. Only to group
# agents by; what is refused is always an exact agent.
my %SHAPE_C;
sub shape_of {
  my $u = shift;
  return $SHAPE_C{$u} if exists $SHAPE_C{$u};
  %SHAPE_C = () if scalar(keys %SHAPE_C) > 100000;
  my $s = '';
  if ($u =~ m{\Amozilla/5\.0 \([^()]+\) (?:applewebkit/[0-9.]+ \(khtml, like gecko\)|gecko/[0-9]+ )}
      && $u !~ $CRAWLRE && $u !~ /https?:/) {
    $s = $u;
    $s =~ s{\b(chrome/|firefox/|version/|edg/|opr/|rv:)[0-9.]+}{$1N}g;
  }
  return $SHAPE_C{$u} = $s;
}

# Chrome desktop stable release dates by major, from Chrome's own release
# schedule (the day it shipped where that was later than planned). A major
# missing here because it is newer than the last row is never stale:
# extending the table is what moves the bound forward, so a table that falls
# behind fails toward refusing less, never more. Majors older than the first
# row reached stable before it and are all well over a year old.
my $CHROME_STABLE = '
  100:2022-03-29 101:2022-04-26 102:2022-05-24 103:2022-06-21 104:2022-08-02
  105:2022-08-30 106:2022-09-27 107:2022-10-25 108:2022-11-29 109:2023-01-10
  110:2023-02-07 111:2023-03-07 112:2023-04-04 113:2023-05-02 114:2023-05-30
  115:2023-07-18 116:2023-08-15 117:2023-09-12 118:2023-10-10 119:2023-10-31
  120:2023-12-05 121:2024-01-23 122:2024-02-20 123:2024-03-19 124:2024-04-16
  125:2024-05-15 126:2024-06-11 127:2024-07-23 128:2024-08-21 129:2024-09-17
  130:2024-10-15 131:2024-11-12 132:2025-01-14 133:2025-02-04 134:2025-03-04
  135:2025-04-01 136:2025-04-29 137:2025-05-27 138:2025-06-24 139:2025-08-05
  140:2025-09-02 141:2025-09-30 142:2025-10-28 143:2025-12-02 144:2026-01-13
  145:2026-02-10 146:2026-03-10 147:2026-04-07 148:2026-05-05 149:2026-06-02
  150:2026-06-30 151:2026-07-29 152:2026-08-25 153:2026-09-08 154:2026-09-22
  155:2026-10-06 156:2026-10-20
';
my (%CHROME_DAY, $CHROME_FIRST);
for my $p (split ' ', $CHROME_STABLE) {
  my ($m, $y, $mo, $d) = $p =~ /\A([0-9]+):([0-9]{4})-([0-9]{2})-([0-9]{2})\z/ or next;
  $CHROME_DAY{$m} = days_from_civil($y, $mo + 0, $d + 0);
  $CHROME_FIRST = $m if !defined $CHROME_FIRST || $m < $CHROME_FIRST;
}
# The last major each old system can run, so a machine that cannot update
# further is never stale: Windows Vista 49 (on XP it is stale by its
# platform, below), 7 and 8.1 109; macOS
# 10.9 67, 10.10 87 or 88 (Google's notes and the build disagree), 10.11 and
# 10.12 103, 10.13 and 10.14 116, 10.15 128, 11 138, 12 150; Android 4.1 to
# 4.3 71, 4.4 81, 5 95, 6 106, 7 119, 8 and 9 138. Pinned by major alone:
# since Chrome 107 every desktop reports the same Windows and macOS version,
# so the platform token cannot tell an old system from a current one.
my %CHROME_PIN = map { $_ => 1 } qw(49 67 71 81 87 88 95 103 106 109 116 119 128 138 150);
# Firefox release dates by major from 100 on, from Mozilla's own data
# (product-details.mozilla.org/1.0/firefox_history_major_releases.json), read
# as Chrome's table is: a major newer than the last row is never stale. Any
# major before 100 is, but the pinned ones.
my $FIREFOX_STABLE = '
  100:2022-05-03 101:2022-05-31 102:2022-06-28 103:2022-07-26 104:2022-08-23
  105:2022-09-20 106:2022-10-18 107:2022-11-15 108:2022-12-13 109:2023-01-17
  110:2023-02-14 111:2023-03-14 112:2023-04-11 113:2023-05-09 114:2023-06-06
  115:2023-07-04 116:2023-08-01 117:2023-08-29 118:2023-09-26 119:2023-10-24
  120:2023-11-21 121:2023-12-19 122:2024-01-23 123:2024-02-20 124:2024-03-19
  125:2024-04-16 126:2024-05-14 127:2024-06-11 128:2024-07-09 129:2024-08-06
  130:2024-09-03 131:2024-10-01 132:2024-10-29 133:2024-11-26 134:2025-01-07
  135:2025-02-04 136:2025-03-04 137:2025-04-01 138:2025-04-29 139:2025-05-27
  140:2025-06-24 141:2025-07-22 142:2025-08-19 143:2025-09-16 144:2025-10-14
  145:2025-11-11 146:2025-12-09 147:2026-01-13 148:2026-02-24 149:2026-03-24
  150:2026-04-21 151:2026-05-19 152:2026-06-16 153:2026-07-21 154:2026-08-18
  155:2026-09-01 156:2026-09-15 157:2026-09-29 158:2026-10-13 159:2026-10-27
  160:2026-11-10 161:2026-11-24 162:2026-12-08
';
my %FIREFOX_DAY;
for my $p (split ' ', $FIREFOX_STABLE) {
  my ($m, $y, $mo, $d) = $p =~ /\A([0-9]+):([0-9]{4})-([0-9]{2})-([0-9]{2})\z/ or next;
  $FIREFOX_DAY{$m} = days_from_civil($y, $mo + 0, $d + 0);
}
# The extended-support majors from 100 on, never stale by date: a user who
# chose one runs it for a year or more, updated, and the last Firefox of an
# old system is mostly one of them (115 on Windows 7 to 8.1 and on macOS 10.12
# to 10.14). Before 100 only the last releases of old systems are kept: 52 on
# Windows Vista (on XP it is stale by its platform, below) and 78 on OS X 10.9
# to 10.11. Add each new extended-support major with its row.
my %FIREFOX_PIN = map { $_ => 1 } qw(52 78 102 115 128 140 153);
# The one old system whose last Firefox is no extended-support major: Mozilla
# ended Firefox for 32-bit Linux with 144. Since 127 it reports x86_64 there
# too, so 144 is kept on any Linux; on Windows and macOS it goes by its date.
my $FIREFOX_LINUX32 = 144;
# Long dead, so stale on any date: Internet Explorer, by its MSIE or Trident
# token (the desktop app was retired on 15 June 2022), and anything on
# Windows NT 5.x, XP and Server 2003 (extended support ended on 8 April 2014
# and 14 July 2015; their last browsers, Chrome 49 and Firefox 52 ESR, had
# their last updates in 2016 and 2018). No later date changes this, so it
# needs no maintenance as Chrome's table above does.
my $DEAD_RE = qr/\bmsie [0-9]|\btrident\/[0-9]|\bwindows nt 5\.[0-9]/;
my %STALE_C;
# Lower-cased agent: true for a desktop or Android Chrome or Edge more than
# a year past its major's stable release, or a desktop Firefox more than a
# year past its own or before 100, on a platform whose browser follows the
# user, and for any agent of the long-dead browsers and systems above. A
# self-declared crawler is never stale. $now is the pass's own clock, so a
# replay judges each minute by its own date.
sub stale_agent {
  my ($u, $now) = @_;
  my $day = int($now / 86400);
  my $ck = "$day\x1f$u";
  return $STALE_C{$ck} if exists $STALE_C{$ck};
  %STALE_C = () if scalar(keys %STALE_C) > 100000;
  my $r = 0;
  if ($u =~ $DEAD_RE && $u !~ /bot|crawl|spider|slurp|scrap|headless|https?:/) {
    $r = 1;
  } elsif ($u =~ m{\Amozilla/5\.0 \(([^()]+)\) (?:applewebkit/[0-9.]+ \(khtml, like gecko\)|gecko/[0-9]+ )}
      && $u !~ /bot|crawl|spider|slurp|scrap|headless|https?:/) {
    my $plat = $1;
    if ($plat !~ /iphone|ipad|ipod|; wv\z|\bcros\b|smart-?tv|web0s|tizen|\btv\b/) {
      if ($u =~ m{\) chrome/([0-9]{1,4})\.[0-9.]+ (?:mobile )?safari/537\.36(?: edg/[0-9.]+)?\z}) {
        my $m = $1 + 0;
        if (!$CHROME_PIN{$m} && defined $CHROME_FIRST) {
          if ($m < $CHROME_FIRST) {
            $r = 1;
          } elsif (defined $CHROME_DAY{$m}) {
            $r = ($day - $CHROME_DAY{$m} > 365) ? 1 : 0;
          }
        }
      } elsif ($u =~ m{ gecko/[0-9]+ firefox/([0-9]{1,4})\.[0-9.]+\z}) {
        my $m = $1 + 0;
        if (!$FIREFOX_PIN{$m} && !($m == $FIREFOX_LINUX32 && $plat =~ /\blinux\b/)) {
          $r = 1 if $m < 100 || (defined $FIREFOX_DAY{$m} && $day - $FIREFOX_DAY{$m} > 365);
        }
      }
    }
  }
  return $STALE_C{$ck} = $r;
}
# The scope a declared agent is stored and enforced under. A self-declared
# crawler keeps the network scope; any other agent takes the stale scope while
# it is stale and that scope is armed, the address scope otherwise. A stored
# scope is re-judged, so a fleet that outlives its agent's first year moves to
# the stale scope without waiting for its fingerprint to expire. Only a hand
# stores an agent of the network scope in another one: that entry is kept as
# it is, so one refused from any address (S) is never made narrower.
sub eff_scope {
  my ($ual, $now, $stored) = @_;
  my $own = scope_of($ual);
  $stored //= $own;
  return 'N' if $stored eq 'N';
  return $stored if $own eq 'N';
  return ($K{ban_s} && stale_agent($ual, $now)) ? 'S' : 'A';
}
# Members are recorded per address for both browser scopes.
sub member_kind { return $_[0] eq 'N' ? 'N' : 'A'; }
# A route class the fingerprint may be refused on: one an exact key can
# carry, never a front page.
sub class_ok {
  my $c = shift // return 0;
  return ($c =~ $CLSRE && $c !~ $LANGRE) ? 1 : 0;
}

sub analyse {
  my ($recs, $cut, $now, $stored, $mem) = @_;
  $stored //= {};
  $mem //= {};
  %GIVE = ();
  my (%hn, %kn, %kip, %knr, %kurl, %kbad, %kwl, %gip, %gnr, %gwl, %gex, %orig);
  my (%gn, %gnrt, %gurl, %gbad, %gphp, %rn, %rip, %rurl, %rcls, %kref, %kown, %b64);
  my $rcap = $K{heavy_php_s} / 10;
  # Whether its own stored fingerprint refuses an agent on a class: the stale
  # scope on any, the address scope where the class is stored for it and, given
  # the address, where that is listed.
  my $own = sub {
    my ($host, $ual, $cls, $ip) = @_;
    my $b = $b64{$ual} //= b64($ual);
    my $F = $stored->{"$host|$b"};
    return 0 unless $F && $F->[0] > $now;
    return 1 if $F->[1] eq 'S' || ($mem->{"C|$host|$cls|$b"} // 0) > $now;
    return defined $ip && ($mem->{"A|$host|$ip|$b"} // 0) > $now ? 1 : 0;
  };
  for my $r (@$recs) {
    next if $r->[0] < $cut || $r->[0] > $now;
    my $host = $r->[2];
    my $g = $host . "\x1f" . $r->[3];
    # On any path, robots.txt too, which has no route class. The names the
    # search engine check judges are exempt in any spelling: the roster is
    # case-sensitive, but nginx compares a key without case.
    $gex{$g} = 1 if $r->[13];
    $gex{$g} = 1 if $K{se_action} && se_claim($r->[4]) ne '';
    next unless defined $r->[5];
    $hn{$host}++;
    my $k = $g . "\x1f" . $r->[5];
    my $ip = $r->[1];
    if (my $w = is_wl($ip)) {
      if ($w == 1) { $gwl{$g}{$ip} = 1; $kwl{$k}{$ip} = 1; }
      next;
    }
    my $bad = ($r->[7] =~ /\A5/ || $r->[7] eq '444') ? 1 : 0;
    $kn{$k}++;
    $kip{$k}{$ip} += $r->[6];
    $knr{$k} += $r->[6];
    # Asked of a shape below: 1 refused by its own fingerprint, 2 not.
    my $mine = $K{shape} && $r->[7] eq '429' ? $own->($host, $r->[3], $r->[5], $ip) : 0;
    $kown{$k} += $mine;
    $kurl{$k}{$r->[8]} |= $mine ? 1 : 2;
    $kbad{$k} += $bad;
    $gip{$g}{$ip}++;
    $gnr{$g}{$ip} += $r->[6];
    $gn{$g}++;
    $gnrt{$g} += $r->[6];
    $gurl{$g}{$r->[8]} = 1;
    $gbad{$g} += $bad;
    # At most a tenth of the cost asked below for one request: one that ran
    # into the time limit would be worth all of it.
    $gphp{$g} += $r->[11] > $rcap ? $rcap : $r->[11];
    $orig{$g} //= $r->[4];
    # The refused requests, counted again on their own for the holds below.
    if ($r->[7] eq '429') {
      $rn{$g}++;
      $rip{$g}{$ip} = 1;
      $rurl{$g}{$r->[8]} = 1;
      $rcls{$g}{$r->[5]} += $r->[6];
      $kref{$k}++;
    }
  }
  my %decl;
  # Every gate but the agent key and the scope, shared by the per-class, the
  # all-routes and the hold tests. Returns the stat line, or undef with any
  # log line already written ($quiet writes none). $nd, when given, is the
  # count of requests the no-Referer count $nr is out of. $crawl is 1 in the
  # test of a crawler over all its routes, which asks no no-Referer share, and
  # 2 in its hold, which asks no distinct-URL share either.
  my %said;
  my $gates = sub {
    my ($host, $g, $label, $n, $ni, $nr, $nu, $nb, $wl, $nd, $quiet, $crawl) = @_;
    $nd //= $n;
    $crawl //= 0;
    return undef if $n < $K{req_min} || $ni < $K{ip_min};
    return undef if 100 * $n < $K{share_pct} * $hn{$host};
    return undef if !$nd || (!$crawl && 100 * $nr < $K{noref_pct} * $nd);
    # The distinct-URL share or, for a stale browser agent, that many distinct
    # URLs whatever their share: a crawl that revisits paged listings from
    # other addresses still asks for hundreds of pages. Never for a current
    # agent: every user of one app sends its one exact string with no Referer,
    # rereading the same listings while opening many items.
    return undef if 100 * $nu < $K{uniq_pct} * $n && $crawl != 2
      && !($K{uniq_min} && $nu >= $K{uniq_min} && stale_agent((split /\x1f/, $g, 2)[1], $now));
    # A cohort almost all answered 444 or 5xx is already refused (banned
    # members, a scanner the bad-path rules answer). A partial refusal, such
    # as the localized in-flight cap shedding the fleet itself, or a backend
    # it pushes into 502s, must not hide it while it still reaches PHP.
    return undef if 100 * $nb > $K{bad_pct} * $n;
    my $stat = sprintf('class=%s ips=%d reqs=%d share=%d%% noref=%d%% uniq=%d%% bad=%d%% urls=%d',
      $label, $ni, $n, int(100 * $n / $hn{$host}), int(100 * $nr / $nd),
      int(100 * $nu / $n), int(100 * $nb / $n), $nu);
    if ($gex{$g}) {
      $said{$g} = 1;
      push @LOG, "EXEMPT host=$host $stat ua=" . show($orig{$g}) unless $quiet;
      return undef;
    }
    if (100 * $wl >= $K{allow_pct} * ($wl + $ni)) {
      $said{$g} = 1;
      push @LOG, "REALIP-SUSPECT host=$host $stat whitelisted=$wl ua=" . show($orig{$g}) unless $quiet;
      return undef;
    }
    return $stat;
  };
  my (%dcls, %dips);
  for my $k (keys %kn) {
    my ($host, $ual, $cls) = split /\x1f/, $k, 3;
    my $g = $host . "\x1f" . $ual;
    my $ni = scalar keys %{$kip{$k}};
    my $stat = $gates->($host, $g, '/' . show($cls), $kn{$k}, $ni, $knr{$k},
      scalar(keys %{$kurl{$k}}), $kbad{$k} // 0, scalar(keys %{$kwl{$k} // {}})) // next;
    $dcls{$g}{$cls} = 1;
    $dips{$g} = $ni if $ni > ($dips{$g} // 0);
    $decl{$g} = [$kn{$k}, $stat, 0] if !$decl{$g} || $kn{$k} > $decl{$g}[0];
  }
  # A fleet that sends many versions of one browser splits its requests over
  # as many agents, each under the gates. So the agents of one shape
  # (shape_of) are also tested together on each route class, whether or not
  # one of them passed alone, and those that did not are declared by it. An
  # exempt agent is none of them and counts for nothing here.
  if ($K{shape}) {
    my (%sk, %wk, %mem, %sum, %seat, @said);
    for my $k (keys %kn, grep { !$kn{$_} } keys %kwl) {
      my ($host, $ual, $cls) = split /\x1f/, $k, 3;
      next if $gex{"$host\x1f$ual"};
      my $sh = shape_of($ual);
      push @{($kn{$k} ? \%sk : \%wk)->{"$host\x1f$sh\x1f$cls"}}, $k if length $sh;
    }
    for my $x (sort keys %sk) {
      my @k = sort @{$sk{$x}};
      next if @k < 2;
      # Nothing to declare or renew without one that could be a member.
      next unless grep { $kn{$_} >= $K{shape_min_reqs} && 100 * $knr{$_} >= $K{noref_pct} * $kn{$_} } @k;
      my ($host, $sh, $cls) = split /\x1f/, $x, 3;
      my ($n, $nr, $nb, $nf, $nref, $nheld) = (0) x 6;
      my (%ip, %wl, %url, %furl, %hurl, %ourl, %is);
      for my $k (@k) {
        my (undef, $ual) = split /\x1f/, $k, 3;
        my $old = stale_agent($ual, $now);
        my $live = $own->($host, $ual, $cls);
        # A stored one still comes when it is a member by its own requests, as
        # below, and asks for one page in four.
        my $held = $live && $kn{$k} >= $K{shape_min_reqs} && 100 * $knr{$k} >= $K{noref_pct} * $kn{$k}
          && 4 * keys(%{$kurl{$k}}) >= $kn{$k} ? 1 : 0;
        $is{$k} = [$old, $live, $held];
        if ($held) {
          $nheld += $kn{$k};
          $hurl{$_} = 1 for keys %{$kurl{$k}};
        }
        $n += $kn{$k};
        $nref += $kref{$k} // 0;
        # What its own fingerprint refused is left out of the distinct URLs, for
        # a refused fleet asks for the same pages again. What another guard
        # refused is counted.
        $nf += $kn{$k} - $kown{$k};
        $nr += $knr{$k};
        $nb += $kbad{$k} // 0;
        $ip{$_} = 1 for keys %{$kip{$k}};
        $url{$_} = 1 for keys %{$kurl{$k}};
        $furl{$_} = 1 for grep { $kurl{$k}{$_} & 2 } keys %{$kurl{$k}};
        next unless $old;
        $ourl{$_} = 1 for keys %{$kurl{$k}};
      }
      $wl{$_} = 1 for map { keys %{$kwl{$_} // {}} } @k, @{$wk{$x} // []};
      next if $n < $K{req_min};
      # A member not stored for this class yet asks all the gates of the shape.
      # The share of distinct URLs is that of the requests its stored members
      # were not refused. The other way past that gate, a count of them, is
      # open to outdated agents only, by their own. $new: 2 any member, 1 an
      # outdated one, 0 none.
      my $nu = scalar keys %url;
      my $wide = 100 * keys(%furl) >= $K{uniq_pct} * $nf;
      my $new = 100 * $nr < $K{noref_pct} * $n ? 0 : $wide ? 2 : $K{uniq_min} && keys(%ourl) >= $K{uniq_min} ? 1 : 0;
      # A stored one is renewed while the shape passes the others and it is a
      # member by itself: with every busy agent refused the rest is too little
      # to judge by, and visitors on the versions of the day send Referers. But
      # a refused fleet asks for a page two to four times in the window, and
      # those who read a few pages, or watch one, would renew it for good: so
      # those that still come must ask for one page in four together too.
      my $keep = 4 * keys(%hurl) >= $nheld ? 1 : 0;
      $orig{"$host\x1f$sh"} //= $sh;
      my $stat = $gates->($host, "$host\x1f$sh", '/' . show($cls), $n, scalar(keys %ip), $nr, $nu, $nb,
        scalar(keys %wl), undef, $new ? 0 : 1, 2) // next;
      my ($old_in, @m) = (0);
      for my $k (@k) {
        my (undef, $ual) = split /\x1f/, $k, 3;
        my $g = "$host\x1f$ual";
        my ($old, $live, $held) = @{$is{$k}};
        if ($dcls{$g} && $dcls{$g}{$cls}) { $old_in ||= $old; next; }
        # What could be refused nowhere by its declaration takes no slot.
        next unless map_safe($ual) && (class_ok($cls) || ($old && $K{ban_s}));
        my $ni = scalar keys %{$kip{$k}};
        my $w = scalar keys %{$kwl{$k} // {}};
        my $ku = scalar keys %{$kurl{$k}};
        # A member by its own requests: enough of them, hardly one with a
        # Referer or from a trusted address and, if it is not stored for this
        # class yet, from two addresses in three, as the gates ask at their
        # least (32 for 48), and almost each for another URL. Visitors, an
        # office and a monitor send such an agent too: they follow links, share
        # an address or ask for one page again and again.
        next if $kn{$k} < $K{shape_min_reqs} || 100 * $knr{$k} < $K{noref_pct} * $kn{$k}
          || 3 * $ni < 2 * ($live ? $K{shape_min_reqs} : $kn{$k}) || 100 * $w >= $K{allow_pct} * ($w + $ni);
        next unless $live ? $keep && $held : 100 * $ku >= $K{uniq_pct} * $kn{$k};
        $old_in ||= $old;
        # Once a day none is renewed for as long as an entry lasts: visitors who
        # send no Referer and read enough pages look like the refused fleet, and
        # would be refused for good. The fleet is declared again in minutes.
        next unless $live ? $now % 86400 >= $K{ttl} : $new == 2 || ($new && $old);
        push @m, [$g, $k, $cls, $ni, sprintf('class=/%s ips=%d reqs=%d share=%d%% noref=%d%% uniq=%d%% bad=%d%% urls=%d via=shape',
          show($cls), $ni, $kn{$k}, int(100 * $kn{$k} / $hn{$host}), int(100 * $knr{$k} / $kn{$k}),
          int(100 * $ku / $kn{$k}), int(100 * ($kbad{$k} // 0) / $kn{$k}), $ku)];
      }
      next unless @m;
      push @said, [$host, $sh, $stat . ($nref ? " refused=$nref" : ''), $old_in, map { $_->[0] } @m];
      # An outdated version must be one of them: the visitors of a site whose
      # pages send no Referer are a shape too, on the versions of the day.
      next unless $old_in;
      for my $m (@m) {
        my ($g, $k) = @$m;
        $seat{$sh}{$g} = 1;
        $sum{$g} += $kn{$k};
        push @{$mem{$g}}, $m;
      }
    }
    # One shape has half the slots at most, over all vhosts, for its busiest
    # members. One that passed alone takes its slot first, and a stored one
    # still refused keeps its own, whatever it sends now, unless a new one is
    # more than three times as busy: such small counts double by chance from one
    # minute to the next, and each change reloads nginx. One beyond the half is
    # renewed all the same, but gives its slot to a new one if one needs it
    # (%GIVE), and so does one that refuses nothing, though a visitor may send
    # it elsewhere on the site or with a Referer.
    my $rq = sub { my $c = 0; $c += $_ for values %{$rcls{$_[0]} // {}}; return $c; };
    for my $g (%seat ? keys %gn : ()) {
      my ($host, $ual) = split /\x1f/, $g, 2;
      my $sh = shape_of($ual);
      next if !$seat{$sh} || $seat{$sh}{$g};
      my $F = $stored->{"$host|" . b64($ual)};
      my $live = $F && $F->[0] > $now ? 1 : 0;
      $seat{$sh}{$g} = 0 if $dcls{$g} || ($live && $rq->($g));
      $GIVE{"$host|" . b64($ual)} = 1 if $live && !exists $seat{$sh}{$g};
    }
    my %take;
    for my $sh (keys %seat) {
      my %rk;
      for my $g (keys %{$seat{$sh}}) {
        my ($host, $ual) = split /\x1f/, $g, 2;
        my $F = $stored->{"$host|" . b64($ual)};
        my $r = $sum{$g} // 0;
        if ($F && $F->[0] > $now) {
          for ($rq->($g), $K{shape_min_reqs}) { $r = $_ if $_ > $r; }
          $r = 3 * $r + 0.5;
          $GIVE{"$host|" . b64($ual)} = 1;
        }
        $rk{$g} = $dcls{$g} ? 9e15 : $r;
      }
      my $half = int($K{max_fp} / 2) || 1;
      for my $g (sort { $rk{$b} <=> $rk{$a} || $a cmp $b } keys %rk) {
        my ($host, $ual) = split /\x1f/, $g, 2;
        my $fk = "$host|" . b64($ual);
        my $in = $half-- > 0 || $dcls{$g} ? 1 : 0;
        $take{$g} = 1 if $in || $GIVE{$fk};
        delete $GIVE{$fk} if $in;
      }
    }
    for my $g (keys %mem) {
      next unless $take{$g};
      for my $m (@{$mem{$g}}) {
        my (undef, $k, $cls, $ni, $stat) = @$m;
        $dcls{$g}{$cls} = 1;
        # Eighth field: a declaration only its shape made. One it made itself
        # keeps the expiry its own test gives.
        $dips{$g} = $ni if $ni > ($dips{$g} // 0) && (!$decl{$g} || $decl{$g}[7]);
        $decl{$g} = [$kn{$k}, $stat, 0, (undef) x 4, 1] if !$decl{$g} || ($decl{$g}[7] && $kn{$k} > $decl{$g}[0]);
      }
    }
    for my $q (@said) {
      my ($host, $sh, $stat, $old_in, @g) = @$q;
      my @d = $old_in ? grep { $take{$_} } @g : ();
      push @LOG, sprintf('SHAPE host=%s %s members=%d declared=%d versions=%s ua=%s%s', $host, $stat, scalar(@g),
        scalar(@d), join(',', map { join('+', (split /\x1f/, $_, 2)[1] =~ m{\b(?:chrome|firefox|version|edg|opr)/([0-9.]+)}g) } @d) || '-',
        show($sh), $old_in ? '' : ' -- no outdated version among them, reported only');
    }
  }
  # Fourth field: every route class that passed, each refused by the
  # fingerprint itself (store_apply). The log line names the busiest. Fifth:
  # the most addresses a passing test counted, which sets the expiry (fp_ttl).
  $decl{$_}[3] = [sort keys %{$dcls{$_}}] for keys %dcls;
  $decl{$_}[4] = $dips{$_} for keys %dips;
  # A stale browser agent is also tested over all its routes on the vhost.
  # The third field marks a declaration only an all-routes test made, by the
  # scope it stands for: it is honoured only while that scope is armed
  # (store_apply). With the stale scope armed
  # one declared on a route class is refused on the whole vhost too, so
  # there the addresses this test counts, when it passes, set the expiry.
  for my $g (keys %gn) {
    my ($host, $ual) = split /\x1f/, $g, 2;
    next unless stale_agent($ual, $now);
    next if $decl{$g} && !$K{ban_s};
    my $ni = scalar keys %{$gip{$g}};
    my $stat = $gates->($host, $g, '*', $gn{$g}, $ni, $gnrt{$g}, scalar(keys %{$gurl{$g}}),
      $gbad{$g} // 0, scalar(keys %{$gwl{$g} // {}}), undef, $decl{$g} ? 1 : 0) // next;
    # One of a shape that passes here by itself is its own declaration, and
    # gives its slot to none.
    delete $GIVE{"$host|" . b64($ual)} if $K{ban_s};
    if ($decl{$g} && $decl{$g}[7]) {
      $decl{$g} = [$gn{$g}, $stat, 0, $decl{$g}[3], $ni];
      next;
    }
    if ($decl{$g}) {
      if ($ni > ($decl{$g}[4] // 0)) {
        $decl{$g}[4] = $ni;
        $decl{$g}[1] .= " vhost_ips=$ni";
      }
      next;
    }
    $decl{$g} = [$gn{$g}, $stat, 'S', undef, $ni];
  }
  # So is an agent that names itself a crawler, when no route class declared
  # it: a crawl spread over many routes can keep each of them under the share
  # gate. No no-Referer share is asked: the network scope refuses it with a
  # Referer too, so the share says nothing about whom that would hit. A cost
  # is asked in its place, the PHP seconds a heavy address needs: a crawler
  # nginx answers from its cache is busy but cheap. A hand entry that refuses
  # it from any address is left as it is.
  for my $g (keys %gn) {
    next if $decl{$g} || $gphp{$g} < $K{heavy_php_s};
    my ($host, $ual) = split /\x1f/, $g, 2;
    next unless names_crawler($ual);
    my $F = $stored->{"$host|" . b64($ual)};
    next if $F && $F->[0] > $now && $F->[1] eq 'S';
    my $ni = scalar keys %{$gip{$g}};
    my $stat = $gates->($host, $g, '*', $gn{$g}, $ni, $gnrt{$g}, scalar(keys %{$gurl{$g}}),
      $gbad{$g} // 0, scalar(keys %{$gwl{$g} // {}}), undef, $said{$g}, 1) // next;
    $decl{$g} = [$gn{$g}, $stat . ' php=' . int($gphp{$g}), 'N', undef, $ni];
  }
  # In the network scope one with no network to list (each address alone in
  # its /16) and no class a key can carry would be refused nowhere: it is
  # reported, never stored, for it would take the slot of a fleet that can be
  # refused. One stored already is left to its hold, or lapses.
  for my $g (keys %decl) {
    my ($host, $ual) = split /\x1f/, $g, 2;
    my $F = $stored->{"$host|" . b64($ual)};
    my $live = ($F && $F->[0] > $now) ? 1 : 0;
    next unless $decl{$g}[2] eq 'N' || eff_scope($ual, $now, $live ? $F->[1] : undef) eq 'N';
    next if grep { class_ok($_) } @{$decl{$g}[3] // []};
    next if @{(members($g, 'N', \%gip, \%gnr, \%gwl))[1]};
    push @LOG, "UNBANNABLE host=$host scope=N $decl{$g}[1] ua=" . show($orig{$g})
      . ' -- no network of it to refuse, reported only' unless $live;
    delete $decl{$g};
  }
  # A stored fingerprint not declared again in this pass (or declared only
  # by an all-routes test whose scope is unarmed, which stores nothing) is
  # held while its refused requests alone pass the same gates
  # over all its routes on the vhost: refused, a fleet reaches no PHP, and
  # it keeps coming. The no-Referer share alone is taken over all its
  # requests on the vhost: a browser-shaped agent is refused only without a
  # Referer, so over its refused requests that share is always whole, and
  # the real visitors a refusal turns away would renew it. A crawler in the
  # network scope is held while all its requests on the vhost pass, with some
  # refused: no visitor sends its name, and its addresses alone in their /16
  # are not refused, so the refused ones can stay under a gate the crawl is
  # well over. It is asked no no-Referer share, for it is refused with a
  # Referer too, and no distinct-URL share, for many a crawler asks again for
  # what was refused. Refused it costs no PHP, so nothing else keeps it. The
  # share of failed answers is asked of no hold: another guard's 444 to part
  # of a crawl says nothing about the rest.
  # Fourth field: the
  # classes those requests reached; fifth: their addresses. A fingerprint
  # declared again takes those classes along as its sixth field, and those
  # addresses when they are more: the busiest class alone can pass a
  # declaration's gates while the fleet, refused, still walks the others,
  # each of them under the gates.
  my %hold;
  for my $g (sort keys %rn) {
    next if $gex{$g};
    my $again = $decl{$g} && (!$decl{$g}[2] || scope_ban($decl{$g}[2])) ? 1 : 0;
    my ($host, $ual) = split /\x1f/, $g, 2;
    my $F = $stored->{"$host|" . b64($ual)} or next;
    next unless $F->[0] > $now;
    my $crawl = ($F->[1] eq 'N' && names_crawler($ual)) ? 2 : 0;
    my ($n, $ni, $nu) = $crawl
      ? ($gn{$g}, scalar(keys %{$gip{$g}}), scalar(keys %{$gurl{$g}}))
      : ($rn{$g}, scalar(keys %{$rip{$g}}), scalar(keys %{$rurl{$g}}));
    my $stat = $gates->($host, $g, '*', $n, $ni, $gnrt{$g}, $nu, 0,
      scalar(keys %{$gwl{$g} // {}}), $gn{$g}, $again || $said{$g}, $crawl) // next;
    my $cls = [sort keys %{$rcls{$g}}];
    if ($again) {
      # It holds itself, whether or not its shape declares it as well.
      $decl{$g}[7] = undef;
      $decl{$g}[5] = $cls;
      if ($ni > ($decl{$g}[4] // 0)) {
        $decl{$g}[4] = $ni;
        $decl{$g}[1] .= " held_ips=$ni";
      }
      next;
    }
    $hold{$g} = [$n, $stat, 0, $cls, $ni];
  }
  return (\%decl, \%gip, \%gnr, \%gwl, \%orig, \%hold, \%rip, \%gex, \%kip, \%rcls);
}

# The heavy scope, per vhost and address: its PHP requests, their PHP seconds,
# its distinct URLs and the time they span. Returns the declarations, the
# holds and the second-stage listings, all keyed "host|address". A hold is
# an address already refused (live in the store), whose refused requests
# alone still pass the request and distinct-URL gates over the span: refused,
# it reaches no PHP, so its PHP seconds cannot pass again while it keeps
# crawling. The stale agents it finds go into analyse's own $fdecl and $fhold
# (their originals into $orig), where the fleet scopes have not put them
# already: a fleet's declaration or hold does the same and more.
# The agent count as logged: counted only up to one past the limit, and not
# at all with the shared-address exemption off.
sub show_uas {
  my ($nua) = @_;
  my $mu = $K{heavy_max_uas};
  return '-' unless $mu;
  return $nua > $mu ? ($mu + 1) . '+' : $nua;
}

sub analyse_heavy {
  my ($recs, $cut, $now, $S, $fdecl, $fhold, $orig, $gex) = @_;
  my $held = $S->{H};
  my (%fsee, %fn, %fnr, %frn, %fru, %frt);
  my (%hall, %hlist, %n, %sec, %u, %ua, %t0, %t1, %rn, %ru, %r0, %r1, %uas, %sn, %ssec, %su);
  # Distinct agent strings per (vhost, address) over all its lines in the
  # window, counted only up to one past the limit.
  my $mu = $K{heavy_max_uas};
  for my $r (@$recs) {
    next if $r->[0] < $cut || $r->[0] > $now || !$r->[12];
    my ($host, $ip, $e) = ($r->[2], $r->[1], $r->[0]);
    next if is_own($ip);
    my $hk = "$host|$ip";
    $uas{$hk}{$r->[4]} = 1 if $mu && !($uas{$hk} && scalar(keys %{$uas{$hk}}) > $mu);
    my $lst = is_listed($ip);
    # A crawler's name exempts, but not one from an address that is not that
    # crawler's, while forged names are refused.
    my $hx = $r->[13] && !($K{se_action} == 2 && ($r->[14] // '') ne '') ? 1 : 0;
    # A stored stale agent's requests, and its refused ones per address. An
    # exempt agent needs no test here: store_apply releases it.
    if ($K{ban_s} && !$lst) {
      my $g = $host . "\x1f" . $r->[3];
      if (!defined $fsee{$g}) {
        my $F = $S->{F}{"$host|" . b64($r->[3])};
        $fsee{$g} = ($F && $F->[0] > $now && stale_agent($r->[3], $now)) ? 1 : 0;
      }
      if ($fsee{$g}) {
        $fn{$g}++;
        $fnr{$g} += $r->[6];
        if ($r->[7] eq '429') {
          $frn{$g}{$ip}++;
          $fru{$g}{$ip}{$r->[8]} = 1;
          push @{$frt{$g}{$ip}}, $e;
          $orig->{$g} //= $r->[4];
        }
      }
    }
    # A refusal renews only what could be declared: never a listed address
    # nor an exempt agent's request.
    if ($r->[7] eq '429' && $held->{$hk} && !$lst && !$hx) {
      $rn{$hk}++;
      $ru{$hk}{$r->[8]} = 1;
      $r0{$hk} = $e if !defined $r0{$hk} || $e < $r0{$hk};
      $r1{$hk} = $e if !defined $r1{$hk} || $e > $r1{$hk};
    }
    next unless $r->[10];
    $hall{$host}++ if $lst != 2;
    if ($lst) { $hlist{$host}++ if $lst == 1; next; }
    next if $hx;
    $n{$hk}++;
    $sec{$hk} += $r->[11];
    $u{$hk}{$r->[8]} = 1;
    $ua{$hk}{$r->[4]}++;
    $t0{$hk} = $e if !defined $t0{$hk} || $e < $t0{$hk};
    $t1{$hk} = $e if !defined $t1{$hk} || $e > $t1{$hk};
    # The second stage: a listed 1 whose listing is live counts on their own
    # the PHP requests logged after that moment, which only a session cookie
    # lets through.
    my $H = $K{hv_session} ? $held->{$hk} : undef;
    if ($H && ($H->[2] // 1) == 1 && ($H->[4] // 0) && $e > $H->[4]) {
      $sn{$hk}++;
      $ssec{$hk} += $r->[11];
      $su{$hk}{$r->[8]} = 1;
    }
  }
  my (%decl, %hold, %seen, %sess);
  for my $hk (sort keys %n) {
    my $nn = $n{$hk};
    next if $nn < $K{heavy_reqs} || $sec{$hk} < $K{heavy_php_s};
    my $nu = scalar keys %{$u{$hk}};
    next if 100 * $nu < $K{heavy_uniq_pct} * $nn;
    my $span = $t1{$hk} - $t0{$hk};
    next if $span < $K{min_span};
    $seen{$hk} = 1;
    my ($host, $ip) = split /\|/, $hk, 2;
    my ($top) = sort { $ua{$hk}{$b} <=> $ua{$hk}{$a} || $a cmp $b } keys %{$ua{$hk}};
    my $nua = scalar keys %{$uas{$hk} // {}};
    my $stat = sprintf('host=%s ip=%s reqs=%d php_s=%d uniq=%d%% span=%ds uas=%s', $host, $ip, $nn,
      int($sec{$hk}), int(100 * $nu / $nn), $span, show_uas($nua));
    # Listed addresses carrying this share of a vhost's PHP requests mean its
    # clients are an edge network's addresses, not its visitors' (a real-client
    # header nginx does not trust): no address of it is declared.
    my $nl = $hlist{$host} // 0;
    if (100 * $nl >= $K{allow_pct} * $hall{$host}) {
      push @LOG, "REALIP-SUSPECT heavy $stat listed=$nl of=$hall{$host} ua=" . show($top);
      next;
    }
    # More agents than one client sends: a shared address whose people browse
    # together, left to the other guards.
    if ($mu && $nua > $mu) {
      push @LOG, "HEAVY-SHARED $stat ua=" . show($top);
      next;
    }
    $decl{$hk} = [$stat, $top];
  }
  for my $hk (sort keys %rn) {
    next if $seen{$hk};
    my $nn = $rn{$hk};
    next if $nn < $K{heavy_reqs};
    my $nu = scalar keys %{$ru{$hk}};
    next if 100 * $nu < $K{heavy_uniq_pct} * $nn;
    my $span = $r1{$hk} - $r0{$hk};
    next if $span < $K{min_span};
    my $nua = scalar keys %{$uas{$hk} // {}};
    my ($host, $ip) = split /\|/, $hk, 2;
    my $stat = sprintf('host=%s ip=%s refused=%d uniq=%d%% span=%ds uas=%s', $host, $ip, $nn,
      int(100 * $nu / $nn), $span, show_uas($nua));
    # The same two tests as at listing, in the same order; an address the
    # listing tests judged in this pass keeps that verdict. Its refusals carry
    # no upstream time and cost nothing (static files are refused too), so in
    # the edge share the held address stands for the fewest PHP requests that
    # could list it, never for its refusals.
    my $of = ($hall{$host} // 0) + $K{heavy_reqs};
    if (100 * ($hlist{$host} // 0) >= $K{allow_pct} * $of) {
      push @LOG, "REALIP-SUSPECT heavy-hold $stat listed=" . ($hlist{$host} // 0) . " of=$of";
      next;
    }
    if ($mu && $nua > $mu) {
      push @LOG, "HEAVY-SHARED $stat";
      next;
    }
    $hold{$hk} = $stat;
  }
  # The request, PHP-second and distinct-URL gates again on those requests
  # alone (the span was asked at listing), then the same two exemptions as at
  # listing, in the same order.
  for my $hk (sort keys %sn) {
    my $nn = $sn{$hk};
    next if $nn < $K{heavy_reqs} || $ssec{$hk} < $K{heavy_php_s};
    my $nu = scalar keys %{$su{$hk}};
    next if 100 * $nu < $K{heavy_uniq_pct} * $nn;
    my ($host, $ip) = split /\|/, $hk, 2;
    my $nua = scalar keys %{$uas{$hk} // {}};
    my $stat = sprintf('host=%s ip=%s reqs=%d php_s=%d uniq=%d%% after=%ds uas=%s', $host, $ip, $nn,
      int($ssec{$hk}), int(100 * $nu / $nn), $now - $held->{$hk}[4], show_uas($nua));
    my $nl = $hlist{$host} // 0;
    if (100 * $nl >= $K{allow_pct} * $hall{$host}) {
      push @LOG, "REALIP-SUSPECT heavy-session $stat listed=$nl of=$hall{$host}";
      next;
    }
    if ($mu && $nua > $mu) {
      push @LOG, "HEAVY-SHARED $stat";
      next;
    }
    $sess{$hk} = $stat;
  }
  # The stale agents of the addresses declared above, one line an agent. No
  # address count of it reaches fp_ttl: these keep _NGINX_FLEET_TTL.
  my %fa;
  for my $hk (sort keys %decl) {
    my ($host) = split /\|/, $hk, 2;
    my $top = $decl{$hk}[1];
    next unless stale_agent(lc $top, $now);
    my $g = $host . "\x1f" . lc $top;
    # Declared by its shape alone, it is by this address too, and gives its
    # slot to none.
    if ($K{ban_s}) {
      $fdecl->{$g}[7] = undef if $fdecl->{$g};
      delete $GIVE{"$host|" . b64(lc $top)};
    }
    next if $fdecl->{$g} || $fhold->{$g} || $gex->{$g};
    $orig->{$g} //= $top;
    $fa{$g}[0]++;
    $fa{$g}[1] += $n{$hk};
  }
  $fdecl->{$_} = [$fa{$_}[1], "class=* ips=$fa{$_}[0] reqs=$fa{$_}[1] via=heavy", 'S', undef,
    undef, undef, 1] for keys %fa;
  # A stored stale agent, whichever scope declared it, whose refused requests
  # go on, an address after another: the requests of a shared address left
  # out, the edge share judged as at the holds above. The span is that of their
  # middle four fifths: one page view has its files refused within seconds, and
  # a stray request at either end of the window must not stretch it.
  for my $g (sort keys %frn) {
    next if $fdecl->{$g} || $fhold->{$g};
    my ($host) = split /\x1f/, $g, 2;
    my ($nn, $ni, @t, %url) = (0, 0);
    for my $ip (keys %{$frn{$g}}) {
      next if $mu && scalar(keys %{$uas{"$host|$ip"} // {}}) > $mu;
      $ni++;
      $nn += $frn{$g}{$ip};
      $url{$_} = 1 for keys %{$fru{$g}{$ip}};
      push @t, @{$frt{$g}{$ip}};
    }
    next if $nn < $K{heavy_reqs};
    @t = sort { $a <=> $b } @t;
    next if $t[int(0.9 * $#t)] - $t[int(0.1 * $#t)] < $K{min_span};
    my $nu = scalar keys %url;
    next if 100 * $nu < $K{heavy_uniq_pct} * $nn;
    next if 100 * $fnr{$g} < $K{noref_pct} * $fn{$g};
    my $stat = sprintf('class=* ips=%d reqs=%d noref=%d%% uniq=%d%% urls=%d via=heavy', $ni, $nn,
      int(100 * $fnr{$g} / $fn{$g}), int(100 * $nu / $nn), $nu);
    my $of = ($hall{$host} // 0) + $K{heavy_reqs};
    if (100 * ($hlist{$host} // 0) >= $K{allow_pct} * $of) {
      push @LOG, "REALIP-SUSPECT heavy-agent host=$host $stat listed=" . ($hlist{$host} // 0) . " of=$of";
      next;
    }
    $fhold->{$g} = [$nn, $stat, 0, [], 0];
  }
  return (\%decl, \%hold, \%sess);
}

sub members {
  my ($g, $scope, $gip, $gnr, $gwl) = @_;
  my $ips = $gip->{$g} // {};
  my @ips = sort { $ips->{$b} <=> $ips->{$a} || $a cmp $b } keys %$ips;
  splice(@ips, $MEM_MAX) if @ips > $MEM_MAX;
  my (@addr, @net, %n16);
  for my $ip (@ips) {
    if ($scope eq 'A') {
      push @addr, $ip if 100 * $gnr->{$g}{$ip} >= $K{noref_pct} * $ips->{$ip};
    } elsif ($ip =~ /\A(\d+\.\d+)\./) {
      $n16{$1}++;
    } else {
      push @net, $ip;
    }
  }
  if (%n16) {
    my %held;
    for my $w (keys %{$gwl->{$g} // {}}) { $held{$1} = 1 if $w =~ /\A(\d+\.\d+)\./; }
    for my $nt (sort keys %n16) {
      push @net, $nt if $n16{$nt} >= $K{net_min_ips} && !$held{$nt} && !net_trusted($nt);
    }
  }
  return (\@addr, \@net);
}

# A fingerprint whose scope is in REPORT is not loaded, so switching a scope
# from BAN to REPORT drops it and store_prune then drops its members.
sub store_load {
  my ($path, $now) = @_;
  my $S = { F => {}, M => {}, H => {}, L => {} };
  return $S unless defined $path && length $path && open my $fh, '<', $path;
  my %st;
  while (my $l = <$fh>) {
    chomp $l;
    my @f = split /\|/, $l, -1;
    # A heavy address's state, merged into its H entry below: seven fields,
    # so a script from before the second stage passes over it.
    if (@f == 7 && $f[0] eq 'S') {
      my (undef, $exp, $host, $x, $lt, $lv, $lvl) = @f;
      next unless $exp =~ /\A[0-9]{1,12}\z/ && $exp > $now && $lt =~ /\A[0-9]{1,12}\z/
        && $lv =~ /\A[0-9]{1,12}\z/ && ($lvl eq '1' || $lvl eq '2')
        && length($host) <= 120 && $host =~ $HOSTRE && ($x =~ $V4RE || defined v6bin($x));
      $st{"$host|" . lc($x)} = [$lvl + 0, $lt + 0, $lv + 0];
      next;
    }
    next unless @f == 5 && $f[1] =~ /\A[0-9]{1,12}\z/ && $f[1] > $now;
    my ($kind, $exp, $host, $x, $b) = @f;
    next unless length($host) <= 120 && $host =~ $HOSTRE && $b =~ $B64RE;
    if ($kind eq 'F') {
      next unless ($x eq 'A' || $x eq 'N' || $x eq 'S') && scope_ban($x);
      my $o = $S->{F}{"$host|$b"};
      $S->{F}{"$host|$b"} = [$exp, $x] if !$o || $exp > $o->[0];
    } elsif ($kind eq 'H') {
      # Independent of any fingerprint; dropped while the heavy scope is in
      # REPORT, so a move to REPORT releases it.
      next unless $K{ban_h} && ($x =~ $V4RE || defined v6bin($x));
      # [expiry, agent, 1 or 2, listed, live]: a 1 with no state line is
      # an address listed before the second stage, its live moment unknown.
      my $hk = "$host|" . lc($x);
      $S->{H}{$hk} = [$exp, $b, 1, 0, 0] if !$S->{H}{$hk} || $exp > $S->{H}{$hk}[0];
    } elsif ($kind eq 'L') {
      # When a pass last found the fingerprint declared or refusing; a time
      # past now (a clock put back) counts as now. A script from before it
      # passes over it.
      next unless $x =~ /\A[0-9]{1,12}\z/;
      my $t = $x > $now ? $now : $x + 0;
      $S->{L}{"$host|$b"} = $t if !defined $S->{L}{"$host|$b"} || $t > $S->{L}{"$host|$b"};
    } elsif (($kind eq 'A' && ($x =~ $V4RE || defined v6bin($x)))
          || ($kind eq 'N' && ($x =~ $NETRE || defined v6bin($x)))
          || ($kind eq 'C' && class_ok($x))) {
      my $mk = "$kind|$host|" . lc($x) . "|$b";
      $S->{M}{$mk} = $exp if !$S->{M}{$mk} || $exp > $S->{M}{$mk};
    }
  }
  close $fh;
  # A fingerprint with no such line (stored by an earlier script, or by hand)
  # was last seen a TTL before its expiry; one put in by hand with a longer
  # expiry counts as seen now.
  for my $fk (keys %{$S->{F}}) {
    next if defined $S->{L}{$fk};
    my $t = $S->{F}{$fk}[0] - $K{ttl};
    $S->{L}{$fk} = $t > $now ? $now : ($t > 0 ? $t : 0);
  }
  # With the second stage set to PASS a stored 2 goes back to 1, so a later
  # switch to REFUSE starts from fresh evidence.
  for my $hk (keys %st) {
    my $H = $S->{H}{$hk} or next;
    @$H[2, 3, 4] = @{$st{$hk}};
    $H->[2] = 1 unless $K{hv_session};
  }
  return $S;
}

# When a listed address's listing went live: the first pass that finds its
# key in the live heavy fragment, with a zones file whose heavy map reads it,
# takes the fleet's last reload as that moment. A reload older than the
# listing cannot have written it, and one no later than the zones file's
# install (whole seconds) may not have loaded that file's heavy map (a
# barracuda pass installs it without a reload), so such a key waits, as it
# does with no reload stamp at all. The second stage counts its PHP requests
# from then on. A key listed before the second stage existed, or listed again
# while its line was live, takes the last reload. A zones file with no heavy
# map refuses nothing, so there no listing is live, and each one waits again
# for a reload once the heavy map is back.
sub heavy_live {
  my ($S, $now) = @_;
  if (defined $A{live_heavy} && length $A{live_heavy} && open my $fh, '<', $A{live_heavy}) {
    while (my $l = <$fh>) {
      $LIVEHV{lc $1} = $2 if $l =~ /\A"([^"]{1,180})" ([12]);\n?\z/;
    }
    close $fh;
  }
  unless ($K{hv_map}) {
    $_->[4] = 0 for values %{$S->{H}};
    return;
  }
  for my $hk (keys %{$S->{H}}) {
    my $H = $S->{H}{$hk};
    next if $H->[4] || !$LIVEHV{$hk};
    my $at = $K{reload_at};
    if (!$at || $at < $H->[3] || $K{zones_at} >= $at) {
      $HVWAIT{$hk} = 1;
      next;
    }
    $at = $now if $at > $now;
    $H->[4] = $at;
  }
}

# Said when a 2 is refused only as a 1, for a zones file with no line for 2.
sub hv_two_note {
  my ($host, $ip) = split /\|/, shift, 2;
  push @LOG, "NOTE: $A{zones} has no line for 2 in its heavy map yet: host=$host ip=$ip is refused only "
    . 'without a session cookie until the script update or a barracuda pass installs the new zones file';
}

sub map_safe {
  my $ua = shift;
  return ($ua =~ $UARE && $ua !~ /\A(?:default|include|hostnames|volatile)\z/
    && length($ua) <= $KEY_MAX) ? 1 : 0;
}

# The expiry a declaration or a hold gives the fingerprint and its classes: a
# fleet of a stale agent or a self-declared crawler that counted at least
# _NGINX_FLEET_LARGE_IPS addresses keeps _NGINX_FLEET_LARGE_TTL. A current
# agent never does: a real visitor sends that string too.
sub fp_ttl {
  my ($ips, $scope) = @_;
  return $K{ttl} if $scope eq 'A';
  return ($K{large_ips} && ($ips // 0) >= $K{large_ips} && $K{large_ttl} > $K{ttl}) ? $K{large_ttl} : $K{ttl};
}
# Stores an expiry, never shortening one already stored.
sub keep_later {
  my ($h, $k, $exp) = @_;
  $h->{$k} = $exp if !defined $h->{$k} || $h->{$k} < $exp;
}

sub store_apply {
  my ($S, $now, $decl, $gip, $gnr, $gwl, $orig, $hold, $rip, $gex, $kip, $rcls) = @_;
  # An agent exempted after it was stored is released as soon as a request of
  # it comes: an entry kept for a month must not outlast the exemption.
  for my $g (sort keys %{$gex // {}}) {
    my ($host, $ual) = split /\x1f/, $g, 2;
    delete $S->{F}{"$host|" . b64($ual)} or next;
    push @LOG, sprintf('RELEASE host=%s its agent is exempt now ua=%s', $host, show($orig->{$g} // $ual));
  }
  # For store_prune's caps: the weight of each fingerprint, the fingerprints
  # this pass stores first, the classes it declares or renews. The weight is
  # the addresses of the window its refusal covers: those that sent its agent
  # without a Referer, whatever they were answered, to the route classes
  # stored for it, declared in this pass or refused in the window (a stale
  # agent: to the vhost). In the network scope those in the networks stored
  # for it or listed by this pass, which are refused on the whole vhost with a
  # Referer too, and those its stored or declared classes refuse: a crawler
  # most of whose addresses come alone in their /16 is hardly refused, and
  # must not take the slot of a fleet that is. Its
  # visitors elsewhere on the site weigh nothing. One measure for a stored
  # fingerprint and a new one: the counts of a declaration (the largest class
  # that passed) and of the refused requests (part of the window, just after a
  # refusal starts) move with the gates, so a steady fleet would weigh now
  # this, now that, and fleets of one size would trade slots. A stored
  # fingerprint neither declared nor refusing a request in the window has
  # none: idle.
  $S->{W} = {};
  $S->{NEW} = {};
  $S->{CT} = {};
  my (%scls, %snet);
  for my $mk (keys %{$S->{M}}) {
    my $kind = substr($mk, 0, 2);
    next unless ($kind eq 'C|' || $kind eq 'N|') && $S->{M}{$mk} > $now;
    my (undef, $host, $x, $b) = split /\|/, $mk, 4;
    push @{($kind eq 'C|' ? \%scls : \%snet)->{"$host|$b"}}, $x;
  }
  my $weigh = sub {
    my ($g, $fk, $scope, $cls) = @_;
    # What a new fingerprint was refused, another guard refused.
    my $live = ($S->{F}{$fk} && $S->{F}{$fk}[0] > $now) ? 1 : 0;
    my %a;
    my %c = map { $_ => 1 } @{$scls{$fk} // []}, @{$cls // []};
    if ($scope eq 'N') {
      my %n = map { $_ => 1 } @{$snet{$fk} // []}, @{(members($g, 'N', $gip, $gnr, $gwl))[1]};
      for my $ip (keys %{$gip->{$g} // {}}) {
        $a{$ip} = 1 if $n{$ip =~ /\A(\d+\.\d+)\./ ? $1 : $ip};
      }
      delete @c{grep { !class_ok($_) } keys %c};
    } elsif ($live) {
      $c{$_} = 1 for grep { $rcls->{$g}{$_} } keys %{$rcls->{$g} // {}};
    }
    for my $x ($scope eq 'S' ? $gnr->{$g} : map { $kip->{"$g\x1f$_"} } keys %c) {
      $a{$_} = 1 for grep { $x->{$_} } keys %{$x // {}};
    }
    return scalar keys %a;
  };
  for my $g (keys %{$rip // {}}) {
    my ($host, $ual) = split /\x1f/, $g, 2;
    my $fk = "$host|" . b64($ual);
    my $F = $S->{F}{$fk} or next;
    $S->{W}{$fk} = $weigh->($g, $fk, eff_scope($ual, $now, $F->[1])) if $F->[0] > $now;
  }
  # The stored classes a fingerprint's refused requests reached; none added.
  my $renew = sub {
    my ($host, $ual, $cls, $exp) = @_;
    for my $c (@{$cls // []}) {
      my $ck = "C|$host|$c|" . b64($ual);
      next unless class_ok($c) && ($S->{M}{$ck} // 0) > $now;
      keep_later($S->{M}, $ck, $exp);
      $S->{CT}{$ck} //= 1;
    }
  };
  my %stored;
  for my $g (sort keys %$decl) {
    my ($host, $ual) = split /\x1f/, $g, 2;
    my $fk = "$host|" . b64($ual);
    # A crawler declared over all its routes leaves the address scope a hand
    # stored it in: its networks are what this declaration refuses.
    my $o = $S->{F}{$fk};
    my $scope = $decl->{$g}[2] eq 'N' ? 'N' : eff_scope($ual, $now, $o ? $o->[1] : undef);
    # A current version a hand stored in the stale scope stays there while that
    # entry has more time left than its shape would give it.
    $scope = 'S' if $decl->{$g}[7] && $o && $o->[1] eq 'S' && $o->[0] > $now + $K{ttl};
    # A declaration only an all-routes test made stands for that test's scope
    # alone. With the stale scope unarmed the agent falls to the address
    # scope, so it is reported here, never stored; an unarmed network scope
    # is reported below as for any other declaration.
    if ($decl->{$g}[2] && $scope ne $decl->{$g}[2]) {
      push @LOG, sprintf('WOULD-BAN host=%s scope=%s %s ua=%s', $host, $decl->{$g}[2], $decl->{$g}[1],
        show($orig->{$g}));
      next;
    }
    my $ban = scope_ban($scope);
    # An agent no exact key can carry is reported, never stored: it could not
    # be refused anyway, and a stored one would take a _NGINX_FLEET_MAX_FP slot
    # that a refusable fleet needs (an attacker could crowd the cap with them).
    unless (map_safe($ual)) {
      push @LOG, sprintf('UNBANNABLE host=%s scope=%s %s ua=%s -- outside the map-safe grammar, reported only',
        $host, $scope, $decl->{$g}[1], show($orig->{$g}));
      next;
    }
    my $ttl = fp_ttl($decl->{$g}[4], $scope);
    push @LOG, sprintf('%s host=%s scope=%s %s ttl=%d ua=%s', ($ban ? 'DECLARE' : 'WOULD-BAN'),
      $host, $scope, $decl->{$g}[1], $ttl, show($orig->{$g}));
    next unless $ban;
    $stored{$g} = 1;
    my $exp = $now + $ttl;
    # Never none: the address that declared a stale agent may send a Referer.
    $S->{W}{$fk} = $weigh->($g, $fk, $scope, $decl->{$g}[3]) || 1;
    $S->{F}{$fk} = [($o && $o->[0] > $exp) ? $o->[0] : $exp, $scope];
    $S->{NEW}{$fk} = $decl->{$g}[7] ? 2 : 1 unless $o && $o->[0] > $now;
    # Each class it passed on lives as long as the fingerprint would from
    # now, and so does a stored one its refused requests still reach; a class
    # none of them reaches ages out on its own.
    for my $c (@{$decl->{$g}[3] // []}) {
      next unless class_ok($c);
      my $ck = "C|$host|$c|" . b64($ual);
      keep_later($S->{M}, $ck, $exp);
      $S->{CT}{$ck} = 2;
    }
    $renew->($host, $ual, $decl->{$g}[5], $exp);
  }
  # A hold renews a stored fingerprint and the stored classes its refused
  # requests reached; it adds no class. In the network scope one that covers
  # none of the window's addresses is not renewed: another guard refused them.
  for my $g (sort keys %{$hold // {}}) {
    my ($host, $ual) = split /\x1f/, $g, 2;
    my $fk = "$host|" . b64($ual);
    my $F = $S->{F}{$fk} or next;
    next unless $F->[0] > $now && map_safe($ual);
    my $scope = eff_scope($ual, $now, $F->[1]);
    next unless scope_ban($scope);
    next if $scope eq 'N' && !$S->{W}{$fk};
    my $ttl = fp_ttl($hold->{$g}[4], $scope);
    push @LOG, sprintf('HOLD host=%s scope=%s %s ttl=%d ua=%s', $host, $scope, $hold->{$g}[1], $ttl,
      show($orig->{$g}));
    my $exp = $now + $ttl;
    $S->{F}{$fk} = [$F->[0] > $exp ? $F->[0] : $exp, $scope];
    $renew->($host, $ual, $hold->{$g}[3], $exp);
  }
  return unless $K{ban_a} || $K{ban_n};
  # Every declaration lists its addresses, but one a heavy address made and
  # this pass only reported.
  my %lists = map { $_ => 1 } grep { !$decl->{$_}[6] || $stored{$_} } keys %$decl;
  for my $g (sort keys %$gip) {
    my ($host, $ual) = split /\x1f/, $g, 2;
    my $b = b64($ual);
    my $F = $S->{F}{"$host|$b"} or next;
    next unless $F->[0] > $now;
    next unless $lists{$g} || scalar(keys %{$gip->{$g}}) >= $K{cand_ips};
    my $kind = member_kind($F->[1]);
    my ($addr, $net) = members($g, $kind, $gip, $gnr, $gwl);
    # A current browser string that its own requests neither declared nor hold
    # in this pass, one of a shape above all, lists only the addresses that
    # asked for a class it is refused on: the others are as well its visitors
    # elsewhere on the site.
    if ($K{shape} && $F->[1] eq 'A' && !$hold->{$g} && (!$decl->{$g} || $decl->{$g}[7]) && length shape_of($ual)) {
      my @c = map { $kip->{"$g\x1f$_"} // {} } @{$scls{"$host|$b"} // []}, @{$decl->{$g} ? $decl->{$g}[3] : []};
      @$addr = grep { my $ip = $_; grep { $_->{$ip} } @c } @$addr if @c;
    }
    for my $x ($kind eq 'A' ? @$addr : @$net) {
      keep_later($S->{M}, "$kind|$host|$x|$b", $now + $K{member_ttl});
    }
  }
}

# HEAVY is logged in either action; only BAN stores (or renews) the address,
# keeping its stage and live moment. A hold renews an address already stored
# and logs HEAVY-HOLD. A second-stage listing turns a stored 1 into a 2 and
# logs HEAVY-SESSION once.
sub store_apply_heavy {
  my ($S, $now, $hdecl, $hhold, $hsess) = @_;
  for my $hk (sort keys %$hdecl) {
    my ($stat, $ua) = @{$hdecl->{$hk}};
    push @LOG, sprintf('HEAVY %s action=%s ua=%s', $stat, $K{ban_h} ? 'BAN' : 'REPORT', show($ua));
    next unless $K{ban_h};
    my $b = b64(length $ua ? substr($ua, 0, 180) : '-');
    if (my $H = $S->{H}{$hk}) {
      $H->[0] = $now + $K{ttl} if $H->[0] < $now + $K{ttl};
      $H->[1] = $b;
    } else {
      # A key whose line is live already, listed again in the pass its
      # listing expired, writes no new line and so gets no reload: the last
      # one loaded it, so it is taken as listed before then.
      $S->{H}{$hk} = [$now + $K{ttl}, $b, 1, $LIVEHV{$hk} ? 0 : $now, 0];
    }
  }
  for my $hk (sort keys %$hhold) {
    my $H = $S->{H}{$hk} or next;
    $H->[0] = $now + $K{ttl} if $H->[0] < $now + $K{ttl};
    push @LOG, "HEAVY-HOLD $hhold->{$hk}";
  }
  for my $hk (sort keys %{$hsess // {}}) {
    my $H = $S->{H}{$hk} or next;
    next unless ($H->[2] // 1) == 1;
    $H->[0] = $now + $K{ttl} if $H->[0] < $now + $K{ttl};
    $H->[2] = 2;
    push @LOG, "HEAVY-SESSION $hsess->{$hk}";
    hv_two_note($hk) unless $K{hv_two};
  }
}

# The stored set at _NGINX_FLEET_MAX_FP. A fingerprint weighs the addresses
# store_apply counted for it; with none it is idle, and $L says since when. Those
# stored before the pass keep their slots and the new ones are placed largest
# first: in a free slot, else the slot of the idle one last seen longest ago,
# else that of the smallest live one when the new one has at least one and a
# half times its addresses, else nowhere. Nothing here asks who came first, so
# fleets of about one size never trade slots as their counts move from minute
# to minute, which would change the maps and reload nginx on every run. One
# left out reaches PHP and is declared again by the next pass.
sub cap_fingerprints {
  my ($S, $now, $L, $W) = @_;
  my ($F, $NEW, $max) = ($S->{F}, $S->{NEW} // {}, $K{max_fp});
  return if keys(%$F) <= $max && !grep { $_ == 2 } values %$NEW;
  my $w = sub { return $W->{$_[0]} // 0; };
  my $name = sub {
    my ($host, $b) = split /\|/, shift, 2;
    return ($host, show(MIME::Base64::decode_base64($b)));
  };
  # The stored ones in the order they give way: the idle ones, the one last
  # seen longest ago first, then the live ones, the smallest first.
  my @old = sort { $w->($a) <=> $w->($b) || ($L->{$a} // 0) <=> ($L->{$b} // 0) || $a cmp $b }
    grep { !$NEW->{$_} } keys %$F;
  my $n = @old;
  while (@old > $max) {
    my $fk = shift @old;
    my ($host, $ua) = $name->($fk);
    push @LOG, sprintf('CAP host=%s fingerprint dropped, %d stored over _NGINX_FLEET_MAX_FP=%d: ips=%d last seen %ds ago ua=%s',
      $host, $n, $max, $w->($fk), $now - ($L->{$fk} // 0), $ua);
    delete $F->{$fk};
  }
  my $free = $max - @old;
  # A member its shape declared (2) comes after the ones that passed alone, and
  # finds a slot only while the shape has under half of them, those counted. At
  # that half it takes the slot of an idle one of its shape or of the one that
  # gave it up, or none. Below the half, at a full store, a live one of its own
  # shape gives way only to three times its addresses: members count tens of
  # them, not hundreds, and would trade slots by chance.
  my $half = int($max / 2) || 1;
  my $shape = sub { return shape_of(MIME::Base64::decode_base64((split /\|/, shift, 2)[1])); };
  my %in;
  my @new = sort { $NEW->{$a} <=> $NEW->{$b} || $w->($b) <=> $w->($a) || $a cmp $b } grep { $F->{$_} } keys %$NEW;
  for my $fk (@new) {
    my $sh = $NEW->{$fk} == 2 ? $shape->($fk) : undef;
    my @own = defined $sh ? grep { $shape->($_) eq $sh } @old : ();
    my $most = defined $sh && @own + (grep { $shape->($_) eq $sh } keys %in) >= $half ? 1 : 0;
    if ($free > 0 && !$most) { $free--; $in{$fk} = 1; next; }
    my ($host, $ua) = $name->($fk);
    my ($give) = grep { $GIVE{$_} || !$w->($_) } @own;
    my $out = $most ? $give : $old[0];
    my $x = $most ? 0 : defined $out && grep({ $_ eq $out } @own) ? 6 : 3;
    my $cap = ($most ? 'half of ' : '') . "_NGINX_FLEET_MAX_FP=$max";
    # An idle one weighs nothing, so any new one takes its slot.
    if (defined $out && 2 * $w->($fk) >= $x * $w->($out)) {
      @old = grep { $_ ne $out } @old;
      my ($ohost, $oua) = $name->($out);
      push @LOG, sprintf('CAP host=%s fingerprint replaced, %s reached: ips=%d by ips=%d of host=%s, last seen %ds ago ua=%s new ua=%s',
        $ohost, $cap, $w->($out), $w->($fk), $host, $now - ($L->{$out} // 0), $oua, $ua);
      delete $F->{$out};
      $in{$fk} = 1;
      next;
    }
    delete $F->{$fk};
    my ($least) = sort { $a <=> $b } map { $w->($_) } @old, keys %in;
    push @LOG, sprintf('CAP host=%s fingerprint not stored, %s reached: ips=%d smallest stored ips=%d ua=%s',
      $host, $cap, $w->($fk), $least, $ua);
  }
}

sub store_prune {
  my ($S, $now) = @_;
  for my $fk (keys %{$S->{F}}) {
    delete $S->{F}{$fk} unless $S->{F}{$fk}[0] > $now && scope_ban($S->{F}{$fk}[1]);
  }
  my ($L, $W) = ($S->{L} //= {}, $S->{W} // {});
  for my $fk (keys %{$S->{F}}) { $L->{$fk} = $now if $W->{$fk}; }
  cap_fingerprints($S, $now, $L, $W);
  for my $fk (keys %$L) { delete $L->{$fk} unless $S->{F}{$fk}; }
  my %ncls;
  for my $mk (keys %{$S->{M}}) {
    my ($kind, $host, $x, $b) = split /\|/, $mk, 4;
    my $F = $S->{F}{"$host|$b"};
    unless ($S->{M}{$mk} > $now && $F && ($kind eq 'C' || member_kind($F->[1]) eq $kind)) {
      delete $S->{M}{$mk};
      next;
    }
    push @{$ncls{"$host|$b"}}, $mk if $kind eq 'C';
  }
  # The classes declared in this pass go first, then those it renewed: one
  # kept for a month must not crowd out the class the fleet walks now.
  my $CT = $S->{CT} // {};
  for my $fk (sort keys %ncls) {
    my @c = sort { ($CT->{$b} // 0) <=> ($CT->{$a} // 0) || $S->{M}{$b} <=> $S->{M}{$a} || $a cmp $b }
      @{$ncls{$fk}};
    next unless @c > $CLS_MAX;
    my ($host) = split /\|/, $fk, 2;
    push @LOG, "CAP host=$host keeps the newest $CLS_MAX of " . scalar(@c) . ' route classes of one fingerprint';
    delete $S->{M}{$_} for @c[$CLS_MAX .. $#c];
  }
  # An address trusted since it was listed (csf.allow, csf.ignore, one of the
  # server's own) is released on the next run.
  for my $hk (sort keys %{$S->{H}}) {
    my (undef, $ip) = split /\|/, $hk, 2;
    if (is_wl($ip)) {
      push @LOG, "HEAVY-RELEASE $hk now trusted";
      delete $S->{H}{$hk};
      next;
    }
    delete $S->{H}{$hk} unless $S->{H}{$hk}[0] > $now && $K{ban_h};
  }
  my @hk = sort { $S->{H}{$b}[0] <=> $S->{H}{$a}[0] || $a cmp $b } keys %{$S->{H}};
  if (@hk > $K{max_entries}) {
    push @LOG, "CAP heavy map holds the newest $K{max_entries} of " . scalar(@hk) . ' addresses';
    delete $S->{H}{$_} for @hk[$K{max_entries} .. $#hk];
  }
}

sub store_text {
  my $S = shift;
  my @o;
  for my $fk (sort keys %{$S->{F}}) {
    my ($host, $b) = split /\|/, $fk, 2;
    push @o, "F|$S->{F}{$fk}[0]|$host|$S->{F}{$fk}[1]|$b\n";
    push @o, "L|$S->{F}{$fk}[0]|$host|" . ($S->{L}{$fk} // 0) . "|$b\n";
  }
  for my $mk (sort keys %{$S->{M}}) {
    my ($kind, $host, $x, $b) = split /\|/, $mk, 4;
    push @o, "$kind|$S->{M}{$mk}|$host|$x|$b\n";
  }
  for my $hk (sort keys %{$S->{H}}) {
    my ($host, $ip) = split /\|/, $hk, 2;
    my $H = $S->{H}{$hk};
    push @o, "H|$H->[0]|$host|$ip|$H->[1]\n";
    push @o, "S|$H->[0]|$host|$ip|" . ($H->[3] // 0) . '|' . ($H->[4] // 0) . '|' . ($H->[2] // 1) . "\n";
  }
  return join '', @o;
}

my %UNBANNABLE_SEEN;
sub render {
  my $S = shift;
  my (%live, %idua, %uaid, %addr, %net, %fp, %cls);
  for my $fk (sort keys %{$S->{F}}) {
    my ($host, $b) = split /\|/, $fk, 2;
    my $ua = MIME::Base64::decode_base64($b);
    unless (map_safe($ua)) {
      push @LOG, "UNBANNABLE host=$host ua=" . show($ua) . ' -- outside the map-safe grammar, reported only'
        unless $UNBANNABLE_SEEN{$fk}++;
      next;
    }
    my $id = 'f' . substr(Digest::MD5::md5_hex($ua), 0, 8);
    next if exists $idua{$id} && $idua{$id} ne $ua;
    $idua{$id} = $ua;
    $uaid{$ua} = $id;
    $live{$fk} = [$id, $S->{F}{$fk}[1]];
    if ($S->{F}{$fk}[1] eq 'S') {
      my $key = "$host|$id";
      $fp{$key} = $S->{F}{$fk}[0] if length($key) <= $KEY_MAX;
    }
  }
  for my $mk (keys %{$S->{M}}) {
    my ($kind, $host, $x, $b) = split /\|/, $mk, 4;
    my $L = $live{"$host|$b"} or next;
    if ($kind eq 'C') {
      # The stale scope already refuses the fingerprint on the whole vhost.
      next if $L->[1] eq 'S';
      my $key = "$host|$x|$L->[0]";
      $cls{$key} = $S->{M}{$mk} if length($key) <= $KEY_MAX;
      next;
    }
    next unless member_kind($L->[1]) eq $kind;
    my $key = "$host|$x|$L->[0]";
    next if length($key) > $KEY_MAX;
    ($kind eq 'A' ? \%addr : \%net)->{$key} = $S->{M}{$mk};
  }
  my %txt;
  my $hdr = "# generated by /var/xdrago/nginx_fleet.sh -- DO NOT EDIT BY HAND.\n";
  $txt{ua} = $hdr . join('', map { "\"$_\" $uaid{$_};\n" } sort keys %uaid);
  my %cnt = (fp => scalar(keys %live), ua => scalar(keys %uaid));
  # The stale fragment is bounded by _NGINX_FLEET_MAX_FP like the agents it
  # names, so it needs no cap of its own.
  $txt{fp} = $hdr . join('', map { "\"$_\" 1;\n" } sort keys %fp);
  $cnt{stale} = scalar keys %fp;
  # Classes are bounded by _NGINX_FLEET_MAX_FP times $CLS_MAX.
  $txt{cls} = $hdr . join('', map { "\"$_\" 1;\n" } sort keys %cls);
  $cnt{cls} = scalar keys %cls;
  for my $spec (['addr', \%addr], ['net', \%net]) {
    my ($name, $h) = @$spec;
    my @k = sort { $h->{$b} <=> $h->{$a} || $a cmp $b } keys %$h;
    if (@k > $K{max_entries}) {
      push @LOG, "CAP $name map holds the newest $K{max_entries} of " . scalar(@k) . ' entries';
      splice(@k, $K{max_entries});
    }
    $txt{$name} = $hdr . join('', map { "\"$_\" 1;\n" } sort @k);
    $cnt{$name} = scalar @k;
  }
  # Bounded by _NGINX_FLEET_MAX_ENTRIES in store_prune. A key is a valid
  # vhost name and a valid address, so it is map-safe by construction. A 2
  # is written as 2 only for a zones file whose heavy map has a line for it:
  # an older one would map 2 to its default and refuse nothing, so there it
  # stays a 1, still refused without a session cookie, with a NOTE when its
  # live line is not a 1 already (a zones file put back to an older one that
  # still has the heavy map; with none, nothing reads the fragment at all).
  my @hv = grep { length($_) <= $KEY_MAX } sort keys %{$S->{H}};
  if ($K{hv_map} && !$K{hv_two}) {
    hv_two_note($_) for grep { ($S->{H}{$_}[2] // 1) == 2 && ($LIVEHV{$_} // 0) != 1 } @hv;
  }
  $txt{heavy} = $hdr . join('', map {
    "\"$_\" " . ((($S->{H}{$_}[2] // 1) == 2 && $K{hv_two}) ? 2 : 1) . ";\n"
  } @hv);
  $cnt{heavy} = scalar @hv;
  # Listings heavy_live left waiting for a reload to go live: the bash makes
  # one for them. One listed again this pass while its line was live is not
  # among them: the next pass takes the last reload for it.
  $cnt{hv_wait} = scalar grep { $HVWAIT{$_} } @hv;
  return (\%txt, \%cnt);
}

sub write_file {
  my ($path, $body) = @_;
  open my $fh, '>', $path or return 0;
  print $fh $body;
  return close($fh) ? 1 : 0;
}

# Search engine names. Any client can send the string of Googlebot, Bingbot or
# Applebot; each of those engines publishes the addresses its crawlers use.
# Everything below judges a claim the way nginx does by the ranges fragment it
# writes, through one tree of address prefixes: a prefix clears the engines
# whose own range it is, or every engine ('-') when it says nothing about who
# is behind it. Every doubt clears.
#
# The claim patterns are the zones file's own lines; this copy stands in only
# while the installed zones file has none yet. Both are kept the same.
my %SE_FB = (
  g => '(googlebot(-image|-video|-news)?|google-inspectiontool|googleother(-image|-video)?|google-cloudvertexbot|adsbot-google(-mobile)?(-apps)?|mediapartners-google|storebot-google)([/;)]| \(|$)',
  b => '(bingbot|msnbot[-a-z]*)/',
  a => 'applebot/',
);
my %SE_NAME = (g => 'google', b => 'bing', a => 'apple');
# The fewest IPv4 and IPv6 ranges a list must hold: a whole list has several
# times as many, so fewer means a cut or a changed document.
my %SE_FLOOR = (g => [100, 100], b => [10, 0], a => [5, 0]);
# A list is trusted for three days after its last good download.
my $SE_AGE = 259200;
# The other vendors that publish ranges, by the names scan_nginx.sh knows them
# by, in its order: for the heavy scope's exemption only.
my @SE_VEN = (
  [openai => 'GPTBot|OAI-SearchBot|OAI-AdsBot|ChatGPT-User'],
  [anthropic => 'ClaudeBot|Claude-User|Claude-SearchBot|Claude-Web|anthropic-ai'],
  [perplexity => 'PerplexityBot|Perplexity-User'],
  [commoncrawl => 'CCBot'],
  [amazon => 'Amazonbot|Amzn-SearchBot|Amzn-User'],
  [mistral => 'MistralAI-User|MistralAI-Index'],
  [duckduckgo => 'DuckDuckBot|DuckAssistBot'],
);
# Networks whose addresses tell nothing: this network, private, shared,
# loopback, link-local, multicast, and 240/4, which Cloudflare can give an
# IPv6 visitor in place of its address.
my @SE_NOBODY = qw(0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12
                   192.168.0.0/16 224.0.0.0/4 240.0.0.0/4 ::/128 ::1/128 fc00::/7 fe80::/10);
my (@SE_CLAIM, %SE_ARM, %SE_WHY, %SE_N, %SE_CC, %SE_LC, %SE_VL);
my %SE_TREE = (4 => {}, 6 => {});
my %SE_LEN = (4 => [], 6 => []);
# The store: V cleared by reverse DNS, R refuted, U no answer; the ranges an
# engine had when last armed; the moment counted up to; the last lists line.
my (%SE_ST, %SE_LAST);
my ($SE_SEEN, $SE_SAID, $SE_SAID_AT, $SE_SIG) = (0, '', 0, '');

# An address or a prefix as (family, bits as text); nothing when it is neither.
# An IPv4 address written as IPv6 is IPv4, as nginx takes it.
sub se_bits {
  my ($x, $min4, $min6) = @_;
  my ($a, $n) = split m{/}, $x // '', 2;
  return unless defined $a && (!defined $n || $n =~ /\A[0-9]{1,3}\z/);
  if ($a =~ $V4RE) {
    $n //= 32;
    return if $n > 32 || $n < ($min4 // 0);
    return (4, substr(unpack('B32', pack('C4', split /\./, $a)), 0, $n));
  }
  my $b = v6bin($a) // return;
  $n //= 128;
  return if $n > 128;
  if (substr($b, 0, 12) eq ("\0" x 10) . "\xff\xff" && $n >= 96) {
    return if $n - 96 < ($min4 // 0);
    return (4, substr(unpack('B32', substr($b, 12)), 0, $n - 96));
  }
  return if $n < ($min6 // 0);
  return (6, substr(unpack('B128', $b), 0, $n));
}
sub se_addr {
  my ($f, $p) = @_;
  my $w = $f == 4 ? 32 : 128;
  my $b = pack("B$w", $p . ('0' x ($w - length $p)));
  return $f == 4 ? join('.', unpack('C4', $b)) : Socket::inet_ntop(Socket::AF_INET6(), $b);
}
sub se_show { return se_addr(@_) . '/' . length $_[1]; }
sub se_put {
  my ($f, $p, $v) = @_;
  my $o = $SE_TREE{$f}{$p} // '';
  $SE_TREE{$f}{$p} = ($v eq '-' || $o eq '-') ? '-' : join('', grep { index($o . $v, $_) >= 0 } qw(g b a));
}
sub se_lens {
  for my $f (4, 6) {
    my %l = map { length($_) => 1 } keys %{$SE_TREE{$f}};
    $SE_LEN{$f} = [sort { $a <=> $b } keys %l];
  }
}
# The engines cleared at a prefix by every prefix it lies in: '-' for all of
# them, whoever they are.
sub se_cleared {
  my ($f, $p) = @_;
  my $c = '';
  for my $l (@{$SE_LEN{$f}}) {
    last if $l > length $p;
    my $v = $SE_TREE{$f}{substr($p, 0, $l)} // next;
    return '-' if $v eq '-';
    $c .= $v;
  }
  return $c;
}
# The armed engines a claim from that prefix is foreign to, in the form the
# fragment holds; '-' for none.
sub se_foreign {
  my ($f, $p, $more) = @_;
  my $c = se_cleared($f, $p);
  return '-' if $c eq '-';
  $c .= $more // '';
  my $r = join('', grep { $SE_ARM{$_} && $SE_ARM{$_}[$f == 4 ? 0 : 1] && index($c, $_) < 0 } qw(g b a));
  return length $r ? $r : '-';
}

# One vendor's list, or the word for why it cannot be trusted now. Whole or
# not at all: one line that is no range refuses it.
sub se_load {
  my ($name, $now) = @_;
  my $dir = $A{se_dir} // '';
  my @d = lstat $dir;
  return 'folder' unless @d && ($d[2] & 0170000) == 0040000 && $d[4] == $> && !($d[2] & 0022);
  my @s = lstat "$dir/$name.txt";
  return 'missing' unless @s;
  return 'not-a-file' unless ($s[2] & 0170000) == 0100000 && $s[4] == $>;
  return 'empty' unless $s[7];
  return 'too-big' if $s[7] > 1048576;
  # A replay judges an old log by the lists it is given.
  if ($MODE ne 'replay') {
    return 'stale' if $now - $s[9] > $SE_AGE;
    return 'future-dated' if $s[9] - $now > 86400;
  }
  open my $fh, '<', "$dir/$name.txt" or return 'unreadable';
  my %got = (4 => {}, 6 => {});
  while (my $l = <$fh>) {
    chomp $l;
    my ($f, $p) = se_bits($l, 8, 19) or return 'invalid';
    $got{$f}{$p} = 1;
  }
  close $fh;
  return \%got;
}

sub se_store_load {
  my $now = shift;
  my $path = $A{se_store} // '';
  return unless length $path && !-l $path && open my $fh, '<', $path;
  while (my $l = <$fh>) {
    chomp $l;
    my ($k, $x, $e, $y, $z) = split /\|/, $l, 5;
    next unless defined $x && $x =~ /\A[0-9]{1,12}\z/;
    if ($k eq 'C') { $SE_SEEN = $x if $x <= $now; next; }
    if ($k eq 'T') { ($SE_SAID_AT, $SE_SAID) = ($x > $now ? 0 : $x, show($e)); next; }
    next unless $x > $now && defined $y && $e =~ /\A[gba]\z/;
    if ($k eq 'N') { $SE_LAST{$e} = [$x + 0, $y + 0] if $y =~ /\A[0-9]{1,9}\z/; next; }
    next unless $k =~ /\A[VRU]\z/;
    my ($f, $p) = se_bits($y, 32, 128) or next;
    # The later line of an address and engine stands.
    $SE_ST{"$e|$f|$p"} = [$k, $x + 0, ($z // '') =~ /\A[a-z0-9._-]{1,253}\z/ ? $z : '-'];
  }
  close $fh;
}

# Read once a pass, before the log: the patterns, the store, the lists and the
# addresses that tell nothing.
sub se_init {
  my $now = shift;
  return unless $K{se_action};
  my %got;
  if (defined $A{zones} && open my $fh, '<', $A{zones}) {
    my $in = 0;
    while (my $l = <$fh>) {
      if ($l =~ /\Amap \$http_user_agent \$boa_se_claim \{\s*\z/) { $in = 1; next; }
      next unless $in;
      last if $l =~ /\A\}/;
      next unless $l =~ /\A\s+"~\*([^"]+)"\s+([gba]);\s*\z/;
      my ($src, $e) = ($1, $2);
      my $re = eval { qr/$src/i } // next;
      $got{$e} = 1;
      push @SE_CLAIM, [$e, $re];
    }
    close $fh;
  }
  @SE_CLAIM = map { [$_, qr/$SE_FB{$_}/i] } qw(g b a) if keys %got < 3;
  se_store_load($now);
  for my $e (qw(g b a)) {
    my $L = se_load($SE_NAME{$e}, $now);
    if (!ref $L) { $SE_WHY{$e} = $L; next; }
    my ($n4, $n6) = map { scalar keys %{$L->{$_}} } (4, 6);
    if ($n4 < $SE_FLOOR{$e}[0] || $n6 < $SE_FLOOR{$e}[1]) { $SE_WHY{$e} = 'too-short'; next; }
    # Half the ranges gone at once is a fault at the vendor sooner than a
    # change of its network: not used until the list is back, or a week later.
    if ($SE_LAST{$e} && 2 * ($n4 + $n6) < $SE_LAST{$e}[1]) { $SE_WHY{$e} = 'shrunk'; next; }
    $SE_ARM{$e} = [$n4 ? 1 : 0, $n6 ? 1 : 0];
    $SE_N{$e} = [$n4, $n6];
    for my $f (4, 6) { se_put($f, $_, $e) for keys %{$L->{$f}}; }
    $SE_SIG .= join(',', $e, map { join ' ', sort keys %{$L->{$_}} } (4, 6)) . "\n";
  }
  my @nobody = (@SE_NOBODY, keys %OWN4);
  push @nobody, Socket::inet_ntop(Socket::AF_INET6(), $_) for keys %OWN6;
  for my $x (@nobody) {
    my ($f, $p) = se_bits($x) or next;
    se_put($f, $p, '-');
  }
  # The allow lists. An entry guest-water.sh added for a crawler clears that
  # engine alone; any other clears all.
  for my $ip (keys %WL4) {
    my ($f, $p) = se_bits($ip) or next;
    se_put($f, $p, $WL4{$ip} eq '1' ? '-' : $WL4{$ip});
  }
  for my $e (@WLC4) {
    my $n = sprintf('%032b', $e->[1]) =~ tr/1//;
    se_put(4, substr(sprintf('%032b', $e->[0]), 0, $n), $e->[2] eq '1' ? '-' : $e->[2]);
  }
  for my $e (@WL6) {
    se_put(6, substr(unpack('B128', $e->[0]), 0, $e->[1]), $e->[2] eq '1' ? '-' : $e->[2]);
  }
  # The proxies nginx takes a visitor's address from: with a list there that
  # fell behind, the address judged can still be the proxy's own.
  for my $file (split /,/, $A{se_real} // '') {
    open my $fh, '<', $file or next;
    while (my $l = <$fh>) {
      next unless $l =~ /\A\s*set_real_ip_from\s+([0-9A-Fa-f:.\/]+)\s*;/;
      my ($f, $p) = se_bits($1) or next;
      se_put($f, $p, '-') if length $p;
    }
    close $fh;
  }
  se_lens();
  # An address judged one by one that its engine's list, or an allow entry,
  # has since taken in needs its line no more.
  for my $k (keys %SE_ST) {
    my ($e, $f, $p) = split /\|/, $k;
    my $c = se_cleared($f, $p);
    delete $SE_ST{$k} if $c eq '-' || index($c, $e) >= 0;
  }
  for my $k (grep { $SE_ST{$_}[0] eq 'V' } keys %SE_ST) {
    my ($e, $f, $p) = split /\|/, $k;
    se_put($f, $p, $e);
  }
  se_lens();
}

# The engine an agent claims to be, tried in nginx's order.
sub se_claim {
  my $u = shift;
  return $SE_CC{$u} if exists $SE_CC{$u};
  %SE_CC = () if scalar(keys %SE_CC) > 100000;
  for my $c (@SE_CLAIM) { return $SE_CC{$u} = $c->[0] if $u =~ $c->[1]; }
  return $SE_CC{$u} = '';
}
# True when a proxy this server does not know passed the request on: the xff
# field is the forwarding header, then the address judged. A proxy nginx
# knows put the visitor's address in the header itself.
sub se_via {
  my ($rest, $ip) = @_;
  my ($x) = $rest =~ / xff="([^"]*)"/ or return 0;
  my @t = split /[,\s]+/, lc $x;
  pop @t;
  return 0 unless @t;
  return (grep { $_ eq $ip } @t) ? 0 : 1;
}
# The engine (its letter) or the other vendor (its name) an agent claims while
# the address is not that one's; '' when it claims none, or in any doubt.
sub se_forged {
  my ($u, $ip, $rest) = @_;
  return '' unless $K{se_action} && $ip ne '';
  my $e = se_claim($u);
  if ($e eq '') {
    my ($v) = grep { $u =~ /$_->[1]/ } @SE_VEN;
    return '' unless $v;
    $e = $v->[0];
  }
  return '' if se_via($rest, $ip);
  my $k = "$e|$ip";
  return $SE_LC{$k} if exists $SE_LC{$k};
  my ($f, $p) = se_bits($ip) or return '';
  my $r = '';
  if (length $e == 1) {
    $r = $e if index(se_foreign($f, $p), $e) >= 0;
  } elsif (!is_wl($ip) && se_cleared($f, $p) ne '-') {
    my $L = $SE_VL{$e} //= se_load($e, $K{now});
    $r = $e if ref $L && %{$L->{$f}} && !grep { $L->{$f}{substr($p, 0, $_)} } 0 .. length $p;
  }
  return $SE_LC{$k} = $r;
}

# What the pass saw: one line for each engine and network, the addresses to
# ask reverse DNS about, and a refusal that reached an engine's own address.
sub se_report {
  my ($recs, $now) = @_;
  return unless $K{se_action};
  my $to = $now - 2;
  my $from = $SE_SEEN > $now - $K{window} ? $SE_SEEN : $now - $K{window};
  my (%g, %ask, %al);
  for my $r (@$recs) {
    next unless $r->[1] ne '';
    my $e = $r->[14];
    if ($e =~ /\A[gba]\z/) {
      $ask{"$e|$r->[1]"}++;
      next unless $r->[0] > $from && $r->[0] <= $to;
      my ($f, $p) = se_bits($r->[1]);
      my $G = $g{$e . '|' . se_show($f, substr($p, 0, $f == 4 ? 24 : 48))} //= {};
      $G->{n}++;
      $G->{ip}{$r->[1]} = 1;
      $G->{host}{$r->[2]}++;
      $G->{ua}{$r->[4]}++;
      $G->{ref}++ if $r->[7] eq '429';
      $G->{php}++ if $r->[10];
      $G->{sec} += $r->[11];
      next;
    }
    $e = se_claim($r->[4]);
    next if $e eq '';
    my ($f, $p) = se_bits($r->[1]) or next;
    # One already cleared is asked again in the last day of its week, so a
    # crawler that keeps coming never loses its line.
    my $s = $SE_ST{"$e|$f|$p"};
    $ask{"$e|$r->[1]"}++ if $s && $s->[0] eq 'V' && $s->[1] - $now < 86400;
    next unless $K{se_action} == 2 && $SE_ARM{$e} && $r->[7] eq '429' && $r->[0] > $from && $r->[0] <= $to;
    my $c = se_cleared($f, $p);
    if ($c ne '-' && index($c, $e) >= 0) { $al{$e}[0]++; $al{$e}[1]{$r->[1]} = 1; }
  }
  $SE_SEEN = $to;
  my $word = $K{se_action} == 2 ? 'SE-FORGED' : 'SE-WOULD-REFUSE';
  my ($i, $mn, $mr) = (0, 0, 0);
  for my $k (sort { $g{$b}{n} <=> $g{$a}{n} || $a cmp $b } keys %g) {
    my $G = $g{$k};
    if (++$i > 12) { $mn++; $mr += $G->{n}; next; }
    my ($e, $net) = split /\|/, $k, 2;
    my ($host) = sort { $G->{host}{$b} <=> $G->{host}{$a} || $a cmp $b } keys %{$G->{host}};
    my ($ua) = sort { $G->{ua}{$b} <=> $G->{ua}{$a} || $a cmp $b } keys %{$G->{ua}};
    my $ref = $G->{ref} // 0;
    push @LOG, sprintf('%s engine=%s net=%s ips=%d reqs=%d %sphp=%d php_s=%d hosts=%d host=%s ua=%s', $word,
      $SE_NAME{$e}, $net, scalar(keys %{$G->{ip}}), $G->{n},
      $K{se_action} == 2 ? "refused=$ref passed=" . ($G->{n} - $ref) . ' ' : '',
      $G->{php} // 0, int($G->{sec}), scalar(keys %{$G->{host}}), show($host), show($ua));
  }
  push @LOG, "$word more nets=$mn reqs=$mr" if $mn;
  push @LOG, sprintf('SE-ALERT engine=%s ips=%d reqs=%d answered 429 at addresses that are its own (another rule can have answered them)',
    $SE_NAME{$_}, scalar(keys %{$al{$_}[1]}), $al{$_}[0]) for sort keys %al;
  # Up to eight addresses a pass, the busiest first, one engine each.
  my (%one, $n);
  for my $k (sort { $ask{$b} <=> $ask{$a} || $a cmp $b } keys %ask) {
    my ($e, $ip) = split /\|/, $k, 2;
    my ($f, $p) = se_bits($ip);
    my $s = $SE_ST{"$e|$f|$p"};
    next if $s && !($s->[0] eq 'V' && $s->[1] - $now < 86400);
    next if $one{"$f|$p"}++;
    last if ++$n > 8;
    print join(' ', 'SECAND', $e, se_addr($f, $p), se_foreign($f, $p, $e), $s ? 'again' : 'new') . "\n";
  }
}

# The dates the ranges may be used on: yesterday, for a server whose clock or
# zone nginx reads a little behind, today and three more. The live fragment's
# dates are kept while they still hold today and the two days after it, so the
# fragment changes, and nginx reloads, every second day.
sub se_dates {
  my $now = shift;
  my @l = localtime $now;
  my $noon = $now - ($l[2] * 3600 + $l[1] * 60 + $l[0]) + 43200;
  my @d = map {
    my @t = localtime($noon + 86400 * $_);
    sprintf('%04d-%02d-%02d', $t[5] + 1900, $t[4] + 1, $t[3]);
  } -1 .. 3;
  if (defined $A{live_sed} && length $A{live_sed} && open my $fh, '<', $A{live_sed}) {
    my (%h, $odd);
    while (my $l = <$fh>) {
      next if $l =~ /\A#/;
      if ($l =~ /\A"~\^(\d{4}-\d{2}-\d{2})T" 1;\n\z/) { $h{$1} = 1; } else { $odd = 1; }
    }
    close $fh;
    return sort keys %h if !$odd && keys %h == 5 && !grep { !$h{$_} } @d[1 .. 3];
  }
  return @d;
}

# Both fragments and the store. Without the action set to BAN, without the
# maps that read them, or with no list to trust, both hold no line, and nginx
# judges nothing.
sub se_write {
  my $now = shift;
  return 1 unless defined $A{tmp_se} && defined $A{tmp_sed};
  my $hdr = "# generated by /var/xdrago/nginx_fleet.sh -- DO NOT EDIT BY HAND.\n";
  my ($body, $dates, $n, $nd) = ('', '', 0, 0);
  if ($K{se_action} == 2 && $K{se_map} && %SE_ARM) {
    # The lists line changes with the lists alone: the bash applies such a
    # change at once and leaves any other to the reload gap.
    $body = '# lists ' . Digest::MD5::md5_hex($SE_SIG) . "\n"
      . '0.0.0.0/0 ' . se_foreign(4, '') . ";\n::/0 " . se_foreign(6, '') . ";\n";
    $n = 2;
    my %V;
    for my $k (grep { $SE_ST{$_}[0] eq 'V' } keys %SE_ST) {
      my (undef, $f, $p) = split /\|/, $k;
      $V{"$f|$p"} = 1;
    }
    my @v;
    for my $f (4, 6) {
      for my $p (sort keys %{$SE_TREE{$f}}) {
        my $l = se_show($f, $p) . ' ' . se_foreign($f, $p) . ";\n";
        if ($V{"$f|$p"}) { push @v, $l; } else { $body .= $l; }
        $n++;
      }
    }
    $body .= "# cleared by reverse DNS\n" . join('', sort @v);
    my @d = se_dates($now);
    $nd = scalar @d;
    $dates = join('', map { "\"~^${_}T\" 1;\n" } @d);
  }
  my $ok = write_file($A{tmp_se}, $hdr . $body);
  $ok &&= write_file($A{tmp_sed}, $hdr . $dates);
  if ($K{se_action}) {
    my $said = join(' ', map {
      "$SE_NAME{$_}=" . ($SE_ARM{$_} ? "armed($SE_N{$_}[0]+$SE_N{$_}[1])" : "unarmed($SE_WHY{$_})")
    } qw(g b a));
    $said .= ' action=' . ($K{se_action} == 2 ? 'BAN' : 'REPORT') . ' maps=' . ($K{se_map} ? 'yes' : 'no');
    # On every change, and once a day.
    if ($said ne $SE_SAID || $now - $SE_SAID_AT >= 86400) {
      push @LOG, "SE-LISTS $said";
      push @LOG, "NOTE: $A{zones} has no search engine maps yet: forged names are logged and not refused "
        . 'until the script update or a barracuda pass installs the new zones file'
        if $K{se_action} == 2 && !$K{se_map};
      ($SE_SAID, $SE_SAID_AT) = ($said, $now);
    }
    my $t = "C|$SE_SEEN\nT|$SE_SAID_AT|$SE_SAID\n";
    for my $e (qw(g b a)) {
      if ($SE_N{$e}) { $t .= 'N|' . ($now + 604800) . "|$e|" . ($SE_N{$e}[0] + $SE_N{$e}[1]) . "\n"; }
      elsif ($SE_LAST{$e}) { $t .= "N|$SE_LAST{$e}[0]|$e|$SE_LAST{$e}[1]\n"; }
    }
    my %cap;
    for my $k (sort { $SE_ST{$b}[1] <=> $SE_ST{$a}[1] || $a cmp $b } keys %SE_ST) {
      my ($e, $f, $p) = split /\|/, $k;
      my $s = $SE_ST{$k};
      next if ++$cap{$s->[0] eq 'V' ? 'V' : 'R'} > 2000;
      $t .= join('|', $s->[0], $s->[1], $e, se_addr($f, $p), $s->[2]) . "\n";
    }
    $ok &&= write_file($A{se_store_tmp}, $t) if defined $A{se_store_tmp};
  }
  print "SE $n $nd\n" if $ok;
  return $ok;
}

if ($MODE eq 'pass') {
  load_allow($A{csf_allow}, $A{web6_allow}, $A{csf_ignore});
  load_own($A{own});
  my $now = $K{now};
  se_init($now);
  my $any_ban = ($K{ban_a} || $K{ban_n} || $K{ban_h}) ? 1 : 0;
  # Loaded first: the heavy scope's holds read the addresses already stored.
  my $S = $any_ban ? store_load($A{store}, $now) : { F => {}, M => {}, H => {}, L => {} };
  heavy_live($S, $now);
  my ($decl, $gip, $gnr, $gwl, $orig, $hold, $rip, $gex, $kip, $rcls) = ({}, {}, {}, {}, {}, {}, {}, {}, {}, {});
  my ($hdecl, $hhold, $hsess) = ({}, {}, {});
  if ($K{detect} && defined $A{log} && open my $fh, '<', $A{log}) {
    my $size = -s $fh;
    my $start = $size > $K{tail_bytes} ? $size - $K{tail_bytes} : 0;
    my $cut = $now - $K{window};
    # Only the window's lines are scored, and one before it only says how far
    # back the log goes, so the read starts a minute before the window, not at
    # the tail's start: on a busy server's 64 MB that read took about 0.7 s of
    # CPU a run for the few hundred lines a window holds.
    my $from = log_from($fh, $start, $size, $cut - 60);
    seek $fh, $from, 0;
    <$fh> if $from > 0;
    my (@recs, $lo);
    while (tell($fh) < $size) {
      my $l = <$fh>;
      last unless defined $l;
      next unless substr($l, -1) eq "\n";
      my ($ts) = $l =~ /\[([^\]]+)\]/ or next;
      my $e = ts_epoch($ts) or next;
      next if $e < $K{since};
      $lo //= $e;
      next if $e < $cut || $e > $now;
      my $r = build_rec($l) or next;
      push @recs, $r;
    }
    close $fh;
    if (defined $lo && $now - $lo >= $K{min_span}) {
      ($decl, $gip, $gnr, $gwl, $orig, $hold, $rip, $gex, $kip, $rcls) = analyse(\@recs, $cut, $now, $S->{F}, $S->{M});
      ($hdecl, $hhold, $hsess) = analyse_heavy(\@recs, $cut, $now, $S, $decl, $hold, $orig, $gex);
    } elsif ($start > 0) {
      push @LOG, 'NOTE: the last ' . int($K{tail_bytes} / 1048576) . ' MB of the log span under '
        . "$K{min_span}s, detection skipped this run (raise _NGINX_FLEET_TAIL_MB)";
    }
    se_report(\@recs, $now);
  }
  store_apply($S, $now, $decl, $gip, $gnr, $gwl, $orig, $hold, $rip, $gex, $kip, $rcls);
  store_apply_heavy($S, $now, $hdecl, $hhold, $hsess);
  store_prune($S, $now);
  my ($txt, $cnt) = render($S);
  my $ok = 1;
  $ok &&= write_file($A{store_tmp}, store_text($S)) if $any_ban;
  $ok &&= write_file($A{tmp_ua}, $txt->{ua});
  $ok &&= write_file($A{tmp_addr}, $txt->{addr});
  $ok &&= write_file($A{tmp_net}, $txt->{net});
  $ok &&= write_file($A{tmp_fp}, $txt->{fp});
  $ok &&= write_file($A{tmp_cls}, $txt->{cls});
  $ok &&= write_file($A{tmp_heavy}, $txt->{heavy});
  $ok &&= se_write($now);
  print "LOG $_\n" for @LOG;
  exit 2 unless $ok;
  printf "RESULT %d %d %d %d %d %d %d\n", $cnt->{fp}, $cnt->{addr}, $cnt->{net}, $cnt->{stale}, $cnt->{cls},
    $cnt->{heavy}, $cnt->{hv_wait};
  exit 0;
}

if ($MODE eq 'replay') {
  load_allow($A{csf_allow}, $A{web6_allow}, $A{csf_ignore});
  load_own($A{own});
  se_init(0);
  print "$_\n" for @LOG;
  my (%se_net, $FLG);
  if (defined $A{flags} && length $A{flags}) { open $FLG, '>', $A{flags} or die "cannot write flags\n"; }
  my (@win, $lo, $next);
  my $S = { F => {}, M => {}, H => {}, L => {} };
  my (%live_ua, %live_addr, %live_net, %live_fp, %live_cls, %live_heavy, %prev, %ev);
  my ($last_reload, $reloads, $passes, $lines, $blocked) = (-1e12, 0, 0, 0, 0);
  my %peak = (fp => 0, addr => 0, net => 0, stale => 0, cls => 0, heavy => 0);
  my (%fp_first, %fp_passes, %fp_holds, %fp_scope, %fp_blocked, %fp_orig);
  my (%hv_first, %hv_passes, %hv_holds, %hv_blocked, %hv_ua);
  my $pass = sub {
    my $now = shift;
    $passes++;
    @LOG = ();
    my ($decl, $gip, $gnr, $gwl, $orig, $hold, $rip, $gex, $kip, $rcls) = ({}, {}, {}, {}, {}, {}, {}, {}, {}, {});
    my ($hdecl, $hhold) = ({}, {});
    if ($now - $lo >= $K{min_span}) {
      ($decl, $gip, $gnr, $gwl, $orig, $hold, $rip, $gex, $kip, $rcls) = analyse(\@win, $now - $K{window}, $now, $S->{F}, $S->{M});
      ($hdecl, $hhold) = analyse_heavy(\@win, $now - $K{window}, $now, $S, $decl, $hold, $orig, $gex);
    }
    $fp_holds{$_}++ for keys %$hold;
    for my $hk (keys %$hdecl) {
      $hv_first{$hk} //= $now;
      $hv_passes{$hk}++;
      $hv_ua{$hk} //= $hdecl->{$hk}[1];
    }
    $hv_holds{$_}++ for grep { $S->{H}{$_} } keys %$hhold;
    for my $g (keys %$decl) {
      my ($host, $ual) = split /\x1f/, $g, 2;
      # An all-routes declaration with the stale scope unarmed stores nothing.
      next if $decl->{$g}[2] && eff_scope($ual, $now, undef) ne $decl->{$g}[2];
      $fp_first{$g} //= $now;
      $fp_passes{$g}++;
      # The latest scope: a fleet whose agent turns stale mid-replay moves.
      $fp_scope{$g} = eff_scope($ual, $now, undef);
      $fp_orig{$g} //= $orig->{$g};
    }
    store_apply($S, $now, $decl, $gip, $gnr, $gwl, $orig, $hold, $rip, $gex, $kip, $rcls);
    store_apply_heavy($S, $now, $hdecl, $hhold);
    store_prune($S, $now);
    my ($txt, $cnt) = render($S);
    for my $l (@LOG) { $ev{$1}++ if $l =~ /\A(SHAPE|UNBANNABLE|CAP|RELEASE|REALIP-SUSPECT|EXEMPT|CONFIG|HEAVY-HOLD|HEAVY-SHARED|HEAVY-RELEASE|HEAVY-SESSION|HEAVY|HOLD)/; }
    # Pass mode writes no fragment and reloads nothing while nothing has ever
    # been live, so the replay must not count that first header-only render.
    return if !%prev && !$cnt->{fp} && !$cnt->{heavy};
    # Pass mode applies a new or expired fingerprint, a scope change, a route
    # class change or a heavy address listed or released at once; a
    # member-only change waits for the reload gap.
    my $fp_changed = $txt->{ua} ne ($prev{ua} // '') || $txt->{fp} ne ($prev{fp} // '')
      || $txt->{cls} ne ($prev{cls} // '') || $txt->{heavy} ne ($prev{heavy} // '');
    my $changed = $fp_changed || $txt->{addr} ne ($prev{addr} // '') || $txt->{net} ne ($prev{net} // '');
    return unless $changed;
    return unless $fp_changed || $now - $last_reload >= $K{reload_gap};
    %prev = %$txt;
    $last_reload = $now;
    $reloads++;
    %live_ua = (); %live_addr = (); %live_net = (); %live_fp = (); %live_cls = (); %live_heavy = ();
    for my $l (split /\n/, $txt->{ua})   { $live_ua{lc $1} = $2 if $l =~ /\A"(.*)" (f[0-9a-f]{8});\z/; }
    for my $l (split /\n/, $txt->{addr}) { $live_addr{lc $1} = 1 if $l =~ /\A"(.*)" 1;\z/; }
    for my $l (split /\n/, $txt->{net})  { $live_net{lc $1} = 1 if $l =~ /\A"(.*)" 1;\z/; }
    for my $l (split /\n/, $txt->{fp})   { $live_fp{lc $1} = 1 if $l =~ /\A"(.*)" 1;\z/; }
    for my $l (split /\n/, $txt->{cls})  { $live_cls{lc $1} = 1 if $l =~ /\A"(.*)" 1;\z/; }
    for my $l (split /\n/, $txt->{heavy}) { $live_heavy{lc $1} = 1 if $l =~ /\A"(.*)" [12];\z/; }
    $peak{$_} = $cnt->{$_} > $peak{$_} ? $cnt->{$_} : $peak{$_} for qw(fp addr net stale cls heavy);
    if (defined $A{dump_dir} && length $A{dump_dir} && $cnt->{addr} >= $peak{addr}) {
      write_file("$A{dump_dir}/nginx_fleet_$_.conf", $txt->{$_}) for qw(ua addr net fp cls heavy);
    }
  };
  for my $file (@FILES) {
    open my $fh, '<', $file or die "cannot read $file\n";
    while (my $l = <$fh>) {
      $lines++;
      my ($ts) = $l =~ /\[([^\]]+)\]/;
      my $e = defined $ts ? ts_epoch($ts) : 0;
      unless ($e) { print $FLG "0\n" if $FLG; next; }
      $lo //= $e;
      $next //= (int($e / 60) + 1) * 60;
      while ($e >= $next) { $pass->($next); $next += 60; }
      my $r = build_rec($l);
      my $blk = 0;
      if ($r && $r->[1] ne '' && (my $id = $live_ua{$r->[3]})) {
        my $nt = $r->[1] =~ /\A(\d+\.\d+)\./ ? $1 : $r->[1];
        # Replay has no cookies: every request is treated as anonymous.
        if ($live_net{"$r->[2]|$nt|$id"}
            || (($live_addr{"$r->[2]|$r->[1]|$id"} || $live_fp{"$r->[2]|$id"}
                 || (defined $r->[5] && $live_cls{"$r->[2]|$r->[5]|$id"})) && $r->[6])) {
          $blk = 1;
          $blocked++;
          $fp_blocked{$r->[2] . "\x1f" . $r->[3]}++;
        }
      }
      # Replay has no cookies: a heavy address is refused on every request,
      # so none reaches PHP again and the second stage lists no 2 here.
      if (!$blk && $r && $r->[1] ne '' && $live_heavy{"$r->[2]|$r->[1]"}) {
        $blk = 1;
        $blocked++;
        $hv_blocked{"$r->[2]|$r->[1]"}++;
      }
      # A forged search engine name, as nginx would judge it: no cookies here.
      if ($r && $r->[14] =~ /\A[gba]\z/) {
        my ($f, $p) = se_bits($r->[1]);
        my $N = $se_net{"$r->[14]|" . se_show($f, substr($p, 0, $f == 4 ? 24 : 48))} //= [0, {}, 0];
        $N->[0]++;
        $N->[1]{$r->[1]} = 1;
        if (!$blk && $K{se_action} == 2) { $blk = 1; $blocked++; $N->[2]++; }
      }
      print $FLG "$blk\n" if $FLG;
      next unless $r;
      # A refused request never reaches PHP.
      @$r[7, 10, 11] = ('429', 0, 0) if $blk;
      push @win, $r;
      shift @win while @win && $win[0][0] < $e - $K{window} - 120;
    }
    close $fh;
  }
  close $FLG if $FLG;
  printf "REPLAY lines=%d passes=%d reloads=%d blocked=%d peak_fingerprints=%d peak_addresses=%d peak_networks=%d peak_stale=%d peak_classes=%d peak_heavy=%d\n",
    $lines, $passes, $reloads, $blocked, $peak{fp}, $peak{addr}, $peak{net}, $peak{stale}, $peak{cls},
    $peak{heavy};
  printf "EVENTS %s\n", join(' ', map { "$_=$ev{$_}" } sort keys %ev);
  my (%sc_fp, %sc_passes, %sc_blocked);
  for my $g (keys %fp_first) {
    my $sc = $fp_scope{$g};
    $sc_fp{$sc}++;
    $sc_passes{$sc} += $fp_passes{$g};
    $sc_blocked{$sc} += $fp_blocked{$g} // 0;
  }
  for my $sc (qw(A N S)) {
    printf "SCOPE scope=%s action=%s fingerprints=%d declaring_passes=%d blocked=%d\n", $sc,
      scope_ban($sc) ? 'BAN' : 'REPORT', $sc_fp{$sc} // 0, $sc_passes{$sc} // 0, $sc_blocked{$sc} // 0;
  }
  for my $g (sort { $fp_first{$a} <=> $fp_first{$b} || $a cmp $b } keys %fp_first) {
    my ($host, $ual) = split /\x1f/, $g, 2;
    printf "FINGERPRINT first=%d passes=%d holds=%d scope=%s action=%s blocked=%d host=%s ua=%s\n", $fp_first{$g},
      $fp_passes{$g}, $fp_holds{$g} // 0, $fp_scope{$g}, scope_ban($fp_scope{$g}) ? 'BAN' : 'REPORT',
      $fp_blocked{$g} // 0, $host, show($fp_orig{$g});
  }
  my ($hv_n, $hv_p, $hv_b) = (scalar(keys %hv_first), 0, 0);
  $hv_p += $_ for values %hv_passes;
  $hv_b += $_ for values %hv_blocked;
  printf "SCOPE scope=H action=%s addresses=%d declaring_passes=%d blocked=%d\n",
    $K{ban_h} ? 'BAN' : 'REPORT', $hv_n, $hv_p, $hv_b;
  for my $hk (sort { $hv_first{$a} <=> $hv_first{$b} || $a cmp $b } keys %hv_first) {
    my ($host, $ip) = split /\|/, $hk, 2;
    printf "HEAVY-ADDRESS first=%d passes=%d holds=%d action=%s blocked=%d host=%s ip=%s ua=%s\n",
      $hv_first{$hk}, $hv_passes{$hk}, $hv_holds{$hk} // 0, $K{ban_h} ? 'BAN' : 'REPORT',
      $hv_blocked{$hk} // 0, $host, $ip, show($hv_ua{$hk});
  }
  if ($K{se_action}) {
    print 'SE-LISTS ', join(' ', map {
      "$SE_NAME{$_}=" . ($SE_ARM{$_} ? "armed($SE_N{$_}[0]+$SE_N{$_}[1])" : "unarmed($SE_WHY{$_})")
    } qw(g b a)), "\n";
    my ($sr, $sb, %si) = (0, 0);
    for my $N (values %se_net) { $sr += $N->[0]; $sb += $N->[2]; $si{$_} = 1 for keys %{$N->[1]}; }
    printf "SCOPE scope=SE action=%s addresses=%d forged=%d blocked=%d\n", $K{se_action} == 2 ? 'BAN' : 'REPORT',
      scalar(keys %si), $sr, $sb;
    for my $k (sort { $se_net{$b}[0] <=> $se_net{$a}[0] || $a cmp $b } keys %se_net) {
      my ($e, $net) = split /\|/, $k, 2;
      printf "SE-NET engine=%s net=%s ips=%d forged=%d blocked=%d\n", $SE_NAME{$e}, $net,
        scalar(keys %{$se_net{$k}[1]}), $se_net{$k}[0], $se_net{$k}[2];
    }
  }
  exit 0;
}
exit 1;
_FLT_PERL_EOF

# Every address an interface of this server holds, comma separated: the
# heavy scope never declares the server itself, whatever address it calls its
# own sites from.
# Whole addresses only, so a cut never leaves part of one standing for another.
_fleet_own_addrs() {
  ip -o addr show 2> /dev/null | awk '{ print $4 }' | cut -d/ -f1 | tr -cd '0-9A-Fa-f:.\n' \
    | awk 'length($0) && (_n += length($0) + 1) <= 4000' | paste -sd, -
}

# Fills _ARGS with the validated knobs every mode passes to the analyser.
_fleet_common_args() {
  local _exempt_b64 _exempt_def_b64 _myip="" _own _shape=1
  _exempt_b64=$(printf '%s' "${_NGINX_FLEET_UA_EXEMPT}" | base64 | tr -d '\n')
  _exempt_def_b64=$(printf '%s' "${_FLT_UA_EXEMPT_DEFAULT}" | base64 | tr -d '\n')
  if [[ -f "${_MYIP_FILE}" ]]; then
    _myip=$(tr -cd '0-9.' 2> /dev/null < "${_MYIP_FILE}")
  fi
  _own=$(_fleet_own_addrs)
  [[ "${_NGINX_FLEET_SHAPE}" = "NO" ]] && _shape=0
  _ARGS=(
    "window=${_NGINX_FLEET_WINDOW}" "min_span=${_NGINX_FLEET_MIN_SPAN}"
    "tail_bytes=$(( _NGINX_FLEET_TAIL_MB * 1048576 ))"
    "ip_min=${_NGINX_FLEET_IP_MIN}" "req_min=${_NGINX_FLEET_REQ_MIN}"
    "share_pct=${_NGINX_FLEET_SHARE_PCT}" "noref_pct=${_NGINX_FLEET_NOREF_PCT}"
    "uniq_pct=${_NGINX_FLEET_UNIQ_PCT}" "uniq_min=${_NGINX_FLEET_UNIQ_MIN}"
    "bad_pct=${_NGINX_FLEET_BAD_PCT}"
    "allow_pct=${_NGINX_FLEET_ALLOW_PCT}" "cand_ips=${_NGINX_FLEET_CAND_IPS}"
    "net_min_ips=${_NGINX_FLEET_NET_MIN_IPS}" "ttl=${_NGINX_FLEET_TTL}"
    "member_ttl=${_NGINX_FLEET_MEMBER_TTL}" "reload_gap=${_NGINX_FLEET_RELOAD_GAP}"
    "large_ips=${_NGINX_FLEET_LARGE_IPS}" "large_ttl=${_NGINX_FLEET_LARGE_TTL}"
    "max_fp=${_NGINX_FLEET_MAX_FP}" "max_entries=${_NGINX_FLEET_MAX_ENTRIES}"
    "heavy_php_s=${_NGINX_FLEET_HEAVY_PHP_S}" "heavy_reqs=${_NGINX_FLEET_HEAVY_REQS}"
    "heavy_uniq_pct=${_NGINX_FLEET_HEAVY_UNIQ_PCT}" "heavy_max_uas=${_NGINX_FLEET_HEAVY_MAX_UAS}"
    "shape=${_shape}" "shape_min_reqs=${_NGINX_FLEET_SHAPE_MIN_REQS}"
    "exempt_b64=${_exempt_b64}" "exempt_default_b64=${_exempt_def_b64}" "myip=${_myip}"
    "own=${_own}"
  )
}

if [[ "${_MODE}" = "replay" ]]; then
  # Case-insensitive like the cnf knobs, but a bad value on the command line is
  # an error rather than a fallback: the operator is watching this run.
  _REPLAY_ACTION="${_REPLAY_ACTION^^}"
  _REPLAY_CRAWLER_ACTION="${_REPLAY_CRAWLER_ACTION^^}"
  _REPLAY_STALE_ACTION="${_REPLAY_STALE_ACTION^^}"
  _REPLAY_HEAVY_ACTION="${_REPLAY_HEAVY_ACTION^^}"
  case "${_REPLAY_ACTION}" in
    REPORT|BAN) : ;;
    *)
      echo "ERROR: --action must be BAN or REPORT" >&2
      exit 1
      ;;
  esac
  case "${_REPLAY_CRAWLER_ACTION}" in
    ""|REPORT|BAN) : ;;
    *)
      echo "ERROR: --crawler-action must be BAN, REPORT or empty" >&2
      exit 1
      ;;
  esac
  case "${_REPLAY_STALE_ACTION}" in
    ""|REPORT|BAN) : ;;
    *)
      echo "ERROR: --stale-action must be BAN, REPORT or empty" >&2
      exit 1
      ;;
  esac
  case "${_REPLAY_HEAVY_ACTION}" in
    REPORT|BAN) : ;;
    *)
      echo "ERROR: --heavy-action must be BAN or REPORT" >&2
      exit 1
      ;;
  esac
  _REPLAY_SE_ACTION="${_REPLAY_SE_ACTION^^}"
  _SE_ACT=0
  case "${_REPLAY_SE_ACTION}" in
    BAN) _SE_ACT=2 ;;
    REPORT) _SE_ACT=1 ;;
    *)
      echo "ERROR: --se-action must be BAN or REPORT" >&2
      exit 1
      ;;
  esac
  if [[ -z "${_REPLAY_SE_DIR}" ]]; then
    _SE_ACT=0
  elif [[ ! -d "${_REPLAY_SE_DIR}" ]]; then
    echo "ERROR: no such folder: ${_REPLAY_SE_DIR}" >&2
    exit 1
  fi
  if (( ${#_REPLAY_FILES[@]} == 0 )); then
    echo "ERROR: --replay needs at least one log file" >&2
    exit 1
  fi
  _FILE_ARGS=()
  for _F in "${_REPLAY_FILES[@]}"; do
    if [[ ! -f "${_F}" ]]; then
      echo "ERROR: no such log: ${_F}" >&2
      exit 1
    fi
    _FILE_ARGS+=("file=${_F}")
  done
  # The replay flags stand in for the cnf action knobs and resolve through the
  # same validation, so an empty --crawler-action inherits --action.
  _NGINX_FLEET_ACTION="${_REPLAY_ACTION}"
  _NGINX_FLEET_CRAWLER_ACTION="${_REPLAY_CRAWLER_ACTION}"
  _NGINX_FLEET_STALE_ACTION="${_REPLAY_STALE_ACTION}"
  _NGINX_FLEET_HEAVY_ACTION="${_REPLAY_HEAVY_ACTION}"
  _fleet_knobs
  _fleet_common_args
  _BAN_A=0
  _BAN_N=0
  _BAN_S=0
  _BAN_H=0
  [[ "${_NGINX_FLEET_ACTION}" = "BAN" ]] && _BAN_A=1
  [[ "${_NGINX_FLEET_CRAWLER_ACTION}" = "BAN" ]] && _BAN_N=1
  [[ "${_NGINX_FLEET_STALE_ACTION}" = "BAN" ]] && _BAN_S=1
  [[ "${_NGINX_FLEET_HEAVY_ACTION}" = "BAN" ]] && _BAN_H=1
  perl -e "${_FLT_PL}" -- mode=replay "${_ARGS[@]}" "ban_a=${_BAN_A}" "ban_n=${_BAN_N}" "ban_s=${_BAN_S}" \
    "ban_h=${_BAN_H}" detect=1 "csf_allow=${_REPLAY_ALLOW}" "csf_ignore=${_REPLAY_IGNORE}" \
    "web6_allow=${_WEB6_ALLOW}" "se_action=${_SE_ACT}" "se_dir=${_REPLAY_SE_DIR}" "zones=${_ZONES_FILE}" \
    "flags=${_REPLAY_FLAGS}" "dump_dir=${_REPLAY_DUMP}" "${_FILE_ARGS[@]}"
  exit $?
fi

if [[ "$(id -u)" -ne 0 ]]; then
  echo "ERROR: must run as root" >&2
  exit 1
fi
if ! command -v nginx > /dev/null 2>&1; then
  exit 0
fi
if [[ "${_MODE}" = "pass" ]]; then
  # Passive replication standby: the web tier is held down, nothing to learn.
  if [[ -e "/root/.standby.cnf" ]] && [[ ! -e "/root/.standby.serve.cnf" ]] \
    && [[ ! -e "/var/log/boa/.standby_promoted.pid" ]]; then
    exit 0
  fi
  # Single instance. The lock descriptors are closed on every service call below:
  # a daemon started under an inherited descriptor would hold the lock forever.
  exec 8> "${_SELF_LOCK}"
  if ! flock -n 8; then
    exit 0
  fi
fi

mkdir -p "${_OUT_DIR}" "${_LOG_DIR}"
if [[ "${_MODE}" = "pass" ]]; then
  _fleet_knobs
  _fleet_common_args
fi

_NOW=$(date +%s)
if [[ ! "${_NOW}" =~ ^[0-9]+$ ]]; then
  exit 0
fi
_SINCE=0
if [[ -f "${_CLEAR_STAMP}" ]]; then
  _SINCE=$(tr -cd '0-9' 2> /dev/null < "${_CLEAR_STAMP}")
  [[ "${_SINCE}" =~ ^[0-9]{1,12}$ ]] || _SINCE=0
fi
_DETECT=0
_BAN_A=0
_BAN_N=0
_BAN_S=0
_BAN_H=0
if [[ "${_NGINX_FLEET_DETECT}" = "YES" ]]; then
  _DETECT=1
  [[ "${_NGINX_FLEET_ACTION}" = "BAN" ]] && _BAN_A=1
  [[ "${_NGINX_FLEET_CRAWLER_ACTION}" = "BAN" ]] && _BAN_N=1
  [[ "${_NGINX_FLEET_STALE_ACTION}" = "BAN" ]] && _BAN_S=1
  [[ "${_NGINX_FLEET_HEAVY_ACTION}" = "BAN" ]] && _BAN_H=1
fi
_ANY_BAN=$(( _BAN_A | _BAN_N | _BAN_H ))
_HV_SES=0
[[ "${_NGINX_FLEET_HEAVY_SESSION}" = "REFUSE" ]] && _HV_SES=1
_SE_ACT=0
if (( _DETECT )); then
  [[ "${_NGINX_FLEET_SE_ACTION}" = "REPORT" ]] && _SE_ACT=1
  [[ "${_NGINX_FLEET_SE_ACTION}" = "BAN" ]] && _SE_ACT=2
fi

# /data/conf is root's, but an Octopus upgrade of an earlier release handed it
# to the account it upgraded, so a name there can still be a link or a FIFO
# that account left. Files there are read and put only inside the real
# directory, through these; work files live in a root-only directory in /run.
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
# stdin as the fresh file $1, owned by uid $2 and gid $3 with the mode $4,
# through the one handle that created it O_EXCL|O_NOFOLLOW (helper.sh.inc).
_ACCT_PUT_PL='use Fcntl; my ($n, $u, $g, $m) = @ARGV; local $/; my $d = <STDIN>; sysopen(my $h, $n, O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW, 0600) or exit 1; (print {$h} $d) or exit 1; chown($u, $g, $h) or exit 1; chmod(oct($m) & 0666, $h) or exit 1; close($h) or exit 1; exit 0'
# The file $1 (root's own, outside /data/conf) put as ./$2 in the current
# (pinned) directory, root's and 0644: written under a fresh name through one
# handle (_ACCT_PUT_PL), then renamed over the name, so a link or a FIFO at
# the name is replaced, never written through or opened; a directory there,
# which the rename cannot replace, is removed first.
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
# ./$1 in the current (pinned) directory copied into the file $2 (root's own,
# outside /data/conf) while ./$1 is a regular file of at most 32 MiB: read
# without following a link or blocking on a FIFO. Status 1 when it is not
# there, not one, or bigger (a file that size is none of these lists, and the
# copy lands in memory-backed /run).
_conf_get_file_here() {
  [ -f "./${1}" ] && [ ! -L "./${1}" ] || return 1
  [ "$(stat -c %s -- "./${1}" 2> /dev/null || echo 0)" -le 33554432 ] || return 1
  dd if="./${1}" of="${2}" iflag=nofollow,nonblock status=none 2> /dev/null
}

# BOA's own proxies in pre.d (the HTTPS one of a control panel, or of a site
# made by xoct ssl-gen, and the plain HTTP one it makes beside that for a
# dedicated address) hand each request to a port 80 vhost, which sees the
# proxy's address and never the visitor's, so what $boa_fleet_block refuses by
# the visitor's address is refused at the proxy or nowhere. These lines are the
# templates' own (conf/ssl_proxy.conf and conf/pln_proxy.conf beside this
# script), byte for byte.
IFS= read -r -d '' _PROXY_BLOCK <<'_PROXY_BLOCK_EOF'
  ### BOA-FLEET-GUARD-BEGIN
  ### Refuse here what the crawler guard refuses by the visitor's address: a
  ### crawler fleet's member, a heavy address, a forged search engine name.
  ### The vhost behind this proxy sees this proxy's own address, which the
  ### guard never judges. The block is in a proxy only while the installed
  ### zones file declares the variable, and not in one that answers every name
  ### for another server, which judges the visitor itself. nginx_fleet.sh puts
  ### it in and takes it out, but for a proxy changed by hand where BOA writes
  ### these lines and one it cannot replace: those stay as they are.
  if ($boa_fleet_block) {
    return 429;
  }
  ### BOA-FLEET-GUARD-END
_PROXY_BLOCK_EOF

# What each proxy named on the command line needs, a line for each: a verdict,
# a line number and the name. want=1 while the zones file declares the
# variable, own=this server's own addresses. A proxy with server_name _ answers
# every name of a dedicated address and hands it on: to this server, when that
# is an address one of its interfaces holds, and it gets the block, or else to
# another one, a moved account's, which judges the visitor itself, and it never
# keeps the block. An HTTPS proxy with a name of its own gets the block whatever
# its target: behind NAT a panel's own address is on no interface. A plain one
# is a dedicated address's always, so its target decides whatever its name. One
# that hands nothing on needs no block: it has no proxy_pass, or none in a
# server whose own return does not send every visitor elsewhere first (to
# HTTPS, where the other proxy judges).
#   put      the block goes in after that line: the end of the ban as the
#            template writes it, or the log_not_found line of a proxy written
#            before the template had a ban
#   cut      the block goes out
#   noanchor no such line, or more than one
#   changed  the marker lines are there and the check between them is not
#   own      it names the variable outside the marker lines, where it may not
#   in       the block is in, as it should be
#   hand     the variable is named, not in a block of BOA's alone: an owner's
#   ok       no block, as it should be, or nothing that can be told now: a
#            generator is still filling the template in, or the server's
#            addresses could not be read
# No POSIX class in here: the oldest mawk BOA runs on has none.
_PROXY_AWK='
function verdict(  v, at, whole, here) {
  if (f == "") return
  v = "ok"
  at = 0
  whole = (pairs && begins == pairs && ends == pairs && inner == refs)
  if (!sends) { goes += goes1; home += home1 }
  here = (goes && goes == home)
  if (half || (want && all && own == "")) v = "ok"
  else if (want && (here || !all)) {
    if (refs) v = whole ? "in" : "hand"
    else {
      if (begins || ends) v = "changed"
      else if (bans == 1 && banat) { v = "put"; at = banat }
      else if (!bans && logs == 1) { v = "put"; at = logat }
      else v = "noanchor"
    }
  } else if (refs) {
    if (whole) v = "cut"
    else v = "own"
  }
  print v, at, f
}
FILENAME != f {
  verdict()
  f = FILENAME
  n = begins = ends = pairs = inside = refs = inner = 0
  bans = ban = banat = logs = logat = named = half = goes = home = 0
  depth = goes1 = home1 = sends = 0
  all = (f ~ /pln_proxy[.]conf$/)
}
{
  n++
  t = $0
  sub(/#.*/, "", t)
  if ($0 == "  ### BOA-FLEET-GUARD-BEGIN") { begins++; inside = 1 }
  if ($0 == "  ### BOA-FLEET-GUARD-END") { ends++; if (inside) pairs++; inside = 0 }
  if (index(t, "$boa_fleet_block")) { refs++; if (inside) inner++ }
  if (index(t, "$is_banned")) bans++
  if ($0 == "  if ($is_banned) {") ban = 1
  else if (ban == 1 && $0 == "    return 444;") ban = 2
  else { if (ban == 2 && $0 == "  }") banat = n; ban = 0 }
  if ($0 ~ /^  log_not_found /) { logs++; logat = n }
  if (!named && $1 == "server_name") {
    named = 1
    if ($2 == "_;") all = 1
    if ($2 == "_dedicated_sn;") half = 1
  }
  if (depth == 1 && $1 == "return") sends = 1
  if ($1 == "proxy_pass") {
    goes1++
    x = $2
    sub(/;.*/, "", x)
    sub(/^https?:\/\//, "", x)
    sub(/[:\/].*/, "", x)
    if (x != "" && index(own, " " x " ")) home1++
  }
  depth += gsub(/[{]/, "", t) - gsub(/[}]/, "", t)
  if (depth == 0) {
    if (!sends) { goes += goes1; home += home1 }
    goes1 = home1 = sends = 0
  }
}
END { verdict() }'

# Every address an interface of this server that is up holds, a blank on each
# side of each; nothing when they cannot be read.
_proxy_own_addrs() {
  ip -o addr show up 2> /dev/null \
    | awk '{ sub(/\/.*/, "", $4); a = a " " $4 } END { if (a != "") print a " " }'
}

# The verdicts for every proxy in the current (pinned) pre.d. A zones file
# that is there and cannot be read says nothing, so nothing is judged then.
_proxy_judge_here() {
  local _want=0 _f
  local -a _files=()
  grep -qF 'map $boa_fleet_uaid $boa_fleet_block {' "${_ZONES_FILE}" 2> /dev/null
  case "$?" in
    0) _want=1 ;;
    1) : ;;
    *) [[ -e "${_ZONES_FILE}" ]] && return 0 ;;
  esac
  for _f in ./*ssl_proxy.conf ./*pln_proxy.conf; do
    [[ "${_f}" == *[[:cntrl:]]* ]] && continue
    [[ -f "${_f}" && ! -L "${_f}" ]] && _files+=("${_f}")
  done
  (( ${#_files[@]} )) || return 0
  awk -v want="${_want}" -v own="$(_proxy_own_addrs)" "${_PROXY_AWK}" "${_files[@]}"
}

# Writes proxy $3 of the current (pinned) pre.d with the block put in ($2 put)
# or taken out ($2 cut), by rename, with the owner and mode of the old file,
# which stays beside it as .fleet-proxy.<pid>.<$1> (nginx reads no dot name
# there); the sum of the new text goes to prx.sum.<$1>. Where the block goes in
# is read off the very text that is written: another writer may have been here
# since the list was made. Status 1 when it cannot be written, 3 when what is
# to go out is not a whole block of BOA's own, 2 when it is not for this run:
# another writer is here in this moment, the text does not wait for the block
# any more, or, for a put in the minute's run, its text changed within the
# last minute, so a generator may still be writing it. The time of
# its text, never its change time: BOA sets the modes in pre.d again every few
# minutes. Taking a block out never waits: until it is out, nginx takes no new
# configuration.
_proxy_one_here() {
  local _i="$1" _v="$2" _f="$3" _s _u _g _m _c _age _at _new _rc
  _new="./.fleet-proxy.$$.${_i}.new"
  _conf_get_file_here "${_f#./}" "${_WORK}/prx.old" || return 2
  _s=$(stat -c '%u %g %a %Y' -- "${_f}" 2> /dev/null)
  read -r _u _g _m _c <<< "${_s}"
  [[ "${_c}" =~ ^[0-9]+$ ]] || return 2
  if [[ "${_MODE}" = "pass" && "${_v}" = "put" ]]; then
    _age=$(( $(date +%s) - _c ))
    (( _age >= 0 && _age < 60 )) && return 2
  fi
  if [[ "${_v}" = "put" ]]; then
    read -r _v _at _ < <(awk -v want=1 -v own="$(_proxy_own_addrs)" "${_PROXY_AWK}" "${_WORK}/prx.old")
    [[ "${_v}" = "put" ]] || return 2
    awk -v at="${_at}" -v blk="${_WORK}/prx.block" '{ print }
      NR == at { while ((getline _l < blk) > 0) print _l }' "${_WORK}/prx.old" > "${_WORK}/prx.new"
  else
    awk '$0 == "  ### BOA-FLEET-GUARD-BEGIN" { if (s) exit 3; s = c = 1; next }
      $0 == "  ### BOA-FLEET-GUARD-END" { if (!s) exit 3; s = 0; next }
      s { next }
      { t = $0; sub(/#.*/, "", t); if (index(t, "$boa_fleet_block")) exit 3; print }
      END { if (s || !c) exit 3 }' "${_WORK}/prx.old" > "${_WORK}/prx.new"
  fi
  _rc=$?
  [[ "${_rc}" -eq 3 ]] && return 3
  if [[ "${_rc}" -ne 0 || ! -s "${_WORK}/prx.new" ]] \
    || ! perl -e "${_ACCT_PUT_PL}" "${_new}" "${_u}" "${_g}" "${_m}" < "${_WORK}/prx.new" \
    || ! cmp -s "${_WORK}/prx.new" "${_new}"; then
    rm -f -- "${_new}"
    return 1
  fi
  if ! cmp -s "${_WORK}/prx.old" "${_f}"; then
    rm -f -- "${_new}"
    return 2
  fi
  if ln -f -- "${_f}" "./.fleet-proxy.$$.${_i}" && mv -f -T -- "${_new}" "${_f}"; then
    md5sum < "${_WORK}/prx.new" | cut -c1-32 > "${_WORK}/prx.sum.${_i}"
    return 0
  fi
  rm -f -- "${_new}"
  return 1
}

# The old files kept beside the proxies go, but for one that could not be put
# back (_PROXY_BACK).
_proxy_done_here() {
  local _k
  for _k in ./.fleet-proxy.*; do
    [[ -e "${_k}" ]] || continue
    grep -qF -- "${_k} " "${_PROXY_BACK}" 2> /dev/null || rm -f -- "${_k}"
  done
}

# Applies the verdicts on stdin in the current (pinned) pre.d and prints what
# came of it: "<put|cut|bad> <n> <./name>", bad for one it cannot replace.
_proxy_apply_here() {
  local _v _at _f _i=0
  _proxy_done_here
  while read -r _v _at _f; do
    case "${_v}" in
      put|again)
        (( _PROXY_HOLD )) && continue
        _v=put
        ;;
      cut) : ;;
      *) continue ;;
    esac
    _i=$(( _i + 1 ))
    _proxy_one_here "${_i}" "${_v}" "${_f}"
    case "$?" in
      0) echo "${_v} ${_i} ${_f}" ;;
      1) echo "bad ${_i} ${_f}" ;;
    esac
  done
}

# Takes back what the "put" lines on stdin changed, and prints for each what
# came of it, with the old file kept:
#   back    the old file is there again: the text was still the one this run
#           wrote
#   theirs  another writer changed, removed or parked it meanwhile: that stands,
#           and only the block goes out of a text that still has it
#   hand    the same, but it names the variable outside a whole block of BOA's:
#           not a line of it is touched
#   kept    neither could be done: the block is still in it
_proxy_undo_here() {
  local _v _i _f _k
  while read -r _v _i _f; do
    [[ "${_v}" = "put" ]] || continue
    _k="./.fleet-proxy.$$.${_i}"
    if [[ ! -f "${_f}" || -L "${_f}" ]]; then
      echo "theirs ${_k} ${_f}"
    elif [[ "$(md5sum < "${_f}" | cut -c1-32)" = "$(cat "${_WORK}/prx.sum.${_i}" 2> /dev/null)" ]]; then
      if mv -f -T -- "${_k}" "${_f}" 2> /dev/null; then
        echo "back ${_k} ${_f}"
      else
        echo "kept ${_k} ${_f}"
      fi
    elif sed 's/#.*//' "${_f}" | grep -qF '$boa_fleet_block'; then
      _proxy_one_here "${_i}.out" cut "${_f}"
      case "$?" in
        0) echo "theirs ${_k} ${_f}" ;;
        3) echo "hand ${_k} ${_f}" ;;
        *) echo "kept ${_k} ${_f}" ;;
      esac
    else
      echo "theirs ${_k} ${_f}"
    fi
  done
}

# nginx's verdict on its configuration as it is on disk: silent when it
# passes, else its first error as one printable line, and 1.
_proxy_nginx_test() {
  local _out _w
  _out=$(nginx -t 2>&1 8>&- 9>&-) && return 0
  _w=$(printf '%s\n' "${_out}" | grep -m1 -E '\[(emerg|crit|error)\]')
  [[ -n "${_w}" ]] || _w=$(printf '%s\n' "${_out}" | head -n 1)
  printf '%s' "${_w:-no reason given}" | tr -cd '[:print:]' | cut -c1-300
  return 1
}

# The names of the lines $1 (put or cut) of the changes made, short.
_proxy_names() {
  awk -v v="$1" '$1 == v { print $3 }' "${_WORK}/prx.did" \
    | sed -e 's#^\./##' -e 's/^z_//' -e 's/_ssl_proxy\.conf$//' -e 's/_pln_proxy\.conf$/ (plain HTTP)/' \
    | paste -sd ' ' - | cut -c1-300
}

# A proxy left as it is gets one line in the log, and another only after it has
# changed.
_proxy_note_left() {
  local _v _at _f _sum _why
  : > "${_WORK}/prx.left"
  while read -r _v _at _f; do
    case "${_v}" in
      noanchor) _why="BOA's lines for the ban and for log_not_found are not in it as BOA writes them" ;;
      changed) _why="the guard's marker lines are in it and its check is not" ;;
      own) _why="it names \$boa_fleet_block in lines BOA did not write" ;;
      *) continue ;;
    esac
    _sum=$(_acct_in_real_dir "${_PRE_D}" md5sum -- "${_f}" 2> /dev/null | cut -c1-32)
    echo "${_sum:-unread} ${_v} ${_f}" >> "${_WORK}/prx.left"
    grep -qxF -- "${_sum:-unread} ${_v} ${_f}" "${_PROXY_LEFT}" 2> /dev/null && continue
    _fleet_note "NOTE: the proxy ${_PRE_D}/${_f#./} is left as it is, out of step with the crawler guard: ${_why}"
  done < "${_WORK}/prx.list"
  if [[ ! -s "${_WORK}/prx.left" ]]; then
    rm -f "${_PROXY_LEFT}"
  elif ! cmp -s "${_WORK}/prx.left" "${_PROXY_LEFT}"; then
    cat "${_WORK}/prx.left" > "${_PROXY_LEFT}"
  fi
}

# The proxies that wait for the block, each with the sum of its text, in the
# current (pinned) pre.d.
_proxy_sums_here() {
  local _v _at _f
  while read -r _v _at _f; do
    [[ "${_v}" = "put" || "${_v}" = "again" ]] && md5sum -- "${_f}"
  done < "${_WORK}/prx.list"
}

_proxy_sum() {
  _acct_in_real_dir "${_PRE_D}" md5sum -- "$1" 2> /dev/null | cut -c1-32
}

# The list $1 as the remembered file $2: none when it is empty.
_proxy_keep() {
  if [[ ! -s "$1" ]]; then
    rm -f "$2"
  elif ! cmp -s "$1" "$2"; then
    cat "$1" > "$2"
  fi
}

# True when the proxy $1 of the current (pinned) pre.d is gone or a link, or can
# be read and does not name the variable.
_proxy_out_here() {
  local _t
  [[ -f "$1" && ! -L "$1" ]] || return 0
  _t=$(sed 's/#.*//' "$1" 2> /dev/null) || return 1
  [[ "${_t}" != *'$boa_fleet_block'* ]]
}

# The verdicts into prx.list, with two things this script remembers. A proxy it
# could not replace ("<time> <sum> <./name>" in _PROXY_STUCK) is stuck while its
# text is the same, and tried again after an hour: what stopped it, a full disk
# or a flag on the file, does not show in the text. One whose block has to go
# and is still in it ("<kept file or -> <./name>" in _PROXY_BACK) has it taken
# out now, and is forgotten only once it is seen without it: a judging that
# failed or could not tell leaves the record as it is.
_proxy_list() {
  local _v _at _f _t _now _x _k _sure=1
  _acct_in_real_dir "${_PRE_D}" _proxy_judge_here > "${_WORK}/prx.raw" 2> /dev/null
  : > "${_WORK}/prx.list"
  : > "${_WORK}/prx.stuck"
  : > "${_WORK}/prx.back" || _sure=0
  if [[ -s "${_PROXY_BACK}" ]]; then
    while read -r _k _f; do
      _v=$(awk -v f="${_f}" '{ v = $1; sub(/^[^ ]* [^ ]* /, "") } $0 == f { print v; exit }' "${_WORK}/prx.raw")
      case "${_v}" in
        in|cut) : ;;
        ""|ok) _acct_in_real_dir "${_PRE_D}" _proxy_out_here "${_f}" && continue ;;
        *) continue ;;
      esac
      echo "${_k} ${_f}" >> "${_WORK}/prx.back" || _sure=0
    done < "${_PROXY_BACK}"
  fi
  _now=$(date +%s)
  while read -r _v _at _f; do
    if [[ "${_v}" = "in" && -s "${_WORK}/prx.back" ]]; then
      _x=$(awk -v f="${_f}" '{ sub(/^[^ ]* /, "") } $0 == f { print 1; exit }' "${_WORK}/prx.back")
      [[ -n "${_x}" ]] && _v=cut
    fi
    if [[ -s "${_PROXY_STUCK}" && ( "${_v}" = "put" || "${_v}" = "cut" ) ]]; then
      _x=$(grep -F -- " $(_proxy_sum "${_f}") ${_f}" "${_PROXY_STUCK}" | head -n 1)
      if [[ -n "${_x}" ]]; then
        echo "${_x}" >> "${_WORK}/prx.stuck"
        _t="${_x%% *}"
        [[ "${_t}" =~ ^[0-9]{1,12}$ ]] || _t=0
        if [[ "${_v}" = "put" ]]; then
          _v=stuck
          (( _now - _t < 0 || _now - _t >= 3600 )) && _v=again
        fi
      fi
    fi
    echo "${_v} ${_at} ${_f}" >> "${_WORK}/prx.list"
  done < "${_WORK}/prx.raw"
  _proxy_keep "${_WORK}/prx.stuck" "${_PROXY_STUCK}"
  if (( _sure )) && [[ -e "${_PROXY_BACK}" ]] && ! cmp -s "${_WORK}/prx.back" "${_PROXY_BACK}"; then
    _proxy_keep "${_WORK}/prx.back" "${_PROXY_BACK}"
    _acct_in_real_dir "${_PRE_D}" _proxy_done_here
  fi
}

# Remembers each proxy this run could not replace, and names it once for each
# text it has.
_proxy_note_stuck() {
  local _v _i _f _sum
  while read -r _v _i _f; do
    [[ "${_v}" = "bad" ]] || continue
    _sum=$(_proxy_sum "${_f}")
    if grep -qF -- " ${_sum} ${_f}" "${_WORK}/prx.stuck"; then
      grep -vF -- " ${_sum} ${_f}" "${_WORK}/prx.stuck" > "${_WORK}/prx.stuck2"
      cat "${_WORK}/prx.stuck2" > "${_WORK}/prx.stuck"
    else
      _fleet_note "ALERT: the proxy ${_PRE_D}/${_f#./} cannot be replaced (a flag on the file, a read-only or a full disk), so it stays as it is, out of step with the crawler guard"
    fi
    echo "$(date +%s) ${_sum} ${_f}" >> "${_WORK}/prx.stuck"
  done < "${_WORK}/prx.did"
  _proxy_keep "${_WORK}/prx.stuck" "${_PROXY_STUCK}"
}

# All that can change the verdict on a refused insert, as one sum: the zones
# file, what nginx loads first, nginx itself, and the proxies that wait.
_proxy_state() {
  {
    md5sum < "${_ZONES_FILE}"
    stat -L -c '%n %s %Y' "${_NGX_ETC}"/nginx.conf "${_NGX_ETC}"/conf.d/* "$(command -v nginx)"
    _acct_in_real_dir "${_PRE_D}" _proxy_sums_here
  } 2> /dev/null | md5sum | cut -c1-32
}

# Records why no block goes in: the state above, nginx's error without the
# block ($1, empty when it passes without) and with it ($2); $3 is kept when it
# is still in one of them. Said once for each reason.
_proxy_hold() {
  if [[ ! -f "${_PROXY_HELD}" || "$(sed -n 2p "${_PROXY_HELD}")" != "$1" \
    || "$(sed -n 3p "${_PROXY_HELD}")" != "$2" ]]; then
    if [[ -n "$1" ]]; then
      _fleet_note "NOTE: nginx -t does not pass as it is, so the crawler guard's refusal is not put into BOA's own proxies until it does: $1"
    elif [[ "${3:-}" = "kept" ]]; then
      _fleet_note "ALERT: nginx -t does not pass with the crawler guard's refusal in BOA's own proxies, and it is still in at least one of them: $2"
    else
      _fleet_note "ALERT: nginx -t does not pass with the crawler guard's refusal in BOA's own proxies, so it is taken back until they, the zones file or nginx change: $2"
    fi
  fi
  printf '%s\n%s\n%s\n' "$(_proxy_state)" "$1" "$2" > "${_PROXY_HELD}"
}

# True when the minute's run may try an insert: nothing is on record, or what
# the record was made for has changed. While the config fails for a reason of
# its own nginx is asked again every ten minutes, and nothing is written. A
# block nginx itself refused gets one more try an hour: a fault that came and
# went between two tests looks the same.
_proxy_may_try() {
  local _own _why _age
  [[ -f "${_PROXY_HELD}" ]] || return 0
  [[ "$(sed -n 1p "${_PROXY_HELD}")" = "$(_proxy_state)" ]] || return 0
  _own=$(sed -n 2p "${_PROXY_HELD}")
  _age=$(( $(date +%s) - $(stat -c %Y "${_PROXY_HELD}" 2> /dev/null || echo 0) ))
  if [[ -z "${_own}" ]]; then
    (( _age < 0 || _age >= 3600 ))
    return
  fi
  (( _age >= 0 && _age < 600 )) && return 1
  _why=$(_proxy_nginx_test) && return 0
  if [[ "${_why}" = "${_own}" ]]; then
    touch "${_PROXY_HELD}"
    return 1
  fi
  return 0
}

# Reloads nginx for proxies this script changed. One that cannot be made now
# (another file fails nginx -t, or the reload itself fails) stays owed, as does
# one a run that was cut off never came to: the record is there before the
# first proxy changes.
_proxy_reload() {
  local _why
  if _why=$(_proxy_nginx_test); then
    if service nginx reload > /dev/null 2>&1 8>&- 9>&-; then
      rm -f "${_PROXY_OWED}"
      return 0
    fi
    _why="nginx -t passes, the reload itself failed"
  fi
  if grep -q said "${_PROXY_OWED}" 2> /dev/null; then
    touch "${_PROXY_OWED}"
  else
    echo "$(date +%s) said" > "${_PROXY_OWED}"
    _fleet_note "NOTE: nginx could not be reloaded for its proxies yet, tried again until it is: ${_why}"
  fi
  return 1
}

# Makes a reload that is owed: every minute in the first five, then every ten.
# A later reload of the fleet maps has paid it.
_proxy_owed() {
  local _t0 _age _now
  [[ "${_MODE}" = "pass" && -f "${_PROXY_OWED}" ]] || return 0
  if [[ "${_RELOAD_STAMP}" -nt "${_PROXY_OWED}" ]]; then
    rm -f "${_PROXY_OWED}"
    return 0
  fi
  _now=$(date +%s)
  _t0=$(tr -cd '0-9' < "${_PROXY_OWED}")
  [[ "${_t0}" =~ ^[0-9]{1,12}$ ]] || _t0=0
  _age=$(( _now - $(stat -c %Y "${_PROXY_OWED}" 2> /dev/null || echo 0) ))
  (( _now - _t0 >= 300 && _age >= 0 && _age < 600 )) && return 0
  exec 9> "${_NGX_LOCK}"
  if flock -w 30 9 && _proxy_reload; then
    _fleet_note "PROXIES: nginx reloaded for its proxies"
  fi
  exec 9>&-
}

# A run that was cut off between an insert and nginx's test of it left the names
# of its proxies in _PROXY_TRY. The test is made now. Where nginx passes, its
# reload is owed: a cut-off barracuda pass left no record of one. Where it does
# not, the block goes out of those proxies again (_proxy_list). False when that
# could not be recorded: the names stay for the next run.
_proxy_cut_off() {
  local _why
  [[ -f "${_PROXY_TRY}" ]] || return 0
  if ! _why=$(_proxy_nginx_test); then
    cat "${_PROXY_TRY}" >> "${_PROXY_BACK}" || return 1
    _fleet_note "NOTE: a run was cut off before nginx tested the crawler guard's refusal in BOA's own proxies, and nginx -t does not pass, so it goes out of any that has it: ${_why}"
  elif [[ ! -f "${_PROXY_OWED}" ]]; then
    date +%s > "${_PROXY_OWED}"
  fi
  rm -f "${_PROXY_TRY}"
}

# Brings BOA's own proxies in pre.d in step with the installed zones file:
# the guard's refusal goes into them while that file declares the variable it
# reads, and out while it does not, since nginx takes no new configuration at
# all while one file names a variable no other declares. Not into all of them:
# a proxy that answers every name for another server never has it, and one
# changed by hand where BOA writes these lines (_proxy_note_left), or one that
# cannot be replaced (_proxy_note_stuck), stays as it is, named in the log.
#
# Judged again under the lock BOA's nginx config writers share, the nightly's
# rewrites of these files among them. No block goes into a config that does
# not test clean without it. One nginx -t does not accept is taken back, and
# only over the text this run wrote (_proxy_undo_here), or by the next run when
# this one is cut off (_proxy_cut_off); the minute's run then waits for a
# change (_proxy_may_try). Taking a block out is never undone.
# While a barracuda or an Octopus pass runs, the minute's run leaves pre.d to
# it.
_fleet_proxies() {
  local _wait=120 _why="" _own="" _mark=0 _tried=0 _puts _cuts _v _k _f
  if [[ "${_MODE}" = "pass" ]]; then
    [[ -e "/run/boa_run.pid" || -e "/run/octopus_install_run.pid" ]] && return 0
    _wait=30
  fi
  [[ -d "${_PRE_D}" ]] || return 0
  _proxy_list
  _proxy_note_left
  if ! grep -qE '^(put|again) ' "${_WORK}/prx.list"; then
    rm -f "${_PROXY_HELD}"
    _PROXY_HOLD=1
  elif [[ "${_MODE}" = "pass" ]] && ! _proxy_may_try; then
    _PROXY_HOLD=1
  fi
  if (( _PROXY_HOLD )) && [[ ! -f "${_PROXY_TRY}" ]] && ! grep -q '^cut ' "${_WORK}/prx.list"; then
    _proxy_owed
    return 0
  fi

  exec 9> "${_NGX_LOCK}"
  if ! flock -w "${_wait}" 9; then
    _fleet_note "NOTE: shared nginx-config lock busy; BOA's own proxies wait for the next run"
    exec 9>&-
    return 0
  fi
  if ! printf '%s' "${_PROXY_BLOCK}" > "${_WORK}/prx.block"; then
    _fleet_note "ALERT: cannot write in ${_WORK}; BOA's own proxies wait for the next run"
    exec 9>&-
    return 0
  fi
  _proxy_cut_off || _PROXY_HOLD=1
  _proxy_list
  if (( ! _PROXY_HOLD )) && grep -qE '^(put|again) ' "${_WORK}/prx.list"; then
    if ! _why=$(_proxy_nginx_test); then
      _proxy_hold "${_why}" ""
      _PROXY_HOLD=1
    else
      _tried=1
      if ! sed -nE 's/^(put|again) [0-9]+ /- /p' "${_WORK}/prx.list" > "${_PROXY_TRY}"; then
        _fleet_note "ALERT: cannot write ${_PROXY_TRY}; the crawler guard's refusal waits for the next run"
        _PROXY_HOLD=1
      fi
    fi
  fi
  if [[ "${_MODE}" = "pass" && ! -f "${_PROXY_OWED}" ]]; then
    date +%s > "${_PROXY_OWED}"
    _mark=1
  fi
  _acct_in_real_dir "${_PRE_D}" _proxy_apply_here < "${_WORK}/prx.list" > "${_WORK}/prx.did"
  _puts=$(grep -c '^put ' "${_WORK}/prx.did")
  _cuts=$(grep -c '^cut ' "${_WORK}/prx.did")
  if (( _puts )) && ! _why=$(_proxy_nginx_test); then
    _acct_in_real_dir "${_PRE_D}" _proxy_undo_here < "${_WORK}/prx.did" > "${_WORK}/prx.undone"
    _puts=0
    while read -r _v _k _f; do
      case "${_v}" in
        theirs)
          _fleet_note "NOTE: the proxy ${_PRE_D}/${_f#./} was changed or taken away while nginx tested it: that stands, without the crawler guard's refusal"
          ;;
        hand)
          _fleet_note "ALERT: the proxy ${_PRE_D}/${_f#./} was changed while nginx tested it, and it names \$boa_fleet_block in lines BOA did not write: it is left as it is"
          ;;
        kept)
          echo "${_k} ${_f}" >> "${_PROXY_BACK}" || _tried=0
          _fleet_note "ALERT: the crawler guard's refusal could not be taken back out of the proxy ${_PRE_D}/${_f#./}, and nginx -t does not pass with it; its old text is kept as ${_PRE_D}/${_k#./}, and it is tried again every minute"
          ;;
      esac
    done < "${_WORK}/prx.undone"
    # a fault another writer brought in meanwhile is not the block's
    if grep -q '^kept ' "${_WORK}/prx.undone"; then
      _proxy_hold "" "${_why}" kept
    elif _own=$(_proxy_nginx_test); then
      _proxy_hold "" "${_why}"
    else
      _proxy_hold "${_own}" ""
    fi
  elif (( _puts )); then
    rm -f "${_PROXY_HELD}"
  fi
  (( _tried )) && rm -f "${_PROXY_TRY}"
  _acct_in_real_dir "${_PRE_D}" _proxy_done_here
  (( _puts )) && _fleet_note "PROXIES: the crawler guard's refusal put into BOA's own proxies (${_puts}): $(_proxy_names put)"
  (( _cuts )) && _fleet_note "PROXIES: the crawler guard's refusal taken out of BOA's own proxies (${_cuts}): $(_proxy_names cut)"
  _proxy_note_stuck
  if [[ "${_MODE}" = "pass" ]] && (( _puts || _cuts )); then
    _proxy_reload
    exec 9>&-
    return 0
  fi
  if (( _cuts && ! _puts )) && ! _why=$(_proxy_nginx_test); then
    _fleet_note "NOTE: nginx -t still does not pass: ${_why}"
  fi
  exec 9>&-
  (( _mark )) && rm -f "${_PROXY_OWED}"
  _proxy_owed
}

_WORK="$(mktemp -d /run/.nginx_fleet.XXXXXX 2> /dev/null)" || {
  _fleet_note "ALERT: cannot create a work directory in /run; fleet maps left untouched"
  exit 1
}
trap 'rm -rf -- "${_WORK}"' EXIT

_fleet_proxies
[[ "${_MODE}" = "proxies" ]] && exit 0

# The analyser writes the new fragments into the work directory; the live ones
# (_OUTN in /data/conf) are read, backed up (_BAKN) and replaced only through
# the pinned helpers above.
_NAMES=(ua addr net fp cls heavy se sed)
declare -A _TMP _OUT _OUTN _BAKN _LIVE
for _F in "${_NAMES[@]}"; do
  _OUTN[${_F}]="nginx_fleet_${_F}.conf"
  _OUT[${_F}]="${_OUT_DIR}/${_OUTN[${_F}]}"
  _TMP[${_F}]="${_WORK}/${_F}.new"
  _BAKN[${_F}]=".nginx_fleet_${_F}.last_good.conf"
  _LIVE[${_F}]="${_WORK}/${_F}.live"
done
_STORE_TMP="${_STORE}.tmp.$$"
_SE_STORE_TMP="${_SE_STORE}.tmp.$$"

_fleet_cleanup() {
  rm -f "${_TMP[ua]}" "${_TMP[addr]}" "${_TMP[net]}" "${_TMP[fp]}" "${_TMP[cls]}" "${_TMP[heavy]}" \
    "${_TMP[se]}" "${_TMP[sed]}" "${_STORE_TMP}" "${_SE_STORE_TMP}"
}

# True when none of the fragment names holds anything; a link or a
# FIFO left there counts as something, so the install below replaces it.
_fleet_no_fragments() {
  local _f
  for _f in "${_NAMES[@]}"; do
    [[ -e "${_OUT[${_f}]}" || -L "${_OUT[${_f}]}" ]] && return 1
  done
  return 0
}

# True when every fragment name holds a regular file or nothing: a link or a
# FIFO left at a name is replaced at once, never left for the reload gap.
_fleet_names_plain() {
  local _f
  for _f in "${_NAMES[@]}"; do
    if [[ -e "${_OUT[${_f}]}" || -L "${_OUT[${_f}]}" ]] && [[ ! -f "${_LIVE[${_f}]}" ]]; then
      return 1
    fi
  done
  return 0
}

# True when the new heavy fragment lists an address the live one lacks.
_fleet_heavy_added() {
  if [[ ! -f "${_LIVE[heavy]}" ]]; then
    grep -q '^"' "${_TMP[heavy]}" 2> /dev/null
    return $?
  fi
  grep -vxF -f "${_LIVE[heavy]}" "${_TMP[heavy]}" 2> /dev/null | grep -q '^"'
}

# Reverse DNS stands in for a list that has not caught up with a new crawler
# address: each engine names its crawlers' addresses in its own zone, and the
# name must lead back to the address, since anyone can write any name into the
# reverse zone of an address of their own. The name a lookup returns is
# somebody else's text, so only host name characters of it are ever read.
_SE_NAME_G='^((crawl|geo-crawl)-[0-9a-f-]+\.(geo\.)?googlebot\.com|(rate-limited-proxy|google-proxy)-[0-9a-f-]+\.google\.com)$'
_SE_NAME_B='^[a-z0-9.-]+\.search\.msn\.com$'
_SE_NAME_A='^[a-z0-9.-]+\.applebot\.apple\.com$'

# True when $1 is a name the engine $2 gives its crawlers.
_se_name_ok() {
  local _re=""
  case "$2" in
    g) _re="${_SE_NAME_G}" ;;
    b) _re="${_SE_NAME_B}" ;;
    a) _re="${_SE_NAME_A}" ;;
    *) return 1 ;;
  esac
  [[ "${1,,}" =~ ${_re} ]]
}

# One lookup within $1 seconds; host's answer, and 0 for one, 1 when the name
# or address has no such record, 2 when nobody could say.
_se_host() {
  local _left="$1" _out _rc
  shift
  (( _left > 0 )) || return 2
  _out=$(timeout -k 1 "${_left}" host -W 2 "$@" 2>&1)
  _rc=$?
  printf '%s\n' "${_out}" | tr -cd 'A-Za-z0-9 .:_()\n-'
  (( _rc == 0 )) && return 0
  [[ "${_out}" =~ NXDOMAIN|has\ no\ [A-Z]+\ record ]] && return 1
  return 2
}

# Judges address $2 for engine $1 within ten seconds. Prints "V <name>" when
# the engine's own reverse name leads back to the address, "R <name>" when the
# address has another name or none, "U -" when DNS gave no answer.
_se_ask() {
  local _e="$1" _a="$2" _t0="${SECONDS}" _ans _rc _nm _x _q="A" _w="address" _first="-" _und=0 _n=0
  [[ "${_a}" == *:* ]] && _q="AAAA" && _w="IPv6 address"
  _ans=$(_se_host 4 "${_a}")
  _rc=$?
  (( _rc == 1 )) && echo "R -" && return 0
  (( _rc == 2 )) && echo "U -" && return 0
  while IFS= read -r _nm; do
    [[ -n "${_nm}" ]] || continue
    _nm="${_nm%.}"
    _nm="${_nm,,}"
    (( ${#_nm} <= 253 )) || continue
    [[ "${_first}" = "-" ]] && _first="${_nm}"
    _se_name_ok "${_nm}" "${_e}" || continue
    (( ++_n > 3 )) && break
    _ans=$(_se_host "$(( 9 - (SECONDS - _t0) < 4 ? 9 - (SECONDS - _t0) : 4 ))" -t "${_q}" "${_nm}")
    _rc=$?
    (( _rc == 2 )) && _und=1
    while IFS= read -r _x; do
      if perl -MSocket -e 'my @b = map { Socket::inet_pton($_ =~ /:/ ? Socket::AF_INET6() : Socket::AF_INET(), $_) } @ARGV;
        exit(defined $b[0] && defined $b[1] && $b[0] eq $b[1] ? 0 : 1)' -- "${_a}" "${_x}" 2> /dev/null; then
        echo "V ${_nm}"
        return 0
      fi
    done < <(sed -n "s/^.* has ${_w} \([0-9A-Fa-f:.]*\)\$/\1/p" <<< "${_ans}")
  done < <(sed -n 's/^.* domain name pointer \([A-Za-z0-9._-]*\)$/\1/p' <<< "${_ans}")
  if (( _und )); then echo "U -"; else echo "R ${_first}"; fi
}

# Asks about the addresses the analyser named, all at once, before the maps
# are put in place, so one that proves to be the engine's own is cleared by
# this very run, or waits for the reload gap like a member. The answers go
# into the store: cleared for a week, refuted for a day, no answer for ten
# minutes. A cleared address shows the engine's list is behind, and a name
# in googleusercontent.com can be a crawler Google has just moved there:
# either one starts a fetch of the lists, at most one an hour.
_se_rdns() {
  local _i=0 _c _e _a _v _how _k _nm _bits _fetch=0 _t
  local -a _pids=()
  local -A _en=([g]=google [b]=bing [a]=apple)
  (( ${#_SE_CAND[@]} )) && [[ "${_NGINX_FLEET_SE_RDNS}" = "YES" ]] || return 0
  command -v host > /dev/null 2>&1 || return 0
  for _c in "${_SE_CAND[@]}"; do
    read -r _e _a _v _how <<< "${_c}"
    _se_ask "${_e}" "${_a}" > "${_WORK}/rdns.${_i}" 2> /dev/null 8>&- &
    _pids+=("$!")
    _i=$(( _i + 1 ))
  done
  wait "${_pids[@]}" 2> /dev/null
  _i=0
  : > "${_WORK}/rdns.geo"
  for _c in "${_SE_CAND[@]}"; do
    read -r _e _a _v _how <<< "${_c}"
    _k=""
    _nm=""
    read -r _k _nm < "${_WORK}/rdns.${_i}"
    _i=$(( _i + 1 ))
    [[ "${_nm}" =~ ^[a-z0-9._-]{1,253}$ ]] || _nm="-"
    case "${_k}" in
      V)
        echo "V|$(( _NOW + 604800 ))|${_e}|${_a}|${_nm}" >> "${_SE_STORE_TMP}"
        _bits=32
        [[ "${_a}" == *:* ]] && _bits=128
        echo "${_a}/${_bits} ${_v};" >> "${_WORK}/rdns.geo"
        if [[ "${_how}" = "new" ]]; then
          _fleet_note "SE-RDNS-VERIFIED engine=${_en[${_e}]} ip=${_a} name=${_nm}"
          _fetch=1
        fi
        ;;
      R)
        echo "R|$(( _NOW + 86400 ))|${_e}|${_a}|${_nm}" >> "${_SE_STORE_TMP}"
        _fleet_note "SE-RDNS-REFUTED engine=${_en[${_e}]} ip=${_a} name=${_nm}"
        [[ "${_nm}" == *.googleusercontent.com ]] && _fetch=1
        ;;
      *)
        # One already cleared stays cleared until its week is over.
        [[ "${_how}" = "new" ]] && echo "U|$(( _NOW + 600 ))|${_e}|${_a}|-" >> "${_SE_STORE_TMP}"
        ;;
    esac
  done
  # The new lines go where the analyser will write them from the next pass on,
  # in the same order, so that pass finds nothing changed.
  if (( _CNT_SE > 0 )) && [[ -s "${_WORK}/rdns.geo" ]]; then
    {
      sed '/^# cleared by reverse DNS$/q' "${_TMP[se]}"
      { sed '1,/^# cleared by reverse DNS$/d' "${_TMP[se]}"; cat "${_WORK}/rdns.geo"; } | sort -u
    } > "${_WORK}/se.merged" && mv -f "${_WORK}/se.merged" "${_TMP[se]}"
  fi
  if (( _fetch )); then
    _t=$(stat -c %Y "${_SE_FETCH_STAMP}" 2> /dev/null)
    [[ "${_t}" =~ ^[0-9]{1,12}$ ]] || _t=0
    if (( _NOW - _t >= 3600 || _t > _NOW )) && grep -q -- '--crawl-ranges' "${_SE_FETCHER}" 2> /dev/null; then
      : > "${_SE_FETCH_STAMP}"
      setsid bash "${_SE_FETCHER}" --crawl-ranges --now > /dev/null 2>&1 < /dev/null 8>&- 9>&- &
    fi
  fi
}

# True when the search engine fragment $1 (se or sed) is not there and would
# hold no line: written with the next change, not a change of its own, so a
# server that refuses no forged name gets no reload for it.
_se_idle() {
  [[ "$1" = "se" || "$1" = "sed" ]] || return 1
  [[ ! -e "${_OUT[$1]}" && ! -L "${_OUT[$1]}" ]] || return 1
  ! grep -qv '^#' "${_TMP[$1]}" 2> /dev/null
}

# True when neither the engines' lists nor the dates changed. Whatever else
# did (an address reverse DNS cleared, an allow entry) waits for the gap.
_se_lists_same() {
  _se_idle se && _se_idle sed && return 0
  [[ -f "${_LIVE[se]}" && -f "${_LIVE[sed]}" ]] || return 1
  cmp -s "${_TMP[sed]}" "${_LIVE[sed]}" || return 1
  [[ "$(grep -m1 '^# lists ' "${_TMP[se]}")" = "$(grep -m1 '^# lists ' "${_LIVE[se]}")" ]]
}

_fleet_revert() {
  local _f
  for _f in "${_NAMES[@]}"; do
    if _acct_in_real_dir "${_OUT_DIR}" _conf_get_file_here "${_BAKN[${_f}]}" "${_WORK}/${_f}.back"; then
      _acct_in_real_dir "${_OUT_DIR}" _conf_put_file_here "${_WORK}/${_f}.back" "${_OUTN[${_f}]}"
    else
      _acct_in_real_dir "${_OUT_DIR}" rm -f -- "./${_OUTN[${_f}]}"
    fi
  done
}

# The live fragments, as regular files only, read into the work directory
# before the analyser runs: the heavy one says which listings are live.
for _F in "${_NAMES[@]}"; do
  _acct_in_real_dir "${_OUT_DIR}" _conf_get_file_here "${_OUTN[${_F}]}" "${_LIVE[${_F}]}"
done

# What the heavy scope's second stage reads besides: when the fleet maps last
# went live, when the zones file was installed (its change time: the install
# keeps the source's modification time), whether its heavy map reads the
# fragment, and whether that map has a line for 2.
_LIVE_AT=0
if [[ -f "${_RELOAD_STAMP}" ]]; then
  _LIVE_AT=$(tr -cd '0-9' 2> /dev/null < "${_RELOAD_STAMP}")
fi
[[ "${_LIVE_AT}" =~ ^[0-9]{1,12}$ ]] || _LIVE_AT=0
_ZONES_AT=$(stat -c %Z "${_ZONES_FILE}" 2> /dev/null)
[[ "${_ZONES_AT}" =~ ^[0-9]{1,12}$ ]] || _ZONES_AT=0
_HV_MAP=0
_HV_TWO=0
if grep -qF 'include  /data/conf/nginx_fleet_heavy.con[f];' "${_ZONES_FILE}" 2> /dev/null; then
  _HV_MAP=1
  if awk 'index($0, "map $boa_fleet_heavy $boa_fleet_hvhit {") == 1 { _m = 1; next }
    _m && /^}/ { _m = 0 }
    _m && $1 == "2" && $2 == "1;" { _f = 1 }
    END { exit !_f }' "${_ZONES_FILE}" 2> /dev/null; then
    _HV_TWO=1
  fi
fi

# What the search engine check reads besides: whether the zones file has the
# maps for its fragments, and the proxies nginx takes a visitor's address from.
_SE_MAP=0
grep -qxF 'geo $remote_addr $boa_se_net {' "${_ZONES_FILE}" 2> /dev/null && _SE_MAP=1
_SE_REAL=""
if (( _SE_ACT )); then
  for _F in nginx_cloudflare_real_ip.conf nginx_cloudflare_real_ip.cmig; do
    _acct_in_real_dir "${_OUT_DIR}" _conf_get_file_here "${_F}" "${_WORK}/${_F}" \
      && _SE_REAL="${_SE_REAL}${_SE_REAL:+,}${_WORK}/${_F}"
  done
fi
_SE_RES=""
_SE_CAND=()
_RESULT=""
while IFS= read -r _LINE; do
  case "${_LINE}" in
    "LOG "*)    _fleet_note "${_LINE#LOG }" ;;
    "RESULT "*) _RESULT="${_LINE#RESULT }" ;;
    "SE "*)     _SE_RES="${_LINE#SE }" ;;
    "SECAND "*) _SE_CAND+=("${_LINE#SECAND }") ;;
  esac
done < <(perl -e "${_FLT_PL}" -- mode=pass "${_ARGS[@]}" "now=${_NOW}" "since=${_SINCE}" \
  "ban_a=${_BAN_A}" "ban_n=${_BAN_N}" "ban_s=${_BAN_S}" "ban_h=${_BAN_H}" "detect=${_DETECT}" \
  "log=${_ACCESS_LOG}" "store=${_STORE}" "store_tmp=${_STORE_TMP}" \
  "csf_allow=${_CSF_ALLOW}" "csf_ignore=${_CSF_IGNORE}" "web6_allow=${_WEB6_ALLOW}" \
  "tmp_ua=${_TMP[ua]}" "tmp_addr=${_TMP[addr]}" "tmp_net=${_TMP[net]}" "tmp_fp=${_TMP[fp]}" \
  "tmp_cls=${_TMP[cls]}" "tmp_heavy=${_TMP[heavy]}" "hv_session=${_HV_SES}" "hv_map=${_HV_MAP}" \
  "hv_two=${_HV_TWO}" "reload_at=${_LIVE_AT}" "zones_at=${_ZONES_AT}" "live_heavy=${_LIVE[heavy]}" \
  "zones=${_ZONES_FILE}" "se_action=${_SE_ACT}" "se_map=${_SE_MAP}" "se_dir=${_SE_DIR}" \
  "se_store=${_SE_STORE}" "se_store_tmp=${_SE_STORE_TMP}" "se_real=${_SE_REAL}" \
  "tmp_se=${_TMP[se]}" "tmp_sed=${_TMP[sed]}" "live_sed=${_LIVE[sed]}" 2> /dev/null)
if [[ ! "${_RESULT}" =~ ^[0-9]+\ [0-9]+\ [0-9]+\ [0-9]+\ [0-9]+\ [0-9]+\ [0-9]+$ ]] \
  || [[ ! "${_SE_RES}" =~ ^[0-9]+\ [0-9]+$ ]]; then
  _fleet_note "ALERT: fleet analyser failed or could not write its temp files; store and live maps left untouched"
  _fleet_cleanup
  exit 1
fi
read -r _CNT_FP _CNT_ADDR _CNT_NET _CNT_STALE _CNT_CLS _CNT_HEAVY _CNT_HVWAIT <<< "${_RESULT}"
read -r _CNT_SE _CNT_SED <<< "${_SE_RES}"

# The search engine check's store: the analyser's, with what reverse DNS says
# now. A failure here only means asking again.
if (( _SE_ACT )); then
  _se_rdns
  mv -f "${_SE_STORE_TMP}" "${_SE_STORE}" \
    || _fleet_note "ALERT: cannot install ${_SE_STORE}; reverse DNS results are lost this run"
else
  rm -f "${_SE_STORE}" "${_SE_STORE_TMP}"
fi

# No scope in BAN (or DETECT=NO) means no store at all, so a later switch back
# to BAN starts from fresh evidence instead of resurrecting old members.
if (( _ANY_BAN )); then
  if (( _CNT_FP == 0 && _CNT_HEAVY == 0 )) && [[ ! -s "${_STORE}" ]]; then
    # Nothing live and nothing recorded: leave no empty file behind, so a box
    # that has never seen a fleet keeps a clean state directory.
    rm -f "${_STORE}" "${_STORE_TMP}"
  elif ! mv -f "${_STORE_TMP}" "${_STORE}"; then
    _fleet_note "ALERT: cannot install ${_STORE}; live maps left untouched"
    _fleet_cleanup
    exit 1
  fi
else
  rm -f "${_STORE}" "${_STORE_TMP}"
fi

# Nothing live and nothing stale to clear: leave the include globs empty.
if (( _CNT_FP == 0 && _CNT_HEAVY == 0 && _CNT_SE == 0 )) && _fleet_no_fragments; then
  _fleet_cleanup
  exit 0
fi
# Fragments are inert until the zones file declares the maps that read them.
if ! grep -qF 'map $boa_fleet_uaid $boa_fleet_block {' "${_ZONES_FILE}" 2> /dev/null; then
  _fleet_cleanup
  exit 0
fi
# A zones file from before the heavy map lists a heavy address but cannot
# refuse it until the new one is installed: the script update installs it
# within the hour of a publish, a barracuda pass on its next run.
if (( _CNT_HEAVY > 0 && _HV_MAP == 0 )) && _fleet_heavy_added; then
  _fleet_note "NOTE: ${_ZONES_FILE} has no heavy map yet: a heavy address is listed, and refused once the script update or a barracuda pass installs the new zones file"
fi

_CHANGED=0
for _F in "${_NAMES[@]}"; do
  if [[ ! -f "${_LIVE[${_F}]}" ]] || ! cmp -s "${_TMP[${_F}]}" "${_LIVE[${_F}]}"; then
    _se_idle "${_F}" && continue
    _CHANGED=1
  fi
done
# A zones file installed after the last fleet reload may not be loaded yet (a
# barracuda pass installs it without a reload, and the script update's own
# reload leaves no stamp here), so a listed heavy address waits for a fleet
# reload before its second stage counts: one is made, within the reload gap.
# An attempt that configtest or the reload refuses records the install and
# is made again once the reload gap has passed since, ten minutes at the
# least: a configtest failing on another file costs one ALERT a gap, not one
# a minute, and a reload made by hand writes no stamp here, so the listing
# still goes live after the fault is fixed. One that succeeds in the
# install's own second is made again after the gap.
_FORCED=0
if (( _HV_SES && _HV_MAP && _CNT_HVWAIT > 0 )); then
  _TRIED=$(tr -cd '0-9' 2> /dev/null < "${_ZONES_TRIED}")
  _TRIED_AT=$(stat -c %Y "${_ZONES_TRIED}" 2> /dev/null)
  [[ "${_TRIED_AT}" =~ ^[0-9]{1,12}$ ]] || _TRIED_AT=0
  _RETRY="${_NGINX_FLEET_RELOAD_GAP}"
  (( _RETRY < 600 )) && _RETRY=600
  if [[ "${_TRIED}" != "${_ZONES_AT}" ]] || (( _NOW - _TRIED_AT >= _RETRY )); then
    _CHANGED=1
    _FORCED=1
  fi
fi
if (( _CHANGED == 0 )); then
  _fleet_cleanup
  exit 0
fi
# A live fleet adds members on most runs. A new or expired fingerprint, one
# moving to the stale scope, a route class it gains or loses, or a heavy
# address listed or released (an expiry, REPORT, clearwebbans), applies at
# once, and so does a search engine's changed list, or the dates it may be
# used on; a member-only change waits for _NGINX_FLEET_RELOAD_GAP since the last
# reload, so a long fleet costs one reload per gap, not one per minute. A
# heavy listing's fragment line carries no expiry, so a renewal changes
# nothing there.
if _fleet_names_plain && [[ -f "${_LIVE[ua]}" ]] && cmp -s "${_TMP[ua]}" "${_LIVE[ua]}" \
  && [[ -f "${_LIVE[fp]}" ]] && cmp -s "${_TMP[fp]}" "${_LIVE[fp]}" \
  && [[ -f "${_LIVE[cls]}" ]] && cmp -s "${_TMP[cls]}" "${_LIVE[cls]}" \
  && [[ -f "${_LIVE[heavy]}" ]] && cmp -s "${_TMP[heavy]}" "${_LIVE[heavy]}" \
  && _se_lists_same; then
  _LAST=0
  if [[ -f "${_RELOAD_STAMP}" ]]; then
    _LAST=$(tr -cd '0-9' 2> /dev/null < "${_RELOAD_STAMP}")
  fi
  [[ "${_LAST}" =~ ^[0-9]{1,12}$ ]] || _LAST=0
  if (( _NOW - _LAST < _NGINX_FLEET_RELOAD_GAP )); then
    _fleet_cleanup
    exit 0
  fi
fi

# A forced reload lands in a later second than the install it is made for,
# so its stamp tells the two apart.
if (( _FORCED )) && (( $(date +%s) <= _ZONES_AT )); then
  sleep 1
fi
exec 9> "${_NGX_LOCK}"
if ! flock -w 30 9; then
  _fleet_note "NOTE: shared nginx-config lock busy; fleet maps deferred to the next run"
  _fleet_cleanup
  exit 0
fi

# Back up every live fragment before touching any, so a failed copy (full
# disk) leaves the live set exactly as it was.
for _F in "${_NAMES[@]}"; do
  _acct_in_real_dir "${_OUT_DIR}" rm -f -- "./${_BAKN[${_F}]}"
  if [[ -f "${_LIVE[${_F}]}" ]] \
    && ! _acct_in_real_dir "${_OUT_DIR}" _conf_put_file_here "${_LIVE[${_F}]}" "${_BAKN[${_F}]}"; then
    _fleet_note "ALERT: cannot back up ${_OUT[${_F}]}; live maps left untouched"
    _acct_in_real_dir "${_OUT_DIR}" rm -f -- "./${_BAKN[ua]}" "./${_BAKN[addr]}" "./${_BAKN[net]}" "./${_BAKN[fp]}" \
      "./${_BAKN[cls]}" "./${_BAKN[heavy]}" "./${_BAKN[se]}" "./${_BAKN[sed]}"
    _fleet_cleanup
    exit 1
  fi
done
for _F in "${_NAMES[@]}"; do
  if ! _acct_in_real_dir "${_OUT_DIR}" _conf_put_file_here "${_TMP[${_F}]}" "${_OUTN[${_F}]}"; then
    _fleet_revert
    _fleet_note "ALERT: cannot install ${_OUT[${_F}]}; last good fleet maps restored"
    _fleet_cleanup
    exit 1
  fi
done

_CONFIGTEST=$(service nginx configtest 2>&1 8>&- 9>&-)
_RC=$?
if (( _RC != 0 )); then
  _fleet_revert
  # Name the line that rejected the set: configtest output can open with
  # unrelated [warn] or [alert] lines that would fill the slice.
  _REASON=$(printf '%s\n' "${_CONFIGTEST}" | grep -m1 -E '\[(emerg|crit|error)\]')
  [[ -n "${_REASON}" ]] || _REASON="${_CONFIGTEST}"
  _fleet_note "ALERT: nginx configtest rejected the fleet maps, last good set restored: $(printf '%s' "${_REASON}" | tr -cd '[:print:]' | cut -c1-300)"
  (( _FORCED )) && echo "${_ZONES_AT}" > "${_ZONES_TRIED}"
  exit 1
fi
if ! service nginx reload > /dev/null 2>&1 8>&- 9>&-; then
  _fleet_revert
  service nginx reload > /dev/null 2>&1 8>&- 9>&-
  _fleet_note "ALERT: nginx reload failed, last good fleet maps restored"
  (( _FORCED )) && echo "${_ZONES_AT}" > "${_ZONES_TRIED}"
  exit 1
fi
# The moment the maps went live, not the run's start: the heavy scope's
# second stage counts a listed address's requests from then on.
_LIVE_AT=$(date +%s)
[[ "${_LIVE_AT}" =~ ^[0-9]+$ ]] || _LIVE_AT="${_NOW}"
echo "${_LIVE_AT}" > "${_RELOAD_STAMP}"
_CNT_HV2=$(grep -c '" 2;$' "${_TMP[heavy]}" 2> /dev/null)
[[ "${_CNT_HV2}" =~ ^[0-9]+$ ]] || _CNT_HV2=0
_fleet_note "RELOAD: fleet maps live (${_CNT_FP} fingerprints, ${_CNT_STALE} stale, ${_CNT_CLS} classes, ${_CNT_ADDR} addresses, ${_CNT_NET} networks, ${_CNT_HEAVY} heavy addresses, ${_CNT_HV2} of them refused with a session too, ${_CNT_SE} search engine ranges)"
exit 0
