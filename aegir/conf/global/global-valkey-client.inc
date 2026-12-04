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
      $client = new Redis;

      if (!empty($options['socket'])) {
        $client->connect($options['socket']);
      }
      else {
        $client->connect($options['host'], $options['port']);
      }

      if (isset($options['password'])) {
        if (is_array($options['password'])) {
          $client->rawCommand('AUTH', $options['password'][0], $options['password'][1]);
        }
        else {
          $client->auth($options['password']);
        }
      }

      if (isset($options['base'])) {
        $client->select($options['base']);
      }

      // The module serializes its data itself (see its own copy).
      $client->setOption(Redis::OPT_SERIALIZER, Redis::SERIALIZER_NONE);

      return $client;
    }

    public function getName() {
      return 'PhpRedis';
    }
  }
}
