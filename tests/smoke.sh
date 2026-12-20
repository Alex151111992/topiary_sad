#!/usr/bin/env bash
# Smoke tests against a running site.
#
#   tests/smoke.sh <base-url> [--expect-version <rev7>] [--redirect-from <url>] [--check-headers] [--full]
#
# Default checks are read-only and safe for production.
# --check-headers verifies the security headers set by .htaccess (Apache only, not php -S).
# SMOKE_BASIC_AUTH=user:password is sent with every request (staging behind HTTP auth).
#
# --full also registers an account, grants admin and creates a product. Use it only
# against a throwaway instance (CI). It needs SMOKE_AUTH_DB_PATH and SMOKE_SITE_DIR
# to run bin/set-admin.php against the same database as the web server.
set -uo pipefail

base=${1:?usage: smoke.sh <base-url> [--expect-version rev] [--redirect-from url] [--full]}; shift
base=${base%/}
expect_version='' redirect_from='' full=0 check_headers=0
while (($#)); do
  case $1 in
    --expect-version) expect_version=$2; shift 2;;
    --redirect-from) redirect_from=$2; shift 2;;
    --full) full=1; shift;;
    --check-headers) check_headers=1; shift;;
    *) echo "unknown option $1" >&2; exit 2;;
  esac
done

failures=0
auth=()
if [[ -n ${SMOKE_BASIC_AUTH:-} ]]; then auth=(--user "$SMOKE_BASIC_AUTH"); fi
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
jar=$tmp/cookies
ok()   { echo "ok    $*"; }
fail() { echo "FAIL  $*"; failures=$((failures + 1)); }

