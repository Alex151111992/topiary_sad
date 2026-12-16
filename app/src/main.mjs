import { Queue } from 'bullmq';
import { loadDatabaseConfig, loadRedisConfig, loadWebConfig } from './config.mjs';
import { createLeadService, LEADS_QUEUE } from './leads.mjs';
import { createLogger, createPool, createRedis, onShutdown } from './runtime.mjs';
import { createSiteServer } from './server.mjs';
import { createRedisStore } from './stores.mjs';

const log = createLogger('app');
const web = loadWebConfig();
const redisConfig = loadRedisConfig();

const redis = createRedis(redisConfig, { name: 'topiary-app' });
redis.on('error', error => log('error', 'redis_error', { error: error.message }));
const queueConnection = createRedis(redisConfig, { name: 'topiary-app-queue', forQueue: true });
queueConnection.on('error', error => log('error', 'redis_queue_error', { error: error.message }));
const pool = createPool(loadDatabaseConfig(), log);
const queue = new Queue(LEADS_QUEUE, { connection: queueConnection });

const server = createSiteServer(web, {
  store: createRedisStore(redis),
  leads: createLeadService({ db: pool, queue, log }),
  health: async () => {
    await redis.ping();
    await pool.query('SELECT 1');
  },
  log,
});

server.listen(web.port, '0.0.0.0', () => {
  log('info', 'listening', { port: web.port, vk: Boolean(web.vk.clientId) });
});

onShutdown(log, async () => {
  await new Promise(resolve => server.close(resolve));
  await queue.close();
  await Promise.allSettled([pool.end(), redis.quit(), queueConnection.quit()]);
});
