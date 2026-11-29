# Shared input clamps for query objects. Tools validate inputs too (M8); these
# keep queries safe on their own.
module QueryLimits
  DEFAULT_LIMIT = 25
  MAX_LIMIT = 50
  MAX_DAYS = 3650
  MAX_OFFSET = 10_000
  MAX_OFFERS = 1_000
  MAX_START_DAYS = 730

  module_function

  def limit(value)
    Integer(value || DEFAULT_LIMIT).clamp(1, MAX_LIMIT)
  end

  def offset(value)
    Integer(value || 0).clamp(0, MAX_OFFSET)
  end

  # Optional: nil stays nil (no filter).
  def offers(value)
    Integer(value).clamp(1, MAX_OFFERS) unless value.nil?
  end

  def start_days(value)
    Integer(value || 0).clamp(0, MAX_START_DAYS)
  end

  def days(value, default:)
    Integer(value || default).clamp(1, MAX_DAYS)
  end
end
