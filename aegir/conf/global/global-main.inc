<?php # global settings.php


/**
 * Bots protection for all tmp/dev sites - works also for aliases
 */
if ($is_bot) {
  if ($is_tmp) {
    // Ignore known bots
    header('X-Accel-Expires: 300');
    header('HTTP/1.0 404 Not Found');
    header("Connection: close");
    exit;
  }
}


/**
 * Site cron protection - cron works only for live sites
 */
if (preg_match("/^\/cron\.php/", $_SERVER['REQUEST_URI']) ||
    preg_match("/^\/cron\//", $_SERVER['REQUEST_URI']) ||
    (!empty($backdropcms) && isset($_SERVER['REQUEST_URI']) &&
     preg_match("/^\/core\/cron\.php/", $_SERVER['REQUEST_URI']))) {
  // Backdrop serves web cron from core/cron.php only; same gate, same policy.
  if (($is_tmp) || (file_exists('/data/conf/sites-cron-off.ctrl'))) {
    // Ignore cron requests
    header('X-Accel-Expires: 300');
    header('HTTP/1.0 404 Not Found');
    header("Connection: close");
    exit;
  }
}
// A site in a subdirectory gets its cron under its parent's name, as
// /<subdir>/cron... The server's switch refuses it like every other site's.
// A temporary name there is let through as ever: the panel's queue names no
// such site as refused.
elseif (!empty($site_subdir) && file_exists('/data/conf/sites-cron-off.ctrl') &&
    preg_match("/^\/" . preg_quote($site_subdir, '/') . "\/(?:cron\.php|cron\/" .
      (!empty($backdropcms) ? "|core\/cron\.php" : "") . ")/", $_SERVER['REQUEST_URI'])) {
  // Ignore cron requests
  header('X-Accel-Expires: 300');
  header('HTTP/1.0 404 Not Found');
  header("Connection: close");
  exit;
}


/**
 * The client address: nginx realip's answer (BOA_NGINX_CLIENT) for a peer
 * realip trusts (the Cloudflare ranges, migration sources), X-Real-IP from a
 * proxy on this box, else the TCP peer. The header chain below serves only
 * nginx whose fastcgi_params predate BOA_NGINX_CLIENT.
 */
