<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

final class PasswordPolicyTest extends TestCase
{
    public function testRejectsShortPasswords(): void
    {
        $this->assertFalse(emailPasswordValid(str_repeat('a', 14)));
        $this->assertTrue(emailPasswordValid(str_repeat('a', 15)));
    }

    public function testCountsCharactersNotBytes(): void
    {
        // 15 Cyrillic letters are 30 bytes but still 15 characters.
        $this->assertTrue(emailPasswordValid(str_repeat('ж', 15)));
        $this->assertFalse(emailPasswordValid(str_repeat('ж', 14)));
    }

    public function testRejectsTooLongPasswords(): void
    {
        $this->assertTrue(emailPasswordValid(str_repeat('a', 128)));
        $this->assertFalse(emailPasswordValid(str_repeat('a', 129)));
        $this->assertFalse(emailPasswordValid(str_repeat('ж', 300)), 'over 512 bytes');
    }

    public function testRejectsNonStrings(): void
    {
        $this->assertFalse(emailPasswordValid(null));
        $this->assertFalse(emailPasswordValid(123456789012345));
        $this->assertFalse(emailPasswordValid(['correct horse battery']));
    }
}
