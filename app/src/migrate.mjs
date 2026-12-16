import { readdir, readFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
import pg from 'pg';
import { loadDatabaseConfig, readSetting } from './config.mjs';
import { createLogger } from './runtime.mjs';

const MIGRATIONS_DIR = new URL('../migrations/', import.meta.url);
const LOCK_ID = 7_351_552; // произвольная константа для pg_advisory_lock

/**
 * Применяет SQL-миграции и синхронизирует роль приложения.
 * Запускается одноразовым контейнером `migrate` перед стартом app/worker.
 * Работает под администратором БД; app и worker ходят под ограниченной ролью.
 */
export async function migrate(client, { appRole, appPassword, log = () => {} }) {
  await client.query('SELECT pg_advisory_lock($1)', [LOCK_ID]);
  try {
    await client.query(`CREATE TABLE IF NOT EXISTS schema_migrations (
      name text PRIMARY KEY, applied_at timestamptz NOT NULL DEFAULT now())`);
    const { rows } = await client.query('SELECT name FROM schema_migrations');
    const applied = new Set(rows.map(row => row.name));
    const files = (await readdir(MIGRATIONS_DIR)).filter(file => /^\d{3}_[a-z0-9_]+\.sql$/.test(file)).sort();

    for (const file of files) {
      if (applied.has(file)) continue;
      const sql = await readFile(new URL(file, MIGRATIONS_DIR), 'utf8');
      await client.query('BEGIN');
      try {
        await client.query(sql);
        await client.query('INSERT INTO schema_migrations (name) VALUES ($1)', [file]);
        await client.query('COMMIT');
        log('info', 'migration_applied', { file });
      } catch (error) {
        await client.query('ROLLBACK');
        throw new Error(`Миграция ${file} не применена: ${error.message}`, { cause: error });
      }
    }

    // Роль приложения и её пароль из Vault. Повторный запуск обновляет пароль —
    // так проходит ротация: новый пароль в Vault -> деплой -> migrate -> рестарт app/worker.
    const role = client.escapeIdentifier(appRole);
    const password = client.escapeLiteral(appPassword);
    const { rowCount } = await client.query('SELECT 1 FROM pg_roles WHERE rolname = $1', [appRole]);
    await client.query(`${rowCount ? 'ALTER' : 'CREATE'} ROLE ${role} LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE PASSWORD ${password}`);
    await client.query(`GRANT CONNECT ON DATABASE ${client.escapeIdentifier(client.database)} TO ${role}`);
    await client.query(`GRANT USAGE ON SCHEMA public TO ${role}`);
    await client.query(`GRANT SELECT, INSERT, UPDATE ON leads TO ${role}`);
    await client.query(`REVOKE ALL ON schema_migrations FROM ${role}`);
    log('info', 'migrations_done', { total: files.length });
  } finally {
    await client.query('SELECT pg_advisory_unlock($1)', [LOCK_ID]);
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const log = createLogger('migrate');
  const base = loadDatabaseConfig();
  const client = new pg.Client({
    ...base,
    user: readSetting('PGADMIN_USER', { fallback: 'postgres' }),
    password: readSetting('PGADMIN_PASSWORD'),
  });
  try {
    await client.connect();
    await migrate(client, { appRole: base.user, appPassword: base.password, log });
    await client.end();
  } catch (error) {
    log('error', 'migrate_failed', { error: error.message });
    process.exitCode = 1;
    await client.end().catch(() => {});
  }
}