if (isset($_SERVER['REMOTE_ADDR']) && php_sapi_name() !== 'cli') {

  $real_ip = null;
  $proxy_header = null;
  $proxy_ip = null;

  // Handle possible comma-separated proxy chain in REMOTE_ADDR
  $raw_proxy_ip = $_SERVER['REMOTE_ADDR'];
  $proxy_ip_list = array_map('trim', explode(',', $raw_proxy_ip));
  $proxy_ip_list = array_filter($proxy_ip_list, function ($ip) {
    return filter_var($ip, FILTER_VALIDATE_IP);
  });

  if (!empty($proxy_ip_list)) {
    $proxy_ip = end($proxy_ip_list); // Trust the last proxy in the chain
  }

  if (isset($_SERVER['BOA_NGINX_CLIENT'])) {
    // nginx passes both the TCP peer (REMOTE_ADDR) and the client its realip
    // module resolved (BOA_NGINX_CLIENT). They differ only when realip trusted
    // that peer, a Cloudflare range or a migration source, the one trust
    // list this box keeps: take its answer. A client header from any other
    // peer is believed by nobody, or a visitor could name its own address.
    $boa_nginx_client = trim($_SERVER['BOA_NGINX_CLIENT']);
    if (!empty($proxy_ip) && filter_var($boa_nginx_client, FILTER_VALIDATE_IP) &&
        $boa_nginx_client !== $proxy_ip) {
      $real_ip = $boa_nginx_client;
      $proxy_header = 'CF-Connecting-IP';
    }
    // A peer on this box (loopback, or the address the request came in on)
    // is the wildcard SSL front or one of BOA's HTTPS proxies. They overwrite
    // X-Real-IP with their own visitor and pass every other client header
    // through untouched, so that one header is the only one believed.
    elseif (!empty($proxy_ip) && !empty($_SERVER['HTTP_X_REAL_IP']) &&
        ($proxy_ip === '127.0.0.1' || $proxy_ip === '::1' ||
         (isset($_SERVER['SERVER_ADDR']) && $proxy_ip === $_SERVER['SERVER_ADDR']))) {
      $boa_hop_client = trim($_SERVER['HTTP_X_REAL_IP']);
      if (filter_var($boa_hop_client, FILTER_VALIDATE_IP)) {
        $real_ip = $boa_hop_client;
        $proxy_header = 'X-Real-IP';
      }
    }
    unset($boa_nginx_client, $boa_hop_client);
  }
  // nginx whose fastcgi_params predate BOA_NGINX_CLIENT (a barracuda pass
  // refreshes them): the header detection it replaced, until then.
  elseif (!empty($_SERVER['HTTP_CF_CONNECTING_IP'])) {
    // Cloudflare (single IP, trusted)
    $real_ip = trim($_SERVER['HTTP_CF_CONNECTING_IP']);
    $proxy_header = 'CF-Connecting-IP';
  }
  elseif (!empty($_SERVER['HTTP_TRUE_CLIENT_IP'])) {
    // Akamai / Fastly (single IP)
    $real_ip = trim($_SERVER['HTTP_TRUE_CLIENT_IP']);
    $proxy_header = 'True-Client-IP';
  }
  elseif (!empty($_SERVER['HTTP_X_REAL_IP'])) {
    // NGINX-style (single IP)
    $real_ip = trim($_SERVER['HTTP_X_REAL_IP']);
    $proxy_header = 'X-Real-IP';
  }
  elseif (!empty($_SERVER['HTTP_X_FORWARDED_FOR'])) {
    // Generic proxy chain (may contain multiple IPs)
    $forwarded_ips = array_map('trim', explode(',', $_SERVER['HTTP_X_FORWARDED_FOR']));
    $forwarded_ips = array_filter($forwarded_ips, function ($ip) {
      return filter_var($ip, FILTER_VALIDATE_IP);
    });
    if (!empty($forwarded_ips)) {
      $real_ip = $forwarded_ips[0]; // First = original client IP
      $proxy_header = 'X-Forwarded-For';
    }
  }

  // Apply the final values
  if (!empty($real_ip) && !empty($proxy_ip) && !empty($proxy_header)) {
    $_SERVER['REMOTE_ADDR'] = $real_ip;

    if (isset($drupal_core) && $drupal_core >= 8) {
      $settings['reverse_proxy'] = TRUE;
      $settings['reverse_proxy_header'] = $proxy_header;
      $settings['reverse_proxy_addresses'] = array($proxy_ip);
    }
  }
}


/**
 * The nodns protection
 */
if ($no_dns) {
  if ($local_req) {
    // Allow local requests
    if (!$is_backend && isset($_SERVER['REMOTE_ADDR'])) {
      header("X-Local-Y: " . $_SERVER['REMOTE_ADDR']);
    }
  }
  else {
    // Ignore remote requests
    header('X-Accel-Expires: 60');
    header('HTTP/1.0 404 Not Found');
    header("Connection: close");
    exit;
  }
}


/**
 * The hidden uri protection
 */
if ($hidden_uri) {
  if ($local_req) {
    // Allow local requests to hidden uri
    if (!$is_backend && isset($_SERVER['REMOTE_ADDR'])) {
      header("X-Local-URI-Y: " . $_SERVER['REMOTE_ADDR']);
    }
  }
  else {
    // Ignore remote requests
    header('X-Accel-Expires: 60');
    header('HTTP/1.0 404 Not Found');
    header("Connection: close");
    exit;
  }
}


/**
 * On the command line there is no MAIN_SITE_NAME, and Drush takes
 * SERVER_NAME from the host of --uri. For a subdirectory site
 * (--uri=example.com/blog) or a site reached by one of its aliases that is
 * another name: the cache prefix and the site INI below would be keyed on
 * it, so the site would read and clear the entries of the domain's site and
 * of every other subdirectory site under it, not the ones its web requests
 * use. The site's own name is its directory, which Drupal has resolved by
 * now: $site_path on Drupal 8+, conf_path() on Drupal 7 and Backdrop.
 */
