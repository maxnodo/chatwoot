require 'rails_helper'

RSpec.describe 'Projected WhatsApp history', type: :request do
  let(:source_account) { create(:account) }
  let(:destination_account) { create(:account) }
  let(:channel) do
    create(:channel_whatsapp, account: source_account, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false)
  end
  let(:source) { create(:conversation, account: source_account, inbox: channel.inbox) }
  let(:destination) { create(:conversation, account: destination_account) }
  let(:first_viewer) { create(:user, account: destination_account, role: :administrator) }
  let(:second_viewer) { create(:user, account: destination_account, role: :administrator) }
  let(:third_viewer) { create(:user, account: destination_account, role: :administrator) }
  let(:cutoff) { Time.iso8601('2024-08-03T08:13:59.519237Z') }
  let(:conversation_path) { "/api/v1/accounts/#{destination_account.id}/conversations/#{destination.display_id}" }
  let(:path) { "#{conversation_path}/whatsapp_history" }
  let(:config) do
    {
      source: { account_id: source.account_id, inbox_id: source.inbox_id, conversation_id: source.id, contact_id: source.contact_id },
      destination: { account_id: destination.account_id, inbox_id: destination.inbox_id,
                     conversation_id: destination.id, contact_id: destination.contact_id },
      user_ids: [first_viewer.id, second_viewer.id], after: cutoff.iso8601(6)
    }
  end

  before do
    create(:installation_config, name: Conversations::WhatsappHistoryProjection::CONFIG_NAME, locked: true, value: config)
  end

  context 'when resolving the mapped conversation' do
    before do
      source.update!(status: :open)
      assistant = create(:captain_assistant, account: source_account)
      create(:captain_inbox, inbox: source.inbox, captain_assistant: assistant)
    end

    it 'returns the linked WhatsApp conversation to Captain for an authorized agent' do
      create(:account_user, account: source_account, user: first_viewer, role: :administrator)

      post "#{conversation_path}/toggle_status", params: { status: 'resolved' }, headers: first_viewer.create_new_auth_token

      expect(response).to have_http_status(:ok)
      expect(destination.reload).to be_resolved
      expect(source.reload).to be_pending
    end

    it 'keeps the source open when a history viewer lacks access to the source account' do
      post "#{conversation_path}/toggle_status", params: { status: 'resolved' }, headers: second_viewer.create_new_auth_token

      expect(response).to have_http_status(:ok)
      expect(destination.reload).to be_resolved
      expect(source.reload).to be_open
    end
  end

  it 'exposes the history capability on the mapped conversation for the configured viewers' do
    get conversation_path, headers: first_viewer.create_new_auth_token
    expect(response.parsed_body['whatsapp_history_available']).to be true

    get conversation_path, headers: third_viewer.create_new_auth_token
    expect(response.parsed_body).not_to have_key('whatsapp_history_available')

    other_conversation = create(:conversation, account: destination_account, inbox: destination.inbox)
    get "/api/v1/accounts/#{destination_account.id}/conversations/#{other_conversation.display_id}/whatsapp_history",
        headers: first_viewer.create_new_auth_token
    expect(response).to have_http_status(:not_found)
  end

  it 'shows only eligible origin messages to both viewers without exposing its metadata' do
    eligible = create(:message, account: source_account, conversation: source, created_at: cutoff + 1.second,
                                content: 'Public reply', source_id: 'private-provider-identifier', content_attributes: { foo: 'private' })
    create(:message, account: source_account, conversation: source, created_at: cutoff)
    create(:message, account: source_account, conversation: source, created_at: cutoff + 1.second, private: true)
    create(:message, account: source_account, conversation: source, created_at: cutoff + 1.second, message_type: :activity)
    create(:message, account: source_account, conversation: source, inbox: create(:inbox, account: source_account),
                     created_at: cutoff + 1.second)
    create(:message, account: destination_account, conversation: destination, created_at: cutoff + 1.second)

    [first_viewer, second_viewer].each do |viewer|
      get path, params: { account: destination_account.id, source_conversation: destination.id }, headers: viewer.create_new_auth_token
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.fetch('payload')).to eq(
        [{ 'id' => eligible.id, 'content' => 'Public reply', 'created_at' => eligible.created_at.iso8601(6),
           'direction' => 'incoming', 'sender' => 'contact', 'attachments' => [] }]
      )
    end

    get path, headers: third_viewer.create_new_auth_token
    expect(response).to have_http_status(:not_found)
  end

  it 'paginates by oldest visible ID and retrieves newly added outgoing messages with the after cursor' do
    messages = create_list(:message, 26, account: source_account, conversation: source, created_at: cutoff + 1.second)
    headers = first_viewer.create_new_auth_token
    get path, headers: headers

    expect(response.parsed_body.fetch('payload').pluck('id')).to eq(messages.last(25).map(&:id))
    expect(response.parsed_body.dig('meta', 'has_more')).to be true

    get path, params: { before: messages.second.id }, headers: headers
    expect(response.parsed_body.fetch('payload').pluck('id')).to eq([messages.first.id])
    expect(response.parsed_body.dig('meta', 'has_more')).to be false

    future = create(:message, account: source_account, conversation: source, created_at: cutoff + 2.seconds,
                              message_type: :outgoing, sender: create(:user, account: source_account))
    get path, params: { after: messages.last.id }, headers: headers

    expect(response.parsed_body.fetch('payload')).to contain_exactly(
      a_hash_including('id' => future.id, 'sender' => 'agent', 'direction' => 'outgoing')
    )
  end

  it 'streams eligible media only after authenticating the mapped viewer' do
    message = create(:message, account: source_account, conversation: source, created_at: cutoff + 1.second)
    attachment = message.attachments.build(account: source_account, file_type: :audio)
    attachment.file.attach(io: StringIO.new('0123456789'), filename: 'audio.ogg', content_type: 'audio/ogg', identify: false)
    attachment.save!
    url = "#{path}/attachments/#{attachment.id}"

    get url, headers: { 'Range' => 'bytes=2-5' }
    expect(response).to have_http_status(:unauthorized)

    get url, headers: third_viewer.create_new_auth_token.merge('Range' => 'bytes=2-5')
    expect(response).to have_http_status(:not_found)

    cookies['cw_d_session_info'] = second_viewer.create_new_auth_token.to_json
    get url, headers: { 'Sec-Fetch-Site' => 'cross-site', 'Range' => 'bytes=2-5' }
    expect(response).to have_http_status(:unauthorized)

    get url, headers: { 'Sec-Fetch-Site' => 'same-origin', 'Range' => 'bytes=2-5' }
    expect(response).to have_http_status(:partial_content)
    expect(response.headers).to include('Content-Range' => 'bytes 2-5/10', 'Cache-Control' => a_string_including('no-store'))
    expect(response.body).to eq('2345')

    message.update!(private: true)
    get url, headers: { 'Sec-Fetch-Site' => 'same-origin', 'Range' => 'bytes=2-5' }
    expect(response).to have_http_status(:not_found)
  end

  it 'fails closed when the privileged mapping is unlocked' do
    InstallationConfig.find_by!(name: Conversations::WhatsappHistoryProjection::CONFIG_NAME).update!(locked: false)

    get path, headers: first_viewer.create_new_auth_token
    expect(response).to have_http_status(:not_found)
  end

  describe 'submitting a WhatsApp reply' do
    let(:intent) { { request_id: SecureRandom.uuid, content: 'Reply from the dashboard' } }
    let(:provider) { instance_double(Whatsapp::Providers::WhatsappCloudService) }

    before do
      create(:account_user, account: source_account, user: first_viewer, role: :administrator)
      create(:message, account: source_account, conversation: source, sender: source.contact, source_id: 'incoming.meta.fixture')
      allow(Whatsapp::Providers::WhatsappCloudService).to receive(:new).and_return(provider)
    end

    it 'queues one attributed origin message for repeated submissions' do
      headers = first_viewer.create_new_auth_token
      get path, headers: headers
      expect(response.parsed_body.dig('meta', 'reply', 'can_send')).to be true

      expect do
        post path, params: intent.merge(source_conversation: destination.id, sender_id: second_viewer.id), headers: headers
      end.to change(source.messages.outgoing, :count).by(1).and not_change(destination.messages, :count)
      expect(response).to have_http_status(:accepted)
      saved = source.messages.find(response.parsed_body.fetch('id'))
      expect(saved).to have_attributes(content: intent.fetch(:content), sender: first_viewer,
                                       account_id: source_account.id, inbox_id: source.inbox_id)

      post path, params: intent, headers: headers
      expect(response.parsed_body).to eq('id' => saved.id, 'state' => 'queued')
      expect(SendReplyJob).to have_been_enqueued.with(saved.id).once
    end

    it 'delivers only once through Meta and reads the acceptance from COC' do
      headers = first_viewer.create_new_auth_token
      post path, params: intent, headers: headers
      saved = source.messages.find(response.parsed_body.fetch('id'))

      allow(provider).to receive(:send_message).with(source.contact_inbox.source_id, saved).and_return('outgoing.meta.fixture')
      2.times { SendReplyJob.perform_now(saved.id) }
      expect(provider).to have_received(:send_message).once
      expect(saved.reload.source_id).to eq('outgoing.meta.fixture')

      get path, params: { after: source.messages.incoming.first.id, reply_ids: [saved.id] }, headers: headers
      expect(response.parsed_body.dig('meta', 'reply_states')).to eq([{ 'id' => saved.id, 'state' => 'accepted' }])
      expect(response.parsed_body.fetch('payload')).to contain_exactly(
        a_hash_including('id' => saved.id, 'sender' => 'agent', 'reply_state' => 'accepted')
      )
    end

    it 'keeps the second viewer in read mode and rejects other conversations and credentials' do
      reader_headers = second_viewer.create_new_auth_token
      get path, headers: reader_headers
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body.fetch('meta')).not_to have_key('reply')

      expect { post path, params: intent, headers: reader_headers }.not_to change(Message, :count)
      expect(response).to have_http_status(:forbidden)

      other = create(:conversation, account: destination_account, inbox: destination.inbox)
      post "/api/v1/accounts/#{destination_account.id}/conversations/#{other.display_id}/whatsapp_history",
           params: intent, headers: first_viewer.create_new_auth_token
      expect(response).to have_http_status(:not_found)

      destination_account.enable_features!(:api_and_webhooks)
      post path, params: intent, headers: { api_access_token: first_viewer.access_token.token }
      expect(response).to have_http_status(:forbidden)
    end

    it 'rejects changed and malformed intents and stops a queued send when the service window expires' do
      headers = first_viewer.create_new_auth_token
      post path, params: intent, headers: headers
      projected = source.messages.find(response.parsed_body.fetch('id'))

      post path, params: intent.merge(content: 'Changed content'), headers: headers
      expect(response).to have_http_status(:conflict)
      post path, params: intent.merge(request_id: 'not-an-intent'), headers: headers
      expect(response).to have_http_status(:unprocessable_entity)

      travel 25.hours do
        headers = first_viewer.create_new_auth_token
        get path, headers: headers
        expect(response.parsed_body.dig('meta', 'reply', 'can_send')).to be false
        expect { post path, params: intent.merge(request_id: SecureRandom.uuid), headers: headers }.not_to change(Message, :count)
        expect(response).to have_http_status(:unprocessable_entity)
        SendReplyJob.perform_now(projected.id)
        expect(projected.reload).to be_failed
      end
    end

    it 'does not resend after a provider timeout and reports the result as unconfirmed' do
      headers = first_viewer.create_new_auth_token
      post path, params: intent, headers: headers
      projected = source.messages.find(response.parsed_body.fetch('id'))
      allow(provider).to receive(:send_message).and_raise(Net::ReadTimeout)

      expect { SendReplyJob.perform_now(projected.id) }.to raise_error(Net::ReadTimeout)
      SendReplyJob.perform_now(projected.id)
      expect(provider).to have_received(:send_message).once

      post path, params: intent, headers: headers
      expect(response.parsed_body).to eq('id' => projected.id, 'state' => 'unconfirmed')

      post "/api/v1/accounts/#{source_account.id}/conversations/#{source.display_id}/messages/#{projected.id}/retry", headers: headers
      expect(response).to have_http_status(:conflict)
      expect(SendReplyJob).to have_been_enqueued.with(projected.id).once
    end

    it 'persists a visible unconfirmed status for a non-JSON 502 and uses the Meta BSUID address' do
      bsuid = 'ES.12345678901234567'
      source.contact_inbox.update!(source_id: bsuid)
      headers = first_viewer.create_new_auth_token
      post path, params: intent, headers: headers
      projected = source.messages.find(response.parsed_body.fetch('id'))

      allow(Whatsapp::Providers::WhatsappCloudService).to receive(:new).and_call_original
      graph_url = "https://graph.facebook.com/v13.0/#{channel.provider_config.fetch('phone_number_id')}/messages"
      graph = stub_request(:post, graph_url).with do |request|
        body = JSON.parse(request.body)
        body['recipient'] == bsuid && body['to'].nil? && body.dig('text', 'body') == intent[:content]
      end.to_return(status: 502, headers: { 'Content-Type' => 'text/plain' }, body: 'Bad Gateway')
      2.times { SendReplyJob.perform_now(projected.id) }
      expect(graph).to have_been_requested.once

      get path, params: { reply_ids: [projected.id] }, headers: second_viewer.create_new_auth_token
      expect(response.parsed_body.fetch('payload')).to include(a_hash_including('id' => projected.id, 'reply_state' => 'unconfirmed'))
      expect(response.parsed_body.dig('meta', 'reply_states')).to eq([{ 'id' => projected.id, 'state' => 'unconfirmed' }])
    end

    it 'expires the visible queue state after a persistent attempt is interrupted' do
      headers = first_viewer.create_new_auth_token
      post path, params: intent, headers: headers
      projected = source.messages.find(response.parsed_body.fetch('id'))
      key = Conversations::WhatsappHistoryReply::ATTRIBUTE
      projected.update!(additional_attributes: { key => projected.additional_attributes.fetch(key).merge('attempted_at' => 3.minutes.ago.to_i) })

      get path, headers: headers
      expect(response.parsed_body.fetch('payload')).to include(a_hash_including('id' => projected.id, 'reply_state' => 'unconfirmed'))

      SendReplyJob.perform_now(projected.id)
      expect(projected.reload.source_id).to be_nil
    end

    it 'does not send to a contact address or a channel changed after enqueue' do
      headers = first_viewer.create_new_auth_token
      post path, params: intent, headers: headers
      first_message = source.messages.find(response.parsed_body.fetch('id'))
      source.contact_inbox.update!(source_id: 'ES.98765432109876543')

      post path, params: intent.merge(request_id: SecureRandom.uuid), headers: headers
      second_message = source.messages.find(response.parsed_body.fetch('id'))
      SendReplyJob.perform_now(first_message.id)
      expect(first_message.reload).to be_failed

      source.inbox.update!(channel: create(:channel_api, account: source_account))
      expect(Messages::SendEmailNotificationService).not_to receive(:new)
      SendReplyJob.perform_now(second_message.id)
      expect(second_message.reload).to be_failed
    end

    it 'refuses a change of recipient identity before the creation lock is acquired' do
      projection = Conversations::WhatsappHistoryProjection.new(user: first_viewer)
      resolved_source = projection.source_conversation
      allow(Conversations::WhatsappHistoryProjection).to receive(:new).with(user: first_viewer).and_return(projection)
      allow(resolved_source).to receive(:with_lock).and_wrap_original do |lock, &block|
        source.contact_inbox.update!(source_id: 'ES.98765432109876543')
        lock.call(&block)
      end

      expect { post path, params: intent, headers: first_viewer.create_new_auth_token }.not_to change(Message, :count)
      expect(response).to have_http_status(:unprocessable_content)
    end

    it 'requires current origin permission at enqueue and delivery' do
      headers = first_viewer.create_new_auth_token
      post path, params: intent, headers: headers
      projected = source.messages.find(response.parsed_body.fetch('id'))

      source_account.suspended!
      post path, params: intent.merge(request_id: SecureRandom.uuid), headers: headers
      expect(response).to have_http_status(:forbidden)
      source_account.active!
      source_account.account_users.find_by!(user: first_viewer).destroy!

      SendReplyJob.perform_now(projected.id)
      expect(projected.reload).to be_failed
      expect(SendReplyJob).to have_been_enqueued.with(projected.id).once
    end
  end
end
