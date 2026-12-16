import { writeFile } from 'node:fs/promises';
import { Queue, Worker } from 'bullmq';
import { loadDatabaseConfig, loadRedisConfig, loadTelegramConfig } from './config.mjs';
import { LEADS_QUEUE, SWEEP_JOB } from './leads.mjs';
import { createLeadProcessor } from './notifier.mjs';
import { createLogger, createPool, createRedis, onShutdown } from './runtime.mjs';

const log = createLogger('worker');
const redisConfig = loadRedisConfig();
const pool = createPool(loadDatabaseConfig(), log);
const telegram = loadTelegramConfig();

const queueConnection = createRedis(redisConfig, { name: 'topiary-worker-queue', forQueue: true });
const workerConnection = createRedis(redisConfig, { name: 'topiary-worker', forQueue: true });
for (const connection of [queueConnection, workerConnection]) {
  connection.on('error', error => log('error', 'redis_error', { error: error.message }));
}

const queue = new Queue(LEADS_QUEUE, { connection: queueConnection });
await queue.upsertJobScheduler('sweep-unnotified-leads', { every: 5 * 60 * 1000 }, { name: SWEEP_JOB });

const worker = new Worker(LEADS_QUEUE, createLeadProcessor({ db: pool, queue, telegram, log }), {
  connection: workerConnection,
  concurrency: 2,
  // Telegram ограничивает частоту сообщений в один чат.
  limiter: { max: 1, duration: 1000 },
});

worker.on('failed', (job, error) => {
  log('warn', 'job_failed', { job: job?.name, jobId: job?.id, attempts: job?.attemptsMade, error: error.message });
});
worker.on('error', error => log('error', 'worker_error', { error: error.message }));
worker.on('ready', () => log('info', 'worker_ready', { queue: LEADS_QUEUE }));

// Docker healthcheck смотрит на свежесть этого файла (см. compose.yaml).
const HEARTBEAT = process.env.WORKER_HEARTBEAT_FILE ?? '/tmp/worker-heartbeat';
const heartbeat = setInterval(() => {
  if (worker.isRunning() && workerConnection.status === 'ready') {
    writeFile(HEARTBEAT, String(Date.now())).catch(() => {});
  }
}, 15000);

onShutdown(log, async () => {
  clearInterval(heartbeat);
  await worker.close();
  await queue.close();
  await Promise.allSettled([pool.end(), queueConnection.quit(), workerConnection.quit()]);
});
