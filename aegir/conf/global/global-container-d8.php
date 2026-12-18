<?php

/**
 * @file
 * Drupal 8+ container cache that never keeps a container with no modules.
 *
 * A request whose kernel found no database reads its module list from an
 * empty config storage and compiles a container with no modules. When the
 * database answers again before that compile ends, the kernel saves it, and
 * every later request of the site loads it and fails until its caches are
 * cleared; what requests cached under it (entity types, routes) keeps the
 * site failing even after a full container replaces it. Such a container is
 * not saved here, and when the site keeps its caches in Valkey a window of
 * its own is opened as the request ends (global-if-valkey.inc), so the next
 * request clears the site's keys, what this request wrote included, before
 * it reads them. A request that ran across a database start opens its site's
 * window as it ends too (ReadyMarker below). Either one leaves a note beside
 * the window naming the site (WindowMarker::note()), which container_guard.sh
 * relays, as root, to the system log: a pool can reach neither the system
 * log nor a log file of PHP-FPM.
 * Loaded through the class map global-valkey.inc registers, by Drupal 8 and
 * later only (PHP 7.0+).
 */

namespace Drupal\boa_container;

use Drupal\Core\Cache\CacheBackendInterface;

/**
 * Wraps the container cache bin; a definition with no modules is not saved.
 *
 * A definition counts as having modules when its container.modules parameter
 * names system, which every installed site has. Anything that is not a
 * container definition is saved as it is.
 */
class ContainerGuard implements CacheBackendInterface {

  /**
   * The wrapped bin.
   *
   * @var \Drupal\Core\Cache\CacheBackendInterface
   */
  protected $inner;

  /**
   * The site's window scope (md5 of its name), or '' to open none.
   *
   * @var string
   */
  protected $scope;

  /**
   * The site's name for the note.
   *
   * @var string
   */
  protected $site;

  public function __construct(CacheBackendInterface $inner, $scope = '', $site = '') {
    $this->inner = $inner;
    $this->scope = preg_match('/^[0-9a-f]{32}$/', (string) $scope) ? (string) $scope : '';
    $this->site = preg_replace('/[^A-Za-z0-9._-]/', '', (string) $site);
  }

  /**
   * Whether $data is a container definition with no modules.
   */
  public static function isEmptyContainer($data) {
    if (!is_array($data) || !isset($data['services']) || !is_array($data['services'])) {
      return FALSE;
    }
    $modules = isset($data['parameters']['container.modules']) ? $data['parameters']['container.modules'] : NULL;
    return !is_array($modules) || !isset($modules['system']);
  }

  /**
   * Plans the site's window and its note, once per request. A site that
   * keeps no caches in Valkey has none to clear, and gets no note.
   */
  protected function refuse($data) {
    if (isset($GLOBALS['boa_container_refused'])) {
      return;
    }
    $window = ($this->scope !== '' && function_exists('_valkey_window_open') && function_exists('_valkey_window_flag_path'));
    // The window opens when the request ends, after all it wrote: from a
    // shutdown function, which a fatal error still reaches, and from the
    // marker's destructor, which runs even when an earlier shutdown function
    // exits (Drush does).
    $marker = new WindowMarker($window ? $this->scope : '', $window ? _valkey_window_flag_path() : '',
      'nomodules', $this->site, !empty($_SERVER['REQUEST_TIME_FLOAT']) ? $_SERVER['REQUEST_TIME_FLOAT'] : 0);
    $GLOBALS['boa_container_refused'] = $marker;
    if ($window) {
      register_shutdown_function(array($marker, 'open'));
    }
  }

  /**
   * {@inheritdoc}
   */
  public function get($cid, $allow_invalid = FALSE) {
    return $this->inner->get($cid, $allow_invalid);
  }

  /**
   * {@inheritdoc}
   */
  public function getMultiple(&$cids, $allow_invalid = FALSE) {
    return $this->inner->getMultiple($cids, $allow_invalid);
  }

  /**
   * {@inheritdoc}
   */
  public function set($cid, $data, $expire = CacheBackendInterface::CACHE_PERMANENT, array $tags = []) {
    if (static::isEmptyContainer($data)) {
      $this->refuse($data);
      return;
    }
    return $this->inner->set($cid, $data, $expire, $tags);
  }

  /**
   * {@inheritdoc}
   */
  public function setMultiple(array $items) {
    foreach ($items as $cid => $item) {
      if (isset($item['data']) && static::isEmptyContainer($item['data'])) {
        $this->refuse($item['data']);
        unset($items[$cid]);
      }
    }
    if (empty($items)) {
      return;
    }
    return $this->inner->setMultiple($items);
  }

  /**
   * {@inheritdoc}
   */
  public function delete($cid) {
    return $this->inner->delete($cid);
  }

