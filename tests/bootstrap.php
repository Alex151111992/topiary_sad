<?php

declare(strict_types=1);

// Unit tests load the site's function libraries directly, with data in a throwaway directory.
$data = sys_get_temp_dir() . '/topiary-unit-' . getmypid();
if (!is_dir($data)) {
    mkdir($data, 0700, true);
}
putenv('AUTH_DB_PATH=' . $data . '/accounts.sqlite');
$_SERVER['DOCUMENT_ROOT'] = dirname(__DIR__) . '/site';

require_once dirname(__DIR__) . '/site/email-auth.php';
require_once dirname(__DIR__) . '/site/catalog.php';

register_shutdown_function(static function () use ($data): void {
    foreach (
        new RecursiveIteratorIterator(
            new RecursiveDirectoryIterator($data, FilesystemIterator::SKIP_DOTS),
            RecursiveIteratorIterator::CHILD_FIRST
        ) as $item
    ) {
        $item->isDir() ? rmdir($item->getPathname()) : unlink($item->getPathname());
    }
    rmdir($data);
});