# fetch <path> [curl args...] -> body in $tmp/body, status in $code, content type in $ctype
fetch() {
  local path=$1; shift
  local out
  out=$(curl -sS --max-time 20 "${auth[@]}" -o "$tmp/body" -w '%{http_code} %{content_type}' "$@" "$base$path" 2>"$tmp/err") || out="000 -"
  code=${out%% *}; ctype=${out#* }
}
is_code() { # <want> <label>: check $code from the last fetch
  if [[ $code == "$1" ]]; then ok "$2 -> $code"; else fail "$2 -> $code, expected $1: $(head -c 200 "$tmp/body")"; fi
}
expect_status() { # <path> <status> [curl args]
  local path=$1 want=$2; shift 2
  fetch "$path" "$@"
  if [[ $code == "$want" ]]; then ok "$path -> $code"; else fail "$path -> $code, expected $want $(head -c 200 "$tmp/err" 2>/dev/null)"; fi
}
expect_json() { # <path> <jq-filter that must be true> [curl args]
  local path=$1 filter=$2; shift 2
  fetch "$path" "$@"
  if [[ $code == 200 && $ctype == application/json* ]] && jq -e "$filter" "$tmp/body" >/dev/null 2>&1; then
    ok "$path -> $filter"
  else
    fail "$path -> $code $ctype, expected JSON with $filter: $(head -c 300 "$tmp/body")"
  fi
}

# Wait up to ~30 s for the site to answer (fresh deploy, PHP warm-up).
for _ in $(seq 1 15); do fetch /; [[ $code == 200 ]] && break; sleep 2; done

echo "# public pages and APIs"
expect_status / 200
if [[ -n $expect_version ]]; then
  if grep -q "?v=$expect_version\"" "$tmp/body"; then ok "index.html serves revision $expect_version"
  else fail "index.html does not reference ?v=$expect_version (old version or cache in front of the site)"; fi
fi
expect_status /admin 200
expect_status /style.css 200
expect_json /api/auth/session '.authenticated == false and (.providers | index("vk") != null)'
expect_json /api/catalog '.products | type == "array"'
expect_json '/calculate.php?height=50&width=50&depth=50' '.price == 10000'
expect_status '/calculate.php?height=0&width=50&depth=50' 422
expect_json /callback-request.php '.question | test("^[0-9]+ \\+ [0-9]+ = \\?$")'
expect_json /api/health '.status == "ok" and .checks.database == "ok" and .checks.storage == "ok"'

if ((check_headers)); then
  echo "# security headers"
  for p in / /api/catalog /style.css; do
    hdrs=$(curl -sS --max-time 20 "${auth[@]}" -o /dev/null -D - "$base$p" | tr -d '\r' | tr '[:upper:]' '[:lower:]')
    for want in "x-content-type-options: nosniff" "x-frame-options: deny" "referrer-policy: " \
                "content-security-policy: default-src 'self'" "frame-ancestors 'none'" "permissions-policy: "; do
      if grep -qF -- "$want" <<< "$hdrs"; then ok "$p has ${want%%:*}"; else fail "$p lacks '$want'"; fi
    done
    if [[ $base == https://* ]]; then
      if grep -q '^strict-transport-security: max-age=' <<< "$hdrs"; then ok "$p has HSTS"; else fail "$p lacks HSTS"; fi
    fi
  done
fi

echo "# private files must stay closed"
for p in /bin/set-admin.php /catalog.php /email-auth.php /.htaccess /tests/ /vk-id/server.mjs; do
  fetch "$p"
  if [[ $code == 403 || $code == 404 ]]; then ok "$p -> $code"; else fail "$p -> $code, expected 403/404"; fi
done
fetch /.git/HEAD
if [[ $code == 200 ]]; then fail "/.git/HEAD is public"; else ok "/.git/HEAD -> $code"; fi

if [[ -n $redirect_from ]]; then
  echo "# canonical host"
  out=$(curl -sS --max-time 20 -o /dev/null -w '%{http_code} %{redirect_url}' "${redirect_from%/}/catalog-check?x=1" 2>&1) || out="000 -"
  if [[ $out == "307 $base/catalog-check?x=1" ]]; then ok "$redirect_from redirects to $base"
  else fail "$redirect_from -> $out, expected 307 to $base"; fi
fi

if ((full)); then
  echo "# full scenario (throwaway instance only)"
  : "${SMOKE_AUTH_DB_PATH:?--full needs SMOKE_AUTH_DB_PATH}" "${SMOKE_SITE_DIR:?--full needs SMOKE_SITE_DIR}"
  email="smoke-$RANDOM@example.test" password="smoke-password-$RANDOM-long"
  json=(-H 'Content-Type: application/json' -H "Origin: $base")
  fetch /api/auth/register -c "$jar" "${json[@]}" \
    --data "{\"email\":\"$email\",\"password\":\"$password\",\"confirmPassword\":\"$password\"}"
  is_code 201 "register"
  fetch /api/auth/register -H 'Content-Type: application/json' -H 'Origin: https://evil.example' \
    --data "{\"email\":\"x$email\",\"password\":\"$password\",\"confirmPassword\":\"$password\"}"
  is_code 403 "register from a foreign origin"
  expect_status /api/admin/session 403 -b "$jar"

  if AUTH_DB_PATH=$SMOKE_AUTH_DB_PATH php "$SMOKE_SITE_DIR/bin/set-admin.php" grant email "$email" >/dev/null; then
    ok "set-admin grant"
  else fail "set-admin grant"; fi
  expect_json /api/admin/session '.admin == true and (.csrfToken | length == 64)' -b "$jar"
  csrf=$(jq -r .csrfToken "$tmp/body" 2>/dev/null)

  form=(-F name=Smoke -F desc=test -F category=Test -F price=1500 -F published=1 -F extraCount=0
        -F "photo=@$SMOKE_SITE_DIR/thumbs/2.webp;type=image/webp")
  fetch /api/admin/products -b "$jar" -H "Origin: $base" "${form[@]}"
  is_code 403 "product without CSRF token"
  fetch /api/admin/products -b "$jar" -H "Origin: $base" -H "X-CSRF-Token: $csrf" "${form[@]}"
  if [[ $code == 201 ]] && img=$(jq -er '.product.img | select(startswith("/media/"))' "$tmp/body"); then
    ok "product with photo -> 201"
    expect_status "$img" 200
  else fail "create product -> $code $(head -c 300 "$tmp/body")"; fi
  expect_json /api/catalog 'any(.products[]; .name == "Smoke")'

  if [[ -n ${SMOKE_MAIL_LOG:-} ]]; then
    echo "# callback form (mail captured to $SMOKE_MAIL_LOG)"
    : > "$SMOKE_MAIL_LOG"
    post() { # <jar> <json>: POST the callback form with that cookie jar
      fetch /callback-request.php -b "$1" -c "$1" -H 'Content-Type: application/json' --data "$2"
    }
    solve() { # <jar>: GET a fresh question, print its answer
      fetch /callback-request.php -b "$1" -c "$1"
      jq -r '.question' "$tmp/body" | awk '{print $1 + $3}'
    }
    a=$tmp/jar-a b=$tmp/jar-b c=$tmp/jar-c
    phone='"phone":"+7 900 111-22-33"'

    answer=$(solve "$a"); sleep 2.1
    post "$a" "{\"name\":\"Ivan\\r\\nBcc: evil@example.test\",$phone,\"message\":\"\",\"answer\":\"$answer\"}"
    is_code 422 "header injection in name"
    post "$a" "{\"name\":\"Ivan\",$phone,\"message\":\"\",\"answer\":\"wrong\"}"
    is_code 422 "wrong captcha answer"

    sleep 3.2; answer=$(solve "$a")
    post "$a" "{\"name\":\"Ivan\",$phone,\"message\":\"\",\"answer\":\"$answer\"}"
    if [[ $code == 422 ]] && grep -q 'слишком быстро' "$tmp/body"; then ok "instant submit rejected"; else fail "instant submit -> $code $(head -c 200 "$tmp/body")"; fi

    sleep 3.2; answer=$(solve "$a"); sleep 2.1
    post "$a" "{\"name\":\"Bot\",$phone,\"message\":\"spam\",\"website\":\"http://spam.example\",\"answer\":\"$answer\"}"
    if [[ $code == 200 ]] && jq -e '.ok == true' "$tmp/body" >/dev/null; then ok "honeypot gets a normal answer"; else fail "honeypot -> $code"; fi

    answer=$(solve "$b"); sleep 2.1
    post "$b" "{\"name\":\"Smoke Тест\",$phone,\"message\":\"Шар 50 см\",\"answer\":\"$answer\",\"website\":\"\"}"
    is_code 200 "callback request"
    post "$b" "{\"name\":\"Again\",$phone,\"message\":\"\",\"answer\":\"1\"}"
    is_code 429 "second request within 30 s"
    post "$c" "{\"name\":\"Other\",$phone,\"message\":\"\",\"answer\":\"1\"}"
    if [[ $code == 429 ]] && grep -q 'много заявок' "$tmp/body"; then ok "per-address limit (5 per hour)"; else fail "6th post from one address -> $code $(head -c 200 "$tmp/body")"; fi

    letters=$(grep -c '^Subject: ' "$SMOKE_MAIL_LOG" || true)
    body=$(awk 'f; /^\r?$/ {f=1}' "$SMOKE_MAIL_LOG" | tr -d '\r\n' | base64 -d 2>/dev/null || true)
    if [[ $letters == 1 && $body == *"Имя: Smoke Тест"* && $body == *"+7 900 111-22-33"* && $body != *evil* && $body != *spam* ]]; then
      ok "exactly one letter, from the real request"
    else
      fail "mail log: $letters letter(s), body: ${body:0:200}"
    fi
  fi

  fetch /api/auth/logout -b "$jar" -c "$jar" "${json[@]}" --data '{}'
  is_code 200 "logout"
  expect_status /api/admin/session 401 -b "$jar"
fi

echo
if ((failures)); then echo "$failures check(s) failed"; exit 1; fi
echo "all checks passed"
