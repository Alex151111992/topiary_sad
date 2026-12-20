#!/usr/bin/env bash
# SCA for the runtime: is this PHP branch still getting security fixes?
#
#   tools/php-eol-check.sh <version> [--warn-only]
#
# <version>     e.g. 8.2 or 8.2.30 (only major.minor matters)
# --warn-only   report problems as warnings, never fail (used for informational checks)
#
# Data: https://endoflife.date/api/php.json, or a local copy in PHP_EOL_DATA (tests, offline runs).
# Fails when the branch is past its end of life, unless ALLOW_EOL_PHP=true.
# Warns when the end of life is less than PHP_EOL_WARN_DAYS (default 90) days away.
set -euo pipefail

version=${1:?usage: php-eol-check.sh <version> [--warn-only]}
warn_only=${2:-}
[[ $version =~ ^([0-9]+)\.([0-9]+) ]] || { echo "::error::'$version' is not a PHP version"; exit 2; }
cycle="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}"
warn_days=${PHP_EOL_WARN_DAYS:-90}

if [[ -n ${PHP_EOL_DATA:-} ]]; then
  data=$(cat "$PHP_EOL_DATA")
else
  data=$(curl -fsS --max-time 20 --retry 3 https://endoflife.date/api/php.json)
fi

eol=$(jq -r --arg c "$cycle" '.[] | select(.cycle == $c) | .eol' <<< "$data")
latest=$(jq -r --arg c "$cycle" '.[] | select(.cycle == $c) | .latest' <<< "$data")
# Branches worth moving to: no end of life within the warning window.
supported=$(jq -r --argjson d "$warn_days" '[.[] | select(.eol == false or (.eol | type == "string" and . > ((now + $d * 86400) | strftime("%Y-%m-%d")))) | .cycle] | join(", ")' <<< "$data")

problem() { # <message>
  if [[ $warn_only == --warn-only || ${ALLOW_EOL_PHP:-false} == true ]]; then
    echo "::warning::$1"
  else
    echo "::error::$1"; exit 1
  fi
}

if [[ -z $eol ]]; then
  problem "PHP $cycle is unknown to endoflife.date (supported now: $supported)"
  exit 0
fi
if [[ $eol == false ]]; then
  echo "PHP $cycle: supported, no end-of-life date yet (latest $latest)"
  exit 0
fi

today=$(date -u +%F)
days_left=$(( ($(date -u -d "$eol" +%s) - $(date -u -d "$today" +%s)) / 86400 ))
if (( days_left <= 0 )); then
  problem "PHP $cycle reached end of life on $eol and gets no security fixes. Upgrade the hosting to one of: $supported"
elif (( days_left <= warn_days )); then
  echo "::warning::PHP $cycle reaches end of life on $eol ($days_left days left). Plan the upgrade to one of: $supported"
else
  echo "PHP $cycle: security support until $eol ($days_left days left, latest $latest)"
fi
