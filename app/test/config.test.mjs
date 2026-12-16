import assert from 'node:assert/strict';
import { mkdtempSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { loadDatabaseConfig, loadWebConfig, readSetting } from '../src/config.mjs';

test('секрет читается из файла *_FILE и имеет приоритет над переменной', () => {
  const dir = mkdtempSync(join(tmpdir(), 'cfg-'));
  const file = join(dir, 'pg');
  writeFileSync(file, 's3cret\n');
  assert.equal(readSetting('PGPASSWORD', { env: { PGPASSWORD_FILE: file, PGPASSWORD: 'other' } }), 's3cret');
  assert.equal(loadDatabaseConfig({ PGPASSWORD_FILE: file }).password, 's3cret');
});

test('отсутствующий секрет останавливает запуск, запасных значений нет', () => {
  assert.throws(() => loadDatabaseConfig({}), /PGPASSWORD/);
  const dir = mkdtempSync(join(tmpdir(), 'cfg-'));
  writeFileSync(join(dir, 'empty'), '\n');
  assert.throws(() => readSetting('X', { env: { X_FILE: join(dir, 'empty') } }), /пуст/);
});

test('PUBLIC_ORIGIN обязателен и без пути', () => {
  assert.throws(() => loadWebConfig({}), /PUBLIC_ORIGIN/);
  assert.throws(() => loadWebConfig({ PUBLIC_ORIGIN: 'https://topiary.test/shop' }), /PUBLIC_ORIGIN/);
  const web = loadWebConfig({ PUBLIC_ORIGIN: 'https://topiary.test', TRUST_PROXY: 'true' });
  assert.equal(web.trustProxy, true);
  assert.equal(web.vk.clientId, undefined);
});
