export const LEADS_QUEUE = 'leads';
export const NOTIFY_JOB = 'notify';
export const SWEEP_JOB = 'sweep';

const PHONE = /^\+?[0-9()\-\s]{7,25}$/;
// eslint-disable-next-line no-control-regex -- намеренно ищем управляющие символы
const CONTROL = /[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/;

function cleanText(value, { max, required }) {
  if (value === undefined || value === null) value = '';
  if (typeof value !== 'string') return { error: true };
  const text = value.normalize('NFC').trim();
  if (CONTROL.test(text) || text.length > max || (required && !text)) return { error: true };
  return { text };
}

/** Проверяет заявку с формы. Возвращает { lead } или { errors: [поля] }. */
export function validateLead(input) {
  if (!input || typeof input !== 'object' || Array.isArray(input)) return { errors: ['body'] };
  const errors = [];
  const name = cleanText(input.name, { max: 100, required: true });
  const phone = cleanText(input.phone, { max: 25, required: true });
  const message = cleanText(input.message, { max: 2000, required: false });
  if (name.error) errors.push('name');
  if (phone.error || !PHONE.test(phone.text) || phone.text.replace(/\D/g, '').length < 7) errors.push('phone');
  if (message.error) errors.push('message');
  if (errors.length) return { errors };
  return { lead: { name: name.text, phone: phone.text, message: message.text } };
}

/**
 * Сохраняет заявку и ставит задачу уведомления.
 * Персональные данные лежат только в Postgres; в очередь уходит id.
 * Если постановка в очередь не удалась, заявка не теряется:
 * её подберёт периодическая задача sweep (notified_at IS NULL).
 */
export function createLeadService({ db, queue, log = () => {} }) {
  return {
    async create(lead) {
      const { rows } = await db.query(
        'INSERT INTO leads (name, phone, message) VALUES ($1, $2, $3) RETURNING id',
        [lead.name, lead.phone, lead.message],
      );
      const id = rows[0].id;
      try {
        // Не держим HTTP-запрос дольше 3 с, если Redis недоступен.
        await Promise.race([
          enqueueNotify(queue, id),
          new Promise((_, reject) => setTimeout(() => reject(new Error('enqueue timeout')), 3000).unref()),
        ]);
      } catch (error) {
        log('warn', 'lead_enqueue_failed', { leadId: id, error: error.message });
      }
      return id;
    },
  };
}

export function enqueueNotify(queue, leadId) {
  return queue.add(NOTIFY_JOB, { leadId: String(leadId) }, {
    jobId: `lead-${leadId}`,
    attempts: 10,
    backoff: { type: 'exponential', delay: 15000 },
    removeOnComplete: { age: 7 * 24 * 3600, count: 1000 },
    removeOnFail: { age: 30 * 24 * 3600 },
  });
}

export function formatLeadMessage(lead) {
  const lines = [
    `Новая заявка #${lead.id} с сайта`,
    `Имя: ${lead.name}`,
    `Телефон: ${lead.phone}`,
  ];
  if (lead.message) lines.push('', lead.message);
  return lines.join('\n');
}
