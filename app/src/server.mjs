import { createHash, randomBytes } from 'node:crypto';
import { createServer } from 'node:http';
import { validateLead } from './leads.mjs';

const VK_ORIGIN = 'https://id.vk.ru';
const CALLBACK_PATH = '/api/auth/vk/callback';
const ATTEMPT_SECONDS = 600;
const SESSION_SECONDS = 3600;
const MAX_BODY_BYTES = 8 * 1024;
const LIMITS = {
  vkStart: { max: 30, window: 600 },
  leads: { max: 5, window: 600 },
};

export function readVkConfig(clientId, redirectUri) {
  if (!clientId && !redirectUri) return null;
  if (!/^[1-9]\d*$/.test(clientId ?? '') || !redirectUri) {
    throw new Error('Укажите VK_CLIENT_ID и VK_REDIRECT_URI.');
  }

  const callback = new URL(redirectUri);
  const loopback = ['127.0.0.1', 'localhost', '[::1]'].includes(callback.hostname);
  const validScheme = callback.protocol === 'https:' || (callback.protocol === 'http:' && loopback);
  if (!validScheme || callback.pathname !== CALLBACK_PATH || callback.username || callback.password || /[?#]/.test(redirectUri)) {
    throw new Error(`VK_REDIRECT_URI должен вести на ${CALLBACK_PATH} по HTTPS. HTTP допустим только для локального адреса.`);
  }
  return { clientId, redirectUri, secure: callback.protocol === 'https:' };
}

function randomId() {
  return randomBytes(32).toString('base64url');
}

function readCookie(request, name) {
  const entry = request.headers.cookie?.split(';').map(cookie => cookie.trim())
    .find(cookie => cookie.startsWith(`${name}=`));
  const value = entry?.slice(name.length + 1);
  return value && /^[A-Za-z0-9_-]{43}$/.test(value) ? value : undefined;
}

function writeCookie(response, name, id, seconds, secure) {
  response.setHeader('Set-Cookie', `${name}=${id}; Path=/; Max-Age=${seconds}; HttpOnly; SameSite=Lax${secure ? '; Secure' : ''}`);
}

function redirect(response, location) {
  response.writeHead(303, { Location: location }).end();
}

function json(response, status, body, headers = {}) {
  response.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', ...headers }).end(JSON.stringify(body));
}

function singleParam(params, key) {
  const values = params.getAll(key);
  return values.length === 1 ? values[0] : null;
}

class BodyError extends Error {
  constructor(status) {
    super(`body ${status}`);
    this.status = status;
  }
}

async function readJsonBody(request) {
  const type = request.headers['content-type'] ?? '';
  if (!/^application\/json(\s*;|$)/i.test(type)) throw new BodyError(415);
  const declared = Number(request.headers['content-length'] ?? 0);
  if (declared > MAX_BODY_BYTES) throw new BodyError(413);

  const chunks = [];
  let size = 0;
  for await (const chunk of request) {
    size += chunk.length;
    if (size > MAX_BODY_BYTES) throw new BodyError(413);
    chunks.push(chunk);
  }
  try {
    return JSON.parse(Buffer.concat(chunks).toString('utf8'));
  } catch {
    throw new BodyError(400);
  }
}

/**
 * HTTP API сайта. Статику отдаёт Caddy, сюда проксируются только /api/* и проверки здоровья.
 *
 * deps:
 *   store  — хранилище попыток/сессий/счётчиков (Redis в проде, память в тестах)
 *   leads  — сервис заявок ({ create(lead) }), может отсутствовать
 *   health — async-проверка зависимостей для /readyz
 */
export function createSiteServer(config = {}, deps = {}) {
  const { fetchVk = fetch, store, leads, health = async () => {}, log = () => {} } = deps;
  if (!store) throw new Error('createSiteServer: не передано хранилище store');

  const vk = readVkConfig(config.vk?.clientId, config.vk?.redirectUri);
  const publicOrigin = config.publicOrigin;
  const trustProxy = Boolean(config.trustProxy);
  const prefix = vk?.secure ? '__Host-' : '';
  const attemptCookie = `${prefix}topiary_vk_attempt`;
  const sessionCookie = `${prefix}topiary_session`;

  function clientIp(request) {
    if (trustProxy) {
      const forwarded = request.headers['x-forwarded-for']?.split(',')[0]?.trim();
      if (forwarded) return forwarded;
    }
    return request.socket?.remoteAddress ?? 'unknown';
  }

  async function limited(name, request) {
    const { max, window } = LIMITS[name];
    const bucket = `${name}:${createHash('sha256').update(clientIp(request)).digest('base64url').slice(0, 22)}`;
    return (await store.hit(bucket, window)) > max;
  }

  async function startVk(request, response) {
    if (!vk) return redirect(response, '/?login=unconfigured#login');
    if (await limited('vkStart', request)) return redirect(response, '/?login=error#login');

    await store.delete('attempt', readCookie(request, attemptCookie));

    const attemptId = randomId();
    const state = randomId();
    const verifier = randomId();
    await store.put('attempt', attemptId, { state, verifier }, ATTEMPT_SECONDS);
    writeCookie(response, attemptCookie, attemptId, ATTEMPT_SECONDS, vk.secure);

    const authorize = new URL('/authorize', VK_ORIGIN);
    authorize.search = new URLSearchParams({
      response_type: 'code',
      client_id: vk.clientId,
      redirect_uri: vk.redirectUri,
      state,
      code_challenge: createHash('sha256').update(verifier).digest('base64url'),
      code_challenge_method: 's256',
    });
    redirect(response, authorize.href);
  }

  async function finishVk(request, response, params) {
    const failed = '/?login=error#login';
    if (!vk) return redirect(response, '/?login=unconfigured#login');

    const attemptId = readCookie(request, attemptCookie);
    const attempt = await store.get('attempt', attemptId);
    if (!attempt || singleParam(params, 'state') !== attempt.state) return redirect(response, failed);
    // Попытка одноразовая: забираем атомарно, второй callback её уже не найдёт.
    if (!(await store.take('attempt', attemptId))) return redirect(response, failed);

    if (params.has('error')) {
      const cancelled = singleParam(params, 'error') === 'access_denied' && !params.has('code');
      return redirect(response, cancelled ? '/?login=cancelled#login' : failed);
    }

    const code = singleParam(params, 'code');
    const deviceId = singleParam(params, 'device_id');
    if (!code || code.length > 4096 || !deviceId || deviceId.length > 512) return redirect(response, failed);

    try {
      const exchangeUrl = new URL('/oauth2/auth', VK_ORIGIN);
      exchangeUrl.search = new URLSearchParams({
        grant_type: 'authorization_code',
        redirect_uri: vk.redirectUri,
        client_id: vk.clientId,
        code_verifier: attempt.verifier,
        state: attempt.state,
        device_id: deviceId,
      });
      const exchange = await fetchVk(exchangeUrl, {
        method: 'POST',
        body: new URLSearchParams({ code }),
        redirect: 'error',
        signal: AbortSignal.timeout(8000),
      });
      if (!exchange.ok) return redirect(response, failed);

      const token = await exchange.json();
      if (!token || token.error || token.state !== attempt.state ||
          typeof token.access_token !== 'string' || !token.access_token.trim() ||
          !Number.isSafeInteger(token.user_id) || token.user_id <= 0) {
        return redirect(response, failed);
      }

      await store.delete('session', readCookie(request, sessionCookie));
      const sessionId = randomId();
      await store.put('session', sessionId, { userId: token.user_id }, SESSION_SECONDS);
      writeCookie(response, sessionCookie, sessionId, SESSION_SECONDS, vk.secure);
      return redirect(response, '/#login');
    } catch (error) {
      log('warn', 'vk_exchange_failed', { error: error.name });
      return redirect(response, failed);
    }
  }

  async function createLead(request, response) {
    if (!leads) return response.writeHead(404).end();
    // Защита от CSRF: форма отправляется только со страницы нашего сайта.
    if (!publicOrigin || request.headers.origin !== publicOrigin) return json(response, 403, { error: 'origin' });
    if (await limited('leads', request)) return json(response, 429, { error: 'rate_limited' }, { 'Retry-After': String(LIMITS.leads.window) });

    let body;
    try {
      body = await readJsonBody(request);
    } catch (error) {
      if (error instanceof BodyError) return json(response, error.status, { error: 'body' });
      throw error;
    }

    const { lead, errors } = validateLead(body);
    if (errors) return json(response, 400, { error: 'validation', fields: errors });

    try {
      const id = await leads.create(lead);
      log('info', 'lead_created', { leadId: String(id) });
      return json(response, 202, { ok: true });
    } catch (error) {
      log('error', 'lead_create_failed', { error: error.message });
      return json(response, 503, { error: 'unavailable' });
    }
  }

  const routes = new Map([
    ['GET /healthz', (request, response) => json(response, 200, { status: 'ok' })],
    ['GET /readyz', async (request, response) => {
      try {
        await health();
        return json(response, 200, { status: 'ready' });
      } catch (error) {
        log('warn', 'readiness_failed', { error: error.message });
        return json(response, 503, { status: 'unavailable' });
      }
    }],
    ['GET /api/auth/session', async (request, response) => {
      const session = await store.get('session', readCookie(request, sessionCookie));
      return json(response, 200, { authenticated: Boolean(session), providers: vk ? ['vk'] : [] });
    }],
    ['GET /api/auth/vk/start', startVk],
    [`GET ${CALLBACK_PATH}`, (request, response, url) => finishVk(request, response, url.searchParams)],
    ['POST /api/leads', createLead],
  ]);
  const knownPaths = new Set([...routes.keys()].map(route => route.split(' ')[1]));

  const server = createServer(async (request, response) => {
    response.setHeader('Cache-Control', 'no-store');
    response.setHeader('Referrer-Policy', 'no-referrer');
    response.setHeader('X-Content-Type-Options', 'nosniff');

    try {
      const url = new URL(request.url, 'http://site.invalid');
      if (url.origin !== 'http://site.invalid') return response.writeHead(400).end();

      const handler = routes.get(`${request.method} ${url.pathname}`);
      if (handler) return await handler(request, response, url);
      if (knownPaths.has(url.pathname)) return response.writeHead(405).end();
      return response.writeHead(404).end();
    } catch (error) {
      log('error', 'request_failed', { error: error.message });
      if (!response.headersSent) return response.writeHead(500).end();
      return response.end();
    }
  });

  server.requestTimeout = 15000;
  server.headersTimeout = 10000;
  return server;
}
