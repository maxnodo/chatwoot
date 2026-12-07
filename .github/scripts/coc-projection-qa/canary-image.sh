#!/usr/bin/env bash
set -euo pipefail
qa_dir=$(cd -- "$(dirname -- "$0")" && pwd)
source "$qa_dir/projection-env.sh"

image=${1:?Usage: canary-image.sh ghcr.io/maxnodo/chatwoot@sha256:<digest> <commit SHA> [version]}
expected_sha=${2:?Expected full Git commit SHA is required}
expected_version=${3:-4.20.2}
[[ $image =~ ^ghcr\.io/maxnodo/chatwoot@sha256:[a-f0-9]{64}$ ]] || { echo 'An immutable Nodo Chatwoot registry digest is required.' >&2; exit 2; }
[[ $expected_sha =~ ^[a-f0-9]{40}$ ]] || { echo 'The full expected Git SHA is required.' >&2; exit 2; }

stage_timeout=${CANARY_STAGE_TIMEOUT:-210}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/nodo-image-canary.XXXXXX")
canary_id=${scratch##*/}
network="$canary_id-net"
storage="$canary_id-storage"
pg="$canary_id-pg"
redis="$canary_id-redis"
web="$canary_id-web"
worker="$canary_id-worker"
bootstrap="$canary_id-bootstrap"
fixture="$canary_id-fixture"
identity_check="$canary_id-image-sha"
label="com.nodo.canary=$canary_id"
database=chatwoot_image_canary
stage=preflight

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  set +e
  if [ "$status" -ne 0 ]; then
    printf 'FAIL stage=%s status=%s\n' "$stage" "$status" >&2
    for target in "$pg" "$redis" "$web" "$worker" "$bootstrap" "$fixture"; do
      if [ "$(docker inspect --type container -f '{{index .Config.Labels "com.nodo.canary"}}' "$target" 2>/dev/null)" = "$canary_id" ]; then
        printf '%s\n' "$target"
        docker inspect --type container -f 'state={{.State.Status}} oom={{.State.OOMKilled}} exit={{.State.ExitCode}} image={{.Image}}' "$target" 2>/dev/null
        docker logs --tail 16 "$target" 2>&1
      fi
    done
  fi
  local dirty=0
  for target in "$identity_check" "$fixture" "$bootstrap" "$worker" "$web" "$redis" "$pg"; do
    if [ "$(docker inspect --type container -f '{{index .Config.Labels "com.nodo.canary"}}' "$target" 2>/dev/null)" = "$canary_id" ]; then
      if [ "$(docker inspect --type container -f '{{.State.Running}}' "$target" 2>/dev/null)" = true ]; then
        timeout -k 2 24 docker stop --time 5 "$target" >/dev/null || dirty=1
      fi
      if [ "$(docker inspect --type container -f '{{index .Config.Labels "com.nodo.canary"}}' "$target" 2>/dev/null)" = "$canary_id" ]; then
        timeout -k 2 15 docker rm --volumes "$target" >/dev/null || dirty=1
      fi
    fi
  done
  if [ "$(docker network inspect -f '{{index .Labels "com.nodo.canary"}}' "$network" 2>/dev/null)" = "$canary_id" ]; then
    timeout -k 2 12 docker network rm "$network" >/dev/null || dirty=1
  fi
  if [ "$(docker volume inspect -f '{{index .Labels "com.nodo.canary"}}' "$storage" 2>/dev/null)" = "$canary_id" ]; then
    timeout -k 2 15 docker volume rm "$storage" >/dev/null || dirty=1
  fi
  local remaining_containers remaining_networks remaining_volumes
  if ! remaining_containers=$(timeout -k 2 12 docker ps -aq --filter "label=$label") ||
     ! remaining_networks=$(timeout -k 2 12 docker network ls -q --filter "label=$label") ||
     ! remaining_volumes=$(timeout -k 2 12 docker volume ls -q --filter "label=$label") ||
     [ -n "$remaining_containers$remaining_networks$remaining_volumes" ]; then
    dirty=1
  fi
  if [ "$dirty" -eq 0 ]; then
    printf 'Cleanup passed for %s\n' "$canary_id"
  else
    printf 'Cleanup requires inspection for %s\n' "$canary_id" >&2
    [ "$status" -ne 0 ] || status=1
  fi
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

printf 'Candidate requested before startup: %s\n' "$image"
printf 'Expected checkout: %s\n' "$expected_sha"
docker info --format 'Docker host {{.Architecture}} cpus={{.NCPU}} ram={{.MemTotal}}'
timeout -k 3 320 docker pull --platform linux/amd64 "$image"
platform=$(docker image inspect "$image" --format '{{.Os}}/{{.Architecture}}')
[ "$platform" = linux/amd64 ]
docker image inspect "$image" --format '{{range .RepoDigests}}{{println .}}{{end}}' | grep -Fx "$image"
image_id=$(docker image inspect "$image" --format '{{.Id}}')
printf 'Candidate Docker image ID: %s platform=%s\n' "$image_id" "$platform"
actual_sha=$(timeout -k 3 30 docker run --rm --name "$identity_check" --label "$label" \
  --pull=never --platform linux/amd64 --network none --entrypoint cat "$image" /app/.git_sha)
[ "$actual_sha" = "$expected_sha" ]
printf 'Image checkout matched: %s\n' "$actual_sha"

stage=isolated-services
pg_image=${CANARY_PG_IMAGE:-pgvector/pgvector:pg17}
redis_image=${CANARY_REDIS_IMAGE:-redis:alpine}
docker image inspect "$pg_image" >/dev/null 2>&1 || timeout -k 3 130 docker pull "$pg_image"
docker image inspect "$redis_image" >/dev/null 2>&1 || timeout -k 3 90 docker pull "$redis_image"
pg_id=$(docker image inspect "$pg_image" --format '{{.Id}}')
redis_id=$(docker image inspect "$redis_image" --format '{{.Id}}')
docker network create --internal --label "$label" "$network" >/dev/null
docker volume create --label "$label" "$storage" >/dev/null
[ "$(docker network inspect --format '{{.Internal}}' "$network")" = true ]
docker run -d --pull=never --name "$pg" --label "$label" --network "$network" --network-alias postgres \
  --tmpfs /var/lib/postgresql/data:rw,size=256m -e POSTGRES_DB="$database" -e POSTGRES_HOST_AUTH_METHOD=trust "$pg_id" >/dev/null
docker run -d --pull=never --name "$redis" --label "$label" --network "$network" --network-alias redis \
  "$redis_id" redis-server --save '' --appendonly no >/dev/null
for ((attempt=1; attempt<=45; attempt++)); do
  if docker exec "$pg" pg_isready -h 127.0.0.1 -U postgres -d "$database" >/dev/null 2>&1 &&
     [ "$(docker exec "$redis" redis-cli PING 2>/dev/null)" = PONG ]; then
    break
  fi
  sleep 2
done
[ "$attempt" -le 45 ]
docker exec "$pg" psql -U postgres -d "$database" -Atc "SELECT 'Isolated PostgreSQL ' || current_setting('server_version')"
[ "$(docker exec "$pg" psql -U postgres -d "$database" -Atc "SELECT current_setting('server_version_num')::int / 10000")" = 17 ]
printf 'Internal network and Redis ready: %s\n' "$network"

app_args=(--init --pull=never --platform linux/amd64 --label "$label" --network "$network"
  --mount "type=volume,source=$storage,target=/app/storage"
  -e RAILS_ENV=production -e NODE_ENV=production -e INSTALLATION_ENV=docker -e ACTIVE_STORAGE_SERVICE=local
  -e POSTGRES_HOST=postgres -e POSTGRES_PORT=5432 -e POSTGRES_USERNAME=postgres -e POSTGRES_DATABASE="$database"
  -e REDIS_URL=redis://redis:6379 -e SECRET_KEY_BASE=coc-image-canary-only-fixture-key
  -e FRONTEND_URL=http://127.0.0.1:3000 -e RAILS_LOG_TO_STDOUT=true -e RAILS_MAX_THREADS=2 -e SIDEKIQ_CONCURRENCY=1)

stage=schema
timeout -k 5 "$stage_timeout" docker run --rm "${app_args[@]}" --name "$bootstrap" "$image" \
  bundle exec rails db:chatwoot_prepare
docker exec "$pg" psql -v ON_ERROR_STOP=1 -U postgres -d "$database" -Atc \
  "SELECT extname || '=' || extversion FROM pg_extension WHERE extname='vector';
   SELECT pg_get_indexdef(indexrelid) || ' valid=' || indisvalid FROM pg_index
   WHERE indexrelid='index_messages_on_conv_account_message_id_desc'::regclass AND indisvalid;" >"$scratch/schema.log"
grep -E '^vector=[0-9.]+' "$scratch/schema.log"
grep -Fx 'CREATE INDEX index_messages_on_conv_account_message_id_desc ON public.messages USING btree (conversation_id, account_id, id DESC) valid=true' "$scratch/schema.log"

stage=fixture
timeout -k 5 "$stage_timeout" docker run -i --rm "${app_args[@]}" --name "$fixture" \
  -e HIST2_CONFIG_KEY="$HIST2_CONFIG_KEY" -e HIST2_CONFIG_VALUE="$HIST2_CONFIG_VALUE" "$image" \
  bundle exec rails runner - <"$qa_dir/projection-fixture.rb" >"$scratch/fixture.log" 2>&1 ||
  { tail -32 "$scratch/fixture.log" >&2; false; }
fixture_json=$(sed -n 's/^HIST2_PROJECTION_FIXTURE=//p' "$scratch/fixture.log")
[ -n "$fixture_json" ]
printf 'Synthetic projection fixture installed for isolated source and destination\n'

stage=web-and-sidekiq
docker run -d "${app_args[@]}" --name "$web" "$image" >/dev/null
docker run -d "${app_args[@]}" --name "$worker" "$image" bundle exec sidekiq -C config/sidekiq.yml >/dev/null
for target in "$web" "$worker"; do
  [ "$(docker inspect -f '{{.Image}}' "$target")" = "$image_id" ]
  [ "$(docker inspect -f '{{.Config.Image}}' "$target")" = "$image" ]
  printf '%s uses %s\n' "$target" "$image_id"
done

stage=web-api
message_count_before=$(docker exec "$pg" psql -U postgres -d "$database" -Atc 'SELECT count(*) FROM messages')
local_count_before=$(docker exec "$pg" psql -U postgres -d "$database" -Atc 'SELECT count(*) FROM messages WHERE account_id=82 AND conversation_id=8201')
[ "$local_count_before" = 222 ]
timeout -k 5 "$stage_timeout" docker exec -i \
  -e HIST2_PROJECTION_FIXTURE="$fixture_json" -e CANARY_STAGE_TIMEOUT="$stage_timeout" -e CANARY_EXPECTED_VERSION="$expected_version" \
  -e HIST2_CAPABILITY_PATH="$HIST2_CAPABILITY_PATH" -e HIST2_HISTORY_SUFFIX="$HIST2_HISTORY_SUFFIX" -e HIST2_AUDIO_PATTERN="$HIST2_AUDIO_PATTERN" \
  "$web" node --input-type=module - <"$qa_dir/projection-probe.mjs"
[ "$(docker exec "$pg" psql -U postgres -d "$database" -Atc 'SELECT count(*) FROM messages')" = "$message_count_before" ]
[ "$(docker exec "$pg" psql -U postgres -d "$database" -Atc 'SELECT count(*) FROM messages WHERE account_id=82 AND conversation_id=8201')" = 222 ]
printf 'Archive reads created no messages and retained 222 destination messages\n'

stage=future-projection
timeout -k 5 "$stage_timeout" docker run -i --rm "${app_args[@]}" --name "$fixture" \
  -e HIST2_PROJECTION_FUTURE=1 "$image" bundle exec rails runner - <"$qa_dir/projection-fixture.rb" >"$scratch/future.log" 2>&1 ||
  { tail -32 "$scratch/future.log" >&2; false; }
future_id=$(sed -n 's/^HIST2_FUTURE=\([0-9][0-9]*\)$/\1/p' "$scratch/future.log")
[[ $future_id =~ ^[0-9]+$ ]]
expected_message_count=$((message_count_before + 1))
[ "$(docker exec "$pg" psql -U postgres -d "$database" -Atc 'SELECT count(*) FROM messages')" = "$expected_message_count" ]
timeout -k 5 "$stage_timeout" docker exec -i \
  -e HIST2_PROJECTION_FIXTURE="$fixture_json" -e HIST2_FUTURE_ID="$future_id" \
  -e CANARY_STAGE_TIMEOUT="$stage_timeout" -e CANARY_EXPECTED_VERSION="$expected_version" \
  -e HIST2_CAPABILITY_PATH="$HIST2_CAPABILITY_PATH" -e HIST2_HISTORY_SUFFIX="$HIST2_HISTORY_SUFFIX" -e HIST2_AUDIO_PATTERN="$HIST2_AUDIO_PATTERN" \
  "$web" node --input-type=module - <"$qa_dir/projection-probe.mjs"
[ "$(docker exec "$pg" psql -U postgres -d "$database" -Atc 'SELECT count(*) FROM messages')" = "$expected_message_count" ]
[ "$(docker exec "$pg" psql -U postgres -d "$database" -Atc 'SELECT count(*) FROM messages WHERE account_id=82 AND conversation_id=8201')" = 222 ]
printf 'The one source insertion is the only new message and destination still has 222 messages\n'

stage=sidekiq-heartbeat
for ((attempt=1; attempt<=35; attempt++)); do
  process_id=$(docker exec "$redis" redis-cli --raw SMEMBERS processes)
  if [ -n "$process_id" ]; then
    first_beat=$(docker exec "$redis" redis-cli --raw HGET "$process_id" beat)
    if [ -n "$first_beat" ]; then
      sleep 7
      second_beat=$(docker exec "$redis" redis-cli --raw HGET "$process_id" beat)
      if [ -n "$second_beat" ] && [ "$second_beat" != "$first_beat" ]; then
        printf 'Sidekiq Redis heartbeat advanced: %s -> %s\n' "$first_beat" "$second_beat"
        break
      fi
    fi
  fi
  sleep 2
done
[ "$attempt" -le 35 ]
for target in "$web" "$worker"; do
  [ "$(docker inspect -f '{{.State.Running}} {{.State.OOMKilled}} {{.RestartCount}}' "$target")" = 'true false 0' ]
done
stage=complete
printf 'PASS isolated canary digest=%s checkout=%s\n' "$image" "$actual_sha"
