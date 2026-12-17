#!/usr/bin/env bash
# End-to-end checks of a running stack through Caddy (HTTPS) -> Apache -> PHP.
# Changes data: registers an account, grants admin, adds a product. Never run
# against production.
#
# Env:
#   SITE_HOST   www host           (default www.topiary-sad.ru)
#   APEX_HOST   apex host          (default topiary-sad.ru)
#   CONNECT_IP  where Caddy listens (default 127.0.0.1)
#   HTTPS_PORT / HTTP_PORT         (default 443 / 80)
#   CA_FILE     CA that signed the test certificate (required)
#   APP_EXEC    command prefix to run inside the app container
#   MAIL_API    Mailpit base URL to check the callback mail (optional)
set -euo pipefail

SITE_HOST=${SITE_HOST:-www.topiary-sad.ru}
APEX_HOST=${APEX_HOST:-topiary-sad.ru}
CONNECT_IP=${CONNECT_IP:-127.0.0.1}
HTTPS_PORT=${HTTPS_PORT:-443}
HTTP_PORT=${HTTP_PORT:-80}
CA_FILE=${CA_FILE:?CA_FILE is required}
APP_EXEC=${APP_EXEC:?APP_EXEC is required}
ORIGIN="https://$SITE_HOST"
[[ $HTTPS_PORT == 443 ]] || ORIGIN="$ORIGIN:$HTTPS_PORT"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
jar="$work/cookies"
pass=0

ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
die() { printf 'FAIL %s\n' "$1" >&2; [[ -f $work/body ]] && head -c 600 "$work/body" >&2 && echo >&2; exit 1; }

# req <method> <url> [curl args...] -> sets $status, body in $work/body, headers in $work/headers
req() {
	local method=$1 url=$2
	shift 2
	status=$(curl -sS --noproxy '*' -o "$work/body" -D "$work/headers" -w '%{http_code}' -X "$method" \
		--cacert "$CA_FILE" \
		--resolve "$SITE_HOST:$HTTPS_PORT:$CONNECT_IP" --resolve "$APEX_HOST:$HTTPS_PORT:$CONNECT_IP" \
		--resolve "$SITE_HOST:$HTTP_PORT:$CONNECT_IP" \
		-b "$jar" -c "$jar" "$@" "$url")
}
header() { grep -i "^$1:" "$work/headers" | head -n1 | cut -d' ' -f2- | tr -d '\r'; }
body_has() { grep -q -- "$1" "$work/body"; }
json() { jq -cr "$1" "$work/body"; }

# --- static site and TLS
req GET "$ORIGIN/"
[[ $status == 200 ]] || die "home page ($status)"
body_has '<html' || die "home page is not HTML"
[[ $(header strict-transport-security) == max-age=* ]] || die "HSTS header"
[[ -z $(header server) ]] || die "Server header must be hidden"
ok "home page over HTTPS, HSTS, no Server header"

req GET "$ORIGIN/image/logo.svg.jpeg"
[[ $status == 200 && $(header content-type) == image/jpeg ]] || die "site images missing in the image ($status)"
req GET "$ORIGIN/thumbs/1.webp"
[[ $status == 200 ]] || die "gallery thumbnails ($status)"
ok "logo and gallery files are served"

