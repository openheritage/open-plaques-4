# <rails-lens:schema:begin>
# database_dialect = "PostgreSQL"
# <rails-lens:schema:end>


class ApplicationRecord < ActiveRecord::Base
  primary_abstract_class
  include Nameable

  has_many :google_analytics, as: :record
  scope :by_date, -> { order created_at: :asc }
  scope :by_id, -> { order id: :desc }
  scope :by_popularity, -> { order "plaques_count DESC NULLS LAST" }
  scope :by_recency, -> { order created_at: :desc }
  scope :randomised, -> { order Arel.sql("RANDOM()") }
  scope :random, ->(l = 1) { l > 1 ? randomised.limit(l) : randomised.limit(l).first }
end
