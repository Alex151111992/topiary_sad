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

    public function testFullTableEvictsOldestInsteadOfLockingEveryoneOut(): void
    {
        $db = emailDb();
        $insert = $db->prepare('INSERT INTO email_rates(key, count, expires_at) VALUES (?, 1, ?)');
        $db->exec('BEGIN');
        for ($i = 0; $i < RATE_MAX_ROWS; $i++) {
            // filler-0 expires first
            $insert->execute(['filler-' . $i, time() + 100 + $i]);
        }
        $db->exec('COMMIT');
        $this->assertTrue(emailTakeRate('newcomer', 10), 'a new key is still accepted');
        $this->assertSame(RATE_MAX_ROWS, (int)$db->query('SELECT COUNT(*) FROM email_rates')->fetchColumn());
        $this->assertFalse(
            (bool)$db->query("SELECT 1 FROM email_rates WHERE key = 'filler-0'")->fetchColumn(),
            'the entry closest to expiry was evicted'
        );
    }

    public function testCustomWindowSetsExpiry(): void
    {
        emailTakeRate('hourly', 5, 3600);
        $expires = (int)emailDb()->query('SELECT expires_at FROM email_rates')->fetchColumn();
        $this->assertEqualsWithDelta(time() + 3600, $expires, 2);
    }

    public function testExpiredEntriesArePruned(): void
    {
        $db = emailDb();
        $db->prepare('INSERT INTO email_rates(key, count, expires_at) VALUES (?, 99, ?)')
            ->execute([hash('sha256', 'old'), time() - 1]);
        $this->assertTrue(emailTakeRate('old', 1));
    }
}
