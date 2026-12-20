require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require_relative '../notes_text'

class NotesTextTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  LINES = ["(Scripture) John 3:16 NKJV", "For God so loved the world", "", "***SHOW TITLE***", "(Slide 2)"]

  class FakeSystem
    attr_reader :calls

    def initialize(export)
      @export = export
      @calls = []
    end

    def capture(*cmd, stdin: "")
      @calls << [cmd, stdin]
      File.write(cmd.last, @export)
      ""
    end
  end

  def setup
    @dir = Dir.mktmpdir
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def made(name, *cmd)
    _, err, status = Open3.capture3(*cmd)
    assert status.success?, err
    File.join(@dir, name)
  end

  def docx
    html = File.join(@dir, "notes.html")
    File.write(html, "<html><body>" + LINES.map { |l| "<p>#{l.empty? ? "&nbsp;" : l}</p>" }.join + "</body></html>")
    made("notes.docx", "textutil", "-convert", "docx", "-output", File.join(@dir, "notes.docx"), html)
  end

  def pdf
    txt = File.join(@dir, "notes.txt")
    File.write(txt, LINES.join("\n"))
    out, err, status = Open3.capture3("cupsfilter", "-m", "application/pdf", txt)
    assert status.success?, err
    File.binwrite(File.join(@dir, "notes.pdf"), out)
    File.join(@dir, "notes.pdf")
  end

  def test_docx_keeps_paragraphs_as_lines
    assert_equal LINES.join("\n") + "\n", NotesText.text(docx)
  end

  def test_pdf_reads_the_text_layer
    text = NotesText.text(pdf)
    LINES.reject(&:empty?).each { |line| assert_includes text, line }
  end

  def test_pages_exports_through_pages_and_normalises
    pages = File.join(@dir, "Behold Week 2.pages")
    Dir.mkdir(pages)
    system = FakeSystem.new("(Title)\r\nFor God so loved  \r\n\r\n (PAUSE)\n")
    assert_equal "(Title)\nFor God so loved\n\n\n(PAUSE)\n", NotesText.text(pages, system)
    cmd, script = system.calls.first
    assert_equal ["osascript", "-", pages], cmd.first(3)
    assert_equal NotesText::PAGES_EXPORT, script
  end

  def test_refuses_other_formats
    file = File.join(@dir, "notes.key")
    File.write(file, "")
    error = assert_raises(NotesText::Failed) { NotesText.text(file) }
    assert_includes error.message, "notes.key"
  end

  def test_cli_prints_the_text
    out, err, status = Open3.capture3(File.join(ROOT, "bin/notes-text"), docx)
    assert status.success?, err
    assert_equal LINES.join("\n") + "\n", out
  end
end
