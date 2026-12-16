import assert from 'node:assert/strict';
import test from 'node:test';
import { createLeadService, formatLeadMessage, validateLead } from '../src/leads.mjs';
import { createLeadProcessor } from '../src/notifier.mjs';
import { createSiteServer } from '../src/server.mjs';
import { createMemoryStore } from '../src/stores.mjs';

const ORIGIN = 'https://shop.example.test';

test('validateLead принимает корректную заявку и нормализует пробелы', () => {
  const { lead, errors } = validateLead({ name: '  Иван ', phone: '+7 (920) 013-23-88', message: 'шар 70 см' });
  assert.equal(errors, undefined);
  assert.deepEqual(lead, { name: 'Иван', phone: '+7 (920) 013-23-88', message: 'шар 70 см' });
  assert.equal(validateLead({ name: 'Иван', phone: '89200132388' }).lead.message, '');
});

test('validateLead отклоняет пустые, длинные, нестроковые и управляющие значения', () => {
  const cases = [
    [null, ['body']],
    [[], ['body']],
    [{ name: '', phone: '+79200132388' }, ['name']],
    [{ name: 'x'.repeat(101), phone: '+79200132388' }, ['name']],
    [{ name: 'Иван', phone: 'позвоните' }, ['phone']],
    [{ name: 'Иван', phone: '+7-(--)--' }, ['phone']],
    [{ name: 'Иван', phone: 79200132388 }, ['phone']],
    [{ name: 'Иван\u0000', phone: '+79200132388' }, ['name']],
    [{ name: 'Иван', phone: '+79200132388', message: 'x'.repeat(2001) }, ['message']],
  ];
  for (const [input, expected] of cases) assert.deepEqual(validateLead(input).errors, expected, JSON.stringify(input)?.slice(0, 60));
});

test('сервис заявок сохраняет в БД и ставит в очередь только id', async () => {
  const queries = [];
  const jobs = [];
  const service = createLeadService({
    db: { query: async (sql, params) => { queries.push({ sql, params }); return { rows: [{ id: 42 }] }; } },
    queue: { add: async (name, data, opts) => { jobs.push({ name, data, opts }); } },
  });
  assert.equal(await service.create({ name: 'Иван', phone: '+79200132388', message: '' }), 42);
  assert.match(queries[0].sql, /INSERT INTO leads/);
  assert.deepEqual(jobs[0].data, { leadId: '42' });
  assert.equal(jobs[0].opts.jobId, 'lead-42');
  assert.ok(jobs[0].opts.attempts > 1);
});

test('сбой очереди не теряет заявку: она сохранена и будет подобрана sweep', async () => {
  const logs = [];
  const service = createLeadService({
    db: { query: async () => ({ rows: [{ id: 7 }] }) },
    queue: { add: async () => { throw new Error('redis down'); } },
    log: (...entry) => logs.push(entry),
  });
  assert.equal(await service.create({ name: 'Иван', phone: '+79200132388', message: '' }), 7);
  assert.equal(logs[0][1], 'lead_enqueue_failed');
});

async function startApi(t, leads) {
  const server = createSiteServer({ publicOrigin: ORIGIN }, { store: createMemoryStore(), leads });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => server.close());
  const base = `http://127.0.0.1:${server.address().port}`;
  return (body, { origin = ORIGIN, type = 'application/json' } = {}) => fetch(`${base}/api/leads`, {
    method: 'POST',
    headers: { 'Content-Type': type, ...(origin ? { Origin: origin } : {}) },
    body: typeof body === 'string' ? body : JSON.stringify(body),
  });
}

