#!/usr/bin/env bash
# Deploys one image tag on the server, with automatic rollback.
#
#   deploy.sh sha-0123456789ab        (GHCR token, if needed, on stdin)
#
# Steps: pull image -> take compose/Caddy config from the image -> validate
# -> backup -> switch -> wait for health -> on failure return to the
# previous tag and config.
set -euo pipefail

TOPIARY_HOME=${TOPIARY_HOME:-/srv/topiary}
HEALTH_TIMEOUT=${HEALTH_TIMEOUT:-120}
KEEP_OLD_IMAGES=${KEEP_OLD_IMAGES:-2}

log() { printf '[deploy %s] %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

tag=${1:-}
[[ $tag =~ ^sha-[0-9a-f]{12}$ ]] || die "usage: deploy.sh sha-<12 hex>"

cd "$TOPIARY_HOME"
[[ -f .env ]] || die "$TOPIARY_HOME/.env is missing"

exec 9>"$TOPIARY_HOME/.deploy.lock"
flock -n 9 || die "another deploy is running"

env_get() { sed -n "s/^$1=//p" .env | tail -n1; }
env_set() { # values are validated by the caller
	if grep -q "^$1=" .env; then sed -i "s|^$1=.*|$1=$2|" .env; else printf '%s=%s\n' "$1" "$2" >> .env; fi
}

image_repo=$(env_get APP_IMAGE)
[[ $image_repo =~ ^ghcr\.io/[a-z0-9._/-]+$ ]] || die "APP_IMAGE in .env must be ghcr.io/<owner>/<repo> in lower case"
image="$image_repo:$tag"
prev_tag=$(env_get APP_TAG)

stage=$(mktemp -d)
registry_auth=""
cleanup() { rm -rf "$stage"; [[ -z $registry_auth ]] || rm -rf "$registry_auth"; }
trap cleanup EXIT

# Registry credentials exist only for this run (short-lived token from GitHub Actions).
token=""
if [[ ! -t 0 ]]; then IFS= read -r token || true; fi
if [[ -n $token ]]; then
	registry_auth=$(mktemp -d)
	export DOCKER_CONFIG=$registry_auth
	printf '%s' "$token" | docker login ghcr.io -u "${GHCR_USER:-github-actions}" --password-stdin >/dev/null
	token=""
fi

log "pulling $image"
docker pull -q "$image" >/dev/null

cid=$(docker create "$image")
docker cp "$cid:/opt/topiary/deploy/." "$stage/" >/dev/null
docker rm "$cid" >/dev/null

compose_new() { APP_TAG=$tag docker compose --project-directory "$TOPIARY_HOME" -f "$stage/compose.yaml" "$@"; }
compose_new config -q || die "compose.yaml from $image is invalid with this .env"

# Other images of the new stack (Caddy) are public; pull them now, because
# `up` below runs with --pull never.
caddy_image=""
while read -r img; do
	[[ $img == "$image" ]] && continue
	docker pull -q "$img" >/dev/null
	[[ $img == caddy:* ]] && caddy_image=$img
done < <(compose_new config --images)
[[ -n $caddy_image ]] || die "no caddy image in the new compose.yaml"

tls_mode=$(env_get TLS_MODE)
docker run --rm --network none -v "$stage/caddy:/etc/caddy:ro" \
	-e SITE_DOMAIN="$(env_get SITE_DOMAIN)" -e SITE_APEX_DOMAIN="$(env_get SITE_APEX_DOMAIN)" \
	-e ACME_EMAIL="$(env_get ACME_EMAIL)" -e TLS_MODE="${tls_mode:-acme}" \
	"$caddy_image" caddy validate --config /etc/caddy/Caddyfile >/dev/null 2>&1 \
	|| die "Caddyfile from $image does not validate"

first_deploy=false
[[ -f compose.yaml && -n $prev_tag ]] || first_deploy=true

if ! $first_deploy && [[ -n $(docker compose ps -q app 2>/dev/null) ]]; then
	log "pre-deploy backup"
	docker compose run --rm -T backup || die "pre-deploy backup failed; nothing changed"
fi

# Keep the running config for rollback.
if ! $first_deploy; then
	rm -rf .rollback && mkdir -p .rollback
	cp -a compose.yaml .rollback/compose.yaml
	cp -a caddy .rollback/caddy
fi

switch_to() { # <tag> <dir with compose.yaml and caddy/>
	local f
	install -m 0644 "$2/compose.yaml" compose.yaml.new && mv compose.yaml.new compose.yaml
	# Update files inside ./caddy instead of replacing the directory: the running
	# container has the directory itself bind-mounted.
	mkdir -p caddy
	for f in "$2"/caddy/*; do
		install -m 0644 "$f" "caddy/.$(basename "$f").new" && mv "caddy/.$(basename "$f").new" "caddy/$(basename "$f")"
	done
	env_set APP_TAG "$1"
	docker compose up -d --pull never --remove-orphans --wait --wait-timeout "$HEALTH_TIMEOUT" || return 1
	# Caddy is not recreated when only the Caddyfile changes.
	docker compose exec -T caddy caddy reload --config /etc/caddy/Caddyfile --force >/dev/null || return 1
}

log "switching ${prev_tag:-<none>} -> $tag"
if switch_to "$tag" "$stage"; then
	printf '%s %s ok\n' "$(date -u +%FT%TZ)" "$tag" >> releases.log
	log "deployed $tag"
else
	printf '%s %s failed\n' "$(date -u +%FT%TZ)" "$tag" >> releases.log
	docker compose logs --tail 80 app >&2 || true
	$first_deploy && die "first deploy of $tag failed; nothing to roll back to"
	log "rolling back to $prev_tag"
	switch_to "$prev_tag" .rollback || die "ROLLBACK FAILED, manual action required"
	die "deploy of $tag failed, rolled back to $prev_tag"
fi

# Keep the current and previous image plus a few older ones for manual rollback.
docker image ls "$image_repo" --format '{{.Tag}}' | grep -E '^sha-[0-9a-f]{12}$' \
	| grep -vx -e "$tag" -e "${prev_tag:-none}" | tail -n +"$((KEEP_OLD_IMAGES + 1))" \
	| while read -r old; do docker image rm "$image_repo:$old" >/dev/null || true; done
