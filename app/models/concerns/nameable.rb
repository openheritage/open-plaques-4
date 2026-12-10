# has a 'name' attribute
module Nameable
  extend ActiveSupport::Concern

  included do
    scope :alphabetically, -> { order("name ASC nulls last") }
    scope :name_contains, ->(term) { where([ "name ILIKE ?", "%#{term.tr(' ', '%').tr('.', '%')}%" ]) }
    scope :name_is, ->(term) { where([ "lower(name) = ?", term.to_s.downcase ]) }
    scope :name_starts_with, ->(term) { where([ "name ILIKE ?", "#{term}%" ]) }

    def name=(val)
      # ensure use of a standard apostrophe
      # remove unwanted spaces
      write_attribute(:name, val&.gsub("’", "'")&.squish)
    end

    def to_s
      name || ""
    end
  end
end
