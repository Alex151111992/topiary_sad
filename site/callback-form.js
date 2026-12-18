{
  const form = document.querySelector('#callback-form');
  const submit = form.querySelector('button[type="submit"]');
  const refresh = document.querySelector('#callback-refresh');
  const question = document.querySelector('#callback-question');
  const answer = document.querySelector('#callback-check');
  const status = document.querySelector('#callback-status');

  async function loadQuestion() {
    submit.disabled = true;
    refresh.disabled = true;
    question.textContent = 'Загружаем пример…';
    answer.value = '';
    try {
      const response = await fetch(form.action, {
        cache: 'no-store',
        signal: AbortSignal.timeout(10000),
      });
      const data = await response.json();
      if (!response.ok || typeof data.question !== 'string') throw new Error();
      question.textContent = data.question;
      refresh.hidden = true;
      submit.disabled = false;
    } catch {
      question.textContent = 'Не удалось загрузить пример.';
      refresh.hidden = false;
    } finally {
      refresh.disabled = false;
    }
  }

  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    if (submit.disabled) return;
    submit.disabled = true;
    status.textContent = 'Отправляем заявку…';
    let updateQuestion = false;

    try {
      const response = await fetch(form.action, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({...Object.fromEntries(new FormData(form)), order:window.orderText()}),
        signal: AbortSignal.timeout(15000),
      });
      const data = await response.json();
      if (typeof data.message !== 'string') throw new Error();
      status.textContent = data.message;
      updateQuestion = data.refresh === true;
      if (response.ok && data.ok === true) { form.reset(); window.confirmOrder(); }
    } catch {
      status.textContent = 'Не удалось подтвердить отправку. Проверьте соединение и повторите позже.';
      updateQuestion = true;
    }

    if (updateQuestion) await loadQuestion();
    else submit.disabled = false;
  });

  refresh.addEventListener('click', loadQuestion);
  loadQuestion();
}
