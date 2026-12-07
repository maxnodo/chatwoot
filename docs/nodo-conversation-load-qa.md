# Conversation loading QA

Use a test account with one WhatsApp inbox, a saved view that includes open and pending conversations, and a conversation containing more than 20 messages. Include activity messages, an attachment, and messages whose IDs and timestamps have different orders. Use a second account to check isolation. Keep production records and credentials out of fixtures and CI.

| Flow | Entry point | Expected result |
| --- | --- | --- |
| Saved conversation list | Open a saved view. The dashboard calls POST /api/v1/accounts/:account_id/conversations/filter. | The requested page contains the permitted conversations, existing counters, and the correct latest and non-activity previews. |
| Conversation details | Open a conversation by its display ID. The dashboard calls GET /api/v1/accounts/:account_id/conversations/:conversation_id. | The conversation, preview, and contact render with the existing response fields. |
| Message history | Open the conversation and scroll back. The dashboard calls GET /api/v1/accounts/:account_id/conversations/:conversation_id/messages. | The most recent page and older pages preserve the existing cursor bounds, chronological order, attachments, and agent visibility. Cover the empty case and a reconnect using an after cursor. |

Run these commands with an isolated PostgreSQL database with pgvector and an isolated Redis instance.

    RAILS_ENV=test bundle exec rails db:create db:schema:load
    bundle exec rspec spec/finders/message_finder_spec.rb \
      spec/controllers/api/v1/accounts/conversations_controller_spec.rb \
      spec/controllers/api/v1/accounts/conversations/messages_controller_spec.rb \
      spec/controllers/public/api/v1/inbox/messages_controller_spec.rb \
      spec/enterprise/controllers/api/v1/accounts/conversations/messages_controller_spec.rb

The Verify Nodo conversation loading workflow runs the conversation-loading job on the validation branch. Record the base, candidate, run, attempt, and checkout SHA in the project's evidence directory alongside the independent review and query plans. Follow [Production Reliability](production-reliability.md) for measurements and the [commit and pull request policy](../AGENTS.md#commits-and-pull-requests) for integration.
