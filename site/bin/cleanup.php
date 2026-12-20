<?php

/**
 * Cron job: removes expired login attempts and sessions from the private storage.
 *   AUTH_DB_PATH=/path/to/accounts.sqlite php bin/cleanup.php
 */

declare(strict_types=1);

if (PHP_SAPI !== 'cli') {
    http_response_code(404);
    exit;
}
require __DIR__ . '/../email-auth.php';

// Attempts live 10 minutes and sessions 1 hour (see vk-auth.php).
$dir = dirname(emailPrivateDir()) . '/sessions';
$removed = is_dir($dir) ? privateFilesGc($dir, '[as]_*.json', 3600 + 60, PHP_INT_MAX) : 0;
fwrite(STDOUT, "removed $removed expired file(s)\n");
