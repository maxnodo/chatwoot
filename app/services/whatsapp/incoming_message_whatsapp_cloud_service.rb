# https://docs.360dialog.com/whatsapp-api/whatsapp-api/media
# https://developers.facebook.com/docs/whatsapp/api/media/

class Whatsapp::IncomingMessageWhatsappCloudService < Whatsapp::IncomingMessageBaseService
  HistoryLifecycle = Conversations::WhatsappHistoryLifecycle

  private

  def processed_params
    @processed_params ||= params[:entry].try(:first).try(:[], 'changes').try(:first).try(:[], 'value')
  end

  def create_message(message, source_id: nil, content_attributes_source: message)
    super
    return @message unless history_source?

    provider_timestamp = HistoryLifecycle.provider_timestamp(content_attributes_source[:timestamp]) if params[:meta_signature_verified] == true
    @message.additional_attributes[HistoryLifecycle::PROVIDER_TIME_KEY] = provider_timestamp&.iso8601(6).to_s
    @message
  end

  def create_messages
    result = super
    if @message&.persisted? && @message.incoming? && @message.additional_attributes[HistoryLifecycle::PROVIDER_TIME_KEY].present?
      Conversations::WhatsappHistoryReopenJob.perform_later(@message.id)
    end
    result
  end

  def history_source?
    return @history_source if defined?(@history_source)

    @history_source = HistoryLifecycle.source_matches?(Conversations::WhatsappHistoryProjection.preview_configuration, @conversation)
  end

  def download_attachment_file(attachment_payload)
    url_response = HTTParty.get(
      inbox.channel.media_url(attachment_payload[:id]),
      headers: inbox.channel.api_headers
    )

    # This url response will be failure if the access token has expired.
    inbox.channel.authorization_error! if url_response.unauthorized?

    return unless url_response.success?

    downloaded_file = Down.download(url_response.parsed_response['url'], headers: inbox.channel.api_headers)
    # WhatsApp Cloud sends the original filename in the payload; preserve it so accented
    # names keep their correct extension instead of relying on the mangled remote metadata.
    filename = attachment_payload[:filename]
    downloaded_file.define_singleton_method(:original_filename) { filename } if filename.present?
    downloaded_file
  end
end