if (!isset($_SERVER['MAIN_SITE_NAME']) && PHP_SAPI === 'cli') {
  $_boa_cli_site_dir = '';
  if (isset($site_path) && is_string($site_path)) {
    $_boa_cli_site_dir = $site_path;
  }
  elseif (function_exists('conf_path')) {
    $_boa_cli_site_dir = conf_path();
  }
  if (is_string($_boa_cli_site_dir) &&
      preg_match('#^(?:\./)?sites/([^/]+)$#', $_boa_cli_site_dir, $_boa_cli_site_m) &&
      $_boa_cli_site_m[1] !== 'default' &&
      $_boa_cli_site_m[1] !== 'all') {
    $_SERVER['SERVER_NAME'] = $_boa_cli_site_m[1];
  }
}


/**
 * Use Ægir/BOA specific MAIN_SITE_NAME instead of possibly fake SERVER_NAME
 */
if (isset($_SERVER['MAIN_SITE_NAME'])) {
  $_SERVER['SERVER_NAME'] = $_SERVER['MAIN_SITE_NAME'];
}


/**
 * Set MAIN_SITE_NAME to match SERVER_NAME, if MAIN_SITE_NAME is not set
 */
if (!isset($_SERVER['MAIN_SITE_NAME']) && isset($_SERVER['SERVER_NAME'])) {
  $_SERVER['MAIN_SITE_NAME'] = $_SERVER['SERVER_NAME'];
}


/**
 * Required for proper Valkey/Redis support on command line / via Drush
 */
if (isset($_SERVER['HTTP_HOST']) && !isset($_SERVER['SERVER_NAME'])) {
  $_SERVER['SERVER_NAME'] = $_SERVER['HTTP_HOST'];
}


/**
 * Force backward compatible SERVER_SOFTWARE
 */
if (!$is_backend) {
  if (isset($_SERVER['SERVER_SOFTWARE']) &&
      !preg_match("/ApacheSolarisNginx/i", $_SERVER['SERVER_SOFTWARE'])) {
    $_SERVER['SERVER_SOFTWARE'] = 'ApacheSolarisNginx/1.31.11';
  }
}


/**
 * Early bots redirect on protected URLs
 */
if (!$is_backend) {
  if (isset($_SERVER['HTTP_HOST']) && $is_bot) {
    if (preg_match("/(?:^tmp\.|\.test\.|\.tmp\.)/i", $_SERVER['HTTP_HOST'])) {
      // Deny known search bots on ^(tmp|foo.(tmp|test)).domain subdomains
      header('X-Accel-Expires: 60');
      header("Location: http://www.aegirproject.org/", true, 301);
      exit;
    }
    elseif (preg_match("/\.(?:host8|boa|aegir|o8)\.(?:biz|io|cc)$/i", $_SERVER['HTTP_HOST'])) {
      // Deny known search bots on some protected CI subdomains
      header('X-Accel-Expires: 60');
      header("Location: https://omega8.cc/", true, 301);
      exit;
    }
  }
}


/**
 * Disable reporting errors by default - enable later only for foo.dev.domain
 */
error_reporting(0);


/**
 * Log the fatal error that ends a web request
 *
 * With reporting off PHP logs nothing, so a fatal error left only a 500
 * behind. At shutdown the request's last error, when it is one that ended
 * the request (the engine's own, which no handler can catch, or a user or
 * catchable fatal error no handler took), goes to the error log with the
 * host and path; the pool cannot write the ini's error_log, so PHP-FPM
 * writes the line to its own error log (/var/log/php/phpNN-fpm-error.log).
 * The level itself stays 0: Drupal 6's original handler logs and shows every
 * warning under any other level. A fatal PHP logged itself (a .dev. alias
 * raises the level) is not repeated, and Drush and every other command line
 * run report their own.
 */
