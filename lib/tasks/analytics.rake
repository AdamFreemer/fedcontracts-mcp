namespace :analytics do
  desc "Delete request logs older than the retention window (180 days, RequestLog::RETENTION). Run daily from Heroku Scheduler."
  task prune: :environment do
    deleted = RequestLog.prune
    puts "Pruned #{deleted} request logs older than #{RequestLog::RETENTION.inspect}"
  end
end
