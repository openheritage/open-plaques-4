# <rails-lens:schema:begin>
# table = "plaques"
# database_dialect = "PostgreSQL"
#
# columns = [
#   { name = "id", type = "integer", pk = true, null = false },
#   { name = "erected_at", type = "date" },
#   { name = "latitude", type = "float" },
#   { name = "longitude", type = "float" },
#   { name = "created_at", type = "datetime" },
#   { name = "updated_at", type = "datetime" },
#   { name = "inscription", type = "text" },
#   { name = "reference", type = "string" },
#   { name = "notes", type = "text" },
#   { name = "parsed_inscription", type = "text" },
#   { name = "colour_id", type = "integer" },
#   { name = "photos_count", type = "integer", null = false, default = "0" },
#   { name = "language_id", type = "integer" },
#   { name = "description", type = "text" },
#   { name = "inscription_is_stub", type = "boolean", default = "false" },
#   { name = "personal_connections_count", type = "integer", default = "0" },
#   { name = "series_id", type = "integer" },
#   { name = "is_accurate_geolocation", type = "boolean", default = "true" },
#   { name = "is_current", type = "boolean", default = "true" },
#   { name = "inscription_in_english", type = "text" },
#   { name = "series_ref", type = "string" },
#   { name = "address", type = "string" },
#   { name = "area_id", type = "integer" },
#   { name = "openstreetmap", type = "string" }
# ]
#
# indexes = [
#   { name = "geo", columns = ["latitude", "longitude"] },
#   { name = "index_plaques_on_area_id", columns = ["area_id"] },
#   { name = "index_plaques_on_colour_id", columns = ["colour_id"] },
#   { name = "index_plaques_on_series_id", columns = ["series_id"] }
# ]
#
# [polymorphic]
# targets = [{ name = "google_analytics", as = "record" }, { name = "taggings", as = "taggable" }, { name = "category_taggings", as = "taggable" }, { name = "tag_taggings", as = "taggable" }]
#
# [callbacks]
# before_save = [{ method = "save_cached_tag_list" }, { method = "use_other_colour_id" }, { method = "usa_townify" }, { method = "unshout" }, { method = "translate" }, { method = "geolocate_from_osm" }]
# after_save = [{ method = "save_owned_tags" }, { method = "save_tags" }]
# before_update = [{ method = "proc" }]
# after_commit = [{ method = "notify_slack" }, { method = "proc" }]
# after_rollback = [{ method = "restore_tag_list_baselines" }]
#
# notes = ["language_id:INDEX", "area_id:FK_CONSTRAINT", "colour_id:FK_CONSTRAINT", "language_id:FK_CONSTRAINT", "series_id:FK_CONSTRAINT", "google_analytics:N_PLUS_ONE", "taggings:N_PLUS_ONE", "base_tags:N_PLUS_ONE", "category_taggings:N_PLUS_ONE", "categories:N_PLUS_ONE", "tag_taggings:N_PLUS_ONE", "tags:N_PLUS_ONE", "personal_connections:N_PLUS_ONE", "photos:N_PLUS_ONE", "sponsorships:N_PLUS_ONE", "organisations:N_PLUS_ONE", "latitude:NOT_NULL", "longitude:NOT_NULL", "inscription:NOT_NULL", "reference:NOT_NULL", "notes:NOT_NULL", "parsed_inscription:NOT_NULL", "description:NOT_NULL", "inscription_is_stub:NOT_NULL", "personal_connections_count:NOT_NULL", "is_accurate_geolocation:NOT_NULL", "is_current:NOT_NULL", "inscription_in_english:NOT_NULL", "series_ref:NOT_NULL", "address:NOT_NULL", "openstreetmap:NOT_NULL", "openstreetmap:LIMIT", "inscription:STORAGE", "notes:STORAGE", "parsed_inscription:STORAGE", "description:STORAGE", "inscription_in_english:STORAGE"]
# <rails-lens:schema:end>


require "aws-sdk-translate"

