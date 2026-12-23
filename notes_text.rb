require 'open3'
require 'tmpdir'
require_relative 'text_clean'

module NotesText
  PAGES_EXPORT = <<~APPLESCRIPT
    on run argv
      tell application "Pages"
        set doc to open (POSIX file (item 1 of argv))
        export doc to (POSIX file (item 2 of argv)) as unformatted text
        close doc saving no
      end tell
    end run
  APPLESCRIPT
  PDF_TEXT = <<~JS
    ObjC.import("PDFKit")
    function run(argv) {
      const doc = $.PDFDocument.alloc.initWithURL($.NSURL.fileURLWithPath(argv[0]))
      if (doc.isNil()) throw new Error("not a readable PDF")
      return doc.string.js
    }
  JS

  class Failed < StandardError; end

  class System
    def capture(*cmd, stdin: "")
      out, err, status = Open3.capture3(*cmd, stdin_data: stdin)
      raise Failed, "#{cmd.first}: #{err.strip}" unless status.success?
      out
    end
  end

  module_function

  def text(path, system = System.new)
    raise Failed, "#{path}: no such file" unless File.exist?(path)
    clean(raw_text(File.expand_path(path), system))
  end

  def raw_text(path, system)
    case File.extname(path).downcase
    when ".pages" then pages(path, system)
    when ".docx" then system.capture("textutil", "-convert", "txt", "-encoding", "UTF-8", "-stdout", path)
    when ".pdf" then system.capture("osascript", "-l", "JavaScript", "-", path, stdin: PDF_TEXT)
    else raise Failed, "#{path}: not a .pages, .docx or .pdf"
    end
  end

  def pages(path, system)
    Dir.mktmpdir do |dir|
      out = File.join(dir, "notes.txt")
      system.capture("osascript", "-", path, out, stdin: PAGES_EXPORT)
      File.read(out)
    end
  end

  def clean(raw)
    lines = raw.dup.force_encoding("UTF-8").scrub.gsub(/\r\n?|[  ]/, "\n").tr(" ", " ").lines
    TextClean.clean(lines.map(&:rstrip).join("\n")).strip + "\n"
  end
end
