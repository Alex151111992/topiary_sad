#!/usr/bin/env bash
# CI side of the deploy. Runs on the GitHub runner.
#
#   ci-ssh.sh setup                 validate config, write SSH key/config, render env block
#   ci-ssh.sh upload <artifact>     copy artifact + remote-deploy.sh to $DEPLOY_HOME/incoming/<run>
#   ci-ssh.sh remote plan|deploy|rollback|status|php-version
#   ci-ssh.sh cleanup               remove the upload dir on the server and the local key
#
# Inputs come from the GitHub Environment (vars/secrets), passed as env variables:
#   SSH_HOST SSH_PORT SSH_USER SSH_PRIVATE_KEY SSH_KNOWN_HOSTS
#   DOCROOT DEPLOY_HOME SITE_URL [AUTH_DB_PATH] [PHP_BIN] [MANAGE_PHP_ENV]
#   if MANAGE_PHP_ENV=true: SITE_ORIGIN VK_CLIENT_ID VK_REDIRECT_URI CALLBACK_MAIL_FROM CALLBACK_MAIL_TO [PHP_VALUES]
set -euo pipefail

die() { echo "::error::$*" >&2; exit 1; }
work=${RUNNER_TEMP:?}/deploy
cfg=$work/ssh_config
run_dir=${DEPLOY_HOME:-}/incoming/${GITHUB_RUN_ID:?}-${GITHUB_RUN_ATTEMPT:-1}
path_re='^/[A-Za-z0-9._/-]+$'

ssh_t() { ssh -F "$cfg" target "$@"; }
# Upload through the SSH stream itself: works even where SFTP/scp is disabled.
put() { # <local file> <remote dir>
  # shellcheck disable=SC2029,SC2094  # remote path is validated; local and remote files differ
  ssh_t "cat > '$2/$(basename "$1")'" < "$1"
}

case ${1:-} in
  setup)
    mkdir -p "$work"; chmod 700 "$work"
    for v in SSH_HOST SSH_USER SSH_PRIVATE_KEY SSH_KNOWN_HOSTS DOCROOT DEPLOY_HOME SITE_URL; do
      [[ -n ${!v:-} ]] || die "$v is not set for this environment"
    done
    [[ $SSH_HOST =~ ^[A-Za-z0-9.-]+$ ]] || die "SSH_HOST must be a host name or IPv4 address"
    [[ $SSH_USER =~ ^[A-Za-z0-9._-]+$ ]] || die "SSH_USER has unexpected characters"
    [[ ${SSH_PORT:-22} =~ ^[0-9]{1,5}$ ]] || die "SSH_PORT must be a number"
    for v in DOCROOT DEPLOY_HOME AUTH_DB_PATH PHP_BIN; do
      [[ -z ${!v:-} || ${!v} =~ $path_re ]] || die "$v must be an absolute path of [A-Za-z0-9._/-]"
    done
    [[ $SITE_URL =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?$ ]] || die "SITE_URL must be https://host without a trailing slash"

    printf '%s\n' "$SSH_PRIVATE_KEY" > "$work/key"; chmod 600 "$work/key"
    printf '%s\n' "$SSH_KNOWN_HOSTS" > "$work/known_hosts"
    cat > "$cfg" <<EOF
Host target
  HostName $SSH_HOST
  Port ${SSH_PORT:-22}
  User $SSH_USER
  IdentityFile $work/key
  IdentitiesOnly yes
  UserKnownHostsFile $work/known_hosts
  StrictHostKeyChecking yes
  BatchMode yes
  ConnectTimeout 15
  ServerAliveInterval 15
  ServerAliveCountMax 4
EOF
    : > "$work/htaccess-env.conf"
    if [[ ${MANAGE_PHP_ENV:-false} == true ]]; then
      for v in SITE_ORIGIN VK_CLIENT_ID VK_REDIRECT_URI CALLBACK_MAIL_FROM CALLBACK_MAIL_TO AUTH_DB_PATH; do
        val=${!v:-}
        [[ -n $val ]] || die "MANAGE_PHP_ENV=true requires $v"
        [[ $val =~ ^[A-Za-z0-9@:/._+-]+$ ]] || die "$v has characters not allowed in SetEnv"
        printf 'SetEnv %s "%s"\n' "$v" "$val" >> "$work/htaccess-env.conf"
      done
      [[ $SITE_ORIGIN == "$SITE_URL" ]] || die "SITE_ORIGIN ($SITE_ORIGIN) must equal SITE_URL ($SITE_URL)"
      # Optional PHP limits, e.g. "upload_max_filesize=4M post_max_size=30M max_file_uploads=7".
      # php_value works only where PHP runs as an Apache module; elsewhere it gives HTTP 500.
      for pair in ${PHP_VALUES:-}; do
        [[ $pair =~ ^([a-z_.]+)=([A-Za-z0-9]+)$ ]] || die "PHP_VALUES entry '$pair' must look like name=value"
        printf 'php_value %s %s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" >> "$work/htaccess-env.conf"
      done
    fi
    ssh_t true || die "SSH connection failed (check key, known_hosts, host, port)"
    echo "SSH OK: $SSH_USER@$SSH_HOST"
    ;;
  upload)
    artifact=${2:?artifact path}
    ssh_t "mkdir -p '$run_dir' && chmod 700 '$run_dir'"
    for f in "$artifact" "$(dirname "$0")/remote-deploy.sh" "$work/htaccess-env.conf"; do put "$f" "$run_dir"; done
    basename "$artifact" > "$work/artifact-name"
    ;;
  remote)
    action=${2:?plan|deploy|rollback|status|php-version}
    envs="DOCROOT='$DOCROOT' DEPLOY_HOME='$DEPLOY_HOME' AUTH_DB_PATH='${AUTH_DB_PATH:-}' PHP_BIN='${PHP_BIN:-php}'"
    case $action in
      plan|deploy)
        envconf=''
        [[ -s $work/htaccess-env.conf ]] && envconf="'$run_dir/htaccess-env.conf'"
        # shellcheck disable=SC2029  # values are validated above and must expand locally
        ssh_t "$envs bash '$run_dir/remote-deploy.sh' $action '$run_dir/$(cat "$work/artifact-name")' $envconf";;
      rollback|status)
        # rollback may run from a separate workflow without an upload
        ssh_t "mkdir -p '$run_dir'"
        put "$(dirname "$0")/remote-deploy.sh" "$run_dir"
        # shellcheck disable=SC2029
        ssh_t "$envs bash '$run_dir/remote-deploy.sh' $action";;
      php-version)
        # The CLI binary the deploy uses; set PHP_BIN to the same version the site runs on.
        # shellcheck disable=SC2016,SC2029  # PHP code; PHP_BIN is validated above
        ssh_t "'${PHP_BIN:-php}' -r 'echo PHP_VERSION;'";;
      *) die "unknown remote action $action";;
    esac
    ;;
  cleanup)
    if [[ -f $cfg ]]; then ssh_t "rm -rf '$run_dir'" || true; fi
    rm -rf "$work"
    ;;
  *) die "usage: ci-ssh.sh setup|upload|remote|cleanup";;
esac
