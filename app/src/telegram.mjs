export class TelegramError extends Error {
  constructor(message, { retryable }) {
    super(message);
    this.retryable = retryable;
  }
}

/**
 * Отправляет текст без parse_mode: данные из формы не интерпретируются как разметка.
 * Токен бота не попадает в текст ошибок и логи.
 */
export async function sendTelegramMessage({ apiUrl, botToken, chatId }, text, { fetchImpl = fetch } = {}) {
  const url = new URL(`/bot${botToken}/sendMessage`, apiUrl);
  let response;
  try {
    response = await fetchImpl(url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ chat_id: chatId, text: text.slice(0, 4000), disable_web_page_preview: true }),
      redirect: 'error',
      signal: AbortSignal.timeout(10000),
    });
  } catch (error) {
    throw new TelegramError(`Telegram недоступен: ${error.name}`, { retryable: true });
  }
  if (response.ok) return;
  const retryable = response.status === 429 || response.status >= 500;
  throw new TelegramError(`Telegram ответил ${response.status}`, { retryable });
}
