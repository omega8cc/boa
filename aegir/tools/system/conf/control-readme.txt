
BOA control files — quick cheat sheet (~/static/control/)
=========================================================

The small plain-text files in this folder let you switch PHP versions,
choose platforms, speed up cloning and more — from your own account, no
root access needed. Create or edit a file, save it, and a background
agent applies the change, usually within a few minutes.

This cheat sheet covers the moves most people need. The full story for
every file lives in the documentation:

  https://docs.boa.io/using                      the guide for your account
  https://docs.boa.io/reference/control-files    every control file, indexed
  https://docs.boa.io/cheat-sheets               all quick-start cheat sheets


Switch PHP versions
-------------------

  echo 8.4 > ~/static/control/fpm.info    the version serving ALL your sites
  echo 8.4 > ~/static/control/cli.info    the version for Drush + shell

Thirteen versions are supported, 5.6 through 8.6 (8.6 is a release
candidate, installed only where your host lists it), but only versions
installed on the server can be used — ask your host if one you need
is missing. The FPM change applies
within about three minutes; cli.info is read by your next shell or
Drush command, and the Ægir task runner follows it within three
minutes.

Per-site exceptions go one per line into multi-fpm.info — the main
domain, a space, then the version. Sites not listed keep following
fpm.info:

  foo.com 8.5
  old.com 7.4

A platform's sites can follow the platform instead: one line per
platform folder in fpm-per-platform.info (relative to ~/static, or the
Publish path shown in the control panel), the web server's PHP only:

  echo "d11-prod 8.4" >> ~/static/control/fpm-per-platform.info

A site's line in multi-fpm.info wins over its platform's line, and that
wins over fpm.info. A Migrate or Clone onto a listed platform moves the
site's PHP in the same reload as its code. A Clone or Migrate whose
target could not run on the version it would get is refused before it
starts, with the line that would fix it. A line that cannot apply, and
a site line that wins over a platform's, are named in
.fpm-per-platform-skipped.info here. Grav and Textpattern sites choose
their PHP themselves, and a subdirectory site is served under its
parent's address by the PHP of the parent's platform: give it a line in
multi-fpm.info.

A site whose code cannot run on the version that serves it (an old
Drupal 7 or Drupal 6 core on PHP 8, say) is moved within a few minutes
to the nearest installed version that can run it: a line for it goes
into multi-fpm.info, below a dated comment line saying why, and a line
it had there is commented out, never deleted. A platform whose code
cannot run on the command-line PHP its tasks get gets a line in
cli-per-platform.info the same way. Such a line goes again once its
site or platform is gone. A site that cannot be moved (no
installed version can run it, or one pool serves all your sites) is
listed with the reason in .fpm-core.info here, and goes from the list
a few minutes after its code is fixed.

A script PHP-FPM keeps stopping at its time limit (180 seconds at
most; three times or more in a day, a cron.php that never finishes,
say) is listed in .fpm-timeout.info here, with the times and the
request's method and first path segment as PHP-FPM logged it, never
its query string, and goes within a day of its last cut. No site is
named: PHP-FPM logs none, and the script's path names the platform.
A job that needs longer runs from the shell with Drush.

Need your shell on another version right now? Create an empty marker
like php83.info here and your next shell/Drush command uses it
immediately. The marker steers your Ægir tasks too (Verify, Clone,
Migrate...) from the next task on, and the platform builds you request
below — each build reads it once, when its run starts.

Drush, Composer and bee all follow cli.info (or your phpNN.info
marker) in the shell. fpm.info, multi-fpm.info and
fpm-per-platform.info never change the command line.

Old and new Drupal cores on one account? Give a platform its own
command-line PHP, one line per platform folder (relative to ~/static,
or the Publish path shown in the control panel):

  echo "d7-legacy 7.4" >> ~/static/control/cli-per-platform.info

Anything that runs on a listed platform — drush, vdrush, bee and
composer in your shell, and every Ægir task on it or its sites — uses
its line, even when a phpNN.info marker names another version.
Everything else follows your marker, else cli.info. A task whose
Drupal core cannot run on the PHP chosen for it is refused before it
starts, with the line that would fix it.

  Docs: https://docs.boa.io/using/tuning/php-version