if (!$is_backend && PHP_SAPI !== 'cli' && !function_exists('boa_log_fatal_error')) {
  function boa_log_fatal_error() {
    $error = error_get_last();
    if (!is_array($error) ||
        !($error['type'] & (E_ERROR | E_PARSE | E_CORE_ERROR | E_COMPILE_ERROR |
          E_USER_ERROR | E_RECOVERABLE_ERROR))) {
      return;
    }
    // log_errors read as PHP reads it: on, yes, true or a non-zero number.
    $log_errors = strtolower(trim((string) ini_get('log_errors')));
    if ((in_array($log_errors, array('on', 'yes', 'true'), TRUE) || (int) $log_errors) &&
        ($error['type'] & error_reporting())) {
      return;
    }
    // Before PHP 7 a parse error in eval()'d code (a PHP filter snippet, say)
    // neither stops the request nor turns it into a 500.
    if ($error['type'] == E_PARSE && PHP_VERSION_ID < 70000 &&
        preg_match("/eval\(\)'d code$/", $error['file'])) {
      return;
    }
    switch ($error['type']) {
      case E_PARSE:
        $label = 'PHP Parse error:  ';
        break;
      case E_RECOVERABLE_ERROR:
        // PHP's own label up to 7.0, renamed in 7.1.
        $label = PHP_VERSION_ID < 70100 ? 'PHP Catchable fatal error:  ' :
          'PHP Recoverable fatal error:  ';
        break;
      default:
        $label = 'PHP Fatal error:  ';
    }
    // The host and path are the visitor's: every byte outside printable ASCII,
    // and the quote and backslash, is written as \xHH, the way nginx writes its
    // access log; a cut never leaves half an escape behind.
    $hex = function ($m) {
      return sprintf('\x%02X', ord($m[0]));
    };
    $cut = function ($s, $n) {
      return preg_replace('/\\\\(?:x[0-9A-F]?)?$/', '', substr($s, 0, $n));
    };
    $host = $cut(preg_replace_callback('/[^\x20\x21\x23-\x5B\x5D-\x7E]/',
      $hex, isset($_SERVER['HTTP_HOST']) ? $_SERVER['HTTP_HOST'] : '-'), 100);
    $uri = $cut(preg_replace_callback('/[^\x20\x21\x23-\x5B\x5D-\x7E]/',
      $hex, isset($_SERVER['REQUEST_URI']) ? $_SERVER['REQUEST_URI'] : '-'), 150);
    // One line: no control character, C1 included, reaches the log. In text
    // that is not UTF-8 a byte above ASCII may be a C1 control on its own.
    $line = $label . substr($error['message'], 0, 500) . ' in ' . $error['file'] .
      ' on line ' . $error['line'];
    $line = preg_replace('/[\x00-\x1F\x7F]|\xC2[\x80-\x9F]/', '?',
      preg_replace('/[\r\n\t]+/', ' ', $line));
    if (!preg_match('//u', $line)) {
      $line = preg_replace('/[\x80-\xFF]/', '?', $line);
    }
    error_log($line . '; host ' . $host . ', uri ' . $uri);
  }
  register_shutdown_function('boa_log_fatal_error');
}


/**
 * Hostmaster specific settings
 */
