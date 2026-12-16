// Отправка формы «Заказать индивидуальный топиарий» на сервер (POST /api/leads).
// Заявка сохраняется в БД, уведомление владельцу уходит через очередь задач.
(function () {
  'use strict';

  const form = document.querySelector('#contacts form');
  if (!form || window.location.protocol === 'file:') return;

  const status = document.createElement('p');
  status.className = 'lead-form-status';
  status.setAttribute('role', 'status');
  status.setAttribute('aria-live', 'polite');
  form.append(status);

  const messages = {
    202: 'Спасибо! Заявка отправлена, мы скоро свяжемся с вами.',
    400: 'Проверьте имя и телефон.',
    429: 'Слишком много заявок подряд. Попробуйте позже.',
  };

  form.addEventListener('submit', async event => {
    event.preventDefault();
    const button = form.querySelector('button[type="submit"]');
    const data = new FormData(form);
    button.disabled = true;
    status.textContent = 'Отправляем…';

    try {
      const response = await fetch('/api/leads', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        credentials: 'same-origin',
        body: JSON.stringify({
          name: data.get('name') ?? '',
          phone: data.get('phone') ?? '',
          message: data.get('message') ?? '',
        }),
        signal: AbortSignal.timeout(10000),
      });
      status.textContent = messages[response.status] ?? 'Не удалось отправить заявку. Позвоните нам или попробуйте позже.';
      if (response.status === 202) form.reset();
    } catch {
      status.textContent = 'Нет связи с сервером. Попробуйте ещё раз.';
    } finally {
      button.disabled = false;
    }
  });
})();
