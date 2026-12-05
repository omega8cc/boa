<?php # global settings.php

/**
 * The PhpRedis client of the Drupal 6 and 7 redis module and its Backdrop
 * port, for a PHP whose PhpRedis cannot send AUTH with a user name (the 4.x
 * that PHP 5.6 runs; 5.3.0 and later take the pair as it is): an account's
 * own login, array(user, password), goes as AUTH <user> <password>. Loaded in
 * place of the module's own copy of this class, which is otherwise the same,
 * only then (global-valkey.inc, global-bd-valkey.inc).
 */
if (!class_exists('Redis_Client_PhpRedis', FALSE)) {
  class Redis_Client_PhpRedis implements Redis_Client_FactoryInterface {

    public function getClient($options = array()) {
      if (isset($options['password']) && is_array($options['password'])) {
        return new Boa_Valkey_Acct_Client($options);
      }
      return Boa_Valkey_Acct_Client::open($options);
    }

    public function getName() {
      return 'PhpRedis';
    }
  }
}

/**
 * The client of an account's own login. PhpRedis 4.x reconnects by itself
 * when its connection drops (a Valkey restart, Valkey's idle timeout during a
 * long command-line run) and then sends again only the AUTH and SELECT it
 * made itself: it never saw the login, which went as a raw command, so its
 * SELECT is refused ("SELECT failed while reconnecting") and every later call
 * of the request returns FALSE, multi() too, on which the module then calls a
 * method. Here each call goes to a PhpRedis client kept inside; a call refused
 * that way makes a fresh one with the login and goes again on it, with what
 * an open pipeline or transaction had queued before it (nothing had been
 * sent: PhpRedis refuses before it writes). A WATCH sent on the lost
 * connection is not sent again: the key may have changed in between, so the
 * block ends as a watched change ends it, exec() answering FALSE (the lock
 * is not taken) with nothing of it sent. A call that fails after it was sent
 * is not repeated: the caller gets its exception, the next call the fresh
 * client. A call that answers with the client itself (multi(), a queued
 * command) answers with this one, so a pipeline stays in here.
 */
if (!class_exists('Boa_Valkey_Acct_Client', FALSE)) {
  class Boa_Valkey_Acct_Client {

    private $options;
    private $client;
    private $queued = NULL;
    private $lost = 0;

    public function __construct($options) {
      $this->options = $options;
      $this->client = self::open($options);
    }

    /**
     * A PhpRedis client as the module's own copy makes one. $strict: FALSE
     * when it did not connect, log in and select (the first client is made
     * as the module's is, whatever its answers).
     */
    public static function open($options, $strict = FALSE) {
      $client = new Redis;

      if (!empty($options['socket'])) {
        $ok = $client->connect($options['socket']);
      }
      else {
        $ok = $client->connect($options['host'], $options['port']);
      }
      if ($strict && !$ok) {
        return FALSE;
      }

      if (isset($options['password'])) {
        if (is_array($options['password'])) {
          $ok = $client->rawCommand('AUTH', $options['password'][0], $options['password'][1]);
          $ok = ($ok === TRUE || $ok === 'OK');
        }
        else {
          $ok = $client->auth($options['password']);
        }
        if ($strict && !$ok) {
          return FALSE;
        }
      }

      if (isset($options['base'])) {
        $ok = $client->select($options['base']);
        if ($strict && !$ok) {
          return FALSE;
        }
      }

      // The module serializes its data itself (see its own copy).
      $client->setOption(Redis::OPT_SERIALIZER, Redis::SERIALIZER_NONE);

      return $client;
    }

    public function __call($name, $args) {
      $verb = strtolower($name);
      // A WATCH block whose connection was lost (1; 2 once its MULTI came).
      if ($this->lost) {
        if ($verb === 'exec') {
          $this->lost = 0;
          return FALSE;
        }
        if ($verb === 'discard' || $verb === 'unwatch') {
          $this->lost = 0;
          return TRUE;
        }
        if ($verb === 'multi') {
          $this->lost = 2;
          return $this;
        }
        if ($this->lost === 2) {
          return $this;
        }
      }
      if ($this->queued === NULL && !$this->lost && in_array($verb, array('multi', 'pipeline', 'watch'), TRUE)) {
        $this->queued = array();
      }
      try {
        $r = call_user_func_array(array($this->client, $name), $args);
      }
      catch (RedisException $e) {
        // Refused before it was written: the reconnect's own AUTH or SELECT
        // failed, no reconnect worked at all, or none was tried because a
        // MULTI or WATCH was open ("Connection lost and socket is in
        // MULTI/watching mode").
        $unsent = (strpos($e->getMessage(), 'while reconnecting') !== FALSE
          || strpos($e->getMessage(), 'Connection lost') === 0);
        $fresh = FALSE;
        try {
          $fresh = self::open($this->options, TRUE);
        }
        catch (Exception $x) {
          $fresh = FALSE;
        }
        if ($fresh) {
          $this->client = $fresh;
        }
        // A WATCH the lost connection held is lost with it, whatever came
        // back: what follows of its block must not run unwatched.
        if (!empty($this->queued) && strtolower($this->queued[0][0]) === 'watch') {
          $this->queued = NULL;
          $this->lost = 1;
          if ($fresh && $unsent) {
            return $this->__call($name, $args);
          }
          throw $e;
        }
        if (!$fresh || !$unsent) {
          $this->queued = NULL;
          throw $e;
        }
        try {
          foreach ((array) $this->queued as $q) {
            call_user_func_array(array($this->client, $q[0]), $q[1]);
          }
          $r = call_user_func_array(array($this->client, $name), $args);
        }
        catch (RedisException $e2) {
          $this->queued = NULL;
          throw $e2;
        }
      }
      if ($this->queued !== NULL) {
        if (in_array($verb, array('exec', 'discard', 'unwatch'), TRUE)) {
          $this->queued = NULL;
        }
        else {
          $this->queued[] = array($name, $args);
        }
      }
      return ($r === $this->client) ? $this : $r;
    }
  }
}
