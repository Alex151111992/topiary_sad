#!/usr/bin/env bash
# Sends a short pipeline report to Telegram. Does nothing when the bot is not configured.
#
#   tools/notify-telegram.sh "<text>"
#
# Env: TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID (repository secrets).
set -euo pipefail

text=${1:?message text required}
if [[ -z ${TELEGRAM_BOT_TOKEN:-} || -z ${TELEGRAM_CHAT_ID:-} ]]; then
  echo "Telegram is not configured (TELEGRAM_BOT_TOKEN / TELEGRAM_CHAT_ID), skipping"
  exit 0
fi

# The token is part of the API path; curl does not print URLs on errors and Actions masks secrets.
if curl -sS --fail --max-time 15 -o /dev/null \
  --data-urlencode "chat_id=$TELEGRAM_CHAT_ID" \
  --data-urlencode "text=$text" \
  --data-urlencode "disable_web_page_preview=true" \
  "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage"; then
  echo "Telegram notification sent"
else
  # A broken notifier must not fail the pipeline it reports on.
  echo "::warning::Telegram notification failed"
fi
