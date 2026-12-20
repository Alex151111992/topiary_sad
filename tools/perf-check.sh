#!/usr/bin/env bash
# Performance and certificate check of a live site (read-only).
#
#   tools/perf-check.sh <base-url>
#
# For each key URL takes PERF_SAMPLES requests and measures the time to first byte.
# Fails when any request is not 200 or the median exceeds PERF_MAX_TTFB_MS.
# For https sites also checks the certificate: warns below SSL_WARN_DAYS, fails below SSL_FAIL_DAYS.
# Writes a Markdown table to $GITHUB_STEP_SUMMARY when it is set.
#
# Env: PERF_SAMPLES (5), PERF_MAX_TTFB_MS (1500), SSL_WARN_DAYS (21), SSL_FAIL_DAYS (7),
#      SMOKE_BASIC_AUTH (user:password for a protected staging)
set -uo pipefail

base=${1:?usage: perf-check.sh <base-url>}; base=${base%/}
samples=${PERF_SAMPLES:-5}
max_ttfb=${PERF_MAX_TTFB_MS:-1500}
warn_days=${SSL_WARN_DAYS:-21}
fail_days=${SSL_FAIL_DAYS:-7}
auth=()
if [[ -n ${SMOKE_BASIC_AUTH:-} ]]; then auth=(--user "$SMOKE_BASIC_AUTH"); fi
summary=${GITHUB_STEP_SUMMARY:-/dev/null}
failures=0

paths=(/ /api/catalog /api/health '/calculate.php?height=50&width=50&depth=50')

{
  echo "### Время ответа: $base"
  echo
  echo "| Адрес | Медиана TTFB, мс | Макс. TTFB, мс | Полный ответ (медиана), мс | Статусы |"
  echo "|---|---:|---:|---:|---|"
} | tee -a "$summary"

median() { sort -n | awk '{a[NR]=$1} END {if (NR == 0) print 0; else if (NR % 2) print a[(NR+1)/2]; else print int((a[NR/2]+a[NR/2+1])/2)}'; }

for path in "${paths[@]}"; do
  ttfb=() total=() codes=()
  for _ in $(seq 1 "$samples"); do
    out=$(curl -sS --max-time 20 "${auth[@]}" -o /dev/null -H 'Cache-Control: no-cache' \
      -w '%{http_code} %{time_starttransfer} %{time_total}' "$base$path" 2>/dev/null) || out="000 20 20"
    read -r code t1 t2 <<< "$out"
    codes+=("$code")
    ttfb+=("$(awk -v s="$t1" 'BEGIN {printf "%d", s * 1000}')")
    total+=("$(awk -v s="$t2" 'BEGIN {printf "%d", s * 1000}')")
  done
  med=$(printf '%s\n' "${ttfb[@]}" | median)
  max=$(printf '%s\n' "${ttfb[@]}" | sort -n | tail -1)
  med_total=$(printf '%s\n' "${total[@]}" | median)
  statuses=$(printf '%s\n' "${codes[@]}" | sort | uniq -c | awk '{printf "%s×%s ", $2, $1}')
  echo "| \`$path\` | $med | $max | $med_total | $statuses|" | tee -a "$summary"
  if grep -qv '^200$' < <(printf '%s\n' "${codes[@]}"); then
    echo "::error::$path answered ${statuses}"; failures=$((failures + 1))
  fi
  if (( med > max_ttfb )); then
    echo "::error::$path median TTFB ${med} ms is above ${max_ttfb} ms"; failures=$((failures + 1))
  fi
done

if [[ $base == https://* ]]; then
  hostport=${base#https://}; hostport=${hostport%%/*}
  host=${hostport%%:*}; port=443
  [[ $hostport == *:* ]] && port=${hostport##*:}
  end=$(openssl s_client -servername "$host" -connect "$host:$port" </dev/null 2>/dev/null |
        openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2)
  if [[ -z $end ]]; then
    echo "::error::could not read the TLS certificate of $host:$port"; failures=$((failures + 1))
  else
    days=$(( ($(date -u -d "$end" +%s) - $(date -u +%s)) / 86400 ))
    printf '\nСертификат %s: действует до %s (%s дн.)\n' "$host" "$end" "$days" | tee -a "$summary"
    if (( days < fail_days )); then
      echo "::error::certificate of $host expires in $days days"; failures=$((failures + 1))
    elif (( days < warn_days )); then
      echo "::warning::certificate of $host expires in $days days, check auto-renewal"
    fi
  fi
fi

if ((failures)); then echo "$failures problem(s)"; exit 1; fi
echo "performance OK"
