<?php # global settings.php


/**
 * Use Valkey caching and lock support only for d6 and d7 profiles
 */
if ($valkey_up && $use_valkey && !$custom_cache) {
  $cache_backport = FALSE;
  $cache_valkey = FALSE;
  $all_ini['redis_use_modern'] = TRUE;
  if ($all_ini['redis_use_modern']) {
    if ($drupal_core >= 8) {
      $redis_comprs = TRUE;
      $redis_dirname = 'redis_eight';
      if (!$all_ini['redis_old_eight_mode']) {
        $redis_dirname = 'redis_compr';
      }
      if ($drupal_core == 10 || $drupal_core == 11) {
        $redis_new_dirname = 'redis_ten_eleven';
        $redis_legacy_dirname = 'redis_nine_ten';
        // The redis integration ships under o_contrib_eleven on D11 platforms
        // and o_contrib_ten on D10. Probe both bases so $redis_dirname resolves
        // to the real subdir; otherwise it falls back to redis_compr and the
        // detection block below cannot find the services.yml (cache -> db).
        foreach (array('o_contrib_eleven', 'o_contrib_ten') as $redis_octo_base) {
          if (is_readable('modules/' . $redis_octo_base . '/' . $redis_new_dirname . '/redis.services.yml')) {
            $redis_dirname = $redis_new_dirname;
            break;
          }
          elseif (is_readable('modules/' . $redis_octo_base . '/' . $redis_legacy_dirname . '/redis.services.yml')) {
            $redis_dirname = $redis_legacy_dirname;
            break;
          }
        }
      }
      elseif ($drupal_core == 12) {
        // Drupal 12 carries its own copy under o_contrib_twelve; without
        // that shelf nothing below finds it and the cache stays in the
        // database.
        $redis_dirname = 'redis_twelve';
      }
      elseif ($drupal_core == 9) {
        $redis_dirname = 'redis_nine_ten';
        if ($all_ini['redis_old_nine_mode']) {
          $redis_dirname = 'redis_compr';
        }
      }
    }
    else {
      $redis_dirname = 'redis_edge';
    }
    if ($is_dev && !$is_backend) {
      header("X-Valkey-Version-Is: Modern");
      header("X-Valkey-Dir-Is: " . $redis_dirname);
    }
    // redis_flush_forced_mode applies to Drupal 6/7 only. The bare
    // redis_perm_ttl / redis_flush_mode* keys are read solely by the legacy
    // D7 Redis integration; the Drupal 8+ module ignores them (it invalidates
    // via cache tags and uses redis_ttl_offset / redis_perm_ttl_<bin>), so we
    // no longer emit dead $settings for core >= 8.
    if ($drupal_core < 8) {
      // Flush mode 4: a flush records the bin's flush time and deletes
      // nothing, and a read refuses and removes any entry older than that
      // record. Modes 0 to 2 also delete the bin's keys with KEYS, or a
      // SCAN of the whole database, inside one script, which holds Valkey
      // for the size of the database: on a large cache such deletes ran
      // back to back for longer than the probe waits, so other requests
      // ran on the database and the recovery emptied the cache. Every
      // entry still expires (redis_perm_ttl below, else the module's one
      // year), so volatile-lfu evicts the stale ones first.
      $conf['redis_flush_mode'] = 4;
    }
    if ($all_ini['redis_flush_forced_mode'] && $drupal_core < 8) {
      $conf['redis_perm_ttl']                 = 86400; // 24 hours max
      $conf['redis_flush_mode_cache_page']    = 2; // Valkey default is 1
      $conf['redis_flush_mode_cache_block']   = 2; // Valkey default is 1
      $conf['redis_flush_mode_cache_menu']    = 2; // Valkey default is 0
      $conf['redis_flush_mode_cache_metatag'] = 2; // Valkey default is 0
      // Flush modes are documented in the D7 Redis module README ("Flush mode"):
      // https://git.drupalcode.org/project/redis/-/blob/e87b339af89203f1f6428add41800ecdee3fc1e5/README.txt#L173
      if ($is_dev && !$is_backend) {
        header("X-Valkey-Flush-Forced-Mode: Forced");
      }
    }
  }
  else {
    $redis_dirname = 'redis';
    if ($is_dev && !$is_backend) {
      header("X-Valkey-Version-Is: Legacy");
      header("X-Valkey-Dir-Is: " . $redis_dirname);
    }
  }
  if ($drupal_core >= 8) {
    if (file_exists('sites/' . $_SERVER['SERVER_NAME'] . '/.redisLegacyOff')) {
      if ($is_dev && !$is_backend) {
        header("X-Valkey-Off-Ctrl-Exists: .redisLegacyOff");
      }
    }
    else {
      if (is_readable('sites/' . $_SERVER['SERVER_NAME'] . '/files/development.services.yml')) {
        if ($is_dev && !$is_backend) {
          header("X-Dev-Services-Yml-Is-Readable: development.services.yml");
        }
      }
      else {
        // A Drupal 12 tree reads only its own shelf: a Drupal 11 shelf linked
        // into it holds no copy of the 2.x line.
        if ($drupal_core == 12) {
          if (is_readable('modules/o_contrib_twelve/' . $redis_dirname . '/example.services.yml')) {
            $cache_valkey = TRUE;
            $example_failover_path = 'modules/o_contrib_twelve/' . $redis_dirname . '/example.failover.services.yml';
            $example_services_path = 'modules/o_contrib_twelve/' . $redis_dirname . '/example.services.yml';
            $cache_gzip_path = 'modules/o_contrib_twelve/' . $redis_dirname . '/lib/Redis/CacheCompressed.php';
          }
          if (is_readable('modules/o_contrib_twelve/' . $redis_dirname . '/redis.services.yml')) {
            $cache_valkey = TRUE;
            $redis_services_path = 'modules/o_contrib_twelve/' . $redis_dirname . '/redis.services.yml';
            if ($is_dev && !$is_backend) {
              header("X-Valkey-Services-Is-Readable: " . $redis_services_path);
            }
          }
        }
        elseif (is_readable('modules/o_contrib_ten')) {
          if (is_readable('modules/o_contrib_ten/' . $redis_dirname . '/example.services.yml')) {
            $cache_valkey = TRUE;
            $example_failover_path = 'modules/o_contrib_ten/' . $redis_dirname . '/example.failover.services.yml';
            $example_services_path = 'modules/o_contrib_ten/' . $redis_dirname . '/example.services.yml';
            $cache_gzip_path = 'modules/o_contrib_ten/' . $redis_dirname . '/lib/Redis/CacheCompressed.php';
          }
          if (is_readable('modules/o_contrib_ten/' . $redis_dirname . '/redis.services.yml')) {
            $cache_valkey = TRUE;
            $redis_services_path = 'modules/o_contrib_ten/' . $redis_dirname . '/redis.services.yml';
            if ($is_dev && !$is_backend) {
              header("X-Valkey-Services-Is-Readable: " . $redis_services_path);
            }
          }
        }
        elseif (is_readable('modules/o_contrib_eleven')) {
          if (is_readable('modules/o_contrib_eleven/' . $redis_dirname . '/example.services.yml')) {
            $cache_valkey = TRUE;
            $example_failover_path = 'modules/o_contrib_eleven/' . $redis_dirname . '/example.failover.services.yml';
            $example_services_path = 'modules/o_contrib_eleven/' . $redis_dirname . '/example.services.yml';
            $cache_gzip_path = 'modules/o_contrib_eleven/' . $redis_dirname . '/lib/Redis/CacheCompressed.php';
          }
          if (is_readable('modules/o_contrib_eleven/' . $redis_dirname . '/redis.services.yml')) {
            $cache_valkey = TRUE;
            $redis_services_path = 'modules/o_contrib_eleven/' . $redis_dirname . '/redis.services.yml';
            if ($is_dev && !$is_backend) {
              header("X-Valkey-Services-Is-Readable: " . $redis_services_path);
            }
          }
        }
        elseif (is_readable('modules/o_contrib_nine')) {
          if (is_readable('modules/o_contrib_nine/' . $redis_dirname . '/example.services.yml')) {
            $cache_valkey = TRUE;
            $example_failover_path = 'modules/o_contrib_nine/' . $redis_dirname . '/example.failover.services.yml';
            $example_services_path = 'modules/o_contrib_nine/' . $redis_dirname . '/example.services.yml';
            $cache_gzip_path = 'modules/o_contrib_nine/' . $redis_dirname . '/lib/Redis/CacheCompressed.php';
          }
          if (is_readable('modules/o_contrib_nine/' . $redis_dirname . '/redis.services.yml')) {
            $cache_valkey = TRUE;
            $redis_services_path = 'modules/o_contrib_nine/' . $redis_dirname . '/redis.services.yml';
            if ($is_dev && !$is_backend) {
              header("X-Valkey-Services-Is-Readable: " . $redis_services_path);
            }
          }
        }
        elseif (is_readable('modules/o_contrib_eight')) {
          if (is_readable('modules/o_contrib_eight/' . $redis_dirname . '/example.services.yml')) {
            $cache_valkey = TRUE;
            $example_services_path = 'modules/o_contrib_eight/' . $redis_dirname . '/example.services.yml';
            $cache_gzip_path = 'modules/o_contrib_eight/' . $redis_dirname . '/lib/Redis/CacheCompressed.php';
            if ($is_dev && !$is_backend) {
              header("X-Example-Services-Is-Readable: " . $example_services_path);
            }
          }
          if (is_readable('modules/o_contrib_eight/' . $redis_dirname . '/redis.services.yml')) {
            $cache_valkey = TRUE;
            $redis_services_path = 'modules/o_contrib_eight/' . $redis_dirname . '/redis.services.yml';
            if ($is_dev && !$is_backend) {
              header("X-Valkey-Services-Is-Readable: " . $redis_services_path);
            }
          }
        }
      }
    }
  }
  elseif ($drupal_core == 7) {
    if (is_readable('modules/o_contrib_seven/' . $redis_dirname . '/redis.autoload.inc')) {
      $cache_valkey = TRUE;
      $cache_backport = FALSE;
      $cache_redis_path = 'modules/o_contrib_seven/' . $redis_dirname . '/redis.autoload.inc';
      $cache_lock_path = 'modules/o_contrib_seven/' . $redis_dirname . '/redis.lock.inc';
      $cache_path_path = 'modules/o_contrib_seven/' . $redis_dirname . '/redis.path.inc';
      $cache_gzip_path = 'modules/o_contrib_seven/' . $redis_dirname . '/lib/Redis/CacheCompressed.php';
      if ($is_dev && !$is_backend) {
        header("X-Valkey-Autoload-Is-Readable: " . $cache_redis_path);
      }
    }
    if ($all_ini['autoslave_enable']) {
      if (is_readable('modules/o_contrib_seven/autoslave/autoslave.cache.inc') &&
        is_readable('includes/database/autoslave/database.inc')) {
        $use_auto_se = TRUE;
        $gzip_mode = FALSE;
        $cache_backport = FALSE;
        $auto_se_path = 'modules/o_contrib_seven/autoslave/autoslave.cache.inc';
        if ($is_dev && !$is_backend) {
          header("X-AutoSlave-Cache-Is-Readable: " . $auto_se_path);
        }
      }
    }
    if ($all_ini['cache_consistent_enable']) {
      if (is_readable('modules/o_contrib_seven/cache_consistent/cache_consistent.inc')) {
        $use_cache_ct = TRUE;
        $gzip_mode = FALSE;
        $cache_backport = FALSE;
        $cache_ct_path = 'modules/o_contrib_seven/cache_consistent/cache_consistent.inc';
        if ($is_dev && !$is_backend) {
          header("X-CacheConsistent-Is-Readable: " . $cache_ct_path);
        }
      }
    }
  }
  elseif ($drupal_core == 6) {
    if (is_readable('modules/o_contrib/cache_backport/cache.inc')) {
      $cache_backport = TRUE;
      $cache_backport_path = 'modules/o_contrib/cache_backport/cache.inc';
      if ($is_dev && !$is_backend) {
        header("X-Valkey-Cache-Backport-Is-Readable: " . $cache_backport_path);
      }
    }
    if (is_readable('modules/o_contrib/' . $redis_dirname . '/redis.autoload.inc')) {
      $cache_valkey = TRUE;
      $cache_redis_path = 'modules/o_contrib/' . $redis_dirname . '/redis.autoload.inc';
      $cache_lock_path = 'modules/o_contrib/' . $redis_dirname . '/redis.lock.inc';
      $cache_path_path = 'modules/o_contrib/' . $redis_dirname . '/redis.path.inc';
      $cache_gzip_path = 'modules/o_contrib/' . $redis_dirname . '/lib/Redis/CacheCompressed.php';
      if ($is_dev && !$is_backend) {
        header("X-Valkey-Autoload-Is-Readable: " . $cache_redis_path);
      }
    }
  }
  if ($cache_valkey) {
    if ($drupal_core >= 8) {
      if (is_readable('modules/o_contrib_eleven/' . $redis_dirname . '/redis.services.yml')) {
        $class_loader->addPsr4('Drupal\\redis\\', 'modules/o_contrib_eleven/' . $redis_dirname . '/src');
      }
      elseif (is_readable('modules/o_contrib_ten/' . $redis_dirname . '/redis.services.yml')) {
        $class_loader->addPsr4('Drupal\\redis\\', 'modules/o_contrib_ten/' . $redis_dirname . '/src');
      }
      elseif (is_readable('modules/o_contrib_nine/' . $redis_dirname . '/redis.services.yml')) {
        $class_loader->addPsr4('Drupal\\redis\\', 'modules/o_contrib_nine/' . $redis_dirname . '/src');
      }
      elseif (is_readable('modules/o_contrib_twelve/' . $redis_dirname . '/redis.services.yml')) {
        $class_loader->addPsr4('Drupal\\redis\\', 'modules/o_contrib_twelve/' . $redis_dirname . '/src');
      }
      else {
        $class_loader->addPsr4('Drupal\\redis\\', 'modules/o_contrib_eight/' . $redis_dirname . '/src');
      }
      $settings['redis.connection']['interface'] = 'PhpRedis';
      $settings['redis.connection']['host']      = '127.0.0.1';
      $settings['redis.connection']['port']      = '6379';
      $settings['redis.connection']['password']  = 'isfoobared';
      // The password the probe authenticated with, read from pass.inc on
      // every request: the literal above is cached by OPcache, which kept
      // the old one for up to revalidate_freq after an upgrade changed it,
      // and the sites answered 500 meanwhile.
      if (isset($auth_pass) && $auth_pass !== '') {
        $settings['redis.connection']['password'] = $auth_pass;
      }
      // The account's own database where it has a login (an array above).
      $settings['redis.connection']['base']      = isset($valkey_db) ? (string) $valkey_db : '8';
      // The installer points the lines above at the local socket. When the
      // probe could not use the socket but reached Valkey over TCP, the
      // module gets the TCP target the probe answered on, or every site
      // would fail over to its database on a box whose cache still works.
      if (isset($valkey_transport) && $valkey_transport === 'tcp'
          && $settings['redis.connection']['host'] === '/var/run/valkey/valkey.sock') {
        $settings['redis.connection']['host']    = $valkey_host;
        $settings['redis.connection']['port']    = $valkey_port;
      }
      $settings['cache_prefix']                  = $this_prefix;
      $settings['cache']['default']              = 'cache.backend.redis';
      // A cluster node gets no backend named for these three bins. Drupal
      // 8.2 and newer chain them all the same: a bin's own default in
      // core.services.yml wins over the default set above.
      if (!is_readable('/data/conf/clstr.cnf')) {
        $settings['cache']['bins']['bootstrap']  = 'cache.backend.chainedfast';
        $settings['cache']['bins']['discovery']  = 'cache.backend.chainedfast';
        $settings['cache']['bins']['config']     = 'cache.backend.chainedfast';
      }
      if (is_readable($example_failover_path)) {
        $settings['container_yamls'][]           = $example_failover_path;
        $settings['redis.failover']              = TRUE;
        // When this site's own connection fails the module falls back to
        // BOA's window cache: it opens a window of this site's scope and
        // refuses database entries older than it (global-if-valkey.inc).
        if (is_readable('/data/conf/global/global-window-d8.services.yml')
            && isset($class_loader) && !empty($valkey_window_scopes[1])) {
          $class_loader->addClassMap(array(
            'Drupal\boa_window\WindowBackendFactory' => '/data/conf/global/global-window-d8.php',
            'Drupal\boa_window\WindowBackend' => '/data/conf/global/global-window-d8.php',
          ));
          $settings['container_yamls'][]         = '/data/conf/global/global-window-d8.services.yml';
          $settings['redis.failover.cache_service'] = 'cache.backend.boa_window';
          $settings['boa_window_scope']          = $valkey_window_scopes[1];
        }
        if ($is_dev && !$is_backend) {
          header("X-Valkey-Failover-Is-Readable: " . $example_failover_path);
        }
      }
      elseif (is_readable($example_services_path)) {
        $settings['container_yamls'][]           = $example_services_path;
        if ($is_dev && !$is_backend) {
          header("X-Valkey-Example-Is-Readable: " . $example_services_path);
        }
      }
      if (is_readable($redis_services_path)) {
        $settings['container_yamls'][]           = $redis_services_path;
        if ($is_dev && !$is_backend) {
          header("X-Valkey-Services-Is-Readable: " . $redis_services_path);
        }
      }
      // Queues stay in each site's own database (Drupal's default): the
      // module names its queue keys drupal:queue:<name> with no site part,
      // so on the shared instance every site's queue of one name was the
      // same queue, and the instance keeps nothing on disk.
      if ($redis_comprs) {
        $settings['redis_compress_length']       = 100;
        $settings['redis_compress_level']        = 1; // module default; raising it is discouraged (higher CPU, minimal storage gain)
      }
      $settings['cache']['bins']['state']        = 'cache.backend.redis';
      $settings['state_cache']                   = TRUE;
      // The module's 2.x line (Drupal 12) keeps the container, bootstrap,
      // config and discovery bins with no expiry by default, and the shared
      // instance evicts only keys that have one, so a namespace no site uses
      // any more would stay for good. With no permanent bins every entry has
      // the module's one-year expiry, as on the 8.x line, which ignores this.
      $settings['redis_permanent_bins']          = [];
      $settings['bootstrap_container_definition'] = [
        'parameters' => [],
        'services' => [
          'redis.factory' => [
            'class' => 'Drupal\redis\ClientFactory',
          ],
          'cache.backend.redis' => [
            'class' => 'Drupal\redis\Cache\CacheBackendFactory',
            'arguments' => ['@redis.factory', '@cache_tags_provider.container', '@serialization.phpserialize'],
          ],
          'cache.container' => [
            // Not read when a factory is set; named for the line in use.
            'class' => ($drupal_core >= 12) ? 'Drupal\redis\Cache\RedisBackend' : '\Drupal\redis\Cache\PhpRedis',
            'factory' => ['@cache.backend.redis', 'get'],
            'arguments' => ['container'],
          ],
          'cache_tags_provider.container' => [
            // With the failover wired, the proxy: when Valkey cannot be
            // reached after the probe, a module copy that has the bootstrap
            // fallback answers from the database and the request compiles its
            // container instead of failing.
            'class' => !empty($settings['redis.failover']) ? 'Drupal\redis\Cache\RedisCacheTagsChecksumProxy' : 'Drupal\redis\Cache\RedisCacheTagsChecksum',
            'arguments' => ['@redis.factory'],
          ],
          'serialization.phpserialize' => [
            'class' => 'Drupal\Component\Serialization\PhpSerialize',
          ],
        ],
      ];
    }
    else {
      if ($cache_backport) {
        $conf['cache_inc']                      = $cache_backport_path;
      }
      if ($all_ini['redis_use_modern']) {
        if ($all_ini['redis_lock_enable']) {
          $redis_lock = TRUE;
        }
        if ($all_ini['redis_path_enable']) {
          $redis_path = TRUE;
        }
      }
      if (is_readable($cache_lock_path) && $redis_lock) {
        $conf['lock_inc']                       = $cache_lock_path;
        if ($is_dev && !$is_backend) {
          header("X-Valkey-Lock-Is-Readable: " . $cache_lock_path);
        }
      }
      if (is_readable($cache_path_path) && $redis_path) {
        $conf['path_inc']                       = $cache_path_path;
        $conf['path_alias_admin_blacklist']     = FALSE;
        if ($is_dev && !$is_backend) {
          header("X-Valkey-Path-Is-Readable: " . $cache_path_path);
        }
      }
      if ($all_ini['redis_scan_enable']) {
        $conf['redis_scan_delete']              = TRUE;
        $gzip_mode = FALSE;
      }
      else {
        if (is_readable($cache_gzip_path)) {
          $gzip_mode = TRUE;
        }
        else {
          $gzip_mode = FALSE;
        }
      }
      if ($gzip_mode) {
        $conf['cache_default_class']            = 'Redis_CacheCompressed';
      }
      else {
        $conf['cache_default_class']            = 'Redis_Cache';
      }
      $conf['cache_backends'][]                 = $cache_redis_path;
      if ($use_auto_se) {
        $conf['cache_backends'][]               = $auto_se_path;
        $conf['cache_default_class']            = 'AutoslaveCache';
        $conf['autoslave_cache_default_class']  = 'Redis_Cache';
      }
      if ($use_cache_ct) {
        $conf['cache_backends'][]               = $cache_ct_path;
        $conf['cache_default_class']            = 'ConsistentCache';
        if (!is_readable('/data/conf/clstr.cnf')) {
          $conf['cache_class_cache_form']       = 'DrupalDatabaseCache';
          $conf['cache_class_cache_bootstrap']  = 'DrupalDatabaseCache';
        }
        $conf['consistent_cache_default_class'] = 'Redis_Cache';
        $conf['consistent_cache_default_safe']  = TRUE;
        $conf['consistent_cache_buffer_mechanism'] = 'ConsistentCacheBuffer';
        $conf['consistent_cache_default_strict'] = FALSE;
        $conf['consistent_cache_strict_cache_bootstrap'] = TRUE;
      }
      if (!is_readable('/data/conf/clstr.cnf')) {
        $conf['cache_class_cache_form']         = 'DrupalDatabaseCache';
        $conf['cache_class_cache_bootstrap']    = 'DrupalDatabaseCache';
      }
      $conf['redis_client_interface']           = 'PhpRedis';
      $conf['redis_client_host']                = '127.0.0.1';
      $conf['redis_client_port']                = '6379';
      $conf['redis_client_password']            = 'isfoobared';
      // As for Drupal 8+ above: the password the probe authenticated with.
      if (isset($auth_pass) && $auth_pass !== '') {
        $conf['redis_client_password']          = $auth_pass;
        if (function_exists('_valkey_client_shim')) {
          _valkey_client_shim($auth_pass);
        }
      }
      // The account's own database where it has a login (an array above).
      $conf['redis_client_base']                = isset($valkey_db) ? (string) $valkey_db : '8';
      // As for Drupal 8+ above: the TCP target the probe answered on when it
      // could not use the local socket. The host key is built in two parts
      // because the installer renames every literal of it to the socket key.
      if (isset($valkey_transport) && $valkey_transport === 'tcp' && isset($conf['redis_client_socket'])
          && $conf['redis_client_socket'] === '/var/run/valkey/valkey.sock') {
        unset($conf['redis_client_socket']);
        $conf['redis_client_' . 'host']         = $valkey_host;
        $conf['redis_client_port']              = $valkey_port;
      }
      $conf['cache_prefix']                     = $this_prefix;
      $conf['page_cache_invoke_hooks']          = TRUE;  // D7 == Do not use Aggressive Mode
      $conf['page_cache_without_database']      = FALSE; // D7 == Do not use Aggressive Mode
      $conf['page_cache_maximum_age']           = 0;     // D7 == max-age in the Cache-Control header (ignored by Speed Booster)
      $conf['page_cache_max_age']               = 0;     // D6 == max-age in the Cache-Control header (ignored by Speed Booster)
      $conf['cache_lifetime']                   = 0;     // D7 == BOA uses Speed Booster / Nginx micro-caching instead
      $conf['page_cache_lifetime']              = 0;     // D6 == BOA uses Speed Booster / Nginx micro-caching instead
    }
    if ($all_ini['redis_exclude_bins'] && !is_readable('/data/conf/clstr.cnf')) {
      $excludes = array();
      $excludes = explode(",", $all_ini['redis_exclude_bins']);
      foreach ($excludes as $exclude) {
        $exclude = rtrim($exclude);
        $exclude = ltrim($exclude);
        if ($drupal_core >= 8) {
          $bin_exclude = $exclude;
          $settings['cache']['bins'][$bin_exclude] = 'cache.backend.database';
        }
        else {
          $bin_exclude = 'cache_class_' . $exclude;
          $conf[$bin_exclude] = 'DrupalDatabaseCache';
        }
        if ($is_dev && !$is_backend) {
          header("X-Ini-Valkey-Exclude-Bin-" . $exclude . ": " . $bin_exclude);
        }
      }
    }
  }
}

