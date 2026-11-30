FactoryBot.define do
  factory :user do
    email { "sdfdfg@sdfs.com" }
    is_admin { true }
    password { FFaker::Internet.password }
    username { FFaker::Internet.user_name }
  end
end