if ($conf['install_profile'] == 'hostmaster') {
  // While an upgrade moves this panel to a new platform, a page saved through
  // a copy that reads the old database goes into the database the move drops.
  // BOA's marker beside sites.php names that database (or none, which holds
  // any copy): such a copy answers 503 to every visitor, administrators
  // included, whatever its hosting release; a copy on the new database is
  // not held. One older than an hour does not count.
  if (!$is_backend) {
    $panel_move = DRUPAL_ROOT . '/sites/.panel-move.info';
    if (is_file($panel_move)) {
      $panel_move_t = @filemtime($panel_move);
      $panel_move_f = preg_split('/\s+/', trim((string) @file_get_contents($panel_move)));
      $panel_move_db = isset($databases['default']['default']['database']) ? $databases['default']['default']['database'] : '';
      if ($panel_move_t !== FALSE && (time() - $panel_move_t) < 3600
        && (empty($panel_move_f[1]) || $panel_move_f[1] === $panel_move_db)) {
        header((isset($_SERVER['SERVER_PROTOCOL']) ? $_SERVER['SERVER_PROTOCOL'] : 'HTTP/1.1') . ' 503 Service Unavailable');
        header('Retry-After: 60');
        header('Cache-Control: no-store');
        print 'The control panel is moving to its new version. Please try again in a few minutes.';
        exit;
      }
    }
  }
  $conf['hosting_require_disable_before_delete'] = 0;
  $conf['hosting_task_refresh_timeout'] = 5555;
  $conf['theme_link'] = FALSE;
  // No page of the panel is kept: a kept refusal went to the next visitor. The
  // variable stays on for its pages all the same, and global-settings.inc
  // leaves it alone: with it off Drupal deletes an entry for every finished
  // form, the filter form of a plain list too, and on a standby, whose
  // database is read-only, the page fails with it.
  $conf['cache'] = $is_backend ? 0 : 1;
  if (!$is_backend && function_exists('drupal_page_is_cacheable')) {
    drupal_page_is_cacheable(FALSE);
  }
  if (!$is_backend && isset($_SERVER['HTTP_USER_AGENT'])) {
    $conf['environment_indicator_overwrite'] = TRUE;
    $conf['environment_indicator_overwritten_position'] = 'top';
    if (is_readable('/data/conf/development-env.ctrl')) {
      $conf['environment_indicator_overwritten_name'] = 'Development';
      $conf['environment_indicator_overwritten_color'] = '#00AA00'; // Green
    }
    elseif (is_readable('/data/conf/staging-env.ctrl')) {
      $conf['environment_indicator_overwritten_name'] = 'Staging';
      $conf['environment_indicator_overwritten_color'] = '#FFCC00'; // Yellow
    }
    elseif (is_readable('/data/conf/production-env.ctrl')) {
      $conf['environment_indicator_overwritten_name'] = 'Production';
      $conf['environment_indicator_overwritten_color'] = '#CC0000'; // Red
    }
    elseif (is_readable('/data/conf/testing-env.ctrl')) {
      $conf['environment_indicator_overwritten_name'] = 'Testing';
      $conf['environment_indicator_overwritten_color'] = '#FF69B4'; // Hot Pink
      //$conf['environment_indicator_overwritten_color'] = '#FFC0CB'; // Light Pink
    }
    else {
      $conf['environment_indicator_overwritten_name'] = 'Production';
      $conf['environment_indicator_overwritten_color'] = '#CC0000'; // Red
    }
    ini_set('session.cookie_lifetime', 0); // Force log-out on browser quit
    header('X-Accel-Expires: 1');
    if (!file_exists('/data/conf/no-https-aegir.inc')) {
      $request_type = ($_SERVER['HTTP_X_FORWARDED_PROTO'] == 'https' ||
      $_SERVER['HTTPS'] == 'on') ? 'SSL' : 'NONSSL';
      if ($request_type != "SSL" &&
          !preg_match("/^\/cron\.php/", $_SERVER['REQUEST_URI'])) { // we force secure connection here
        header('X-Accel-Expires: 5');
        header("Location: https://" . $_SERVER['HTTP_HOST'] . $_SERVER['REQUEST_URI'], true, 301);
        exit;
      }
    }
  }
  // Pages of a hosted panel that stay closed. Drupal has the page in q by
  // now, from the address or from its query alike, and finds it whatever the
  // case of its letters and however the node's number is written, so the
  // page is what is asked here, never the address.
  if (!$is_backend && isset($_SERVER['HTTP_HOST']) &&
      preg_match("/\.(?:host8|boa|aegir|o8)\.(?:biz|io|cc)\.?(?::[0-9]+)?$/i", $_SERVER['HTTP_HOST'])) {
    // Told here, since the panel does not know its host's names: it keeps every
    // server, its own platform and its own site to its host.
    // The numbers below stay for a panel whose hosting does not know this yet.
    $conf['hosting_panel_hosted'] = TRUE;
    $panel_page = isset($_GET['q']) && is_string($_GET['q']) ? explode('/', strtolower(trim($_GET['q'], '/'))) : array();
    $panel_page += array('', '', '', '');
    if (($panel_page[0] == 'admin' && $panel_page[1] == 'user' && $panel_page[2] == 'user' && strpos($panel_page[3], 'create') === 0) ||
        ($panel_page[0] == 'node' && $panel_page[1] == 'add' && strpos($panel_page[2], 'server') === 0) ||
        ($panel_page[0] == 'node' && in_array((int) $panel_page[1], array(1, 2, 4, 5, 7, 8, 10), TRUE) &&
          preg_match("/^(?:edit|delete)/", $panel_page[2]))) {
      header('X-Accel-Expires: 5');
      header("Location: https://" . $_SERVER['HTTP_HOST'] . "/hosting/sites", true, 301);
      exit;
    }
  }
}


