# Private traffic dashboard at /admin. HTTP Basic auth from ADMIN_USER and
# ADMIN_PASSWORD; when either is unset the page does not exist (404).
class AdminController < ActionController::Base
  layout "admin"

  before_action :require_admin

  def show
    @report = TrafficReport.new(window: params[:window], audience: params[:audience])
  end

  private

  def require_admin
    user = ENV["ADMIN_USER"].to_s
    password = ENV["ADMIN_PASSWORD"].to_s
    return head(:not_found) if user.empty? || password.empty?

    authenticate_or_request_with_http_basic("fedcontracts admin") do |given_user, given_password|
      # Compare both, always, so timing doesn't reveal which one was wrong.
      [ ActiveSupport::SecurityUtils.secure_compare(given_user, user),
        ActiveSupport::SecurityUtils.secure_compare(given_password, password) ].all?
    end
  end
end
