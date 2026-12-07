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
end