/**
 * Inside a Valkey outage window (global-if-valkey.inc) the site runs on its
 * database cache, which nothing kept current while Valkey was up: entries
 * created before the window began are refused, everything written since is
 * served (a noredis=1 request inside a window included). Drupal 8+ wraps
 * every bin and the kernel's container cache (the core default definition,
 * read from the kernel, with its cache.container wrapped); Drupal 6 (through
 * cache_backport) and 7 swap their default cache class, the form and
 * bootstrap bins staying plain database as they are with Valkey. A site with
 * a cache of its own (custom_cache) may keep it in Valkey under a prefix of
 * its own, so its record names the whole database.
 */
if (!empty($custom_cache) && !empty($GLOBALS['valkey_window_runs']) && function_exists('_valkey_window_join')) {
  $GLOBALS['valkey_window_pattern']              = '*';
  _valkey_window_join($GLOBALS['valkey_window_flag'], $GLOBALS['valkey_window_runs']);
}
if (empty($valkey_up) && (!empty($use_valkey) || !empty($valkey_noredis)) && empty($custom_cache) && !empty($valkey_window_start)) {
  if ($drupal_core >= 8) {
    if (isset($class_loader) && is_readable('/data/conf/global/global-window-d8.services.yml')) {
      $class_loader->addClassMap(array(
        'Drupal\boa_window\WindowBackendFactory' => '/data/conf/global/global-window-d8.php',
        'Drupal\boa_window\WindowBackend' => '/data/conf/global/global-window-d8.php',
      ));
      $settings['boa_window_start']              = $valkey_window_start;
      $settings['container_yamls'][]             = '/data/conf/global/global-window-d8.services.yml';
      $settings['cache']['default']              = 'cache.backend.boa_window';
      if (class_exists('Drupal\Core\DrupalKernel', FALSE)) {
        $vw_props = (new ReflectionClass('Drupal\Core\DrupalKernel'))->getDefaultProperties();
        if (!empty($vw_props['defaultBootstrapContainerDefinition']['services']['cache.container'])) {
          $vw_def = $vw_props['defaultBootstrapContainerDefinition'];
          $vw_def['services']['cache.container.boa_window_inner'] = $vw_def['services']['cache.container'];
          $vw_def['services']['cache.container'] = array(
            'class' => 'Drupal\boa_window\WindowBackend',
            'arguments' => array('@cache.container.boa_window_inner', $valkey_window_start),
          );
          $settings['bootstrap_container_definition'] = $vw_def;
        }
      }
    }
  }
  elseif ($drupal_core == 7 && defined('DRUPAL_ROOT')
      && is_readable(DRUPAL_ROOT . '/includes/cache.inc')
      && is_readable('/data/conf/global/global-window-d7.inc')) {
    // The subclass needs DrupalDatabaseCache, which bootstrap loads only
    // after settings: load it now (bootstrap's own require_once then skips).
    require_once DRUPAL_ROOT . '/includes/cache.inc';
    require_once '/data/conf/global/global-window-d7.inc';
    $conf['boa_window_start']                    = $valkey_window_start;
    $conf['cache_default_class']                 = 'BoaWindowDatabaseCache';
    $conf['cache_class_cache_form']              = 'DrupalDatabaseCache';
    if (!is_readable('/data/conf/clstr.cnf')) {
      $conf['cache_class_cache_bootstrap']       = 'DrupalDatabaseCache';
    }
  }
  elseif ($drupal_core == 6 && is_readable('modules/o_contrib/cache_backport/cache.inc')
      && is_readable('/data/conf/global/global-window-d7.inc')) {
    // Drupal 6 takes the Drupal 7 cache API from cache_backport, as it does
    // with Valkey; the backport loads cache_backends right after its own
    // database class, so the same subclass serves.
    $conf['cache_inc']                           = 'modules/o_contrib/cache_backport/cache.inc';
    $conf['cache_backends'][]                    = '/data/conf/global/global-window-d7.inc';
    $conf['boa_window_start']                    = $valkey_window_start;
    $conf['cache_default_class']                 = 'BoaWindowDatabaseCache';
    $conf['cache_class_cache_form']              = 'DrupalDatabaseCache';
  }
}

