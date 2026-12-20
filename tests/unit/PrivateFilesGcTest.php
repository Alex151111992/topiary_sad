<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

final class PrivateFilesGcTest extends TestCase
{
    private string $dir;

    protected function setUp(): void
    {
        $this->dir = sys_get_temp_dir() . '/topiary-gc-' . bin2hex(random_bytes(4));
        mkdir($this->dir);
    }

    protected function tearDown(): void
    {
        array_map('unlink', glob($this->dir . '/*') ?: []);
        rmdir($this->dir);
    }

    public function testRemovesOnlyExpiredMatchingFiles(): void
    {
        foreach (['a_old.json', 's_old.json', 'a_new.json', 'keep_old.txt'] as $name) {
            touch($this->dir . '/' . $name);
        }
        $old = time() - 7200;
        touch($this->dir . '/a_old.json', $old);
        touch($this->dir . '/s_old.json', $old);
        touch($this->dir . '/keep_old.txt', $old);

        $this->assertSame(2, privateFilesGc($this->dir, '[as]_*.json', 3660));
        $left = array_map('basename', glob($this->dir . '/*'));
        sort($left);
        $this->assertSame(['a_new.json', 'keep_old.txt'], $left);
    }

    public function testRespectsTheLimit(): void
    {
        for ($i = 0; $i < 5; $i++) {
            touch($this->dir . "/a_$i.json", time() - 7200);
        }
        $this->assertSame(3, privateFilesGc($this->dir, 'a_*.json', 60, 3));
        $this->assertCount(2, glob($this->dir . '/*'));
    }
}