Install or refresh platforms (no root needed)
---------------------------------------------

  1. Put the platform symbols you want in ~/static/control/platforms.info
     (UPPERCASE, separated by spaces or newlines), or the keyword ALL
     to always get everything:

       DE4 CMS BDR
       (or)
       ALL

  2. touch ~/static/control/run-upgrade.pid

Your Ægir instance upgrade starts within a few minutes; the trigger
file is removed automatically. Without platforms.info the trigger is
ignored. Note that platforms.info REPLACES the default list — pinned
symbols mean you skip distributions added in future releases, while
ALL skips only the platforms built when named: the CiviCRM ones (BDC
DEC) and Drupal 12 (DT0), which stays out of ALL until its build carries
a released Drush 15. ALL BDC gets everything and BDC.

The Drupal 8+ platforms BOA provides (every distribution and the plain
Drupal 9, 10 and 11 cores) and both CiviCRM platforms are for
demonstration and compatibility testing only, not production, and their
security updates are best effort. Run production sites on a platform you
build yourself in ~/static (docs.boa.io: Building a platform).

The CiviCRM platforms (BDC: Backdrop with CiviCRM, DEC: Drupal 11 with
CiviCRM) come with CiviCRM installed on every new site. Each is one
platform, built only when named, of about 240 MB (BDC) or 520 MB (DEC).
DEC needs PHP 8.4 or newer.

DT0 builds Drupal 12 (12.0) for testing, built only when named: it needs
PHP 8.5 or 8.6 in both fpm.info and cli.info, and the upgrade skips it
with a NOTE in its log while either is older than 8.5.

Drupal 11 and 12 symbols (DT0 DE5 DE4 and the Drupal 11 distributions CMS
CK3 LGV THR VBX FOS OCS DEC) need MySQL 8, which on BOA means Percona 8.4.
On a Percona 5.7 server they are skipped with a NOTE in the upgrade log, and
a Drupal 11 or 12 site Install stops with that one reason; ask your host to
upgrade the server's Percona to 8.4 first (docs.boa.io: Percona 8 upgrade
readiness).

Platform symbols:

  Backdrop (built by default; a server can opt out)
    BDR — Backdrop CMS prod/stage/dev
    BDC — Backdrop CMS with CiviCRM (built only when named)

  Grav (opt-in; ask your host to switch it on for the server)
    GRV — Grav 2 prod/stage/dev

  Textpattern (opt-in; ask your host to switch it on for the server)
    TXP — Textpattern prod/stage/dev

  Drupal 12 (for testing, built only when named, on the PHP it needs)
    DT0 — Drupal 12 prod/stage/dev

  Drupal 11.5
    DE5 — Drupal 11.5 prod/stage/dev
    CK3 — Commerce v.3
    CMS — Drupal CMS
    DEC — CiviCRM on Drupal 11 (built only when named)
    LGV — LocalGov

  Drupal 11.4
    DE4 — Drupal 11.4 prod/stage/dev
    OCS — OpenCulturas
    THR — Thunder
    VBX — Varbase 11

  Held out until farmOS releases on Drupal 11.4 (not built; platforms
  already on a server keep their sites)
    FOS — farmOS (Drupal 11.3)

  Retired, no longer built (platforms already on a server keep their sites):
    DE3 DE2 DE1 — Drupal 11.3 to 11.1
    DX6 DX5 DX4 DX3 DX2 DX1 DX0 — Drupal 10.6 to 10.0
    CK2 EZC OFD OPG SOC — Commerce v.2, EzContent, OpenFed, Opigno LMS
    and Social, the Drupal 10 distributions

  Drupal 9
    DL9 — Drupal 9 prod/stage/dev

  Drupal 7
    DL7 — Drupal 7 prod/stage/dev
    CK1 — Commerce v.1
    UC7 — Ubercart

  Drupal 6
    DL6 — Pressflow (LTS) prod/stage/dev
    UC6 — Ubercart

