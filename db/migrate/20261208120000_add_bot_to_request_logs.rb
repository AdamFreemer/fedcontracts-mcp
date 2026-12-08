class AddBotToRequestLogs < ActiveRecord::Migration[8.1]
  # Snapshot of RequestLog::BOT_PATTERN at the time of writing, for the backfill.
  PATTERN = "bot|crawl|spider|probe|liveness|census|index|watch|health|monitor|scan|research|uptime|" \
            "glama|mcpbeat|verifymcp|reliability|sealkeeper|legion|factanker|doctor"

  def up
    add_column :request_logs, :bot, :boolean, null: false, default: false
    add_index :request_logs, [ :bot, :occurred_at ]

    execute <<~SQL
      UPDATE request_logs SET bot = TRUE
      WHERE user_agent ~* '#{PATTERN}' OR client_name ~* '#{PATTERN}' OR tool_name ~ '^__.*__$'
    SQL
  end

  def down
    remove_column :request_logs, :bot
  end
end
