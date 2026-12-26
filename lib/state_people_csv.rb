# frozen_string_literal: true

require "csv"

# Writes a state's people.csv, keeping each person's dob from the file it replaces, as the fetchers don't collect it.
module StatePeopleCsv
  # people: objects with id, title, first_name and last_name. id_column: the state's id column, such as "vic id".
  def self.write(path, id_column, people)
    dobs = File.exist?(path) ? CSV.read(path, headers: true).to_h { |row| [row[id_column].to_i, row["dob"]] } : {}
    CSV.open(path, "w") do |csv|
      csv << [id_column, "title", "first name", "last name", "dob"]
      people.each do |p|
        row = [p.id, p.title, p.first_name, p.last_name]
        csv << (dobs[p.id].to_s.empty? ? row : row + [dobs[p.id]])
      end
    end
  end
end
