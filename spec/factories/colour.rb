FactoryBot.define do
  factory :colour do
    to_create do |instance|
      instance.id = Colour.find_or_create_by(name: instance.name).id
      instance.reload
    end
  end
end
