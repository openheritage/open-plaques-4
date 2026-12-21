require "open-uri"
require "ostruct"

# Wikidata has structure "entities": {"Q123": { ... }}
# The Q code is unknown to us in advance
class OpenStruct
  def disambiguation?
    q&.descriptions&.en&.value&.to_s&.include?("disambiguation page")
  end

  def not_found?
    qcode == "-1"
  end

  def qcode
    entities&.root_key&.to_s
  end

  def q
    entities&.send(qcode.to_s)
  end

  def root_key
    @table.keys.first
  end
end

# A Wikidata object has much information in the open graph
class Wikidata
  def self.qcode(term)
    term = term.tr(
      "’ß#ÀÁÂÃÄÅàáâãäåĀāĂăĄąÇçĆćĈĉĊċČčÐðĎďĐđÈÉÊËèéêëĒēĔĕĖėĘęĚěĜĝĞğĠġĢģĤĥĦħÌÍÎÏìíîïĨĩĪīĬĭĮįİıĴĵĶķĸĹĺĻļĽľĿŀŁłÑñŃńŅņŇňŉŊŋÒÓÔÕÖØòóôõöøŌōŎŏŐőŔŕŖŗŘřŚśŜŝŞşŠšſŢţŤťŦŧÙÚÛÜùúûüŨũŪūŬŭŮůŰűŲųŴŵÝýÿŶŷŸŹźŻżŽž",
      "'s AAAAAAaaaaaaAaAaAaCcCcCcCcCcDdDdDdEEEEeeeeEeEeEeEeEeGgGgGgGgHhHhIIIIiiiiIiIiIiIiIiJjKkkLlLlLlLlLlNnNnNnNnnNnOOOOOOooooooOoOoOoRrRrRrSsSsSsSssTtTtTtUUUUuuuuUuUuUuUuUuUuWwYyyYyYZzZzZz"
    )
    term.gsub!(/[Ææ]/, "Æ": "AE", "æ": "ae")
    api_root = "https://www.wikidata.org/w/api.php?action="
    name_and_dates = term.match(/(.*) \((\d\d\d\d)\s*-*\s*(\d\d\d\d)\)/)
    if name_and_dates
      name = name_and_dates[1]
      born = name_and_dates[2]
      died = name_and_dates[3]
    else
      name_and_dates = term.match(/(.*) \(d.\s*-*\s*(\d\d\d\d)\)/)
      if name_and_dates
        name = name_and_dates[1]
        died = name_and_dates[2]
      else
        name_and_dates = term.match(/(.*) \(b.\s*-*\s*(\d\d\d\d)\)/)
        if name_and_dates
          name = name_and_dates[1]
          born = name_and_dates[2]
        else
          name = term
        end
      end
    end
    begin
      api = "#{api_root}wbgetentities&sites=enwiki&titles=#{name}&format=json"
      Rails.logger.debug(api)
      response = URI.parse(api).open
      resp = response.read
      wikidata = JSON.parse(resp, object_class: OpenStruct)
      if wikidata.not_found?
        #  try again with first letter in uppercase
        name = name[0].upcase + name[1..]
        api = "#{api_root}wbgetentities&sites=enwiki&titles=#{name}&format=json"
        Rails.logger.debug(api)
        response = URI.parse(api).open
        resp = response.read
        wikidata = JSON.parse(resp, object_class: OpenStruct)
      end
      if (wikidata.not_found? || wikidata.disambiguation?) && (born || died)
        api = "#{api_root}query&list=search&srsearch=#{name}&format=json"
        Rails.logger.debug(api)
        response = URI.parse(api).open
        resp = response.read
        search_wikidata = JSON.parse(resp, object_class: OpenStruct)
        search_wikidata.query.search.each do |search_result|
          w = Wikidata.new(search_result.title)
          return w.qcode if w.dates?(born, died) && !w.disambiguation?
        end
      end
      if wikidata.not_found? || wikidata.disambiguation?
        nil
      elsif born || died
        w = Wikidata.new(wikidata.qcode)
        w.qcode if w.dates?(born, died)
      else
        wikidata.qcode
      end
    rescue URI::InvalidURIError
      Rails.logger.error "nasty char in there"
    rescue OpenURI::HTTPError => e
      Rails.logger.error e.message
    end
  end

  def initialize(wikidata_id)
    return unless wikidata_id&.match(/Q\d*$/)

    @id = wikidata_id
  end

  def claims
    return if !data || data.not_found?

    data.q&.claims
  end

  def born_in
    return unless claims

    c = claims.P569&.select { |c| c.rank == "preferred" }&.first || claims.P569&.first
    t = c&.mainsnak&.datavalue&.value&.time
    return unless t

    t.match(/\+*(\d*)/)[1]
  end

  def born_on
    return unless claims

    c = claims.P569&.select { |c| c.rank == "preferred" }&.first || claims.P569&.first
    t = c&.mainsnak&.datavalue&.value&.time
    precision = c&.mainsnak&.datavalue&.value&.precision

    # can be +1600-00-00 for 'unknown month and day' which breaks datetime
    return unless t && precision == 11 # day-level precision

    t.match(/\+*(\d*-\d\d-\d\d)/)[1]
  end

  def born_on_circa
    return unless born_in

    born_on || born_in + "-01-01"
  end

  def dates?(born, died)
    return false if disambiguation?
    return false unless (born.present? && born_in.present?) || (died.present? && died_in.present?)

    Rails.logger.debug("#{qcode} does (#{born}-#{died}) == (#{born_in}-#{died_in}) ?")
    b_match = born.present? && born_in.present? ? born.to_s == born_in: true
    d_match = died.present? && died_in.present? ? died.to_s == died_in : true
    b_match && d_match
  end

  def died_in
    return unless claims

    c = claims.P570&.select { |c| c.rank == "preferred" }&.first || claims.P570&.first
    t = c&.mainsnak&.datavalue&.value&.time
    return unless t

    t.match(/\+*(\d*)/)[1]
  end

  def died_on
    return unless claims

    c = claims.P570&.select { |c| c.rank == "preferred" }&.first || claims.P570&.first
    t = c&.mainsnak&.datavalue&.value&.time
    precision = c&.mainsnak&.datavalue&.value&.precision

    # can be +1600-00-00 for 'unknown month and day' which breaks datetime
    return unless t && precision == 11 # day-level precision

    t.match(/\+*(\d*-\d\d-\d\d)/)[1]
  end

  def died_on_circa
    return unless died_in

    died_on || died_in + "-01-01"
  end

  def disambiguation?
    return unless claims

    data.disambiguation?
  end

  def en_wikipedia_url
    return if !data || data.not_found?

    t = data&.q&.sitelinks&.enwiki&.title
    "https://en.wikipedia.org/wiki/#{t.gsub(' ', '_')}" if t
  end

  def image
    return unless claims

    t = claims.P18&.first&.mainsnak&.datavalue&.value

    "https://commons.wikimedia.org/wiki/File:#{t}" if t
  end

  def not_found?
    data&.not_found?
  end

  def qcode
    return if !data || data.not_found?

    data.qcode
  end

  def url
    "https://www.wikidata.org/wiki/#{@id}"
  end

  private

  def data
    @data ||= begin
      Rails.logger.debug("GET WIKIDATA")
      root = "https://www.wikidata.org/w/api.php"
      uri = "#{root}?action=wbgetentities&ids=#{@id}&format=json"
      # response = URI.parse(api).open
      config = {
        headers: { "User-Agent": "OpenPlaques/4.0 (https://openplaques.org/; jez.nicholson+openplaques@gmail.com) open-plaques/4.0" },
        verify: false
        # , debug_output: STDOUT
      }
      response = HTTParty.get(uri, config)
      resp = response.body
      JSON.parse(resp, object_class: OpenStruct)
    end
  end
end