  /**
   * {@inheritdoc}
   */
  public function deleteMultiple(array $cids) {
    return $this->inner->deleteMultiple($cids);
  }

  /**
   * {@inheritdoc}
   */
  public function deleteAll() {
    return $this->inner->deleteAll();
  }

  /**
   * {@inheritdoc}
   */
  public function invalidate($cid) {
    return $this->inner->invalidate($cid);
  }

  /**
   * {@inheritdoc}
   */
  public function invalidateMultiple(array $cids) {
    return $this->inner->invalidateMultiple($cids);
  }

  /**
   * {@inheritdoc}
   */
  public function invalidateAll() {
    return $this->inner->invalidateAll();
  }

  /**
   * {@inheritdoc}
   */
  public function garbageCollection() {
    return $this->inner->garbageCollection();
  }

  /**
   * {@inheritdoc}
   */
  public function removeBin() {
    return $this->inner->removeBin();
  }

}

/**
 * Opens the site's window once, at the end of the request.
 */
class WindowMarker {

  /**
   * The scope to open, '' once opened or when there is none.
   *
   * @var string
   */
  protected $scope;

  /**
   * The flag path of the site's Valkey folder, read while the request ran.
   *
   * @var string
   */
  protected $flagPath;

  /**
   * Why the window opens, for the note: a word static::note() knows.
   *
   * @var string
   */
  protected $reason;

  /**
   * The site's name, for the note.
   *
   * @var string
   */
  protected $site;

  /**
   * When the request started (epoch, with microseconds), for the note.
   *
   * @var float
   */
  protected $start;

  public function __construct($scope, $flag_path, $reason = '', $site = '', $start = 0) {
    $this->scope = (string) $scope;
    $this->flagPath = (string) $flag_path;
    $this->reason = (string) $reason;
    $this->site = (string) $site;
    $this->start = (float) $start;
  }

  public function open() {
    if ($this->scope !== '' && $this->flagPath !== '') {
      $scope = $this->scope;
      $this->scope = '';
      $win = static::openSite($scope, $this->flagPath);
      if ($win !== FALSE && $win[1] !== 'busy') {
        static::note($this->reason, $scope, $this->flagPath, $this->site, $this->start, $win[0]);
      }
    }
  }

  /**
   * Leaves the note of a window this request opened or joined, beside it in
   * the site's flag folder (win.<scope>.note), for container_guard.sh to
   * relay to the system log at its next check: one line of the reason
   * (nomodules: a container with no modules was not saved; dbstart: the
   * request ran across a database start), the site's name without www.,
   * whose md5 is the scope, the request's start and the window's id. Written
   * like the window files, under a random name and renamed over the note
   * before it: one note a site at a time is enough, the guard reads each
   * window's once. Nothing when the name is not the scope's own, or holds
   * other characters than letters, digits, dots, hyphens and underscores.
   */
  public static function note($reason, $scope, $flag_path, $site, $start, $id) {
    $name = preg_replace('`^www\.`', '', (string) $site);
    if (($reason !== 'nomodules' && $reason !== 'dbstart') || !preg_match('/^[0-9a-f]{32}$/', (string) $scope)
        || !preg_match('/^[A-Za-z0-9._-]{1,253}$/', $name) || md5($name) !== $scope || (float) $start <= 0
        || !preg_match('/^[0-9]{9,11}\.[0-9]{6}-[0-9a-f]{32}$/', (string) $id) || (string) $flag_path === ''
        || !function_exists('_valkey_window_write') || !function_exists('_valkey_window_file')) {
      return FALSE;
    }
    return _valkey_window_write(_valkey_window_file($flag_path, $scope, 'note'),
      $reason . ' ' . $name . ' ' . sprintf('%.6F', (float) $start) . ' ' . $id);
  }

