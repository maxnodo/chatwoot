class Conversations::WhatsappHistoryReopenJob < ApplicationJob
  self.enqueue_after_transaction_commit = true

  retry_on Conversations::WhatsappHistoryLifecycle::DeletionInProgress, ActiveRecord::Deadlocked, wait: 5.seconds, attempts: 12

  def perform(message_id)
    Conversations::WhatsappHistoryLifecycle.record_incoming(message_id)
  end
end
