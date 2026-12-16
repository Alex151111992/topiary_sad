/**
 * Интеграционные проверки на настоящих Postgres и Redis.
 * Запускаются в CI (service-контейнеры) и локально:
 *   PGHOST=... PGPORT=... PGPASSWORD=<app> PGADMIN_PASSWORD=<admin> \
 *   REDIS_HOST=... REDIS_PORT=... REDIS_PASSWORD=... npm run test:integration
 * Redis должен быть запущен с тем же ACL, что и в проде (deploy/redis/users.acl.ctmpl).
 */
import assert from 'node:assert/strict';
import test from 'node:test';
import { Queue, QueueEvents, Worker } from 'bullmq';
import pg from 'pg';
import { loadDatabaseConfig, loadRedisConfig, readSetting } from '../../src/config.mjs';
import { createLeadService, LEADS_QUEUE, SWEEP_JOB } from '../../src/leads.mjs';
import { migrate } from '../../src/migrate.mjs';
import { createLeadProcessor } from '../../src/notifier.mjs';
import { createRedis } from '../../src/runtime.mjs';
import { createSiteServer } from '../../src/server.mjs';
import { createRedisStore } from '../../src/stores.mjs';

const dbConfig = loadDatabaseConfig();
const redisConfig = loadRedisConfig();
const adminConfig = { ...dbConfig, user: readSetting('PGADMIN_USER', { fallback: 'postgres' }), password: readSetting('PGADMIN_PASSWORD') };
const queueName = `${LEADS_QUEUE}-it-${process.pid}`;

async function withAdmin(fn) {
  const client = new pg.Client(adminConfig);
  await client.connect();
  try { return await fn(client); } finally { await client.end(); }
}

test('миграции идемпотентны и выдают роли приложения минимальные права', async () => {
  await withAdmin(client => migrate(client, { appRole: dbConfig.user, appPassword: dbConfig.password }));
  await withAdmin(client => migrate(client, { appRole: dbConfig.user, appPassword: dbConfig.password }));

  const app = new pg.Pool(dbConfig);
  try {
    const { rows } = await app.query("INSERT INTO leads (name, phone) VALUES ('Тест', '+79200000000') RETURNING id");
    await app.query('UPDATE leads SET notified_at = now() WHERE id = $1', [rows[0].id]);
    await assert.rejects(app.query('DELETE FROM leads'), /permission denied/);
    await assert.rejects(app.query('SELECT * FROM schema_migrations'), /permission denied/);
    await assert.rejects(app.query('CREATE TABLE evil (id int)'), /permission denied/);
    await assert.rejects(app.query('DROP TABLE leads'), /must be owner/);
    await assert.rejects(app.query("INSERT INTO leads (name, phone) VALUES ('', '1')"), /check constraint/);
  } finally {
    await app.end();
  }
});

test('хранилище сессий в Redis: TTL, атомарный take, счётчики, ACL', async () => {
  const redis = createRedis(redisConfig, { name: 'it-store' });
  try {
    const store = createRedisStore(redis);
    await store.put('attempt', 'a1', { state: 's' }, 60);
    assert.ok((await redis.ttl('topiary:attempt:a1')) > 50);
    const [first, second] = await Promise.all([store.take('attempt', 'a1'), store.take('attempt', 'a1')]);
    assert.deepEqual([first, second].filter(Boolean), [{ state: 's' }]);
    assert.equal(await store.hit('it-bucket', 60), 1);
    assert.equal(await store.hit('it-bucket', 60), 2);
    // ACL: ключи вне префиксов и опасные команды недоступны.
    await assert.rejects(redis.set('other:key', '1'), /NOPERM/);
    await assert.rejects(redis.flushall(), /NOPERM/);
    await assert.rejects(redis.config('GET', 'requirepass'), /NOPERM/);
  } finally {
    await redis.quit();
  }
});

test('сквозной путь: форма -> Postgres -> BullMQ -> воркер -> Telegram', async t => {
  const pool = new pg.Pool(dbConfig);
  const queueConnection = createRedis(redisConfig, { name: 'it-queue', forQueue: true });
  const workerConnection = createRedis(redisConfig, { name: 'it-worker', forQueue: true });
  const storeConnection = createRedis(redisConfig, { name: 'it-app' });
  const queue = new Queue(queueName, { connection: queueConnection });
  const eventsConnection = createRedis(redisConfig, { name: 'it-events', forQueue: true });
  const events = new QueueEvents(queueName, { connection: eventsConnection });
  const sent = [];
  const worker = new Worker(queueName, createLeadProcessor({
    db: pool, queue,
    telegram: { apiUrl: 'https://api.telegram.test', botToken: '1:x', chatId: '-1' },
    fetchImpl: async (url, options) => { sent.push(JSON.parse(options.body).text); return new Response('{}'); },
  }), { connection: workerConnection });

  const server = createSiteServer({ publicOrigin: 'https://shop.example.test' }, {
    store: createRedisStore(storeConnection),
    leads: createLeadService({ db: pool, queue }),
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));

  t.after(async () => {
    server.close();
    await worker.close();
    await events.close();
    await queue.obliterate({ force: true });
    await queue.close();
    await pool.end();
    await Promise.allSettled([queueConnection.quit(), workerConnection.quit(), storeConnection.quit(), eventsConnection.quit()]);
  });
  await events.waitUntilReady();

  const completed = new Promise(resolve => events.on('completed', ({ jobId, returnvalue }) => resolve({ jobId, returnvalue })));
  const response = await fetch(`http://127.0.0.1:${server.address().port}/api/leads`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Origin: 'https://shop.example.test' },
    body: JSON.stringify({ name: 'Интеграция', phone: '+7 920 111 22 33', message: 'Шар 70 см' }),
  });
  assert.equal(response.status, 202);
  const done = await completed;
  assert.match(done.jobId, /^lead-\d+$/);
  assert.equal(done.returnvalue, 'notified');
  assert.match(sent[0], /Интеграция/);

  const leadId = done.jobId.slice('lead-'.length);
  const { rows } = await pool.query('SELECT notified_at FROM leads WHERE id = $1', [leadId]);
  assert.ok(rows[0].notified_at);

  // Заявка, которая не попала в очередь, подбирается задачей sweep.
  const lost = await withAdmin(client => client.query(
    "INSERT INTO leads (name, phone, created_at) VALUES ('Потерянная', '+79201112233', now() - interval '10 minutes') RETURNING id"));
  const lostId = String(lost.rows[0].id);
  const recovered = new Promise(resolve => events.on('completed', ({ jobId }) => { if (jobId === `lead-${lostId}`) resolve(); }));
  await queue.add(SWEEP_JOB, {});
  await recovered;
  assert.ok(sent.some(text => text.includes('Потерянная')));
});
