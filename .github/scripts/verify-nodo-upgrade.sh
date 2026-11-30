#!/usr/bin/env bash
set -euo pipefail

candidate_image=${1:?Candidate image required}
baseline_image=ghcr.io/maxnodo/chatwoot@sha256:7279678e91b5e24b89cfbb1b4fc7843a51dc922ab1d390180bfe970da1521fa7

docker pull "$baseline_image"
docker pull "$candidate_image"
docker pull pgvector/pgvector:pg17
docker pull redis:alpine

docker network create --internal nodo-staging
docker run -d --name staging-pg --network nodo-staging \
  -e POSTGRES_HOST_AUTH_METHOD=trust -e POSTGRES_DB=chatwoot_staging pgvector/pgvector:pg17
docker run -d --name staging-redis --network nodo-staging redis:alpine

rails_args=(
  --network nodo-staging
  -e RAILS_ENV=production
  -e RAILS_LOG_TO_STDOUT=true
  -e SECRET_KEY_BASE=isolated-chatwoot-staging-fixtures-only
  -e POSTGRES_HOST=staging-pg
  -e POSTGRES_DATABASE=chatwoot_staging
  -e POSTGRES_USERNAME=postgres
  -e POSTGRES_PASSWORD=
  -e REDIS_URL=redis://staging-redis:6379/0
  -e ENABLE_ACCOUNT_SIGNUP=false
)
db() {
  docker exec -i staging-pg psql -v ON_ERROR_STOP=1 -At -U postgres -d chatwoot_staging "$@"
}

for attempt in {1..30}; do
  if docker exec staging-pg pg_isready -U postgres -d chatwoot_staging; then break; fi
  sleep 2
done

docker run --rm "${rails_args[@]}" --entrypoint bundle "$baseline_image" exec rails db:chatwoot_prepare
# The production database also has Nodo's scheduling tables. Load their DDL
# into the fixture database without registering the external dispatcher.
db -c 'CREATE ROLE anon; CREATE ROLE authenticated; CREATE ROLE service_role'
sed '/^CREATE EXTENSION /d' supabase/migrations/20260512101922_scheduled_messages_setup.sql | db
sed '/^SELECT cron.schedule(/,$d' supabase/migrations/20261004162631_add_weekly_recurring_messages.sql | db
db < supabase/migrations/20261011210000_add_message_campaign_drafts.sql
db < supabase/migrations/20261011223000_add_reviewable_campaign_recurrences.sql
db -c "INSERT INTO accounts (name, created_at, updated_at, feature_flags_ext_1)
VALUES ('Staging campaigns active', NOW(), NOW(), 129), ('Staging campaigns inactive', NOW(), NOW(), 1)"

db <<'SQL'
INSERT INTO captain_assistants (name, account_id, created_at, updated_at)
SELECT assistant.name, accounts.id, NOW(), NOW()
FROM accounts CROSS JOIN (VALUES ('Staging Copilot'), ('Staging Assistant')) AS assistant(name)
WHERE accounts.name = 'Staging campaigns active';

INSERT INTO captain_custom_tools (account_id, slug, title, endpoint_url, http_method, param_schema, created_at, updated_at)
SELECT id, 'create_weekly_recurring_message', 'Schedule weekly message', 'https://example.invalid/recurrence', 'POST',
       '[{"name":"conversation_id","type":"integer","description":"Conversation display ID"}]'::jsonb, NOW(), NOW()
FROM accounts WHERE name = 'Staging campaigns active';
SQL

docker run --rm "${rails_args[@]}" --entrypoint bundle "$candidate_image" exec rails db:chatwoot_prepare
expected=$'Staging campaigns active|262145\nStaging campaigns inactive|1'
actual=$(db -c "SELECT name, feature_flags_ext_1 & 262273 FROM accounts WHERE name LIKE 'Staging campaigns %' ORDER BY name")
[[ "$actual" == "$expected" ]]
echo "Verified Evolution campaign flags after upgrading from the deployed Nodo image."
[[ "$(db -c "SELECT COUNT(DISTINCT assistant_id) FROM captain_custom_tools WHERE slug = 'create_weekly_recurring_message'")" == 2 ]]
echo "Verified the existing account tool is retained for both assistants."

docker run --rm "${rails_args[@]}" --entrypoint bundle "$candidate_image" \
  exec rails runner 'Nodo::GenerateCampaignDraftsJob.perform_now'

docker run -d --name staging-web "${rails_args[@]}" "$candidate_image"
docker run -d --name staging-worker "${rails_args[@]}" "$candidate_image" bundle exec sidekiq -C config/sidekiq.yml

for attempt in {1..30}; do
  if docker exec staging-web ruby -rnet/http -e 'exit(Net::HTTP.get_response(URI("http://localhost:3000/health")).is_a?(Net::HTTPSuccess))'; then
    if docker exec staging-worker ruby -rnet/http -e 'exit(Net::HTTP.get_response(URI("http://localhost:7433/")).is_a?(Net::HTTPSuccess))'; then
      test "$(docker inspect -f '{{.State.Running}}' staging-worker)" = true
      echo "Rails health check passed and Sidekiq entered the processing loop."
      exit 0
    fi
  fi
  sleep 2
done

docker logs --tail 80 staging-web
docker logs --tail 80 staging-worker
exit 1
