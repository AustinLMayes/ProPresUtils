require 'digest'
require 'fileutils'
require 'open3'
require 'tmpdir'

module Asset
  ASSETS = "Media/Assets"
  BRIGHT = 0.5

  class Failed < StandardError; end

  class Library
    def initialize(workspace)
      @dir = File.join(workspace, ASSETS)
    end

    def import(file)
      entry = target(file)
      FileUtils.cp(file, File.join(@dir, File.basename(entry["path"]))) if entry["imported"]
      entry
    end

    def target(file)
      size, digest = File.size(file), Digest::SHA256.file(file)
      existing = Dir.children(@dir).sort.find { |name| same?(File.join(@dir, name), size, digest) }
      return entry(existing, false) if existing
      entry(free_name(File.basename(file)), true)
    end

    private

    def same?(path, size, digest)
      File.file?(path) && File.size(path) == size && Digest::SHA256.file(path) == digest
    end

    def free_name(name)
      ext = File.extname(name)
      base = File.basename(name, ext)
      candidate = name
      n = 0
      candidate = "#{base}-#{n += 1}#{ext}" while File.exist?(File.join(@dir, candidate))
      candidate
    end

    def entry(name, imported)
      {"path" => File.join(ASSETS, name), "imported" => imported}
    end
  end

  module_function

  def brightness(file)
    Dir.mktmpdir do |dir|
      bmp = File.join(dir, "small.bmp")
      _, err, status = Open3.capture3("sips", "-s", "format", "bmp", "-z", "32", "32", file, "--out", bmp)
      raise Failed, "#{file}: #{err.strip}" unless status.success? && File.exist?(bmp)
      mean_luma(File.binread(bmp)).round(3)
    end
  end

  def size(file)
    out, err, status = Open3.capture3("sips", "-g", "pixelWidth", "-g", "pixelHeight", file)
    width, height = out[/pixelWidth: (\d+)/, 1], out[/pixelHeight: (\d+)/, 1]
    raise Failed, "#{file}: #{err.strip}" unless status.success? && width && height
    [width.to_i, height.to_i]
  end

  def mean_luma(bmp)
    offset = bmp[10, 4].unpack1("V")
    width, height = bmp[18, 8].unpack("l<l<")
    bpp = bmp[28, 2].unpack1("v") / 8
    stride = (width * bpp + 3) / 4 * 4
    lumas = height.abs.times.flat_map do |row|
      width.times.map do |col|
        b, g, r = bmp[offset + row * stride + col * bpp, 3].unpack("C3")
        0.2126 * r + 0.7152 * g + 0.0722 * b
      end
    end
    lumas.sum / lumas.size / 255.0
  end

  def styling(brightness)
    brightness > BRIGHT ? "S - BLACK" : "S - White"
  end
end
