#!/bin/sh
set -eu

cd "$(dirname "$0")"

if [ -e .env ] || [ -L .env ]; then
  echo "Error: .env already exists; remove it only if you want to regenerate it." >&2
  exit 1
fi

if ! render_group=$(getent group render); then
  echo "Error: could not find the render group." >&2
  exit 1
fi

render_gid=$(printf '%s\n' "$render_group" | cut -d: -f3)
case $render_gid in
  ''|*[!0-9]*)
    echo "Error: the render group has an invalid GID." >&2
    exit 1
    ;;
esac

if command -v openssl >/dev/null 2>&1; then
  api_key=$(openssl rand -hex 24)
else
  api_key=$(head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n')
fi

{
  printf 'RENDER_GID=%s\n' "$render_gid"
  printf 'LLAMA_API_KEY=%s\n' "$api_key"
} > .env
mkdir -p models

echo "Created .env with RENDER_GID=$render_gid and a generated LLAMA_API_KEY."
echo
echo "Client setup (Pi):"
echo "  export LLAMA_BASE_URL=http://<this-host>:9931"
echo "  export LLAMA_API_KEY=$api_key"
echo
echo "Open WebUI will be at http://<this-host>:3000 — create the first account"
echo "there, which becomes admin. It holds the API key server-side, so browser"
echo "users never see it."
echo
echo "Next:"
echo "  1. scripts/check-host.sh      # preflight: RAM, GTT, model files, docker"
echo "  2. scripts/fetch-model.sh     # download models (~40 GB total)"
echo "  3. docker compose up -d"