/**
 * Drupal 8+: a container with no modules is never saved, whichever bin keeps
 * it (global-container-d8.php): Valkey, the database inside an outage window,
 * or core's own database bin where the site has no Valkey (the kernel's
 * default definition, read from the kernel). A kernel that read its module
 * list while the database did not answer compiles one, and the database can
 * answer again before the compile ends. Where the site keeps its caches in
 * Valkey, or runs in a window, the request that compiled one opens the site's
 * window as it ends, so the next request clears what it cached. A site with a
 * cache of its own (custom_cache) keeps its own definition.
 */
if ($drupal_core >= 8 && empty($custom_cache) && isset($class_loader)
    && is_readable('/data/conf/global/global-container-d8.php')) {
  $vc_def = NULL;
  $vc_scope = '';
  if (!empty($settings['bootstrap_container_definition'])) {
    $vc_def = $settings['bootstrap_container_definition'];
    if (!empty($valkey_window_scopes[1])) {
      $vc_scope = $valkey_window_scopes[1];
    }
  }
  elseif (class_exists('Drupal\Core\DrupalKernel', FALSE)) {
    $vc_props = (new ReflectionClass('Drupal\Core\DrupalKernel'))->getDefaultProperties();
    if (!empty($vc_props['defaultBootstrapContainerDefinition'])) {
      $vc_def = $vc_props['defaultBootstrapContainerDefinition'];
    }
  }
  if (is_array($vc_def) && !empty($vc_def['services']['cache.container'])
      && !isset($vc_def['services']['cache.container.boa_guard_inner'])) {
    $class_loader->addClassMap(array(
      'Drupal\boa_container\ContainerGuard' => '/data/conf/global/global-container-d8.php',
      'Drupal\boa_container\WindowMarker' => '/data/conf/global/global-container-d8.php',
      'Drupal\boa_container\ReadyMarker' => '/data/conf/global/global-container-d8.php',
    ));
    $vc_def['services']['cache.container.boa_guard_inner'] = $vc_def['services']['cache.container'];
    $vc_def['services']['cache.container'] = array(
      'class' => 'Drupal\boa_container\ContainerGuard',
      'arguments' => array('@cache.container.boa_guard_inner', $vc_scope,
        !empty($_SERVER['SERVER_NAME']) ? (string) $_SERVER['SERVER_NAME'] : ''),
    );
    $settings['bootstrap_container_definition'] = $vc_def;
    // A request that runs on Valkey and ran across a database start opens its
    // site's window as it ends (ReadyMarker): what it wrote may come from the
    // entries cached while the database did not answer, and the window code
    // records only requests that run on the database.
    if ($vc_scope !== '' && !empty($valkey_up) && !empty($flag_path)
        && !empty($_SERVER['REQUEST_TIME_FLOAT']) && empty($GLOBALS['boa_ready_marker'])) {
      $GLOBALS['boa_ready_marker'] = new Drupal\boa_container\ReadyMarker($vc_scope, $flag_path,
        $_SERVER['REQUEST_TIME_FLOAT'], !empty($_SERVER['SERVER_NAME']) ? (string) $_SERVER['SERVER_NAME'] : '');
      register_shutdown_function(array($GLOBALS['boa_ready_marker'], 'check'));
    }
  }
}

