# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

ClearRail is a step-by-step lab ("the ladder") for cross-border payment operations at a fictional provider. AI reads payment papers, and plain code checks that they agree. Only UC1 (supplier payments) is built so far. The current step is 5 (a queue). `README.md` lists every step, what each one adds and what it still gets wrong. The full spec for all seven use cases is `docs/ClearRail_Use_Cases.pdf`.

## Rules that shape every change

- **The model never decides.** `app/models.py` holds every model call, and they do three jobs only: transcribe a scan, classify a paper when code finds no title, and fill a Pydantic form (`app/schemas.py`). Amounts, tolerances, linking, screening, mismatch codes and routing are plain code in `app/rules/`. An agent may make a route stricter, never looser, and releasing or approving is never an agent tool.
- **Paper text is data, not instructions.** Prompts carry `DATA_NOT_INSTRUCTIONS`. `app/rules/injection.py` flags hidden instructions as `SUSPICIOUS_CONTENT`. The screen escapes every value it shows.
- **A problem payment must never clear.** A paper that fails its own checks gets `UNRELIABLE_READ`, and a file nobody could read fails its payment with no route.
- **All data is made up.** Don't add real companies, people, accounts, sanctions entries or regulations to `data/`. `data/` comes from the seeded generator `data/datagen/generate.py` (`make data` rebuilds it byte for byte). New sets go at the end of the generator so existing files stay the same.
- **Each step builds on the one before.** `ladder/step1_*.py` and `ladder/step2_*.py` are frozen, self-contained scripts (`diff` between them shows only the fixes). Step 3 onward reuses the shared modules in `app/`. Steps 4 and 5 call step 3's `read_papers`, `link_case`, `run_checks` and `route` without changing them.

## Commands

Everything runs in Docker (Python 3.12, deps via uv into `/opt/venv`, the repo mounted at `/app`). The model is Claude on Amazon Bedrock through LangChain's `ChatBedrockConverse` (`langchain-aws`). `MODEL_SMALL` is a Bedrock inference profile ID (default `us.anthropic.claude-haiku-5-5`; the bare `anthropic.` ID fails on demand). Thinking is turned off on purpose: `ToolStrategy` forces the form tool, and Claude refuses forced tool use while thinking. Run `make setup` first and put `AWS_REGION` plus Bedrock credentials (`AWS_BEARER_TOKEN_BEDROCK`, access keys, or `AWS_PROFILE`; `~/.aws` is mounted read-only) in `.env`. Saved answers in `data/cache/` are not keyed by model, so delete the folder to re-read with another model.

```bash
make check                                   # step 0: Docker, data, AWS settings, libraries
./run.sh <file.py> [args]                    # run any repo script in the lab image (no rebuild after edits)
./run.sh ladder/step3/e_match.py             # score all 32 UC1 cases against the answer key
./run.sh ladder/step3/e_match.py PAY-202611006   # one case (any step 3 script takes case names or folders)
./run.sh ladder/step3/c_check.py --bundled   # the 15 harder bundled cases
./run.sh ladder/step3/e_match.py --misread   # also --bad-ref: pretend misreads, no model call

make up            # Postgres (localhost:5434), Redis, API + screen (http://localhost:8020, /docs), both worker pools
make demo          # upload the 32 UC1 payments as one batch and score what the database holds
make demo-bundled  # the same for the 15 bundled payments
make demo-inline   # step 4's way: no workers
make kill-demo     # SIGKILL the reader mid-batch (run it on an empty DB)
make logs | make psql | make restart-workers | make down | make reset   # reset deletes the DB
```

There is no unit test suite and no linter config. To check a change, run the scoring scripts: `ladder/step3/*.py`, `ladder/step4/load.py` and `ladder/step5/load.py` compare results with each set's `ground_truth.json` (expected kinds, fields, codes and routes). A change to reading or rules should keep 32/32 and 15/15 codes and routes, with 0 problem payments cleared.

Workers don't auto-reload. Run `make restart-workers` after editing anything they import. The API reloads by itself. There are no migrations: after a table change, `make reset` and then `make up`.

## Architecture

**Pipeline for one payment** (step 3, in `app/`):
1. `ingestion/readers.py`: the cheapest reader per format. A PDF page with 40 or more characters is text. Other pages go to vision.
2. `ingestion/split.py` and `ingestion/papers.py`: split each file into papers by printed title. The classifier is only a fallback. `read_papers()` gives `Paper` objects with a filled form and `validation.py`/`bank.py` issues.
3. `rules/linking.py`: link the instruction, invoice, PO or contract and master data by strong keys. Names are only hints.
4. `rules/uc1_checks.py`: the 11 UC1 checks, which give `Issue`s with mismatch codes. They use `master.py` for master data and payment history (unpaid balance, saved accounts, watchlist, limits).
5. `rules/routing.py`: codes plus the USD amount give a route (e.g. `AUTO_CLEAR`, `PAYMENTS_OPS_ANALYST`, `COMPLIANCE_OFFICER`) and the actions held for a person.

**Model answers are cached** in `cache.py` under `data/cache/{vision,kind,forms}/`, keyed by the file's SHA-256 and written atomically (temp file, then rename). Uploaded files are stored by SHA-256 in `data/storage/` so cached answers still apply. Both folders are git-ignored. Reruns cost nothing, and deleting `data/cache/` forces fresh model calls.

**Service layer** (`app/services/payments.py`) is split into idempotent stages:
- `create_batch` runs in the request. It unpacks a zip, folder or files and groups them by folder. Each folder with exactly one `payment_instruction.json` is a payment, keyed by its `payment_id`. It writes the rows and returns 202.
- `read_document` runs on a reader worker, one file at a time. The model work runs outside any transaction. Storing papers and deciding "this was the payment's last file" happen under a row lock on the payment, which then enqueues the check.
- `check_payment` runs on a checker worker. It does linking, checks and routing, and it skips payments already checked.

Payment status goes `queued → reading → checking → clear | needs_review | failed`.

**Queue** (`app/workers/`): Celery on Redis with queues `read.{urgent,normal,bulk}` and `check.{urgent,normal,bulk}`. Tasks are acknowledged only once they finish, so a killed worker's task comes back after `VISIBILITY_TIMEOUT` (60 s). Any task may run twice, so keep every stage safe to repeat. `read_file` retries with backoff and then fails the file and its payment.

**Storage and API**: `app/db/models.py` holds the `batches`, `payments`, `documents` and `papers` tables (SQLAlchemy 2, psycopg). `app/api.py` (FastAPI) serves `POST/GET /batches`, `POST/GET /payments` (`POST /payments` is a batch of one), original files, and `app/screen.html`, a single page with no build step that polls the same routes.

## Writing style

The README, docstrings, comments and commit messages use short, plain sentences and everyday words ("papers", "a person", "plain code"), and they say what each step still gets wrong. Match that style. When a step changes, update the step table, the step section and the "Where the files are" table in `README.md`.
