<?php

declare(strict_types=1);

header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store');
header('X-Content-Type-Options: nosniff');

require_once __DIR__ . '/email-auth.php';

// Anti-spam limits (per client address, stored hashed in the private database).
const CALLBACK_QUESTIONS_PER_15_MIN = 60;
const CALLBACK_POSTS_PER_HOUR = 5;
// A person needs at least this long to read the form and solve the sum.
const CALLBACK_MIN_SECONDS = 2;

function respond(int $status, array $response): void
{
    http_response_code($status);
    echo json_encode($response, JSON_UNESCAPED_UNICODE);
    exit;
}

/** Rate limit that fails open: a database outage must not hide the form from customers. */
function callbackAllowed(string $kind, int $limit, int $windowSeconds): bool
{
    try {
        return emailTakeRate('callback-' . $kind . ':' . clientIp(), $limit, $windowSeconds);
    } catch (Throwable $error) {
        error_log('callback rate limit unavailable: ' . $error->getMessage());
        return true;
    }
}

$method = $_SERVER['REQUEST_METHOD'];
if ($method !== 'GET' && $method !== 'POST') {
    header('Allow: GET, POST');
    respond(405, ['message' => 'Этот способ запроса не поддерживается.']);
}
if ($method === 'GET' && !callbackAllowed('question', CALLBACK_QUESTIONS_PER_15_MIN, 900)) {
    header('Retry-After: 900');
    respond(429, ['message' => 'Слишком много запросов. Попробуйте позже.']);
}

if ($method === 'POST') {
    $mediaType = strtolower(trim(explode(';', $_SERVER['CONTENT_TYPE'] ?? '', 2)[0]));
    if ($mediaType !== 'application/json') {
        respond(415, ['message' => 'Форма принимает только заявки с сайта.']);
    }
}

session_name('topiary_callback');
$https = !empty($_SERVER['HTTPS']) && $_SERVER['HTTPS'] !== 'off';
if (
    !session_start([
    'use_strict_mode' => 1,
    'cookie_httponly' => true,
    'cookie_samesite' => 'Strict',
    'cookie_secure' => $https,
    ])
) {
    respond(503, ['message' => 'Форма временно недоступна.']);
}

$now = time();
$challenge = $_SESSION['challenge'] ?? null;
if ($method === 'GET') {
    if ($challenge === null || $challenge['expires'] <= $now) {
        $left = random_int(2, 12);
        $right = random_int(1, 9);
        $challenge = [
            'question' => "$left + $right = ?",
            'answer' => (string) ($left + $right),
            'expires' => $now + 600,
            'issued' => $now,
        ];
        $_SESSION['challenge'] = $challenge;
    }
    respond(200, ['question' => $challenge['question']]);
}

if (($_SESSION['next_attempt'] ?? 0) > $now) {
    respond(429, ['message' => 'Подождите немного перед следующей отправкой.']);
}
if (!callbackAllowed('post', CALLBACK_POSTS_PER_HOUR, 3600)) {
    header('Retry-After: 3600');
    respond(429, ['message' => 'С вашего адреса уже отправлено много заявок. Попробуйте через час или позвоните нам.']);
}

$body = file_get_contents('php://input', false, null, 0, 8193);
if ($body === false || strlen($body) > 8192) {
    respond(413, ['message' => 'Заявка слишком большая.']);
}
$fields = json_decode($body, true, 4);
if (!is_array($fields)) {
    respond(400, ['message' => 'Не удалось прочитать заявку.']);
}
// Hidden field people never see: a bot that fills it gets a normal answer and no letter.
if (($fields['website'] ?? '') !== '') {
    unset($_SESSION['challenge']);
    $_SESSION['next_attempt'] = $now + 30;
    respond(200, ['ok' => true, 'message' => 'Заявка передана на отправку. Мы свяжемся с вами.', 'refresh' => true]);
}

$name = is_string($fields['name'] ?? null) ? trim($fields['name']) : '';
$phone = is_string($fields['phone'] ?? null) ? trim($fields['phone']) : '';
$description = is_string($fields['message'] ?? null) ? trim($fields['message']) : '';
$digits = preg_replace('/[^0-9]/', '', $phone);
if (!preg_match('/^[^\p{C}]{1,80}$/uD', $name)) {
    respond(422, ['message' => 'Укажите имя длиной до 80 символов.']);
}
if (strlen($phone) > 30 || !preg_match('/^\+?[0-9 ()-]+$/D', $phone) || strlen($digits) < 10 || strlen($digits) > 15) {
    respond(422, ['message' => 'Проверьте номер телефона. Нужно от 10 до 15 цифр.']);
}
if (!preg_match('/^.{0,1000}$/usD', $description)) {
    respond(422, ['message' => 'Описание должно быть не длиннее 1000 символов.']);
}

$order = $fields['order'] ?? '';
if (!is_string($order) || strlen($order) > 2500) {
    respond(422, ['message' => 'Сократите список товаров.']);
}
if ($order !== '') {
    $description .= "\nВыбор клиента (требуется проверка цены):\n" . $order;
}
unset($_SESSION['challenge']);
$_SESSION['next_attempt'] = $now + 3;
$answer = $fields['answer'] ?? null;
if ($challenge !== null && $now - ($challenge['issued'] ?? 0) < CALLBACK_MIN_SECONDS) {
    respond(422, ['message' => 'Заявка отправлена слишком быстро. Решите новый пример и повторите.', 'refresh' => true]);
}
if ($challenge === null || $challenge['expires'] <= $now || $answer !== $challenge['answer']) {
    respond(422, ['message' => 'Решите новый пример и повторите отправку.', 'refresh' => true]);
}

$recipient = getenv('CALLBACK_MAIL_TO') ?: 'topiary-sad@yandex.ru';
$sender = getenv('CALLBACK_MAIL_FROM') ?: ini_get('sendmail_from');
if (!function_exists('mail') || !filter_var($sender, FILTER_VALIDATE_EMAIL) || !filter_var($recipient, FILTER_VALIDATE_EMAIL)) {
    respond(503, ['message' => 'Почта формы временно недоступна. Повторите позже.', 'refresh' => true]);
}

$_SESSION['next_attempt'] = $now + 30;
session_write_close();
$subject = '=?UTF-8?B?' . base64_encode('Заявка на звонок') . '?=';
$letter = "Сад топиариев\r\nИмя: $name\r\nТелефон: $phone\r\nОписание: " . ($description === '' ? '—' : $description);
$headers = [
    'From' => $sender,
    'MIME-Version' => '1.0',
    'Content-Type' => 'text/plain; charset=UTF-8',
    'Content-Transfer-Encoding' => 'base64',
];
$sent = @mail($recipient, $subject, chunk_split(base64_encode($letter)), $headers);
if (!$sent) {
    respond(503, ['message' => 'Почта формы временно недоступна. Повторите позже.', 'refresh' => true]);
}
respond(200, ['ok' => true, 'message' => 'Заявка передана на отправку. Мы свяжемся с вами.', 'refresh' => true]);
