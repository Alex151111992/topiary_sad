<?php
// Emulates release/site/.htaccess for `php -S` (dev only).
$p = parse_url($_SERVER['REQUEST_URI'], PHP_URL_PATH);
$root = $_SERVER['DOCUMENT_ROOT'];
if (preg_match('~^/(tests|bin)(/|$)~', $p)) { http_response_code(403); exit; }
$b = basename($p);
if (preg_match('~(?i)(^\.|\.(sqlite(-.*)?|db(-.*)?|mjs|log|md)$|^(email-auth|catalog)\.php$)~', $b)) { http_response_code(403); exit; }
if (preg_match('~^/admin/?$~', $p)) { readfile("$root/admin.html"); exit; }
if (preg_match('~^/(api/catalog|api/admin/.*|media/.*|api/auth/.*|api/health|auth/vkid)$~', $p)) { require "$root/vk-auth.php"; exit; }
return false;
