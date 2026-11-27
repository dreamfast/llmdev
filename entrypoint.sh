#!/bin/bash
set -e

# Ensure persistent volume subdirs exist (the llmdev-local volume may have
# been initialized by an older image without these). Idempotent and safe.
mkdir -p /home/user/.local/bin \
         /home/user/.local/cargo \
         /home/user/.local/composer \
         /home/user/.local/go/bin \
         /home/user/.local/cache \
         /home/user/.local/state/bash 2>/dev/null || true

if [ -d /home/user/.gnupg-ro ]; then
  cp -a /home/user/.gnupg-ro /tmp/.gnupg
  chmod -R 700 /tmp/.gnupg
  export GNUPGHOME=/tmp/.gnupg
  if [ -f /tmp/.gnupg/public-keys.asc ]; then
    gpg --batch --import /tmp/.gnupg/public-keys.asc 2>/dev/null || true
  fi
fi

case "${LLMDEV_AGENT:-pi}" in
  shell)     exec /bin/bash "$@" ;;
  pi|*)      exec pi "$@" ;;
esac
