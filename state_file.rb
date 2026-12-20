require 'fileutils'
require 'json'

class StateFile
  DIR = File.expand_path("~/.local/state/propresutils")

  def initialize(workspace, name, env)
    @file = ENV[env] || File.join(DIR, "#{name}.json")
    @all = File.exist?(@file) ? JSON.parse(File.read(@file)) : {}
    @entries = (@all[workspace] ||= {})
  end

  def [](key)
    @entries[key]
  end

  def []=(key, value)
    @entries[key] = value
  end

  def delete(key)
    @entries.delete(key)
  end

  def select(&block)
    @entries.select(&block)
  end

  def save
    FileUtils.mkdir_p(File.dirname(@file))
    File.write(@file, JSON.pretty_generate(@all))
  end
end
