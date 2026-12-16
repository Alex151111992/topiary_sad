import { Redis } from 'ioredis';
import pg from 'pg';

/** Структурированный лог в stdout (JSON-строки). Персональные данные сюда не передаются. */
export function createLogger(service) {
  return (level, event, fields = {}) => {
    const line = JSON.stringify({ time: new Date().toISOString(), level, service, event, ...fields });
    (level === 'error' || level === 'warn' ? process.stderr : process.stdout).write(`${line}\n`);
  };
}

export function createRedis(redisConfig, { name, forQueue = false } = {}) {
  return new Redis({
    ...redisConfig,
    connectionName: name,
    // BullMQ требует maxRetriesPerRequest: null для блокирующих соединений воркера.
    // Обычным запросам — короткий таймаут, чтобы HTTP-обработчик не зависал при недоступном Redis.
    maxRetriesPerRequest: forQueue ? null : 1,
    ...(forQueue ? {} : { commandTimeout: 2000 }),
    retryStrategy: times => Math.min(times * 500, 5000),
  });
}

export function createPool(databaseConfig, log) {
  const pool = new pg.Pool(databaseConfig);
  pool.on('error', error => log('error', 'pg_pool_error', { error: error.message }));
  return pool;
}

/** Корректное завершение по SIGTERM/SIGINT (docker stop) с ограничением по времени. */
export function onShutdown(log, close) {
  let stopping = false;
  const stop = async signal => {
    if (stopping) return;
    stopping = true;
    log('info', 'shutdown', { signal });
    const timer = setTimeout(() => process.exit(1), 20000).unref();
    try {
      await close();
      clearTimeout(timer);
      process.exit(0);
    } catch (error) {
      log('error', 'shutdown_failed', { error: error.message });
      process.exit(1);
    }
  };
  process.on('SIGTERM', stop);
  process.on('SIGINT', stop);
}
