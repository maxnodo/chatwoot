#!/usr/bin/env bash
set -euo pipefail

test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
test "$(git rev-parse HEAD^)" = "$CANDIDATE_SHA"
test "$(git rev-parse HEAD^^)" = ba5b38c805a0a61b29475cc706bed7af853657bc
psql -XAt -c "select current_setting('server_version_num')::integer / 10000" | grep -qx 17

qa=.github/coc-contact-delete-ci
source_sql=supabase/migrations/20261025202000_add_coc_recurring_news_deliveries.sql
migration=supabase/migrations/20261207142252_coc_recurring_news_cascade_contact_delete.sql
scratch=$(mktemp -d)
git show "$CANDIDATE_SHA:$source_sql" > "$scratch/owner.sql"
git show "$CANDIDATE_SHA:$migration" > "$scratch/migration.sql"
echo "0ff17d8663ff4391f4fe08d5993e65befc258a8e33bcf8c9d738bfaec2e41f23  $scratch/migration.sql" | sha256sum --check
echo "Testing $CANDIDATE_SHA"

# Load the three original tables and their indexes from the owner's migration.
grep -q '^ALTER TABLE public.nodo_coc_recurring_news_schedules ENABLE ROW LEVEL SECURITY;' "$scratch/owner.sql"
sed '/^ALTER TABLE public.nodo_coc_recurring_news_schedules ENABLE ROW LEVEL SECURITY;/,$d' "$scratch/owner.sql" > "$scratch/tables.sql"
sql=(psql -X -v ON_ERROR_STOP=1)
"${sql[@]}" -f "$qa/parents.sql" -f "$scratch/tables.sql" -f "$qa/articles.sql" -f "$qa/fixtures.sql" -f "$qa/baseline.sql"

catalog="SELECT conname, pg_get_constraintdef(oid), convalidated FROM pg_constraint WHERE contype='f' AND conrelid::regclass::text LIKE 'nodo_coc_%' ORDER BY conname"
selected='nodo_coc_recurring_news_schedules_contact_id_fkey'
"${sql[@]}" -At -c "$catalog" > "$scratch/before"
test "$(wc -l < "$scratch/before")" -eq 11
grep "^$selected|" "$scratch/before" | grep -F 'ON DELETE RESTRICT|t'

"${sql[@]}" -f "$scratch/migration.sql"
"${sql[@]}" -At -c "$catalog" > "$scratch/after"
diff -u <(grep -v "^$selected|" "$scratch/before") <(grep -v "^$selected|" "$scratch/after")
grep "^$selected|" "$scratch/after" | grep -F 'ON DELETE CASCADE|t'
"${sql[@]}" -f "$qa/candidate.sql"
