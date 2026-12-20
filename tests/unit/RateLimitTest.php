<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

final class RateLimitTest extends TestCase
{
    protected function setUp(): void
    {
        emailDb()->exec('DELETE FROM email_rates');
    }

    public function testAllowsUpToTheLimit(): void
    {
        $this->assertTrue(emailTakeRate('ip:203.0.113.1', 3));
        $this->assertTrue(emailTakeRate('ip:203.0.113.1', 3));
        $this->assertTrue(emailTakeRate('ip:203.0.113.1', 3));
        $this->assertFalse(emailTakeRate('ip:203.0.113.1', 3));
    }

    public function testKeysAreIndependent(): void
    {
        $this->assertTrue(emailTakeRate('a', 1));
        $this->assertFalse(emailTakeRate('a', 1));
        $this->assertTrue(emailTakeRate('b', 1));
    }

    public function testStoresHashedKeys(): void
    {
        emailTakeRate('email:client@example.ru', 5);
        $keys = emailDb()->query('SELECT key FROM email_rates')->fetchAll(PDO::FETCH_COLUMN);
        $this->assertSame([hash('sha256', 'email:client@example.ru')], $keys);
    }

    public function testFullTableRefusesNewKeysButKeepsCountingKnownOnes(): void
    {
        $db = emailDb();
        $insert = $db->prepare('INSERT INTO email_rates(key, count, expires_at) VALUES (?, 1, ?)');
        $db->exec('BEGIN');
        for ($i = 0; $i < 4095; $i++) {
            $insert->execute(['filler-' . $i, time() + 900]);
        }
        $db->exec('COMMIT');
        $this->assertTrue(emailTakeRate('known', 10), 'the 4096th key still fits');
        $this->assertFalse(emailTakeRate('new', 10), 'table is full');
        $this->assertTrue(emailTakeRate('known', 10), 'existing keys keep working');
    }

    public function testExpiredEntriesArePruned(): void
    {
        $db = emailDb();
        $db->prepare('INSERT INTO email_rates(key, count, expires_at) VALUES (?, 99, ?)')
            ->execute([hash('sha256', 'old'), time() - 1]);
        $this->assertTrue(emailTakeRate('old', 1));
    }
}