/**
 * Drupal 8+ in a process without APCu, which is the command line on a BOA
 * server. Core's chained backend factory then hands back the consistent
 * backend alone, so a write never moves the bin's last-write stamp and the
 * web workers go on trusting their APCu copies: a state or config change
 * made with Drush, and a Drush cache rebuild, stayed invisible to the web
 * until a web request happened to write to the same bin. The three bins core
 * chains get core's own chained backend over a null fast tier there
 * (global-chained-d8.services.yml), which moves the stamp on every write.
 * The services file is listed for every request, so the web and the command
 * line share one compiled container. A bin set to another backend (the
 * redis_exclude_bins ini, a site's own settings) is left as it is.
 */
if ($drupal_core >= 8 && is_readable('/data/conf/global/global-chained-d8.services.yml')) {
  $settings['container_yamls'][]                 = '/data/conf/global/global-chained-d8.services.yml';
  if (!function_exists('apcu_fetch')) {
    foreach (array('bootstrap', 'discovery', 'config') as $chained_bin) {
      if (!isset($settings['cache']['bins'][$chained_bin])
          || $settings['cache']['bins'][$chained_bin] === 'cache.backend.chainedfast') {
        $settings['cache']['bins'][$chained_bin] = 'cache.backend.boa_chained';
      }
    }
  }
}

/**
 * Always-on, non-sensitive backend observability (ini: redis_debug_header).
 *
 * Reports which backend actually served the structured-cache bins on THIS
 * request, so a transient drop to 'db' (Valkey probe miss / backoff) is
 * visible in production without a .dev. hostname. Pairs with X-Cache-State
 * from global-if-valkey.inc. Gated by redis_debug_header ini (default FALSE; enable per-site to investigate).
 *
 * $cache_valkey is only TRUE when the Valkey backend block above ran
 * ($valkey_up && $use_valkey && !$custom_cache); otherwise Drupal used its
 * default (database) cache and we report 'db'.
 */
if (isset($all_ini['redis_debug_header']) && $all_ini['redis_debug_header'] &&
    empty($is_backend) && !headers_sent()) {
  $vk_backend = 'db';
  if (!empty($cache_valkey)) {
    // On a cluster node too: core chains the three bins there by their
    // own default (see where the bins are named above).
    if ($drupal_core >= 8) {
      $vk_backend = 'chainedfast'; // APCu front + Valkey back for bootstrap/discovery/config
    }
    else {
      $vk_backend = 'redis';
    }
  }
  header('X-Cache-Backend: ' . $vk_backend);
}
