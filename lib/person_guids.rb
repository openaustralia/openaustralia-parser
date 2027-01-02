# frozen_string_literal: true

require "csv"

# Reads the permanent id of each person in every parliament, from data/person-guids.csv, and the ids they replaced, from
# data/person-guid-redirects.csv. add-person-guids.rb writes both files.
class PersonGuids
  class Error < StandardError; end

  FILE = "person-guids.csv"
  REDIRECTS_FILE = "person-guid-redirects.csv"

  def initialize(data_dir = File.expand_path("../data", __dir__))
    @data_dir = data_dir
  end

  # parliament: "federal", or a state's code in capitals such as "NSW".
  # id: the federal person count, or the id in the state's own files.
  def fetch(parliament, id)
    guids.fetch([parliament, id.to_i]) do
      raise Error, "#{parliament} person #{id} has no row in #{FILE}. Run add-person-guids.rb and commit the result."
    end
  end

  # The ids that this one replaced, once two people turned out to be the same person.
  def replaced_by(guid)
    replaced.fetch(guid, [])
  end

  # Adds a person's replaced ids to their element in people.xml.
  def write_redirects(xml, guid)
    replaced_by(guid).each { |old| xml.guidredirect(oldguid: old, newguid: guid) }
  end

  # Each guid, by [parliament, id].
  def guids
    @guids ||= read(FILE).to_h { |row| [[row["parliament"], row["id"].to_i], row["guid"]] }
  end

  # Each replaced guid, with the one that replaced it.
  def redirects
    @redirects ||= read(REDIRECTS_FILE).to_h { |row| [row["old guid"], row["new guid"]] }
  end

  private

  def replaced
    @replaced ||= redirects.keys.group_by { |old| redirects[old] }
  end

  def read(file)
    CSV.read(File.join(@data_dir, file), headers: true, encoding: "UTF-8")
  end
end
