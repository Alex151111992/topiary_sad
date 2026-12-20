<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

final class PrivateDataPathTest extends TestCase
{
    private string|false $saved;

    protected function setUp(): void
    {
        $this->saved = getenv('AUTH_DB_PATH');
    }

    protected function tearDown(): void
    {
        putenv('AUTH_DB_PATH=' . $this->saved);
    }

    public function testRejectsRelativePath(): void
    {
        putenv('AUTH_DB_PATH=data/accounts.sqlite');
        $this->expectException(RuntimeException::class);
        emailPrivateDir();
    }

    public function testRejectsPathInsideTheSite(): void
    {
        putenv('AUTH_DB_PATH=' . dirname(__DIR__, 2) . '/site/accounts.sqlite');
        $this->expectExceptionMessage('outside website sources');
        emailPrivateDir();
    }

    public function testAcceptsPathOutsideTheSite(): void
    {
        $this->assertStringEndsWith('accounts.sqlite', emailPrivateDir());
    }
}
