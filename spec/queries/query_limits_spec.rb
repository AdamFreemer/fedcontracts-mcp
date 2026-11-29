require "rails_helper"

RSpec.describe QueryLimits do
  describe ".limit" do
    it "defaults to 25 and clamps to 1..50" do
      expect(described_class.limit(nil)).to eq(25)
      expect(described_class.limit(500)).to eq(50)
      expect(described_class.limit(0)).to eq(1)
      expect(described_class.limit("10")).to eq(10)
    end

    it "rejects non-numeric input" do
      expect { described_class.limit("lots") }.to raise_error(ArgumentError)
    end
  end

  describe ".days" do
    it "uses the default and clamps to 1..3650" do
      expect(described_class.days(nil, default: 90)).to eq(90)
      expect(described_class.days(99_999, default: 90)).to eq(3650)
      expect(described_class.days(-5, default: 90)).to eq(1)
    end
  end

  describe ".start_days" do
    it "defaults to 0 and clamps to 0..730" do
      expect(described_class.start_days(nil)).to eq(0)
      expect(described_class.start_days(-3)).to eq(0)
      expect(described_class.start_days(9_999)).to eq(730)
    end
  end

  describe ".offers" do
    it "stays nil when unset and clamps to 1..1000" do
      expect(described_class.offers(nil)).to be_nil
      expect(described_class.offers(0)).to eq(1)
      expect(described_class.offers("3")).to eq(3)
      expect(described_class.offers(5_000)).to eq(1_000)
    end
  end
end