/**
 * Optional site and platform level settings defined in the ini files
 * Note: the site-level ini file takes precedence over platform level ini
 *
 * The parse itself lives in the core-agnostic global-ini-parse.inc, shared
 * with the Backdrop chain head; $all_ini is seeded here so every consumer
 * below has the defaults even if that partial is unreadable.
 */
$all_ini = $boa_ini;
if (is_readable('/data/conf/global/global-ini-parse.inc')) {
  include_once('/data/conf/global/global-ini-parse.inc');
}


/**
 * Display All Active INI Values on .dev. URL
 */
if (is_array($all_ini) && $is_dev && !$is_backend) {
  if ($ini_plr_src) {
    header("X-Ini-Plr-Src: " . $ini_plr_src);
  }
  if ($ini_loc_src) {
    header("X-Ini-Loc-Src: " . $ini_loc_src);
  }
  if (!$ini_plr_src && !$ini_loc_src) {
    header("X-Ini-Src: BOA-Default");
  }
  header("X-Ini-Valkey-Use-Modern: " . $all_ini['redis_use_modern']);
  header("X-Ini-Valkey-Flush-Forced-Mode: " . $all_ini['redis_flush_forced_mode']);
  header("X-Ini-Valkey-Lock-Enable: " . $all_ini['redis_lock_enable']);
  header("X-Ini-Valkey-Path-Enable: " . $all_ini['redis_path_enable']);
  header("X-Ini-Valkey-Scan-Enable: " . $all_ini['redis_scan_enable']);
  header("X-Ini-Valkey-Old-Nine-Mode: " . $all_ini['redis_old_nine_mode']);
  header("X-Ini-Valkey-Old-Eight-Mode: " . $all_ini['redis_old_eight_mode']);
  header("X-Ini-Valkey-Cache-Disable: " . $all_ini['redis_cache_disable']);
  header("X-Ini-Valkey-Exclude-Bins: " . $all_ini['redis_exclude_bins']);
  header("X-Ini-Speed-Booster-Anon-Cache-Ttl: " . $all_ini['speed_booster_anon_cache_ttl']);
  header("X-Ini-Allow-Anon-Node-Add: " . $all_ini['allow_anon_node_add']);
  header("X-Ini-Enable-NewRelic-Integration: " . $all_ini['enable_newrelic_integration']);
  header("X-Ini-Disable-Admin-Dos-Protection: " . $all_ini['disable_admin_dos_protection']);
  header("X-Ini-Allow-Private-File-Downloads: " . $all_ini['allow_private_file_downloads']);
  header("X-Ini-Server-Name-Cookie-Domain: " . $all_ini['server_name_cookie_domain']);
  header("X-Ini-Auto-Detect-Facebook-Integration: " . $all_ini['auto_detect_facebook_integration']);
  header("X-Ini-Auto-Detect-Domain-Access-Integration: " . $all_ini['auto_detect_domain_access_integration']);
  header("X-Ini-Advagg-Auto-Configuration: " . $all_ini['advagg_auto_configuration']);
  header("X-Ini-Sql-Conversion-Mode: " . $all_ini['sql_conversion_mode']);
  header("X-Ini-Enable-Strict-User-Register-Protection: " . $all_ini['enable_strict_user_register_protection']);
  header("X-Ini-Entitycache-Dont-Enable: " . $all_ini['entitycache_dont_enable']);
  header("X-Ini-Views-Cache-Bully-Dont-Enable: " . $all_ini['views_cache_bully_dont_enable']);
  header("X-Ini-Views-Content-Cache-Dont-Enable: " . $all_ini['views_content_cache_dont_enable']);
  header("X-Ini-Ignore-User-Register-Protection: " . $all_ini['ignore_user_register_protection']);
  header("X-Ini-Session-Cookie-Ttl: " . $all_ini['session_cookie_ttl']);
  header("X-Ini-Session-Gc-Eol: " . $all_ini['session_gc_eol']);
  header("X-Ini-Disable-Drupal-Page-Cache: " . $all_ini['disable_drupal_page_cache']);
  header("X-Ini-Set-Composer-Manager-Vendor-Dir: " . $all_ini['set_composer_manager_vendor_dir']);
  header("X-Ini-AutoSlave-Enable: " . $all_ini['autoslave_enable']);
  header("X-Ini-CacheConsistent-Enable: " . $all_ini['cache_consistent_enable']);
  header("X-Ini-Valkey-Connect-Timeout: " . $all_ini['redis_connect_timeout']);
  header("X-Ini-Valkey-Read-Timeout: " . $all_ini['redis_read_timeout']);
  header("X-Ini-Valkey-Backoff-Ttl: " . $all_ini['redis_backoff_ttl']);
  header("X-Ini-Valkey-Probe-Retry: " . $all_ini['redis_probe_retry']);
  header("X-Ini-Valkey-Flush-Apcu-On-Recovery: " . $all_ini['redis_flush_apcu_on_recovery']);
  header("X-Ini-Valkey-Debug-Header: " . $all_ini['redis_debug_header']);
  header("X-Ini-Valkey-Debug: " . $all_ini['redis_debug']);
  if (isset($all_ini['sql_web_max_exec_ms'])) {
    header("X-Ini-Sql-Web-Max-Exec-Ms: " . $all_ini['sql_web_max_exec_ms']);
  }
}