# A physical commemorative plaque, which is either currently installed, or
# was once installed on a building, site or monument. Our definition of plaques is quite wide,
# encompassing 'traditional' blue plaques that commemorate a historic person's connection to a
# place, as well as plaques that commemorate buildings, events, and so on.
class Plaque < ApplicationRecord
  include ApplicationHelper
  include ActionView::Helpers::TextHelper
  include Geolocatable

  acts_as_taggable_on :categories
  acts_as_taggable_on :tags
  belongs_to :area, counter_cache: true, optional: true
  belongs_to :colour, counter_cache: true, optional: true
  belongs_to :language, counter_cache: true, optional: true
  belongs_to :series, counter_cache: true, optional: true
  has_many :personal_connections, dependent: :destroy
  has_many :people, -> { distinct }, through: :personal_connections
  has_many :photos, -> { where(of_a_plaque: true).order(:shot) }, inverse_of: :plaque
  has_many :sponsorships, dependent: :destroy
  has_many :organisations, through: :sponsorships
  delegate :name, to: :colour, prefix: true, allow_nil: true
  delegate :name, :alpha2, to: :language, prefix: true, allow_nil: true
  before_save :use_other_colour_id
  before_save :usa_townify
  before_save :unshout
  before_save :translate
  before_save :geolocate_from_osm
  before_update do
    raise "spammer attempt to spoil coordinates" if latitude_changed? && latitude.zero?
    raise "spammer attempt to spoil coordinates" if longitude_changed? && longitude.zero?
  end
  after_commit :notify_slack, on: :create
  accepts_nested_attributes_for :photos, reject_if: proc { |attributes| attributes["photo_url"].blank? }
  validates_uniqueness_of :series_ref, scope: [ :series_id ], if: -> { series_id && series_ref.present? }
  scope :by_series_ref, -> { order(:series_ref) }
  scope :coloured, -> { where("colour_id IS NOT NULL") }
  scope :connected, -> { where("personal_connections_count > 0").order(id: :desc) }
  scope :current, -> { where(is_current: true).order(id: :desc) }
  scope :detailed_address_no_geo, -> { where(latitude: nil).where("address IS NOT NULL") } # TODO: fix this
  scope :geolocated, -> { where([ "plaques.latitude IS NOT NULL" ]) }
  scope :geo_no_location, -> { where([ "latitude IS NOT NULL AND address IS NULL" ]) }
  scope :no_description, -> { where("description = '' OR description IS NULL") }
  scope :no_english_version, -> { where("language_id > 1").where(inscription_is_stub: false, inscription_in_english: nil) }
  scope :partial_inscription, -> { where(inscription_is_stub: true).order(id: :desc) }
  scope :partial_inscription_photo, -> { where(photos_count: 1..99_999, inscription_is_stub: true).order(id: :desc) }
  scope :photographed, -> { where("photos_count > 0") }
  scope :photographed_not_coloured, -> { where([ "photos_count > 0 AND colour_id IS NULL" ]) }
  scope :uncoloured, -> { where(colour_id: nil) }
  scope :unconnected, -> { where(personal_connections_count: 0).order(id: :desc) }
  scope :ungeolocated, -> { where(latitude: nil).order(id: :desc) }
  scope :unphotographed, -> { where(photos_count: 0, is_current: true).order(id: :desc) }
  attr_accessor :country, :other_colour_id, :force_us_state

  def as_geojson(options = {})
    options = { only: %i[id uri inscription] } if !options || !options[:only]
    {
      type: "Feature",
      geometry: {
        type: "Point",
        coordinates: [ longitude, latitude ],
        is_accurate: is_accurate_geolocation
      },
      properties: as_json(options)
    }
  end

  def as_json(options = {})
    if !options || !options[:only]
      options = {
        only: %i[id inscription erected_at is_current updated_at latitude longitude],
        include: {
          photos: {
            only: [],
            methods: %i[uri thumbnail_url shot_name attribution]
          },
          organisations: {
            only: [ :name ],
            methods: [ :uri ]
          },
          language: {
            only: %i[name alpha2]
          },
          area: {
            only: :name,
            include: {
              country: {
                only: %i[name alpha2],
                methods: :uri
              }
            },
            methods: :uri
          },
          people: {
            only: [],
            methods: %i[uri full_name primary_role_name]
          },
          see_also: {
            only: [],
            methods: %i[uri]
          }
        },
        methods: %i[uri title address subjects colour_name machine_tag geolocated? photographed? thumbnail_url]
      }
    end
    super options
  end

  def coordinates
    geolocated? ? "#{latitude},#{longitude}" : ""
  end

  def distance_between(lat1, lon1, lat2, lon2)
    rad_per_deg = Math::PI / 180
    earth_radius_in_meters = 6_371_000
    lat1_rad = lat1.to_f * rad_per_deg
    lat2_rad = lat2.to_f * rad_per_deg
    lon1_rad = lon1.to_f * rad_per_deg
    lon2_rad = lon2.to_f * rad_per_deg
    a = Math.sin((lat2_rad - lat1_rad) / 2)**2 + Math.cos(lat1_rad) * Math.cos(lat2_rad) * Math.sin((lon2_rad - lon1_rad) / 2)**2
    c = 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a))
    (earth_radius_in_meters * c).round # Delta in meters
  end

  def distance_to(thing)
    distance_between(latitude, longitude, thing.latitude, thing.longitude)
  end

  def erected_at_string
    return unless erected_at?

    if erected_at.month == 1 && erected_at.day == 1
      erected_at.year.to_s
    else
      erected_at.to_s
    end
  end

  def erected?
    if erected_at?
      return false if erected_at.year > Date.today.year

      return false if erected_at.day != 1 && erected_at.month != 1 && erected_at > Date.today
    end

    true
  end

  def erected_at_string=(date)
    self.erected_at = if date&.match(/\d\d\d\d/)
      Date.parse("#{date}-01-01")
    elsif date.present?
      Date.parse(date)
    else
      date
    end
  rescue
    Rails.logger.error("could not parse Date #{date}")
  end

  def foreign?
    !(language.nil? || language&.alpha2 == "en")
  end

  def full_address
    a = address || ""
    if area
      a += ", #{area&.name}"
      a += ", #{area.country&.name}"
    end
    a
  end

  def inscription=(val)
    # ensure use of a standard apostrophe
    write_attribute(:inscription, val.gsub("’", "'").squish)   
  end 

  def inscription_preferably_in_english
    translate
    inscription_in_english && !inscription_in_english.blank? ? inscription_in_english.gsub(/\r/, " ").gsub(/\n/, " ") : inscription.gsub(/\r/, " ").gsub(/\n/, " ")
  end

  def latitude
    super ? super.round(5) : nil
  end

  def lead_subject
    people.first
  end

  def longitude
    super ? super.round(5) : nil
  end

  def machine_tag
    "openplaques:id=#{id}"
  end

  def main_photo
    @main_photo ||= photos.first&.preferred_clone? ? photos.first : photos.second
  end

  def main_photo_reverse
    photos.reverse_detail_order.first unless photos.empty?
  end

  def other_photos
    others = []
    photos.each do |p|
      others << p if p != main_photo && p.preferred_clone?
    end
    others.uniq
  end

  def openstreetmap=(value)
    super(value.to_s.match(/\D*(\d*)/)[1])
  end

  def openstreetmap_url
    return "https://osm.org/node/#{openstreetmap.match(/\D*(\d*)/)[1]}" if openstreetmap.present?

    geolocated? ? "https://osm.org/#map=19/#{latitude}/#{longitude}" : "https://osm.org/search?query=#{full_address}"
  end

  def photographed?
    photos_count.positive?
  end

  def roughly_geolocated?
    !geolocated? || (geolocated? && !is_accurate_geolocation)
  end

  def see_also
    if id
      sql = "select distinct
        plaques.id,
        plaques.inscription,
        plaques.area_id,
        plaques.latitude,
        plaques.longitude,
        plaques.series_id,
        plaques.series_ref
        from personal_connections as pc_main
        inner join personal_connections as pc_related
           on pc_related.person_id = pc_main.person_id
        inner join plaques on plaques.id = pc_related.plaque_id
        where pc_main.plaque_id = #{id}
          and pc_related.plaque_id != #{id}"
      @related_plaques ||= Plaque.find_by_sql(sql)
      ActiveRecord::Associations::Preloader.new(records: @related_plaques, associations: %i[photos area]).call
      @related_plaques
    else
      # not been saved yet
      []
    end
  end

  # 1.upto(Plaque.maximum(:id)).each { |i| p = Plaque.find_by_id(i); p&.serialize(format: :json) }
  def serialize(format: :geojson)
    case format
    when :geojson
      io = StringIO.new(JSON.dump(as_geojson))
      key = "#{id}.geojson"
    when :csv
      io = StringIO.new(PlaqueCsv.new([ self ]).build)
      key = "#{id}.csv"
    when :json
      io = StringIO.new(JSON.dump(as_json))
      key = "#{id}.json"
    end
    as = ActiveStorage::Blob.service
    if as.class.name.include? "Disk"
      p = if us_state
            if area.present?
              File.join as.root, area.country.name.parameterize, us_state.parameterize, area.town.parameterize, key
            else
              File.join as.root, "united-states", us_state&.parameterize, key
            end
      elsif area.present?
            File.join as.root, area.country&.name&.parameterize, area.town&.parameterize, key
      else
            File.join as.root, key
      end
      path_for = p.tap { |path| FileUtils.mkdir_p File.dirname(path) }
      IO.copy_stream(io, path_for)
    else
      key = [ area&.country&.name&.parameterize, us_state&.parameterize, area&.town&.parameterize, key ].reject(&:nil?).join("/")
      as.upload(key, io, checksum: nil, content_type: "application/json")
    end
  end

  def subjects
    number_of_subjects = 3
    if people.size == number_of_subjects + 1
      first_people = []
      people.first(number_of_subjects - 1).each do |person|
        first_people << person[:name]
      end
      first_people << pluralize_with_no(people.size - number_of_subjects + 1, "other")
      first_people.to_sentence
    elsif people.size > number_of_subjects
      first_4_people = []
      people.first(number_of_subjects).each do |person|
        first_4_people << person[:name]
      end
      first_4_people << pluralize_with_no(people.size - number_of_subjects, "other")
      first_4_people.to_sentence
    elsif !people.empty?
      people.collect(&:name).to_sentence
    end
  end

  def thumbnail_url
    return nil if main_photo.nil?

    main_photo.thumbnail_url != "" ? main_photo.thumbnail_url : main_photo.file_url
  end

  def title
    if people.size > 4
      first_4_people = []
      people.first(4).each do |person|
        first_4_people << person[:name]
      end
      first_4_people << pluralize_with_no(people.size - 4, "other")
      first_4_people.to_sentence
    elsif people.any?
      t = people.collect(&:name).to_sentence
      t += " #{colour_name}" if colour_name && colour_name != "unknown"
      "#{t} plaque"
    elsif colour_name && colour_name != "unknown"
      t = "#{colour_name.to_s.capitalize} plaque"
      t += " № #{id}" if id.present?
      t
    elsif id.present?
      "plaque № #{id}"
    else
      "plaque"
    end
  end

  def to_s
    title
  end

  def translate
    return unless foreign? && inscription_in_english.blank?

    begin
      client = Aws::Translate::Client.new(region: "eu-west-1")
      resp = client.translate_text(
        {
          text: inscription,
          source_language_code: language.alpha2,
          target_language_code: "en"
        }
      )
      self.inscription_in_english = "#{resp.translated_text} [AWS Translate]"
    rescue
      puts("plaque #{id} failed to translate")
    end
  end

  def uri
    "https://openplaques.org#{Rails.application.routes.url_helpers.plaque_path(self)}" if id
  end

  def usa_townify
    return unless area.nil? && us_state

    usa = Country.find_by(alpha2: "us")
    state_towns = Area.where("country_id = #{usa.id} and name ilike '%#{us_state}'")
    state_towns.each do |area|
      # match any address that includes a town name from the state
      next unless area.name != ", #{us_state}" && address.include?(area.town)

      self.area = area
      self.address = address.reverse.sub(", #{area.name}".reverse, "").reverse.squish
      self.address = address.reverse.sub(area.name.reverse, "").reverse.squish
      self.address = address.reverse.sub("in #{area.town}".reverse, "").reverse.squish
      self.address = address.reverse.sub(", #{area.town}".reverse, "").reverse.squish
      break
    end
  end

  def us_state
    return area&.state if area

    return force_us_state if force_us_state

    matches = /(.*), ([A-Z][A-Z]\z)/.match(address)
    matches[2] if matches
  end

  def wikimedia_tag
    "{{Open Plaques|plaqueid=#{id}}}"
  end

  # from OpenStreetMap documentation
  def self.get_lat_lng_for_number(zoom, xtile, ytile)
    n = 2.0**zoom
    lon_deg = xtile / n * 360.0 - 180.0
    lat_rad = Math.atan(Math.sinh(Math::PI * (1 - 2 * ytile / n)))
    lat_deg = 180.0 * (lat_rad / Math::PI)
    { lat_deg: lat_deg, lng_deg: lon_deg }
  end

  # from OpenStreetMap documentation
  def self.get_tile_number(lat_deg, lng_deg, zoom)
    lat_rad = lat_deg / 180 * Math::PI
    n = 2.0**zoom
    x = ((lng_deg + 180.0) / 360.0 * n).to_i
    y = ((1.0 - Math.log(Math.tan(lat_rad) + (1 / Math.cos(lat_rad))) / Math::PI) / 2.0 * n).to_i
    { x: x, y: y }
  end

  def self.tile(zoom, xtile, ytile, options)
    top_left = get_lat_lng_for_number(zoom, xtile, ytile)
    bottom_right = get_lat_lng_for_number(zoom, xtile + 1, ytile + 1)
    latitude = bottom_right[:lat_deg].to_s..top_left[:lat_deg].to_s
    longitude = top_left[:lng_deg].to_s..bottom_right[:lng_deg].to_s
    # tile = '/plaques/'
    # tile += options + '/' if options && options != '' && options != 'all'
    # tile += "tiles/#{zoom}/#{xtile}/#{ytile}"
    case options
    when "unphotographed"
      unphotographed
        .select(:id, :inscription, :latitude, :longitude, :is_accurate_geolocation)
        .where(latitude: latitude, longitude: longitude)
    when "unconnected"
      unconnected
        .select(:id, :inscription, :latitude, :longitude, :is_accurate_geolocation)
        .where(latitude: latitude, longitude: longitude)
    else
      self
        .select(:id, :inscription, :latitude, :longitude, :is_accurate_geolocation)
        .where(latitude: latitude, longitude: longitude)
    end
  end

  private

  def geolocate_from_osm
    return unless openstreetmap_changed? && openstreetmap.present?

    api = "https://www.openstreetmap.org/api/0.6/node/#{openstreetmap}"
    response = URI.parse(api).open
    resp = response.read
    matches = resp.match /lat="(-*\d*.\d*)" lon="(-*\d*.\d*)/
    return unless matches

    tolerance = 0.5
    osm_latitude = matches[1].to_f
    osm_longitude = matches[2].to_f
    if geolocated? && ((latitude - osm_latitude).abs > tolerance || (longitude - osm_longitude).abs > tolerance)
      phrase = "https://osm.org/node/#{openstreetmap} possibly has an incorrect openplaques:id tag value"
      Rails.logger.debug(phrase)

      hook = ENV.fetch("SLACKHOOK", "")
      return if hook.empty?
  
      notifier = Slack::Notifier.new(hook)
      notifier.ping "<a href='https://osm.org/node/#{openstreetmap}'>node/#{openstreetmap}</a> possibly has an incorrect openplaques:id tag value"
      return
    end
    self.latitude = osm_latitude
    self.longitude = osm_longitude
    self.is_accurate_geolocation = true
  end

  # this action is not an essential part of the data model
  # could consider wisper gem for simple pub-sub
  # https://karolgalanciak.com/blog/2019/11/30/from-activerecord-callbacks-to-publish-slash-subscribe-pattern-and-event-driven-design/
  def notify_slack
    return unless Rails.env.production?

    hook = ENV.fetch("SLACKHOOK", "")
    return if hook.empty?

    notifier = Slack::Notifier.new(hook)
    phrase = [ "a new plaque was created", "someone just added", "new plaque alert!" ].sample
    notifier.ping "#{phrase} <a href='#{uri}'>#{inscription_preferably_in_english}</a>"
  end

  def unshout
    return unless inscription && inscription&.upcase == inscription

    # IT IS ALL IN CAPITALS, I AM SHOUTING
    self.inscription = inscription.capitalize
  end

  def use_other_colour_id
    self.colour_id = other_colour_id if !colour && other_colour_id
  end
end