req GET "http://$SITE_HOST:$HTTP_PORT/"
[[ $status == 308 && $(header location) == https://* ]] || die "http -> https redirect ($status)"
ok "http redirects to https"

req GET "https://$APEX_HOST:$HTTPS_PORT/catalog-test"
[[ $status == 307 && $(header location) == "https://www.topiary-sad.ru/catalog-test" ]] || die "apex -> www ($status $(header location))"
ok "apex redirects to www (.htaccess)"

# --- private files stay private
for path in /bin/set-admin.php /email-auth.php /catalog.php /.htaccess; do
	req GET "$ORIGIN$path"
	[[ $status == 403 ]] || die "$path must be forbidden ($status)"
done
ok "bin/, service PHP files and dotfiles are forbidden"

# --- calculator from the release checklist: 50 x 50 x 50 cm = 10 000 RUB
req GET "$ORIGIN/calculate.php?height=50&width=50&depth=50"
[[ $status == 200 && $(json .price) == 10000 ]] || die "calculator ($status)"
ok "calculator 50x50x50 = 10000"

# --- accounts
req GET "$ORIGIN/api/auth/session"
[[ $status == 200 && $(json .providers) == '["email","vk"]' ]] || die "session endpoint ($status)"
ok "auth session endpoint, account storage available"

email="smoke-$(date +%s)@example.com"
password="smoke-password-$RANDOM-long"
req POST "$ORIGIN/api/auth/register" -H "Origin: $ORIGIN" -H 'Content-Type: application/json' \
	--data "{\"email\":\"$email\",\"password\":\"$password\",\"confirmPassword\":\"$password\"}"
[[ $status == 201 ]] || die "register ($status)"
grep -qi 'set-cookie: __Host-topiary_session=.*Secure' "$work/headers" || die "session cookie must be __Host- and Secure"
ok "register by e-mail, __Host- Secure cookie"

req POST "$ORIGIN/api/auth/register" -H "Origin: https://evil.example" -H 'Content-Type: application/json' \
	--data '{"email":"x@example.com","password":"aaaaaaaaaaaaaaaa","confirmPassword":"aaaaaaaaaaaaaaaa"}'
[[ $status == 403 ]] || die "foreign Origin must be rejected ($status)"
ok "foreign Origin rejected"

req GET "$ORIGIN/api/admin/products"
[[ $status == 403 ]] || die "non-admin must not manage products ($status)"
ok "ordinary user has no admin access"

$APP_EXEC php bin/set-admin.php grant email "$email" | grep -q 'Role updated' || die "set-admin CLI"
req GET "$ORIGIN/api/admin/session"
[[ $status == 200 ]] || die "admin session ($status)"
csrf=$(json .csrfToken)
ok "admin granted via bin/set-admin.php"

# 1x1 PNG
printf 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==' | base64 -d > "$work/photo.png"
req POST "$ORIGIN/api/admin/products" -H "Origin: $ORIGIN" -H "X-CSRF-Token: $csrf" \
	-F 'name=Smoke product' -F 'desc=created by smoke test' -F 'price=1234.50' -F 'category=Тест' \
	-F 'published=1' -F 'id=' -F 'version=' -F "photo=@$work/photo.png;type=image/png"
[[ $status == 201 ]] || die "create product ($status)"
media=$(json .product.img)
[[ $media == /media/* ]] || die "uploaded photo path ($media)"
ok "product with photo created"

rm -f "$jar"
req GET "$ORIGIN$media"
[[ $status == 200 && $(header content-type) == image/png ]] || die "public photo ($status)"
req GET "$ORIGIN/api/catalog"
body_has 'Smoke product' || die "product in public catalog"
ok "anonymous visitor sees product and photo"

# --- callback form: HTTPS detection behind the proxy + mail
req GET "$ORIGIN/callback-request.php"
[[ $status == 200 ]] || die "callback challenge ($status)"
grep -qi 'set-cookie: topiary_callback=.*secure' "$work/headers" || die "callback cookie must be Secure (HTTPS seen by PHP)"
question=$(json .question)
[[ $question =~ ^([0-9]+)\ \+\ ([0-9]+) ]] || die "challenge format: $question"
answer=$((BASH_REMATCH[1] + BASH_REMATCH[2]))
phone="+7 900 $((RANDOM % 900 + 100))-00-00"
req POST "$ORIGIN/callback-request.php" -H 'Content-Type: application/json' \
	--data "{\"name\":\"Smoke\",\"phone\":\"$phone\",\"message\":\"test\",\"order\":\"\",\"answer\":\"$answer\"}"
if [[ -n ${MAIL_API:-} ]]; then
	[[ $status == 200 ]] || die "callback form ($status)"
	sleep 1
	id=$(curl -fsS --noproxy '*' "$MAIL_API/api/v1/messages" | jq -r '.messages[0].ID // empty')
	[[ -n $id ]] || die "no mail in Mailpit"
	curl -fsS --noproxy '*' "$MAIL_API/api/v1/message/$id" | grep -qF "${phone}" || die "mail does not contain the phone"
	ok "callback form sends mail through msmtp, Secure cookie"
else
	[[ $status == 200 || $status == 503 ]] || die "callback form ($status)"
	ok "callback form answers ($status, mail not checked), Secure cookie"
fi

printf '\nsmoke: %d checks passed\n' "$pass"
