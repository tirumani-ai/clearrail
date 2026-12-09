#!/bin/sh
# Run a Python file inside the ClearRail lab image.
#   ./run.sh check.py
#   ./run.sh some_step.py data/uc1_supplier_payments/PAY-202611001
cd "$(dirname "$0")" || exit 1
[ -f .env ] || cp .env.example .env
docker build -q -t clearrail:lab . >/dev/null || { echo "Docker build failed: is Docker Desktop running?"; exit 1; }
# An AWS profile in ~/.aws (AWS_PROFILE in .env) reaches the container read-only.
[ -d "$HOME/.aws" ] && AWS_DIR="-v $HOME/.aws:/root/.aws:ro"
# shellcheck disable=SC2086
exec docker run --rm --env-file .env $AWS_DIR -v "$PWD:/app" -w /app -e PYTHONPATH=/app clearrail:lab python "$@"
