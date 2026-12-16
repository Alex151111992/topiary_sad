import { readFileSync } from 'node:fs';

/**
 * Конфигурация читается только из окружения процесса.
 * Секреты передаются файлами: для ключа FOO читается файл из FOO_FILE
 * (его рендерит Vault Agent). Прямое значение FOO допускается для
 * несекретных параметров и для локальной разработки.
 * Значений по умолчанию для секретов нет: если секрета нет, процесс
 * не стартует, а не работает с «запасным» паролем.
 */
export function readSetting(name, { env = process.env, required = true, fallback } = {}) {
  const filePath = env[`${name}_FILE`];
  if (filePath) {
    const value = readFileSync(filePath, 'utf8').trim();
    if (!value && required) throw new Error(`Файл секрета ${name}_FILE пуст`);
    return value || fallback;
  }
  const value = env[name]?.trim();
  if (value) return value;
  if (fallback !== undefined) return fallback;
  if (required) throw new Error(`Не задан параметр ${name} (или ${name}_FILE)`);
  return undefined;
}

function readInt(name, fallback, env) {
  const raw = readSetting(name, { env, required: false, fallback: String(fallback) });
  const value = Number(raw);
  if (!Number.isSafeInteger(value) || value <= 0) throw new Error(`${name} должен быть положительным целым`);
  return value;
}

export function loadRedisConfig(env = process.env) {
  return {
    host: readSetting('REDIS_HOST', { env, fallback: 'redis' }),
    port: readInt('REDIS_PORT', 6379, env),
    username: readSetting('REDIS_USERNAME', { env, fallback: 'topiary' }),
    password: readSetting('REDIS_PASSWORD', { env }),
  };
}

export function loadDatabaseConfig(env = process.env) {
  return {
    host: readSetting('PGHOST', { env, fallback: 'postgres' }),
    port: readInt('PGPORT', 5432, env),
    database: readSetting('PGDATABASE', { env, fallback: 'topiary' }),
    user: readSetting('PGUSER', { env, fallback: 'topiary_app' }),
    password: readSetting('PGPASSWORD', { env }),
    max: readInt('PGPOOL_MAX', 10, env),
    connectionTimeoutMillis: 5000,
    idleTimeoutMillis: 30000,
    statement_timeout: 10000,
    application_name: readSetting('SERVICE_NAME', { env, fallback: 'topiary' }),
  };
}

export function loadWebConfig(env = process.env) {
  const clientId = readSetting('VK_CLIENT_ID', { env, required: false });
  const redirectUri = readSetting('VK_REDIRECT_URI', { env, required: false });
  const publicOrigin = readSetting('PUBLIC_ORIGIN', { env });
  const origin = new URL(publicOrigin);
  if (origin.origin !== publicOrigin) throw new Error('PUBLIC_ORIGIN должен быть вида https://example.ru без пути');
  return {
    port: readInt('PORT', 3000, env),
    publicOrigin,
    vk: { clientId, redirectUri },
    trustProxy: readSetting('TRUST_PROXY', { env, required: false, fallback: 'false' }) === 'true',
  };
}

export function loadTelegramConfig(env = process.env) {
  return {
    apiUrl: readSetting('TELEGRAM_API_URL', { env, required: false, fallback: 'https://api.telegram.org' }),
    botToken: readSetting('TELEGRAM_BOT_TOKEN', { env }),
    chatId: readSetting('TELEGRAM_CHAT_ID', { env }),
  };
}
