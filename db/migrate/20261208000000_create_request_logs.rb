class CreateRequestLogs < ActiveRecord::Migration[8.1]
  def change
    # One row per HTTP request (uptime pings and /admin excluded), for the traffic dashboard.
    create_table :request_logs do |t|
      t.datetime :occurred_at, null: false
      t.string :kind, null: false # mcp | page | not_found | other
      t.string :http_method, null: false
      t.string :path, null: false
      t.integer :status, null: false
      t.integer :duration_ms, null: false
      t.inet :ip
      t.string :user_agent
      t.string :referer
      # JSON-RPC detail, /mcp only
      t.string :rpc_method
      t.string :tool_name
      t.jsonb :tool_arguments
      t.string :client_name
      t.string :client_version
      t.string :protocol_version
      t.boolean :is_error, null: false, default: false
      t.string :result_summary
    end

    add_index :request_logs, :occurred_at
    add_index :request_logs, [ :kind, :occurred_at ]
    add_index :request_logs, [ :ip, :rpc_method ]
  end
end