/**
 * Bound how long a single WEB query may run.
 *
 * Percona ships max_execution_time = 0 and BOA never set it, so one
 * pathological SELECT holds a php-fpm worker and a database thread until the
 * 180s request reaper fires. A few hundred of those stack into a metastable
 * collapse the box cannot recover from on its own, which is exactly how a
 * distributed scraper hitting one uncached expensive view took a 64-core
 * server to load 264.
 *
 * Web only, and never on scheduled site cron: drush, migrations and mydumper
 * backups run on the CLI, and Ægir's scheduled cron is a web request to the
 * cron routes ($boa_web_cron below). All of them run long queries
 * legitimately, so they keep the unlimited default. This mirrors the split BOA
 * already applies to PHP's own max_execution_time (180 for the FPM inis, 3600
 * for the CLI ini).
 *
 * Milliseconds, and it applies to read-only SELECTs only. Anything at or above
 * the 180s FPM ceiling is inert.
 *
 * Per-site override is the BOA ini, sql_web_max_exec_ms in
 * sites/<host>/modules/boa_site_control.ini (or the platform-level
 * boa_platform_control.ini); 0 disables the cap for that site. It has to be the
 * ini rather than $conf, because local.settings.php and sites/all/settings.php
 * are both included AFTER this file, so anything they set in $conf arrives too
 * late to be read here. $conf is still honoured for the rare case where it was
 * set earlier in the global chain.
 *
 * A site that must override from local.settings.php can instead edit the
 * init_commands entry directly, which works because Drupal only reads that
 * array when it opens the connection, long after every settings file has run.
 *
 * D6 has no $databases array, so the guard below skips it.
 *
 * The statement is one SET with the session variable inside a MySQL-versioned
 * executable comment. MySQL and Percona execute the comment from 5.7.8, the
 * release that introduced max_execution_time, so both assignments run there;
 * MariaDB has no such variable and ignores every comment versioned in the
 * MySQL-only range (5.7 up to 9.x), so it runs the harmless user-variable
 * assignment alone instead of rejecting the connection's init command. A
 * site whose database lives on an additional MariaDB server therefore works
 * without any override; a bare SET SESSION max_execution_time made it answer
 * 500 from the web tier while the CLI worked.
 *
 * Caveat: a site whose own settings ASSIGN init_commands rather than adding a
 * key are included later and will drop this.
 */

