<?php

declare(strict_types=1);

header('Content-Type: application/json; charset=utf-8');
header('Cache-Control: no-store');
if ($_SERVER['REQUEST_METHOD'] !== 'GET') {
    header('Allow: GET');
    http_response_code(405);
    exit('{}');
}
$volume = 1;
foreach (['height','width','depth'] as $name) {
    $v = $_GET[$name] ?? null;
    if (!is_string($v) || !preg_match('/^[0-9]{1,4}(?:\.[0-9])?$/D', $v) || (float)$v < 1 || (float)$v > 2000) {
        http_response_code(422);
        exit('{"error":"Введите размеры от 1 до 2000 см с точностью до миллиметра."}');
    }
    $volume *= (int)round((float)$v * 10);
}
echo json_encode(['price' => max(1000, (int)round($volume * 80000 / 1e9))]);
