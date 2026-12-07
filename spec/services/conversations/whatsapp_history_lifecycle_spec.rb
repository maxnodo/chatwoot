require 'rails_helper'

RSpec.describe Conversations::WhatsappHistoryLifecycle, type: :request do
  let(:source_account) { create(:account) }
  let(:destination_account) { create(:account) }
  let(:channel) do
    create(:channel_whatsapp, account: source_account, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false)
  end
  let(:source) do
    sender = create(:contact, account: source_account, name: 'Synthetic WhatsApp sender', phone_number: '+12025550131')
    link = create(:contact_inbox, contact: sender, inbox: channel.inbox, source_id: sender.phone_number.delete_prefix('+'))
    create(:conversation, account: source_account, inbox: channel.inbox, contact: sender, contact_inbox: link)
  end
  let(:destination_inbox) do
    api_channel = create(:channel_api, account: destination_account, webhook_url: 'https://relay.example.test/synthetic')
    create(:inbox, account: destination_account, channel: api_channel)
  end
  let(:destination_contact) { create(:contact, account: destination_account, phone_number: source.contact.phone_number) }
  let(:destination) { create(:conversation, account: destination_account, inbox: destination_inbox, contact: destination_contact) }
  let(:writer) { create(:user, account: destination_account, role: :administrator) }
  let(:reader) { create(:user, account: destination_account, role: :administrator) }
  let(:outsider) { create(:user, account: destination_account, role: :administrator) }
  let(:deletion_time) { Time.iso8601('2025-03-19T13:02:14.579512Z') }
  let(:config) do
    {
      'source' => described_class.identity(source),
      'destination' => described_class.identity(destination),
      'user_ids' => [writer.id, reader.id], 'after' => (deletion_time - 1.day).iso8601(6),
      'reopen_on_incoming' => { 'source_contact_inbox_id' => source.contact_inbox_id }
    }
  end
  let!(:installation_config) { create(:installation_config, name: described_class::Projection::CONFIG_NAME, locked: true, value: config) }

  def incoming_message(timestamp, verified: true)
    external_id = "wamid.synthetic-#{SecureRandom.hex(8)}"
    phone_number = source.contact_inbox.source_id
    event = [{
      changes: [{ field: 'messages', value: {
        contacts: [{ wa_id: phone_number, profile: { name: 'Synthetic WhatsApp sender' } }],
        messages: [{ id: external_id, from: phone_number, timestamp: timestamp, type: 'text', text: { body: 'Synthetic WhatsApp input' } }]
      } }]
    }]
    param = { object: 'whatsapp_business_account', entry: event, meta_signature_verified: verified }.with_indifferent_access
    Whatsapp::IncomingMessageWhatsappCloudService.new(inbox: source.inbox, params: param).perform
    source.messages.find_by!(source_id: external_id)
  end

  def reopened
    destination_inbox.conversations.find(installation_config.reload.value.dig('destination', 'conversation_id'))
  end

  def saved_view_query
    {
      payload: [{ attribute_key: 'status', filter_operator: 'equal_to', values: %w[open pending], query_operator: nil, attribute_model: 'standard' }]
    }
  end

  it 'recreates one empty shell only for a later Meta inbound after the async delete' do
    original_id = destination.id
    contact_id = destination_contact.id
    travel_to(deletion_time, with_usec: true)
    destination_contact.destroy!
    travel 1.second
    stale = incoming_message(deletion_time.to_i.to_s)
    expect { described_class.record_incoming(stale.id) }.not_to change(Conversation, :count)

    travel 1.second
    incoming = incoming_message(Time.current.to_i.to_s)
    expect { described_class.record_incoming(incoming.id) }.to raise_error(StandardError) { |error|
      expect(error.class.name).to eq('Conversations::WhatsappHistoryLifecycle::DeletionInProgress')
    }
    destination.reload.destroy!

    expect { described_class.record_incoming(incoming.id) }.to have_enqueued_job(ActionCableBroadcastJob).with(
      contain_exactly(writer.pubsub_token, reader.pubsub_token), described_class::ACTIVITY_EVENT,
      hash_including(account_id: destination_account.id)
    )
    replacement = reopened
    expect(replacement).to have_attributes(id: be > original_id, contact_id: be > contact_id,
                                           inbox_id: destination_inbox.id, status: 'open', last_activity_at: Time.at(Time.current.to_i).utc)
    replacement_state = {
      local_messages: replacement.messages.count,
      sender_contacts: destination_account.contacts.where(phone_number: source.contact.phone_number).count,
      cutoff: installation_config.reload.value['after']
    }
    expect(replacement_state).to eq(local_messages: 0, sender_contacts: 1, cutoff: deletion_time.iso8601(6))
    expect { described_class.record_incoming(incoming.id) }.not_to change(Conversation, :count)
  end

  it 'shows only the new WhatsApp messages in the reopened saved view for the authorized viewers' do
    create(:account_user, account: source_account, user: writer, role: :administrator)
    travel_to(deletion_time, with_usec: true)
    destination_contact.destroy!
    destination.destroy!
    travel 1.second
    incoming_message(deletion_time.to_i.to_s)
    travel 1.second
    incoming = incoming_message(Time.current.to_i.to_s)
    described_class.record_incoming(incoming.id)
    replacement = reopened

    base = "/api/v1/accounts/#{destination_account.id}/conversations"
    { writer => true, reader => nil }.each do |user, can_send|
      get "#{base}/#{replacement.display_id}/whatsapp_history", headers: user.create_new_auth_token
      response_data = response.parsed_body
      expect([response_data.fetch('payload').pluck('id'), response_data.dig('meta', 'reply', 'can_send')]).to eq([[incoming.id], can_send])
    end
    get "#{base}/#{replacement.display_id}/whatsapp_history", headers: outsider.create_new_auth_token
    expect(response).to have_http_status(:not_found)
    post "#{base}/filter", params: saved_view_query, headers: writer.create_new_auth_token
    expect(response.parsed_body.fetch('payload')).to contain_exactly(
      a_hash_including('id' => replacement.display_id, 'messages' => [], 'whatsapp_history_available' => true)
    )
    post "#{base}/filter", params: saved_view_query, headers: outsider.create_new_auth_token
    expect(response.parsed_body.fetch('payload').sole).not_to have_key('whatsapp_history_available')
  end

  it 'does not reopen a deleted conversation when its contact was kept' do
    travel_to(deletion_time, with_usec: true)
    destination.destroy!
    travel 2.seconds
    message = incoming_message(Time.current.to_i.to_s)

    expect { described_class.record_incoming(message.id) }.not_to change(Conversation, :count)
    expect(installation_config.reload.value).not_to have_key(described_class::PENDING_KEY)
  end

  it 'does not reopen for a rolled back delete, an unrelated sender, or an outgoing' do
    travel_to(deletion_time, with_usec: true)
    other_conversation = create(:conversation, account: destination_account, inbox: destination_inbox)
    other_conversation.destroy!
    Contact.transaction(requires_new: true) do
      destination_contact.destroy!
      raise ActiveRecord::Rollback
    end
    expect(installation_config.reload.value).not_to have_key(described_class::PENDING_KEY)

    destination_contact.reload.destroy!
    destination.destroy!
    travel 2.seconds
    attributes = { described_class::PROVIDER_TIME_KEY => Time.current.utc.iso8601(6) }
    unrelated = create(:message, conversation: create(:conversation), message_type: :incoming, additional_attributes: attributes)
    outgoing = create(:message, conversation: source, account: source_account, inbox: source.inbox,
                                message_type: :outgoing, additional_attributes: attributes, source_id: 'wamid.outgoing')

    expect do
      described_class.record_incoming(unrelated.id)
      described_class.record_incoming(outgoing.id)
    end.not_to change(Conversation, :count)
  end

  it 'leaves standard deletion and ingestion unchanged when the projection is not opted in' do
    installation_config.update!(value: config.except(described_class::OPTION_KEY))
    destination_contact.destroy!
    message = incoming_message(Time.current.to_i.to_s)

    expect(message.additional_attributes).not_to have_key(described_class::PROVIDER_TIME_KEY)
    expect(installation_config.reload.value).not_to have_key(described_class::PENDING_KEY)
  end

  it 'allows legacy native ingestion but ignores an unverified input for the projection lifecycle' do
    travel_to(deletion_time, with_usec: true)
    destination_contact.destroy!
    destination.destroy!
    travel 2.seconds
    incoming = incoming_message(Time.current.to_i.to_s, verified: false)

    expect(incoming.additional_attributes[described_class::PROVIDER_TIME_KEY]).to eq('')
    expect { described_class.record_incoming(incoming.id) }.not_to change(Conversation, :count)
    expect(installation_config.reload.value).to have_key(described_class::PENDING_KEY)
  end

  it 'shows the new history flag in a web process that already rendered the old destination' do
    web_cache = ActiveSupport::Cache::MemoryStore.new
    worker_cache = ActiveSupport::Cache::MemoryStore.new
    allow(Rails).to receive(:cache).and_return(web_cache)
    base = "/api/v1/accounts/#{destination_account.id}/conversations"
    get "#{base}/#{destination.display_id}", headers: writer.create_new_auth_token
    expect(response.parsed_body['whatsapp_history_available']).to be true

    travel_to(deletion_time, with_usec: true)
    destination_contact.destroy!
    destination.destroy!
    travel 2.seconds
    allow(Rails).to receive(:cache).and_return(worker_cache)
    incoming = incoming_message(Time.current.to_i.to_s)
    described_class.record_incoming(incoming.id)
    replacement = reopened

    allow(Rails).to receive(:cache).and_return(web_cache)
    get "#{base}/#{replacement.display_id}", headers: writer.create_new_auth_token
    expect(response.parsed_body).to include('id' => replacement.display_id, 'whatsapp_history_available' => true)
  end

  it 'records the first signed input immediately after enabling the projection lifecycle' do
    allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    installation_config.update!(value: config.except(described_class::OPTION_KEY))
    incoming_message(Time.current.to_i.to_s)
    installation_config.update!(value: config)

    incoming = incoming_message(Time.current.to_i.to_s)
    expect(incoming.additional_attributes).to include(described_class::PROVIDER_TIME_KEY => Time.at(Time.current.to_i).utc.iso8601(6))
  end

  it 'advances an existing resolved shell monotonically and excludes a delayed pre-cutoff Meta replay' do
    travel_to(deletion_time - 1.hour)
    archived = create(:message, conversation: source, account: source_account, inbox: source.inbox)
    create(:message, conversation: source, account: source_account, inbox: source.inbox)

    settings = installation_config.value
    settings.fetch(described_class::OPTION_KEY)['legacy_message_ids'] = [archived.id]
    installation_config.update!(value: settings)
    destination.update!(last_activity_at: archived.created_at, status: :resolved)
    travel_to(deletion_time)
    delayed = incoming_message((deletion_time - 2.days).to_i.to_s)
    expect { described_class.record_incoming(delayed.id) }.not_to(change { destination.reload.last_activity_at })

    travel 5.seconds
    incoming = incoming_message(Time.current.to_i.to_s)
    expect { described_class.record_incoming(incoming.id) }.to change { destination.reload.last_activity_at }.to(Time.at(Time.current.to_i).utc)
    expect(destination).to be_resolved
    expect(destination.last_message_at).to eq(destination.last_activity_at)
    expect { described_class.record_incoming(incoming.id) }.not_to have_enqueued_job(ActionCableBroadcastJob)
    get "/api/v1/accounts/#{destination_account.id}/conversations/#{destination.display_id}/whatsapp_history", headers: reader.create_new_auth_token
    expect(response.parsed_body.fetch('payload').pluck('id')).to eq([archived.id, incoming.id])
  end
end
