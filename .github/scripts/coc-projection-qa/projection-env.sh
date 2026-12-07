# Synthetic data to exercise the exact source/destination pair in an isolated database.
export HIST2_CONFIG_KEY=NODO_WHATSAPP_HISTORY_PROJECTION
export HIST2_CONFIG_VALUE='{"source":{"account_id":71,"inbox_id":701,"conversation_id":7101,"contact_id":551},"destination":{"account_id":82,"inbox_id":802,"conversation_id":8201,"contact_id":552},"user_ids":[731,742],"after":"2024-06-15T10:15:30.123456Z"}'
export HIST2_CAPABILITY_PATH=whatsapp_history_available
export HIST2_HISTORY_SUFFIX=/whatsapp_history
export HIST2_AUDIO_PATTERN='/whatsapp_history/attachments/{attachment_id}'
