#!/usr/bin/env bash
set -euo pipefail

qa=$(cd -- "$(dirname -- "$0")" && pwd)
read -r image expected_sha < "$qa/candidate.txt"
[[ $image =~ ^ghcr[.]io/maxnodo/chatwoot@sha256:[a-f0-9]{64}$ && $expected_sha =~ ^[a-f0-9]{40}$ ]]
git merge-base --is-ancestor "$expected_sha" HEAD
if git diff --name-only "$expected_sha" HEAD | grep -Ev '^([.]github/workflows/nodo-coc-respuesta-image-canary[.]yml|qa/coc-respuesta-image/[^/]+)$'; then
  printf 'Unexpected delta from the product commit
' >&2
  exit 1
fi

scratch=$(mktemp -d "${TMPDIR:-/tmp}/nodo-r1-canary.XXXXXX")
run_id=${scratch##*/}
label="com.nodo.canary=$run_id"
network="$run_id-net"
browser_network="$run_id-browser"
storage="$run_id-storage"
pg="$run_id-pg"
redis="$run_id-redis"
meta="$run_id-meta"
web="$run_id-web"
worker="$run_id-worker"
relay="$run_id-relay"
check="$run_id-image-check"
bootstrap="$run_id-bootstrap"
fixture="$run_id-fixture"
database=nodo_reply_image_canary
stage=identity

cleanup() {
  local status=$?
  trap - EXIT INT TERM
  set +e
  if [ "$status" -ne 0 ]; then
    printf 'FAIL stage=%s\n' "$stage" >&2
    for name in "$bootstrap" "$fixture" "$web" "$worker" "$meta" "$relay"; do
      docker logs --tail 22 "$name" 2>&1 || true
    done
  fi
  local dirty=0
  for name in "$check" "$bootstrap" "$fixture" "$worker" "$web" "$pg" "$redis" "$meta" "$relay"; do
    if [[ $(docker inspect --type container -f '{{index .Config.Labels "com.nodo.canary"}}' "$name" 2>/dev/null) == "$run_id" ]]; then
      timeout -k 2 15 docker rm -fv "$name" >/dev/null || dirty=1
    fi
  done
  docker network inspect "$network" >/dev/null 2>&1 && timeout 15 docker network rm "$network" >/dev/null
  docker network inspect "$browser_network" >/dev/null 2>&1 && timeout 15 docker network rm "$browser_network" >/dev/null
  docker volume inspect "$storage" >/dev/null 2>&1 && timeout 15 docker volume rm "$storage" >/dev/null
  [[ -z $(docker ps -aq --filter "label=$label") ]] || dirty=1
  [[ -z $(docker network ls -q --filter "label=$label") ]] || dirty=1
  [[ -z $(docker volume ls -q --filter "label=$label") ]] || dirty=1
  if [[ $dirty -ne 0 ]]; then
    printf 'FAIL canary cleanup\n' >&2
    status=1
  else
    printf 'Canary resources removed\n'
  fi
  rm -f "$scratch/fixture.log"
  rmdir "$scratch"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

docker info --format 'Docker {{.Architecture}} cpus={{.NCPU}} ram={{.MemTotal}}'
timeout -k 5 300 docker pull --platform linux/amd64 "$image"
[[ $(docker image inspect -f '{{.Os}}/{{.Architecture}}' "$image") == linux/amd64 ]]
docker image inspect -f '{{range .RepoDigests}}{{println .}}{{end}}' "$image" | grep -Fx "$image"
image_id=$(docker image inspect -f '{{.Id}}' "$image")
actual_sha=$(docker run --rm --pull=never --platform linux/amd64 --network none --name "$check" --label "$label" --entrypoint cat "$image" /app/.git_sha)
[[ $actual_sha == "$expected_sha" ]]
printf 'Immutable platform digest verified %s production checkout %s\n' "$image" "$actual_sha"

stage=isolated-services
timeout -k 5 130 docker pull pgvector/pgvector:pg17
timeout -k 5 130 docker pull redis:7-alpine
timeout -k 5 130 docker pull python:3.12-alpine
docker network create --internal --label "$label" "$network" >/dev/null
[[ $(docker network inspect -f '{{.Internal}}' "$network") == true ]]
docker network create --label "$label" "$browser_network" >/dev/null
docker volume create --label "$label" "$storage" >/dev/null
docker run -d --pull=never --name "$pg" --label "$label" --network "$network" --network-alias postgres \
  --tmpfs /var/lib/postgresql/data:rw,size=256m -e POSTGRES_DB="$database" -e POSTGRES_HOST_AUTH_METHOD=trust pgvector/pgvector:pg17 >/dev/null
docker run -d --pull=never --name "$redis" --label "$label" --network "$network" --network-alias redis \
  redis:7-alpine redis-server --save '' --appendonly no >/dev/null
docker run -d --pull=never --name "$meta" --label "$label" --network "$network" --network-alias meta \
  --mount "type=bind,source=$qa/meta.py,target=/emulator.py,readonly" python:3.12-alpine python /emulator.py >/dev/null
for ((attempt=1; attempt<=40; attempt++)); do
  if docker exec "$pg" pg_isready -h 127.0.0.1 -U postgres -d "$database" >/dev/null 2>&1 &&
     [[ $(docker exec "$redis" redis-cli PING 2>/dev/null) == PONG ]]; then
    break
  fi
  sleep 2
done
[[ $attempt -le 40 ]]
[[ $(docker exec "$pg" psql -U postgres -d "$database" -Atc 'SELECT current_setting($$server_version_num$$)::int / 10000') == 17 ]]
printf 'PostgreSQL 17, Redis and Meta emulator isolated on %s\n' "$network"

app_args=(--init --pull=never --platform linux/amd64 --label "$label" --network "$network"
  --mount "type=volume,source=$storage,target=/app/storage"
  -e RAILS_ENV=production -e NODE_ENV=production -e INSTALLATION_ENV=docker -e ACTIVE_STORAGE_SERVICE=local
  -e POSTGRES_HOST=postgres -e POSTGRES_PORT=5432 -e POSTGRES_USERNAME=postgres -e POSTGRES_DATABASE="$database"
  -e REDIS_URL=redis://redis:6379 -e SECRET_KEY_BASE=nodo-reply-image-canary-synthetic-only
  -e FRONTEND_URL=http://127.0.0.1:5312 -e RAILS_LOG_TO_STDOUT=true -e RAILS_MAX_THREADS=2 -e SIDEKIQ_CONCURRENCY=1
  -e WEB_CONCURRENCY=1 -e WHATSAPP_CLOUD_BASE_URL=http://meta:5135)

stage=schema-and-fixture
timeout -k 5 130 docker run --rm "${app_args[@]}" --name "$bootstrap" "$image" bundle exec rails db:chatwoot_prepare
timeout -k 5 130 docker run -i --rm "${app_args[@]}" --name "$fixture" "$image" bundle exec rails runner - \
  < "$qa/fixture.rb" > "$scratch/fixture.log" 2>&1 || { cat "$scratch/fixture.log" >&2; false; }
grep -Fx 'Synthetic archive, three roles and audio ready' "$scratch/fixture.log"

stage=web-and-sidekiq
docker run -d "${app_args[@]}" --name "$web" --network-alias web "$image" >/dev/null
docker run -d "${app_args[@]}" --name "$worker" "$image" bundle exec sidekiq -C config/sidekiq.yml >/dev/null
docker run -d --pull=never --name "$relay" --label "$label" --network "$browser_network" -p 127.0.0.1:5312:5312 \
  --mount "type=bind,source=$qa/relay.py,target=/relay.py,readonly" python:3.12-alpine python /relay.py >/dev/null
docker network connect "$network" "$relay"
[[ $(docker port "$relay" 5312/tcp) == '127.0.0.1:5312' ]]
for name in "$web" "$worker"; do
  [[ $(docker inspect -f '{{.Image}}' "$name") == "$image_id" && $(docker inspect -f '{{.Config.Image}}' "$name") == "$image" ]]
  [[ $(docker exec "$name" cat /app/.git_sha) == "$expected_sha" ]]
  [[ $(docker inspect -f '{{range $network, $details := .NetworkSettings.Networks}}{{$network}}{{end}}' "$name") == "$network" ]]
done
health_status=
for ((attempt=1; attempt<=60; attempt++)); do
  if curl --fail --silent --max-time 2 http://127.0.0.1:5312/health >/dev/null &&
     [[ $(docker exec "$redis" redis-cli --raw SCARD processes) == 1 ]] &&
     health_status=$(curl --fail --silent --max-time 4 http://127.0.0.1:5312/api) &&
     node -e 'const x = JSON.parse(process.argv[1]); process.exit(x.version === "4.20.2" && x.data_services === "ok" && x.queue_services === "ok" ? 0 : 1)' "$health_status"; then
    break
  fi
  sleep 2
done
if [[ $attempt -gt 60 ]]; then
  printf 'Version, DB or queue not ready: %s
' "$health_status" >&2
  exit 1
fi
printf 'Health version/DB/queue verified on attempt %s
' "$attempt"
worker_id=$(docker exec "$redis" redis-cli --raw SMEMBERS processes)
first_beat=$(docker exec "$redis" redis-cli --raw HGET "$worker_id" beat)

stage=browser-and-delivery
R1_CANARY_ORIGIN=http://127.0.0.1:5312 timeout -k 4 300 node "$qa/browser.mjs"
meta_counts=$(docker exec "$meta" python -c 'from urllib.request import urlopen; print(urlopen("http://127.0.0.1:5135/_canary/count").read().decode())')
node -e 'const x = JSON.parse(process.argv[1]); if (x.calls !== 1 || x.correct !== 1) throw new Error(JSON.stringify(x)); console.log("Meta emulator received exactly one call for the expected destination")' "$meta_counts"
# The native contact deletion purges its old local messages in a background job.
for ((attempt=1; attempt<=25; attempt++)); do
  projection_counts=$(docker exec "$pg" psql -U postgres -d "$database" -Atc "SELECT
    (SELECT count(*) FROM messages WHERE account_id=611 AND inbox_id=670 AND conversation_id=45007 AND sender_id=3201 AND sender_type='User' AND message_type=1 AND source_id='wamid.canary.accepted'),
    (SELECT count(*) FROM messages WHERE account_id=827 AND inbox_id=921),
    (SELECT count(*) FROM messages WHERE account_id=611 AND inbox_id=670 AND conversation_id=45007 AND sender_type='User' AND message_type=1)")
  [[ $projection_counts == '1|0|1' ]] && break
  sleep 1
done
[[ $projection_counts == '1|0|1' ]]
printf 'Final persisted message, local history, outgoing source count: %s\n' "$projection_counts"
for ((attempt=1; attempt<=12; attempt++)); do
  second_beat=$(docker exec "$redis" redis-cli --raw HGET "$worker_id" beat)
  if [[ -n $second_beat && $second_beat != "$first_beat" ]]; then break; fi
  sleep 2
done
[[ $attempt -le 12 ]]
for name in "$web" "$worker"; do
  [[ $(docker inspect -f '{{.State.Running}} {{.State.OOMKilled}} {{.RestartCount}}' "$name") == 'true false 0' ]]
done
stage=complete
printf 'PASS digest=%s source=%s\n' "$image" "$expected_sha"