test('POST /api/leads: успешная заявка, CSRF, тип, размер и валидация', async t => {
  const created = [];
  const post = await startApi(t, { create: async lead => { created.push(lead); return created.length; } });
  const good = { name: 'Иван', phone: '+7 920 013 23 88', message: 'Шар' };

  const ok = await post(good);
  assert.equal(ok.status, 202);
  assert.equal(ok.headers.get('cache-control'), 'no-store');
  assert.deepEqual(await ok.json(), { ok: true });

  assert.equal((await post(good, { origin: 'https://evil.example' })).status, 403);
  assert.equal((await post(good, { origin: null })).status, 403);
  assert.equal((await post(good, { type: 'text/plain' })).status, 415);
  assert.equal((await post('{not json')).status, 400);
  assert.equal((await post({ ...good, message: 'x'.repeat(9000) })).status, 413);
  const invalid = await post({ name: '', phone: '1' });
  assert.equal(invalid.status, 400);
  assert.deepEqual((await invalid.json()).fields, ['name', 'phone']);
  assert.equal(created.length, 1);
});

test('POST /api/leads ограничивает частоту с одного адреса', async t => {
  const post = await startApi(t, { create: async () => 1 });
  const statuses = [];
  for (let i = 0; i < 7; i += 1) statuses.push((await post({ name: 'Иван', phone: '+79200132388' })).status);
  assert.deepEqual(statuses, [202, 202, 202, 202, 202, 429, 429]);
});

test('POST /api/leads отвечает 503, если БД недоступна', async t => {
  const post = await startApi(t, { create: async () => { throw new Error('db down'); } });
  const response = await post({ name: 'Иван', phone: '+79200132388' });
  assert.equal(response.status, 503);
  assert.doesNotMatch(await response.text(), /db down/);
});

test('GET на /api/leads и неизвестный метод получают 405', async t => {
  const server = createSiteServer({ publicOrigin: ORIGIN }, { store: createMemoryStore(), leads: { create: async () => 1 } });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => server.close());
  const response = await fetch(`http://127.0.0.1:${server.address().port}/api/leads`);
  assert.equal(response.status, 405);
});

function fakeDb(lead) {
  const updates = [];
  return {
    updates,
    query: async (sql, params) => {
      if (sql.startsWith('SELECT id, name')) return { rows: lead ? [lead] : [] };
      if (sql.startsWith('UPDATE')) { updates.push(params); return { rowCount: 1 }; }
      return { rows: [] };
    },
  };
}

const telegram = { apiUrl: 'https://api.telegram.test', botToken: '123:SECRET', chatId: '-100' };

test('воркер отправляет текст без разметки и помечает заявку', async () => {
  const lead = { id: '5', name: '<b>Иван</b>', phone: '+79200132388', message: '*шар*', notified_at: null };
  const db = fakeDb(lead);
  const calls = [];
  const process = createLeadProcessor({
    db, queue: {}, telegram,
    fetchImpl: async (url, options) => { calls.push({ url, body: JSON.parse(options.body) }); return new Response('{}'); },
  });
  assert.equal(await process({ name: 'notify', data: { leadId: '5' } }), 'notified');
  assert.equal(calls[0].url.pathname, '/bot123:SECRET/sendMessage');
  assert.equal(calls[0].body.chat_id, '-100');
  assert.equal(calls[0].body.parse_mode, undefined);
  assert.equal(calls[0].body.text, formatLeadMessage(lead));
  assert.deepEqual(db.updates, [['5']]);
});

test('воркер: повтор для 429/5xx, без повторов для 4xx и уже отправленных', async () => {
  const { UnrecoverableError } = await import('bullmq');
  const lead = { id: '5', name: 'Иван', phone: '+79200132388', message: '', notified_at: null };
  const run = status => createLeadProcessor({
    db: fakeDb(lead), queue: {}, telegram, fetchImpl: async () => new Response('{}', { status }),
  })({ name: 'notify', data: { leadId: '5' } });

  await assert.rejects(run(429), error => !(error instanceof UnrecoverableError) && !/SECRET/.test(error.message));
  await assert.rejects(run(502), error => !(error instanceof UnrecoverableError));
  await assert.rejects(run(401), error => error instanceof UnrecoverableError && !/SECRET/.test(error.message));

  const done = createLeadProcessor({ db: fakeDb({ ...lead, notified_at: new Date() }), queue: {}, telegram, fetchImpl: () => assert.fail('не должен вызываться') });
  assert.equal(await done({ name: 'notify', data: { leadId: '5' } }), 'already-notified');
});
