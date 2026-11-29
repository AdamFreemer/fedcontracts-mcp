require "rails_helper"

RSpec.describe Opportunity do
  it "requires a notice_id" do
    expect(described_class.new(notice_id: nil)).not_to be_valid
  end

  it "requires notice_id to be unique" do
    described_class.create!(notice_id: "n1")
    expect(described_class.new(notice_id: "n1")).not_to be_valid
  end
end