  /**
   * Opens the site's window, or joins the one pending, after all the request
   * wrote: the window's id and how ('opened', 'joined', or 'busy' when a
   * pass of the pending window was still under way after 30 s), or FALSE.
   *
   * A site window's pass always clears the site's own prefix, so a pending
   * window is joined while its pass has not begun: deciding, failed (the
   * next attempt reads afresh) or silent for 20 s, longer than its 15 s
   * lease and the seconds a renewal takes to rewrite the marker (the next
   * request takes it over and scans again from the start). One whose
   * pass is under way may have passed what the request wrote: the request
   * waits for it to end and then opens the site's next window, or joins the
   * one it left pending; after 30 s it records the site for that window
   * instead, so the pass opens the site's next window as it ends (a record
   * already there for that window, written before the pass began, does not
   * do it). Only the site's own keys, never the box's: a box
   * window may empty the whole cache database. Up to 30 s, from the end of a
   * request whose answer went out already.
   */
  public static function openSite($scope, $flag_path) {
    if (!preg_match('/^[0-9a-f]{32}$/', (string) $scope) || (string) $flag_path === ''
        || !function_exists('_valkey_window_open') || !function_exists('_valkey_window_pending')
        || !function_exists('_valkey_window_file') || !function_exists('_valkey_window_read_recovering')) {
      return FALSE;
    }
    $deadline = microtime(TRUE) + 30;
    while (TRUE) {
      $pending = _valkey_window_pending($flag_path, $scope);
      $how = 'joined';
      if ($pending === FALSE) {
        $pending = _valkey_window_open($scope, $flag_path);
        if ($pending === FALSE) {
          return FALSE;
        }
        $how = 'opened';
      }
      $rec = _valkey_window_read_recovering(_valkey_window_file($flag_path, $scope, 'recovering'));
      if ($rec === FALSE || $rec[0] !== $pending || $rec[1] === 'deciding' || $rec[1] === 'failed'
          || time() - $rec[2] > 20) {
        return array($pending, $how);
      }
      if (microtime(TRUE) >= $deadline) {
        // The pass read the window's records as it began, and before it
        // closes the window it opens the site's next one for a record
        // written since (_valkey_window_recover()): what this request wrote
        // after the pass went over it is cleared by that next window.
        if (function_exists('_valkey_window_record')) {
          _valkey_window_record($flag_path, $scope, $pending, $scope . '_');
        }
        return array($pending, 'busy');
      }
      usleep(100000);
    }
  }

  public function __destruct() {
    $this->open();
  }

}

/**
 * Opens the site's window as a request that ran across a database start ends.
 *
 * A request that began before the database was ready and runs on Valkey can
 * read what other requests cached while the database did not answer (the
 * entity types and routes of an empty container) and write what it builds
 * from them after the site's window was already recovered: a page cached as
 * a 404 for an hour, say. The window code records only the requests that run
 * on the database, so such a request opens its site's window as it ends,
 * after all it wrote, or joins one already pending (WindowMarker::openSite),
 * and leaves its note there (WindowMarker::note()); the site's next request
 * clears its keys. The ready moment is the time of STAMP, root's own
 * file, which BOA's mysql init script writes when the server answers (within
 * a fifth of a second, plus the probe) and container_guard.sh writes for a
 * start the script did not make (at its next minute's check). Its time is in
 * whole seconds, so a request that started up to a second after the moment
 * counts too; one that started later never does, so only the requests in
 * flight at the start open a window. A request that ends before the stamp is
 * written reads the start before and opens none; its site is cleared by the
 * heals and the sweep of container_guard.sh. Every other request does one
 * lstat() at its end, nothing else.
 */
class ReadyMarker {

  const STAMP = '/var/tmp/fpm/mysql.ready';

  /**
   * The site's window scope (md5 of its name), or '' to open none.
   *
   * @var string
   */
  protected $scope;

  /**
   * The flag path of the site's Valkey folder, as the request chose it.
   *
   * @var string
   */
  protected $flagPath;

  /**
   * When the request started (epoch, with microseconds).
   *
   * @var float
   */
  protected $start;

  /**
   * The site's name for the note.
   *
   * @var string
   */
  protected $site;

  /**
   * Whether the end of the request was checked already.
   *
   * @var bool
   */
  protected $done = FALSE;

  public function __construct($scope, $flag_path, $start, $site = '') {
    $this->scope = preg_match('/^[0-9a-f]{32}$/', (string) $scope) ? (string) $scope : '';
    $this->flagPath = (string) $flag_path;
    $this->start = (float) $start;
    $this->site = preg_replace('/[^A-Za-z0-9._-]/', '', (string) $site);
  }

  /**
   * Opens the window when the request started before the latest ready moment.
   *
   * Called from a shutdown function, which a fatal error still reaches, and
   * from the destructor, which runs even when an earlier shutdown function
   * exits (Drush does); the first call decides.
   */
  public function check() {
    if ($this->done) {
      return;
    }
    $this->done = TRUE;
    if ($this->scope === '' || $this->flagPath === '' || $this->start <= 0) {
      return;
    }
    $st = @lstat(self::STAMP);
    if (!is_array($st) || ($st['mode'] & 0170000) !== 0100000 || $st['uid'] !== 0) {
      return;
    }
    $ready = (int) $st['mtime'];
    if ($this->start >= $ready + 1 || $ready > time()) {
      return;
    }
    $win = WindowMarker::openSite($this->scope, $this->flagPath);
    if ($win !== FALSE && $win[1] !== 'busy') {
      WindowMarker::note('dbstart', $this->scope, $this->flagPath, $this->site, $this->start, $win[0]);
    }
  }

  public function __destruct() {
    $this->check();
  }

}
