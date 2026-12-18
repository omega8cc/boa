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
 * it reads them. Loaded through the class map global-valkey.inc registers,
 * by Drupal 8 and later only (PHP 7.0+).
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
   * The site's name for the log line.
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
   * Logs the refusal and plans the site's window, once per request.
   */
  protected function refuse($data) {
    if (isset($GLOBALS['boa_container_refused'])) {
      return;
    }
    $site = $this->site;
    if ($site === '' && isset($data['parameters']['site.path']) && is_string($data['parameters']['site.path'])) {
      $site = preg_replace('/[^A-Za-z0-9._\/-]/', '', $data['parameters']['site.path']);
    }
    $window = ($this->scope !== '' && function_exists('_valkey_window_open') && function_exists('_valkey_window_flag_path'));
    error_log('BOA: a container with no modules was not saved for site ' . ($site !== '' ? $site : 'unknown')
      . ($window ? '; its cache is cleared on its next request' : ''));
    // The window opens when the request ends, after all it wrote: from a
    // shutdown function, which a fatal error still reaches, and from the
    // marker's destructor, which runs even when an earlier shutdown function
    // exits (Drush does).
    $marker = new WindowMarker($window ? $this->scope : '', $window ? _valkey_window_flag_path() : '');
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

  public function __construct($scope, $flag_path) {
    $this->scope = (string) $scope;
    $this->flagPath = (string) $flag_path;
  }

  public function open() {
    if ($this->scope !== '' && $this->flagPath !== '' && function_exists('_valkey_window_open')) {
      $scope = $this->scope;
      $this->scope = '';
      _valkey_window_open($scope, $this->flagPath);
    }
  }

  public function __destruct() {
    $this->open();
  }

}
