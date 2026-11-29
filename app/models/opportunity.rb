class Opportunity < ApplicationRecord
  validates :notice_id, presence: true, uniqueness: true
end