Older cores need matching legacy PHP versions installed — on hosted
BOA ask your host if you need one enabled.

  Docs: https://docs.boa.io/using/sites-and-platforms/platforms


Fast cloning and migration
--------------------------

Super-fast per-table parallel database dumps are the default for the
safety copies a Migrate or a Delete takes for itself. The trade-off:
those archives keep no classic single-file DB dump, so a Restore
from one brings back the files and keeps the site's current
database. Every Backup task carries a classic dump and restores
both, and nightly backups still cover you.

  touch ~/static/control/MyClassic.info    opt out — classic dumps again,
  rm ~/static/control/MyQuick.info         once both are done
  touch ~/static/control/FastTrack.info    opt in — also skip the verify
                                           tasks run before clone/migrate

Verify-first is the default; to return to it later, delete
FastTrack.info.

  Docs: https://docs.boa.io/using/sites-and-platforms/faster-clone-migrate


Unlock your codebase for in-place upgrades
------------------------------------------

Nightly maintenance keeps your platform code owned by the backend
user — day-to-day edits still work via the shared group, but composer
and git upgrades need the owner's rights:

  touch ~/static/control/unlock.info    hand code ownership to your
                                        shell user (next nightly run)
  rm ~/static/control/unlock.info       restore the default protection
                                        (next nightly run)

Back up the codebase yourself first — the Backup task never includes
it. Run composer in the repository root, then WAIT until the PHP and
Nginx caches expire and the sites are proven working BEFORE you run
Verify on the platform: Verify hands ownership straight back, and a
broken platform then stays broken until the next nightly run returns
it to you. An empty skip.info in a platform root excludes just that
platform from the nightly ownership management.

  Docs: https://docs.boa.io/using/deploying-code/in-place-upgrades


When the task queue is stuck
----------------------------

  touch ~/static/control/clear-drush-cache.info

A broken platform build can pause queued tasks for a day or two; this
purges the backend build workspace and Drush caches so tasks flow
again, then removes itself.

  Docs: https://docs.boa.io/using/deploying-code/building-a-platform
  More first aid: https://docs.boa.io/cheat-sheets/when-somethings-wrong


Also available here
-------------------

  run-sftp-password-update.pid — rotate your SSH/SFTP password; the
      new one appears here as new-<account>.ftp-password.txt

  web-group-notes.txt — notes on your account's own web group (what
      it left as it is, and what clears it: "phase B waits until
      ..."), written by BOA and readable only by your main login;
      it appears once your host converts web groups on this server:
      your account's, or one whose files your sites use
      https://docs.boa.io/operating/security/per-instance-group

  run-php-fpm-reload.pid — graceful PHP-FPM reload, clears APCu
      (higher plans, or ask your host; once in 15 minutes: one made
      again sooner is removed with no reload)
      https://docs.boa.io/using/caching/php-opcache-and-apcu

  newrelic.info — your New Relic license key (pairs with a per-site
      INI opt-in)
      https://docs.boa.io/using/extra-services/new-relic

  compass.info — Ruby Gems (Sass/Compass) and NPM (Gulp/Bower)
      tooling for your shell
      https://docs.boa.io/using/deploying-code/dev-workflow

  ip/access.txt — allow or deny visitor IPs for your sites
  ip/user_admin.txt — lock login + admin pages to your IPs
  ai/policy.txt — your AI crawler policy
      https://docs.boa.io/using/protecting-your-site/access-control

  remote_backups/ — off-site backup credentials and config
      https://docs.boa.io/using/backups/mybackup-and-quota

Everything else, indexed: https://docs.boa.io/reference/control-files


A note on INI files
-------------------

Per-site settings (caching, cookies, module opt-outs and more) do not
live in this folder — on Drupal and Backdrop platforms they go in
boa_site_control.ini or boa_platform_control.ini inside your platform
tree (Grav and Textpattern sites have neither file):

  https://docs.boa.io/cheat-sheets/control-files


This README is refreshed automatically with every BOA release — edits
made here will be overwritten.
