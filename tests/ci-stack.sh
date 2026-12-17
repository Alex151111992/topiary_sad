#!/usr/bin/env bash
# Brings up the production compose stack with a locally built image, Caddy's
# internal CA and Mailpit instead of a real SMTP server, then runs:
#   smoke.sh, client-IP check, backup.sh, restore.sh.
#
#   tests/ci-stack.sh topiary:ci
set -euo pipefail

image=${1:?usage: ci-stack.sh <image:tag>}
repo=$(cd "$(dirname "$0")/.." && pwd)
home=$(mktemp -d)
export TOPIARY_HOME=$home
SITE_HOST=www.topiary-sad.ru
ORIGIN="https://$SITE_HOST"

as_root() { if [[ $(id -u) == 0 ]]; then "$@"; else sudo -n "$@"; fi; }
step() { printf '\n=== %s\n' "$*"; }

mkdir -p "$home/secrets" "$home/backups"
: > "$home/secrets/smtp_password"
as_root chown 33:33 "$home/backups"
cp "$repo/deploy/compose.yaml" "$home/compose.yaml"
cp -r "$repo/deploy/caddy" "$home/caddy"
cat > "$home/.env" <<EOF
APP_IMAGE=${image%:*}
APP_TAG=${image##*:}
SITE_DOMAIN=$SITE_HOST
SITE_APEX_DOMAIN=topiary-sad.ru
ACME_EMAIL=ci@example.com
TLS_MODE=internal
VK_CLIENT_ID=54889426
CALLBACK_MAIL_TO=orders@example.com
CALLBACK_MAIL_FROM=site@example.com
SMTP_HOST=mailpit
SMTP_PORT=1025
SMTP_TLS=off
SMTP_USER=
BACKUP_DIR=$home/backups
BACKUP_KEEP_DAYS=14
EOF
cat > "$home/compose.override.yaml" <<'EOF'
services:
  mailpit:
    image: axllent/mailpit:latest
    networks: [web]
    ports: ["127.0.0.1:8025:8025"]
EOF

cd "$home"
cleanup() {
	status=$?
	if [[ $status != 0 ]]; then docker compose logs --no-color --tail 200 || true; fi
	docker compose down -v --remove-orphans >/dev/null 2>&1 || true
	as_root rm -rf "$home"
	exit "$status"
}
trap cleanup EXIT

step "compose up"
docker compose config -q
docker compose up -d --wait --wait-timeout 180

for _ in $(seq 30); do
	docker compose cp caddy:/data/caddy/pki/authorities/local/root.crt "$home/ca.crt" >/dev/null 2>&1 && break
	sleep 1
done
[[ -s $home/ca.crt ]] || { echo "Caddy internal CA not found"; exit 1; }

step "smoke"
CA_FILE=$home/ca.crt APP_EXEC="docker compose exec -T -u www-data app" MAIL_API=http://127.0.0.1:8025 \
	"$repo/tests/smoke.sh"

step "real client IP reaches PHP (mod_remoteip)"
logs=$(docker compose logs --no-log-prefix app | grep '"GET /api/catalog')
if grep -q '^172\.30\.213\.10 ' <<<"$logs"; then
	echo "Apache logs Caddy's address instead of the client: rate limits would be global"; exit 1
fi
echo "ok   client address: $(head -n1 <<<"$logs" | cut -d' ' -f1)"

curl_site() {
	curl -sS --noproxy '*' -o /dev/null -w '%{http_code}' --cacert "$home/ca.crt" --resolve "$SITE_HOST:443:127.0.0.1" "$@"
}
login_status() {
	curl_site -X POST "$ORIGIN/api/auth/login" -H "Origin: $ORIGIN" -H 'Content-Type: application/json' \
		--data '{"email":"late@example.com","password":"late-account-password-1"}'
}

step "backup"
"$repo/deploy/bin/backup.sh"
archive=$(find "$home/backups" -maxdepth 1 -name 'topiary-*.tar.gz' | sort | tail -n1)
listing=$(tar -tzf "$archive")
if ! grep -qx 'accounts.sqlite' <<<"$listing" || ! grep -q '^catalog-images/.' <<<"$listing"; then
	echo "archive content: $listing"; exit 1
fi
(cd "$home/backups" && sha256sum -c --quiet "$(basename "$archive").sha256")
echo "ok   $(basename "$archive")"

step "restore"
code=$(curl_site -X POST "$ORIGIN/api/auth/register" -H "Origin: $ORIGIN" -H 'Content-Type: application/json' \
	--data '{"email":"late@example.com","password":"late-account-password-1","confirmPassword":"late-account-password-1"}')
[[ $code == 201 ]] || { echo "register after backup: $code"; exit 1; }
[[ $(login_status) == 200 ]] || { echo "login before restore failed"; exit 1; }
sleep 1 # restore.sh takes a safety backup; keep its name different
ASSUME_YES=1 "$repo/deploy/bin/restore.sh" "$archive"
[[ $(login_status) == 401 ]] || { echo "account created after the backup must be gone"; exit 1; }
curl -sS --noproxy '*' --cacert "$home/ca.crt" --resolve "$SITE_HOST:443:127.0.0.1" "$ORIGIN/api/catalog" | grep -q 'Smoke product' \
	|| { echo "catalog not restored"; exit 1; }
docker compose exec -T -u www-data app sh -c 'ls -d /var/lib/topiary/.pre-restore-*' >/dev/null
echo "ok   restored; previous data kept in .pre-restore-*"

step "all CI stack checks passed"
