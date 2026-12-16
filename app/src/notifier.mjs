import { UnrecoverableError } from 'bullmq';
import { enqueueNotify, formatLeadMessage, NOTIFY_JOB, SWEEP_JOB } from './leads.mjs';
import { sendTelegramMessage, TelegramError } from './telegram.mjs';

/**
 * Обработчик задач очереди заявок. Отделён от main воркера, чтобы его можно было
 * тестировать с подставными db/queue/fetch.
 */
export function createLeadProcessor({ db, queue, telegram, fetchImpl = fetch, log = () => {} }) {
  async function notify(leadId) {
    const { rows } = await db.query(
      'SELECT id, name, phone, message, notified_at FROM leads WHERE id = $1',
      [leadId],
    );
    const lead = rows[0];
    if (!lead) throw new UnrecoverableError(`lead ${leadId} not found`);
    if (lead.notified_at) return 'already-notified';

    try {
      await sendTelegramMessage(telegram, formatLeadMessage(lead), { fetchImpl });
    } catch (error) {
      if (error instanceof TelegramError && !error.retryable) throw new UnrecoverableError(error.message);
      throw error;
    }
    await db.query('UPDATE leads SET notified_at = now() WHERE id = $1 AND notified_at IS NULL', [leadId]);
    log('info', 'lead_notified', { leadId: String(leadId) });
    return 'notified';
  }

  /** Находит заявки, которые не попали в очередь (например, Redis был недоступен). */
  async function sweep() {
    const { rows } = await db.query(
      `SELECT id FROM leads
        WHERE notified_at IS NULL
          AND created_at < now() - interval '2 minutes'
          AND created_at > now() - interval '7 days'
        ORDER BY id LIMIT 100`,
    );
    for (const { id } of rows) await enqueueNotify(queue, id);
    if (rows.length) log('info', 'lead_sweep', { count: rows.length });
    return rows.length;
  }

  return async job => {
    if (job.name === NOTIFY_JOB) return notify(job.data.leadId);
    if (job.name === SWEEP_JOB) return sweep();
    throw new UnrecoverableError(`unknown job ${job.name}`);
  };
}
