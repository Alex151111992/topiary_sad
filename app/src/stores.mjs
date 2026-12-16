/**
 * Хранилище коротких записей (попытки входа, сессии) и счётчиков rate limit.
 *
 * Интерфейс:
 *   put(kind, id, value, ttlSeconds)
 *   get(kind, id)            -> value | null
 *   take(kind, id)           -> value | null  (атомарно прочитать и удалить)
 *   delete(kind, id)
 *   hit(bucket, ttlSeconds)  -> число обращений в текущем окне
 *
 * В проде используется Redis: записи живут ровно TTL, переживают рестарт
 * приложения и общие для нескольких реплик. Память процесса — только для тестов.
 */

const PREFIX = 'topiary';

export function createRedisStore(redis) {
  const key = (kind, id) => `${PREFIX}:${kind}:${id}`;
  return {
    async put(kind, id, value, ttlSeconds) {
      await redis.set(key(kind, id), JSON.stringify(value), 'EX', ttlSeconds);
    },
    async get(kind, id) {
      if (!id) return null;
      const raw = await redis.get(key(kind, id));
      return raw ? JSON.parse(raw) : null;
    },
    async take(kind, id) {
      if (!id) return null;
      // GETDEL атомарен: повторный или одновременный callback не получит попытку второй раз.
      const raw = await redis.getdel(key(kind, id));
      return raw ? JSON.parse(raw) : null;
    },
    async delete(kind, id) {
      if (id) await redis.del(key(kind, id));
    },
    async hit(bucket, ttlSeconds) {
      const k = `${PREFIX}:rl:${bucket}`;
      const [[, count]] = await redis.multi().incr(k).expire(k, ttlSeconds, 'NX').exec();
      return count;
    },
  };
}

export function createMemoryStore({ now = Date.now } = {}) {
  const items = new Map();
  const key = (kind, id) => `${kind}:${id}`;
  const alive = entry => entry && entry.expiresAt > now();

  return {
    async put(kind, id, value, ttlSeconds) {
      items.set(key(kind, id), { value, expiresAt: now() + ttlSeconds * 1000 });
    },
    async get(kind, id) {
      const entry = items.get(key(kind, id));
      return alive(entry) ? entry.value : null;
    },
    async take(kind, id) {
      const k = key(kind, id);
      const entry = items.get(k);
      items.delete(k);
      return alive(entry) ? entry.value : null;
    },
    async delete(kind, id) {
      items.delete(key(kind, id));
    },
    async hit(bucket, ttlSeconds) {
      const k = key('rl', bucket);
      const entry = items.get(k);
      if (!alive(entry)) {
        items.set(k, { value: 1, expiresAt: now() + ttlSeconds * 1000 });
        return 1;
      }
      entry.value += 1;
      return entry.value;
    },
  };
}
