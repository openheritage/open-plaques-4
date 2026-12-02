# <rails-lens:schema:begin>
# table = "people"
# database_dialect = "PostgreSQL"
#
# columns = [
#   { name = "id", type = "integer", pk = true, null = false },
#   { name = "name", type = "string" },
#   { name = "born_on", type = "date" },
#   { name = "died_on", type = "date" },
#   { name = "created_at", type = "datetime" },
#   { name = "updated_at", type = "datetime" },
#   { name = "personal_connections_count", type = "integer" },
#   { name = "personal_roles_count", type = "integer" },
#   { name = "index", type = "string" },
#   { name = "born_on_is_circa", type = "boolean" },
#   { name = "died_on_is_circa", type = "boolean" },
#   { name = "surname_starts_with", type = "string" },
#   { name = "introduction", type = "text" },
#   { name = "gender", type = "string", default = "u" },
#   { name = "aka", type = "text", default = "{}" },
#   { name = "find_a_grave_id", type = "string" },
#   { name = "ancestry_id", type = "string" },
#   { name = "wikidata_id", type = "string" },
#   { name = "ethnicity", type = "string" },
#   { name = "citation", type = "string" },
#   { name = "latitude", type = "float" },
#   { name = "longitude", type = "float" },
#   { name = "max_latitude", type = "float" },
#   { name = "max_longitude", type = "float" },
#   { name = "min_latitude", type = "float" },
#   { name = "min_longitude", type = "float" },
#   { name = "en_wikipedia_url", type = "string" }
# ]
#
# indexes = [
#   { name = "born_and_died", columns = ["born_on", "died_on"] },
#   { name = "index_people_on_index", columns = ["index"] },
#   { name = "index_people_on_surname_starts_with", columns = ["surname_starts_with"] }
# ]
#
# [polymorphic]
# targets = [{ name = "google_analytics", as = "record" }]
#
# [callbacks]
# before_save = [{ method = "aka_accented_name" }, { method = "fill_wikidata_id" }, { method = "update_index" }]
# after_save = [{ method = "depiction_from_dbpedia!" }]
#
# notes = ["birth_connection:INVERSE_OF", "death_connection:INVERSE_OF", "main_photo:INVERSE_OF", "google_analytics:N_PLUS_ONE", "personal_roles:N_PLUS_ONE", "roles:N_PLUS_ONE", "personal_connections:N_PLUS_ONE", "plaques:N_PLUS_ONE", "name:NOT_NULL", "personal_connections_count:NOT_NULL", "personal_roles_count:NOT_NULL", "index:NOT_NULL", "born_on_is_circa:NOT_NULL", "died_on_is_circa:NOT_NULL", "surname_starts_with:NOT_NULL", "introduction:NOT_NULL", "gender:NOT_NULL", "aka:NOT_NULL", "ethnicity:NOT_NULL", "citation:NOT_NULL", "latitude:NOT_NULL", "longitude:NOT_NULL", "max_latitude:NOT_NULL", "max_longitude:NOT_NULL", "min_latitude:NOT_NULL", "min_longitude:NOT_NULL", "en_wikipedia_url:NOT_NULL", "born_on_is_circa:DEFAULT", "died_on_is_circa:DEFAULT", "wikidata_id:LIMIT", "ethnicity:LIMIT", "citation:LIMIT", "en_wikipedia_url:LIMIT", "introduction:STORAGE", "aka:STORAGE"]
# <rails-lens:schema:end>


