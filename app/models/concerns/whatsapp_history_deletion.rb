module WhatsappHistoryDeletion
  extend ActiveSupport::Concern

  included do
    before_destroy :prepare_whatsapp_history_deletion, prepend: true
    after_destroy :record_whatsapp_history_deletion
  end

  private

  def prepare_whatsapp_history_deletion
    @whatsapp_history_deletion = Conversations::WhatsappHistoryLifecycle.for_deletion(self)
  end

  def record_whatsapp_history_deletion
    @whatsapp_history_deletion&.record_deletion
  end
end
