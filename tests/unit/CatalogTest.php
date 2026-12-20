<?php

declare(strict_types=1);

use PHPUnit\Framework\TestCase;

final class CatalogTest extends TestCase
{
    public function testIdentityFromEmailSession(): void
    {
        $this->assertSame(['email', 'abc'], catalogIdentity(['account' => ['id' => 'abc']]));
    }

    public function testIdentityFromVkSession(): void
    {
        $this->assertSame(['vk', '12345'], catalogIdentity(['userId' => 12345]));
    }

    public function testNoIdentityForMissingOrMalformedSession(): void
    {
        $this->assertNull(catalogIdentity(null));
        $this->assertNull(catalogIdentity([]));
        $this->assertNull(catalogIdentity(['userId' => '0']));
        $this->assertNull(catalogIdentity(['userId' => '12a']));
        $this->assertNull(catalogIdentity(['account' => ['id' => 42]]));
    }

    public function testNobodyIsAdminByDefault(): void
    {
        $this->assertFalse(catalogIsAdmin(['account' => ['id' => 'someone']]));
        $this->assertFalse(catalogIsAdmin(null));
    }

    public function testCsrfTokenIsBoundToTheSession(): void
    {
        $a = catalogCsrf(str_repeat('a', 64));
        $this->assertMatchesRegularExpression('/^[0-9a-f]{64}$/', $a);
        $this->assertSame($a, catalogCsrf(str_repeat('a', 64)));
        $this->assertNotSame($a, catalogCsrf(str_repeat('b', 64)));
    }

    public function testPublicRowHidesAdminFields(): void
    {
        $row = [
            'id' => 1, 'name' => 'Шар', 'description' => 'd', 'price_cents' => 150050,
            'category' => 'Растения', 'image' => '/media/x.webp', 'published' => 1, 'version' => 3, 'updated_at' => 1,
        ];
        $public = catalogRow($row, false);
        $this->assertSame(1500.5, $public['price']);
        $this->assertArrayNotHasKey('published', $public);
        $this->assertArrayNotHasKey('version', $public);

        $admin = catalogRow($row, true);
        $this->assertTrue($admin['published']);
        $this->assertSame(3, $admin['version']);
    }

    public function testTextFieldIsTrimmed(): void
    {
        $_POST['name'] = "  Топиарий  \n";
        $this->assertSame('Топиарий', catalogText('name', 2, 80));
    }
}