# A subject commemorated on a plaque
class Person < ApplicationRecord
  include Geolocatable

  has_many :personal_roles, dependent: :destroy
  has_many :roles, -> { distinct }, through: :personal_roles
  has_many :personal_connections, dependent: :destroy
  has_many :plaques, -> { distinct }, through: :personal_connections
  has_one :birth_connection, -> { where("verb_id in (8, 504)") }, class_name: "PersonalConnection"
  has_one :death_connection, -> { where("verb_id in (3, 49, 161, 1108)") }, class_name: "PersonalConnection"
  has_one :main_photo, class_name: "Photo"
  validates_presence_of :name
  after_initialize :sex
  before_save :aka_accented_name
  before_save :fill_wikidata_id
  before_save :update_index
  after_save :depiction_from_wikidata!
  scope :aka, ->(term) { where([ "array_to_string(aka, ' ') ILIKE ?", "#{term.gsub(' ', '%')}%" ]) }
  scope :connected, -> { where("personal_connections_count > 0") }
  scope :dated, -> { where("born_on IS NOT NULL or died_on IS NOT NULL") }
  scope :female, -> { where(gender: "f") }
  scope :male, -> { where(gender: "m") }
  scope :non_holocaust, -> { joins(:personal_roles).where("personal_roles.role_id != 5375") }
  scope :photographed, -> { joins(:main_photo) }
  scope :roled, -> { where("personal_roles_count > 0") }
  scope :unconnected, -> { where(personal_connections_count: [ nil, 0 ]) }
  scope :undated, -> { where("born_on IS NULL and died_on IS NULL") }
  scope :ungendered, -> { where(gender: "u") }
  scope :unphotographed, -> { where("id not in (select person_id from photos)") }
  scope :unroled, -> { where(personal_roles_count: [ nil, 0 ]) }
  scope :with_counts, lambda {
    select <<~SQL
      people.*,
      (
        select count(distinct plaque_id)
          FROM personal_connections
          WHERE personal_connections.person_id = people.id
      ) as plaques_count
    SQL
  }

  DATE_REGEX = /c?[\d]{4}/.freeze
  DATE_RANGE_REGEX = /(?:\(#{DATE_REGEX}-#{DATE_REGEX}\)|#{DATE_REGEX}-#{DATE_REGEX})/.freeze

  def self.search(term)
    Rails.logger.debug("search for '#{term}'")
    cap = 20 # to protect from stupid searches like "%a%"
    matches = []
    name = term
    name_and_dates = term.match(/(.*) \(*(\d\d\d\d)\s*-*\s*(\d\d\d\d)*\)*/)
    if name_and_dates
      name = name_and_dates[1]
      born = name_and_dates[2]
      died = name_and_dates[3]
    end
    @people = []
    unaccented_phrase = name.tr(
      "’ßÀÁÂÃÄÅàáâãäåĀāĂăĄąÇçĆćĈĉĊċČčÐðĎďĐđÈÉÊËèéêëĒēĔĕĖėĘęĚěĜĝĞğĠġĢģĤĥĦħÌÍÎÏìíîïĨĩĪīĬĭĮįİıĴĵĶķĸĹĺĻļĽľĿŀŁłÑñŃńŅņŇňŉŊŋÒÓÔÕÖØòóôõöøŌōŎŏŐőŔŕŖŗŘřŚśŜŝŞşŠšſŢţŤťŦŧÙÚÛÜùúûüŨũŪūŬŭŮůŰűŲųŴŵÝýÿŶŷŸŹźŻżŽž",
      "'sAAAAAAaaaaaaAaAaAaCcCcCcCcCcDdDdDdEEEEeeeeEeEeEeEeEeGgGgGgGgHhHhIIIIiiiiIiIiIiIiIiJjKkkLlLlLlLlLlNnNnNnNnnNnOOOOOOooooooOoOoOoRrRrRrSsSsSsSssTtTtTtUUUUuuuuUuUuUuUuUuUuWwYyyYyYZzZzZz"
    )
    unaccented_phrase.gsub!(/[Ææ]/, "Æ": "AE", "æ": "ae")
    phrase_like = "%#{name.tr(' ', '%').tr('.', '%')}%"
    unaccented_phrase_like = "%#{unaccented_phrase.tr(' ', '%').tr('.', '%')}%"
    @people += Person.name_starts_with(name).limit(cap)
    @people += Person.name_contains(name).limit(cap)
    @people += Person.where([ "name ILIKE ?", phrase_like ]).limit(cap)
    @people += Person.where([ "name ILIKE ?", unaccented_phrase_like ]).limit(cap) if name.match(/[À-ž]/)
    @people += Person.where([ "array_to_string(aka, ' ') ILIKE ?", "%#{name}%" ]).limit(cap)
    @people += Person.where([ "array_to_string(aka, ' ') ILIKE ?", phrase_like ]).limit(cap)
    @people += Person.where([ "array_to_string(aka, ' ') ILIKE ?", unaccented_phrase_like ]).limit(cap) if name.match(/[À-ž]/)
    @people.uniq!
    Rails.logger.debug("people so far #{@people}")
    if name_and_dates
      exact_matches = @people.find_all { |person| person.born_in.to_i == born.to_i && person.died_in.to_i == died.to_i }
      matches = exact_matches.nil? ? exact_matches : @people
    else
      matches = @people
    end
    matches
  end

  def accented_name?
    name != unaccented_name
  end

  # this sucks, but the autocomplete uses json and wants to pass it
  def action_id
    default_action&.id
  end

  def age
    return "c. #{died_on.year - born_on.year}" if age_is_circa?

    if died_on && born_on
      a = died_on.year - born_on.year
      a -= 1 if born_on.month > died_on.month || (born_on.month >= died_on.month && born_on.day > died_on.day)
      return a.to_s
    end
    return Time.now.year - born_in if born_in && inanimate_object?

    return Time.now.year - born_in if born_in && born_in > 1910

    "unknown"
  end

  def age_is_circa?
    died_on && born_on && born_on.month == 1 && born_on.day == 1 && died_on.month == 1 && died_on.day == 1
  end

  def aka_accented_name
    return unless accented_name? && !aka.include?(unaccented_name)

    aka_will_change!
    aka.push(unaccented_name)
  end

  def alive?
    !dead?
  end

  def ancestry_url
    "http://www.ancestry.co.uk/genealogy/records/#{ancestry_id}" if ancestry_id && !ancestry_id&.blank?
  end

  def animal?
    roles.find(&:animal?) ? true : false
  end

  def as_json(options = nil)
    unless options && options[:only]
      options = {
        only: [],
        include: {
          personal_roles: {
            only: [],
            include: {
              role: {
                only: :name,
                methods: [ :uri ]
              },
              related_person: {
                only: [], methods: %i[uri full_name]
              }
            }
          }
        },
        methods: %i[
          born_in
          dbpedia_uri
          died_in
          find_a_grave_url
          full_name
          name_and_dates
          names
          primary_role
          sex
          surname
          type
          uri
          wikidata_id
          wikipedia_url
        ]
      }
    end
    super(options)
  end

  def born_at
    birth_connection&.location
  end

  def born_in
    born_on&.year
  end

  def children
    issue = []
    relationships.each do |relationship|
      issue << relationship.related_person if relationship.role.role_type == "parent"
    end
    issue.uniq.sort! { |a, b| a.born_on || 0 <=> b.born_on || 0 }
  end

  def children?
    children.size.positive?
  end

  def citation_html
    citation || "OpenPlaques"
  end

  def clergy?
    roles.any? { |role| role.role_type == "clergy" }
  end

  def creation_word
    return "from" if thing?

    return "formed in" if group?

    return "built in" if place?

    "born in"
  end

  def current_personal_roles
    current = personal_roles.select(&:current?)
    current.sort! do |b, a|
      if a.role.priority && b.role.priority
        a.role.priority <=> b.role.priority
      elsif a.role.priority
        1
      else
        -1
      end
    end
    current
  end

  def current_roles
    current_personal_roles.collect(&:role)
  end

  def dates
    dates = ""
    if born_in
      dates = "("
      dates << born_in.to_s
      if died_in
        dates << "-#{died_in}" if born_in != died_in
      else
        dates << (alive? ? "-present" : "-?")
      end
      dates << ")"
    elsif died_in
      dates = "(d.#{died_in})"
    end
    dates
  end

  def dates_from_wikidata!
    return unless age_is_circa?

    self.born_on = wikidata.born_on if wikidata.born_on
    self.died_on = wikidata.died_on if wikidata.died_on
  end

  def dbpedia_abstract
    return nil unless dbpedia_json

    begin
      dbpedia_json[dbpedia_uri.to_s]["http://dbpedia.org/ontology/abstract"].find { |abstract| abstract["lang"] == "en" }["value"]
    rescue
    end
  end

  def dbpedia_depiction
    return nil unless dbpedia_json

    begin
      dbpedia_json[dbpedia_uri]["http://xmlns.com/foaf/0.1/depiction"].first["value"]
    rescue
    end
  end

  # call DBpedia and cache the response
  def dbpedia_json
    return @dbpedia_json if defined? @dbpedia_json

    @dbpedia_json = nil
    return @dbpedia_json if dbpedia_uri.blank?

    begin
      api = "#{dbpedia_uri.gsub('resource', 'data')}.json"
      response = URI.parse(api).open
      resp = response.read
      @dbpedia_json = JSON.parse(resp)
    rescue
    end
  end

  def dbpedia_data_uri
    "#{dbpedia_uri.gsub('resource', 'data')}.json"
  end

  def dbpedia_uri
    wikipedia_url&.gsub("en.wikipedia.org/wiki", "dbpedia.org/resource")&.gsub("https", "http")
  end

  def dead?
    !died_in.nil? || (person? || animal?) && !born_in.nil? && born_in < 1910
  end

  def default_action
    action = Verb.find_by(name: "was")
    if type == "thing" || type == "place" || type == "place" || type == "group"
      action = Verb.find_by(name: "sited")
    elsif primary_role&.role&.name == "architect"
      action = Verb.find_by(name: "designed")
    elsif primary_role&.role&.name == "benefactor"
      action = Verb.find_by(name: "donated")
    end
    action
  end

  def default_thumbnail_url
    "/assets/NoPersonSqr.png"
  end

  def depiction_from_wikidata!
    return if main_photo

    wikidata_depiction = wikidata&.image
    return unless wikidata_depiction

    begin
      photo = Photo.new(url: wikidata_depiction, person: self)
      photo.populate
      photo.save
    rescue
    end
  end

  def description
    introduction && introduction[..50]
  end

  def destruction_word
    return "until" if thing?

    return "ended in" if group?

    return "closed in" if place?

    "died in"
  end

  def died_in
    died_on&.year
  end

  def died_at
    death_connection&.location
  end

  def existence_word
    alive? ? "is" : "were"
  end

  def family_relationships
    family = []
    relationships.each do |relationship|
      family << relationship if relationship.role.family? == true
    end
    family
  end

  def family?
    family_relationships.size.positive?
  end

  def father
    relationships.each do |relationship|
      return relationship.related_person if relationship.role.role_type == "child" && !relationship.related_person.nil? && relationship.related_person.male?
    end
    nil
  end

  def female?
    self.gender = "f" if ungendered? && roles.any?(&:female?)
    return unless name

    self.gender = "f" if
      ungendered? &&
      %w[
        Abigail
        Ada Adelaide Adele
        Agnes
        Alessandra Alexandra Alice Alison
        Amalie Amelia
        Anastasia Ann Anna Anne Annie Antoinette
        Arabella Aria
        Athena
        Aurora
        Ava
        Ayla
        Beatriz Bella Bertha Betsy Betsey Betty
        Bonnie
        Brenda
        Caroline Cäcilie
        Charlotte Chloe
        Clara
        Constance
        Daisy Darcie
        Deborah Delilah
        Diana
        Dolly Doris Dorothea Dorothy
        Eden Edith
        Elaine Eleanor Elfriede Elisabeth Elise Eliza Elizabeth Ella Ellen Ellie Elly Elodie Eloise Elsbeth Elsa Else Elsie
        Emilia Emilie Emily Emma
        Erika Erin Erna Ernestine
        Esme
        Eva Eve Evelyn Evie
        Fanny
        Fatima
        Flora Florence
        Franziska Freya Frida Frieda
        Georgia Georgina Gerda Gertrud Gertrude
        Gladys
        Grace Greta Grete
        Hallie
        Hanna Harper Harriet Hattie Hazel
        Helen Helene Henrietta Henriette Herta Hertha
        Hilde Hildegard
        Ida
        Imogen
        Ilse
        Irene Iris Irma
        Isabella Isabelle Isla
        Jacqueline Jane Janet Jasmine
        Jeanne Jenny Jennifer Jessica
        Johanna Josephine
        Judith Julia Julie
        Karen
        Kate Käte Käthe Katherine Kathleen
        Keira
        Klara
        Lara Laura Layla
        Letitia
        Lidia Lily Lina Liz
        Lola Lotte Lottie Louise Louisa
        Lucie Lucy Luise Luna
        Lyla Lyra
        Mabel Maeve Maisie Mala Margaret Margery Margot Maria Marianne Marie Marjorie Marjory Martha Mary Maryam Maryse Mathilde Matilda May Maya
        Mercy Meta
        Mia Mila Minna Minnie
        Monica Monika
        Myla Myra
        Nancy
        Nelly Nellie
        Nora Nova
        Olga Olive Olivia
        Ophelia
        Orla
        Ottilie
        Paloma Paula Pauline
        Peggy Penelope
        Phoebe Phyllis
        Poppy
        Precious Priscilla
        Rachel Raya
        Robyn
        Regina
        Roberta Rosa Rose Rosemary Rosie
        Ruby Ruth
        Sally Sara Sarah
        Scarlett
        Selma
        Shelley Shirley
        Sienna
        Sofia Sonia Sophia Sophie
        Susan Susanna
        Teresa
        Thea Theresa Therese Toni
        Ursula
        Vera
        Victoria Violet Virginia
        Wilhelmina Willow Winifred
        Zara Zoe
      ].include?(firstname)
    self.gender = "m" if ungendered? && !inanimate_object?
    gender == "f"
  end

  def fill_wikidata_id
    return if wikidata_id&.match(/Q\d*$/)

    t = name
    t = "#{name} (#{born_in}-#{died_in})" if born_in && died_in
    self.wikidata_id = Wikidata.qcode(t)
  end

  def find_a_grave_url
    "http://www.findagrave.com/cgi-bin/fg.cgi?page=gr&GRid=#{find_a_grave_id}" if find_a_grave_id && !find_a_grave_id&.blank?
  end

  def firstname
    name&.split&.first
  end

  def full_name
    "#{title} #{name} #{letters}".gsub(" , ", ", ").squish
  end

  def group?
    roles.find(&:group?) ? true : false
  end

  def inanimate_object?
    inanimate = gender == "n" || thing? || group? || place?
    self.gender = "n" if inanimate && gender != "n"
    inanimate
  end

  def letters
    letters = ""
    current_personal_roles.each do |pr|
      letters << " #{pr.suffix}" unless pr.suffix.blank? || letters.include?(" #{pr.suffix}")
    end
    letters.squish
  end

  def machine_tag
    "openplaques:subject:id=#{id}"
  end

  def male?
    self.gender = "m" if ungendered? &&
      %w[
        Abel Abraham
        Adam Adolf Adolphus Adrian
        Alan Albert Albie Alexander Alex Alfredo Alfred Alf Allen Alphonse
        Anatole Angelo Andrew Angus Antoine Antonio Anton
        Archibald Archie Arnold Arthur
        Augustus
        Barry
        Benjamin Ben Benedict Bernard
        Bill
        Bob Boris
        Brian Bryan
        Carlo Carl Caspar Casper
        Charles Christian Christopher
        Ciaran
        Claude
        Colin
        Cuthbert
        Cyril
        Daniel Dan Danny David Davey
        Dennis
        Dick
        Dominic
        Donald
        Duncan
        Edgar Edmund Edmond Edmund Edward Edwarde Edwardo Edwin
        Elias Elijah Elliott
        Eric Ernest Ernesto
        Felice Felix
        Filippo
        Francesco Francisco Francis Frank Fraser Frederic Frederick Fred
        Gaetano Gary Gavin
        George Georges Gerard
        Giacomo Giovanni Gilbert Giulio
        Gus
        Harold Harry
        Henri Henry Henryk Herbert Herman
        Horace Howard
        Hugh Humphrey
        Isaac
        Ivan
        Jack Jacob Jacques James
        Jean-Paul Jeremy
        Jimmy Jim
        John Johnny Jon Jonas Josiah Joseph
        Karl
        Kenneth Ken
        Laurent Lawrence
        Len Leonard Leopold Leo Lewis
        Lorenzo Louis
        Luciano Luigi
        Marcel Marco Maurice Martin Matthew Matt Matthias
        Michael Michel Mick
        Montague Montgomery
        Murray
        Nathan
        Neil
        Noah Norman
        Nicholas Nick Nicolas
        Owen
        Patrick Paul
        Pedro Percy Peter Petr
        Philip Philippe
        Pierre Pietro
        Raffaello Ralph Raymond Ray
        Rees Reginald Reg Reggie
        Richard
        Robert Roberto Rod Roger Roland Rory Ross Rowland Roy
        Russell Russ
        Samuel
        Sebastian
        Sergey
        Sidney Sid Simon
        Solomon
        Spencer
        Stanley Stephen Steve Steven Stewart
        Stuart
        Terry
        Theodorus Theo Thomas
        Tommy Tom
        Ugo
        Vincent Vince Vincenzo
        Waldo Walter
        Wilfred Wilf William Will Willie
        Zachariah Zachary Zach
      ].include?(firstname)
    !female?
  end

  def mother
    relationships.each do |relationship|
      return relationship.related_person if relationship.role.role_type == "child" && !relationship.related_person.nil? && relationship.related_person.female?
    end
    nil
  end

  def name=(val)
    # ensure use of a standard apostrophe
    write_attribute(:name, val&.gsub("’", "'")&.squish)
  end

  def name_and_dates
    "#{full_name} #{dates}".squish
  end

  # a set of versions of a person's name, in precision order
  def names
    nameparts = name.split
    firstinitial = nameparts.second ? "#{firstname[0, 1]}." : ""
    secondname = nameparts.third ? nameparts.second : ""
    secondinitial = nameparts.third ? "#{secondname[0, 1]}." : ""
    middlenames = nameparts.length > 2 ? nameparts.from(1).to(nameparts.from(1).length - 2) : []
    middleinitials = ""
    middlenames.each_with_index do |name, index|
      middleinitials << " " if index.positive?
      middleinitials << "#{name.to_s[0, 1]}."
    end
    lastname = nameparts.last
    lastname_is_roman_numeral = lastname.match? /^M{0,4}(CM|CD|D?C{0,3})(XC|XL|L?X{0,3})(IX|IV|V?I{0,3})$/
    names = []
    names << full_name # Sir Joseph Aloysius Hansom CBE KBE / King Charles I of England
    names << "#{title} #{name}" if titled? # Sir Joseph Aloysius Hansom / King Charles I
    names << full_name.gsub(title, "").squish if full_name.include?(" of ") && titled? # Charles I of England
    names += aka.compact # Boz, Charlie Cheese, and Crackers
    names << "#{title} #{firstinitial} #{middleinitials} #{lastname}" if titled? && secondname.present? # Sir J. A. Hansom
    names << "#{title} #{firstinitial} #{lastname}" if titled? && lastname.present? && !lastname_is_roman_numeral # Sir J. Hansom
    names << name if name != full_name # Joseph Aloysius Hansom
    if name.include? "," # George Inn, Barcombe
      names << name.split(/,/).first
    else
      names << "#{title} #{name.split(/ of /).first}" if name.include?(" of ") && titled? # King Charles II [of England]
      names << name.split(/ of /).first if name.include?(" of ") # [King] Charles II [of England]
      names << "#{firstname} #{middleinitials} #{lastname}" if secondname.present? # Joseph A[loysius]. R[obert]. Hansom
      names << "#{firstinitial} #{middleinitials} #{lastname}" if secondname.present? # J. A. R. Hansom
      names << "#{firstname} #{nameparts.second} #{lastname}" if secondname.present? # Joseph Aaron Hansom
      names << "#{firstname} #{secondinitial} #{lastname}" if secondname.present? # Joseph A. Hansom
      names << "#{firstinitial} #{secondname} #{lastname}" if secondname.present? # J. Aaron Hansom
      names << "#{title} #{firstname} #{lastname}" if secondname.present? && titled? # Sir Joseph Hansom
      names << "#{firstname} #{lastname}" if secondname.present? # Joseph Hansom
      names << "#{firstinitial} #{lastname}" if lastname.present? && !lastname_is_roman_numeral # J. Hansom
      names << "#{title} #{lastname}" if titled? && !lastname_is_roman_numeral # Lord Carlisle
      names << "#{title} #{firstname}" if titled? # Sir William
      names << lastname if lastname.present? && !lastname_is_roman_numeral # Kitchener
      names << firstname if lastname.present? # Charles
    end
    names.uniq.compact
  end

  def non_family_relationships
    non_family = []
    relationships.each do |relationship|
      non_family << relationship if relationship.role.family? != true
    end
    non_family
  end

  def person?
    !(animal? || thing? || group? || place?)
  end

  def personal_pronoun
    return "it" if inanimate_object?

    "they"
  end

  def place?
    roles.find(&:place?) ? true : false
  end

  def possessive
    return "its" if inanimate_object?

    return "their" if female?

    return "their" if male?

    "their"
  end

  def primary_role
    primary_roles&.first
  end

  def primary_roles
    @primary_roles ||= begin
      r = personal_roles.select(&:primary?)
      if r.empty?
        if !straight_roles.empty?
          # if >1 then cannot judge which is the "best" role
          r << straight_roles.first
        elsif !non_family_relationships.empty?
          r << non_family_relationships.first
        end
      end
      r
    end
  end

  def primary_role_name
    primary_role&.name
  end

  def related_to?(person)
    relationships.each do |r|
      return true if r.related_person == person
    end
    false
  end

  def relationships
    @relationships ||= begin
      relationships = personal_roles.select(&:relationship?)
      relationships.sort { |a, b| a.started_at.to_s <=> b.started_at.to_s }
    end
  end

  def role_names
    names = []
    personal_roles.each { |personal_role| names << personal_role.name }
    names
  end

  def sex
    return "female" if female?

    return "object" if inanimate_object?

    "male"
  end

  def siblings
    siblings = []
    father&.children&.each { |child| siblings << child if child != self }
    mother&.children&.each { |child| siblings << child if child != self }
    siblings.uniq.sort! { |a, b| a.born_on || 0 <=> b.born_on || 0 }
  end

  def spousal_relationships
    spousal_relationships = []
    relationships.each do |relationship|
      spousal_relationships << relationship if relationship.role.role_type == "spouse"
    end
    spousal_relationships
  end

  def spouses
    people = []
    relationships.each do |relationship|
      people << relationship.related_person if relationship.role.role_type == "spouse"
    end
    people
  end

  def straight_roles
    @straight_roles ||= begin
      straight_roles = personal_roles.reject(&:relationship?)
      straight_roles.sort { |a, b| a.primary.to_s + a.started_at.to_s <=> a.primary.to_s + b.started_at.to_s }
    end
  end

  def surname
    name[name.downcase.rindex(" #{surname_starts_with.downcase}") ? name.downcase.rindex(" #{surname_starts_with.downcase}") + 1 : 0, name.size]
  end

  def thing?
    roles.find(&:thing?) ? true : false
  end

  def title
    title = ""
    current_personal_roles.each do |pr|
      if !pr.role.prefix.blank?
        # NB a clergyman or Commonwealth citizen does not get called 'Sir'
        title << "#{pr.role.prefix} " if !title.include?(pr.role.prefix) && !(pr.role.prefix == "Sir" && clergy?)
      elsif pr.role.used_as_a_prefix? && !title.include?(pr.role.display_name)
        title << "#{role.display_name} "
      end
    end
    title.squish
  end

  def titled?
    title != ""
  end

  def to_s
    name
  end

  def type
    return "man" if person? && male?

    return "woman" if person? && female?

    return "person" if person?

    return "animal" if animal?

    return "thing" if thing?

    return "place" if place?

    return "group" if group?

    "?"
  end

  def unaccented_name
    name.tr(
      "ÀÁÂÃÄÅàáâãäåĀāĂăĄąÇçĆćĈĉĊċČčÐðĎďĐđÈÉÊËèéêëĒēĔĕĖėĘęĚěĜĝĞğĠġĢģĤĥĦħÌÍÎÏìíîïĨĩĪīĬĭĮįİıĴĵĶķĸĹĺĻļĽľĿŀŁłÑñŃńŅņŇňŉŊŋÒÓÔÕÖØòóôõöøŌōŎŏŐőŔŕŖŗŘřŚśŜŝŞşŠšſŢţŤťŦŧÙÚÛÜùúûüŨũŪūŬŭŮůŰűŲųŴŵÝýÿŶŷŸŹźŻżŽž",
      "AAAAAAaaaaaaAaAaAaCcCcCcCcCcDdDdDdEEEEeeeeEeEeEeEeEeGgGgGgGgHhHhIIIIiiiiIiIiIiIiIiJjKkkLlLlLlLlLlNnNnNnNnnNnOOOOOOooooooOoOoOoRrRrRrSsSsSsSssTtTtTtUUUUuuuuUuUuUuUuUuUuWwYyyYyYZzZzZz"
    ).gsub(/[Ææ]/, "Æ": "AE", "æ": "ae")
  end

  def ungendered?
    gender == "u"
  end

  def update_index
    self.index = name[0, 1].downcase
    if surname_starts_with.blank?
      self.surname_starts_with = name[name.rindex(" ") ? name.rindex(" ") + 1 : 0, 1].downcase
    end
    surname_starts_with.downcase!
  end


  def uri(format = :html)
    "https://openplaques.org#{Rails.application.routes.url_helpers.person_path(self, format: format)}"
  end

  def wikidata
    return unless wikidata_id

    Wikidata.new(wikidata_id)
  end

  def wikidata_url
    "https://www.wikidata.org/wiki/#{wikidata_id}" if wikidata_id && !wikidata_id&.blank? && wikidata_id != "Q" && wikidata_id != "t"
  end

  def wikipedia_url
    return en_wikipedia_url if en_wikipedia_url

    update(en_wikipedia_url: Wikidata.new(wikidata_id).en_wikipedia_url)
    en_wikipedia_url
  rescue
    # timeout?
    puts "Wikidata timeout?"
  end
end