/**
 * Pin the D7 fallback hash salt BEFORE the web-only mutation below.
 *
 * The Aegir D7 settings template ships $drupal_hash_salt = '', so core
 * derives the salt at call time as sha256(serialize($databases)). Adding
 * init_commands on web requests only would make the web and the CLI
 * serialize different arrays, i.e. two different salts; every one-time
 * login link minted by Drush or the Aegir backend (drush uli, the panel
 * Log in button) would then be rejected by the web side with a redirect
 * to the request-new-password page.
 *
 * Pinning the pre-mutation value keeps the salt identical in both
 * contexts and byte-identical to the salt all previously issued tokens
 * were minted with, so nothing outstanding is invalidated. It also makes
 * the salt immune to any future $databases edits lower in this chain.
 * D6 has no hash salt, D8+ get a real hash_salt from the settings
 * template, so only D7 needs the pin.
 */
if (isset($drupal_core) && $drupal_core == '7'
  && empty($drupal_hash_salt)
  && isset($databases['default']['default'])) {
  $drupal_hash_salt = hash('sha256', serialize($databases));
}

/**
 * Scheduled site cron keeps the unlimited default.
 *
 * Ægir runs a site's scheduled cron as a web request unless the instance has
 * log/hosting_cron_use_backend.txt: curl to /cron.php?cron_key= (D6, D7),
 * /cron/<key> (D8+) or /core/cron.php?cron_key= (Backdrop). nginx admits only
 * the box itself to those locations, on port 80 and on the wildcard SSL
 * front, and the hosting queue sends them one site after another, so they
 * cannot pile up the way visitor traffic does.
 *
 * The path is matched exactly, unlike the cron gate at the top of this file:
 * /cron.php/x or /cron/../node reach index.php through the page locations,
 * where Drupal 7 still routes ?q=node, so a prefix match would give any
 * visitor an uncapped page. A path that matches the pattern below is one
 * nginx cannot normalise into another location, so it arrives only through
 * the cron locations. Cron of a subdirectory site (/<subdir>/cron...) is not
 * recognised here, though the gate above knows it, and stays capped.
 */
$boa_web_cron = (isset($_SERVER['REQUEST_URI']) && is_string($_SERVER['REQUEST_URI'])
  && preg_match('#^/(?:cron\.php|core/cron\.php|cron/[A-Za-z0-9_-]+)(?:\?|$)#', $_SERVER['REQUEST_URI']));

if (PHP_SAPI !== 'cli' && !$boa_web_cron && isset($databases['default']['default'])) {
  $boa_max_exec_ms = 30000;
  if (isset($all_ini['sql_web_max_exec_ms'])) {
    $boa_max_exec_ms = (int) $all_ini['sql_web_max_exec_ms'];
  }
  elseif (isset($conf['boa_sql_web_max_exec_ms'])) {
    $boa_max_exec_ms = (int) $conf['boa_sql_web_max_exec_ms'];
  }
  if ($boa_max_exec_ms > 0) {
    if (!isset($databases['default']['default']['init_commands'])
      || !is_array($databases['default']['default']['init_commands'])) {
      $databases['default']['default']['init_commands'] = array();
    }
    $databases['default']['default']['init_commands']['boa_max_exec'] =
      'SET @boa_max_exec = 1 /*!50708 , SESSION max_execution_time = ' . $boa_max_exec_ms . ' */';
  }
  unset($boa_max_exec_ms);
}

/**
 * The same cap for Backdrop, on the array Backdrop actually reads.
 *
 * The Backdrop settings template writes the simplified scalar $database, a
 * local of backdrop_settings_initialize() that core copies wholesale into
 * $databases['default']['default'] only AFTER settings.php has returned, so
 * the $databases form above is never seen there. The mysql driver merges
 * and executes init_commands the same way, so only the target array differs.
 */
if (PHP_SAPI !== 'cli' && !$boa_web_cron && !empty($backdropcms) && isset($database) && is_array($database)) {
  $boa_max_exec_ms = 30000;
  if (isset($all_ini['sql_web_max_exec_ms'])) {
    $boa_max_exec_ms = (int) $all_ini['sql_web_max_exec_ms'];
  }
  if ($boa_max_exec_ms > 0) {
    if (!isset($database['init_commands']) || !is_array($database['init_commands'])) {
      $database['init_commands'] = array();
    }
    $database['init_commands']['boa_max_exec'] =
      'SET @boa_max_exec = 1 /*!50708 , SESSION max_execution_time = ' . $boa_max_exec_ms . ' */';
  }
  unset($boa_max_exec_ms);
}
unset($boa_web_cron);
