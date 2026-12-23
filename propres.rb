require 'open3'
require_relative 'pro_store'

module Propres
  APP = "/Applications/ProPresenter.app"
  MAIN_BINARY = "ProPresenter.app/Contents/MacOS/ProPresenter$"
  QUIT_PROMPT = "Are you sure you want to quit ProPresenter?"
  QUIT = <<~APPLESCRIPT
    ignoring application responses
      tell application "ProPresenter" to quit
    end ignoring
  APPLESCRIPT
  DIALOG = <<~APPLESCRIPT
    tell application "System Events"
      if not (exists process "ProPresenter") then return ""
      tell process "ProPresenter"
        set texts to {}
        repeat with w in (every window whose subrole is "AXDialog")
          set texts to texts & (value of every static text of w)
        end repeat
      end tell
    end tell
    set AppleScript's text item delimiters to linefeed
    return texts as text
  APPLESCRIPT
  CLICK_OK = <<~APPLESCRIPT
    tell application "System Events" to tell process "ProPresenter"
      click button "OK" of (first window whose subrole is "AXDialog")
    end tell
  APPLESCRIPT

  HIDE = 'tell application "System Events" to set visible of process "ProPresenter" to false'

  class Failed < StandardError
    attr_reader :code

    def initialize(message, code = 1)
      super(message)
      @code = code
    end
  end

  class System
    def running?
      system("pgrep", "-f", MAIN_BINARY, out: File::NULL)
    end

    def sync_state
      ProStore.sync_state
    end

    def osascript(script)
      out, err, status = Open3.capture3("osascript", "-", stdin_data: script)
      raise Failed, "osascript: #{err.strip}" unless status.success?
      out.strip
    end

    def launch
      system("open", APP) or raise Failed, "open #{APP} failed"
    end

    def run(command)
      system(*command)
    end

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def sleep(seconds)
      Kernel.sleep(seconds)
    end
  end

  class App
    def initialize(system = System.new, sync_wait: 120, quit_wait: 60, open_wait: 600, quiet: 30, poll: 2)
      @system = system
      @sync_wait, @quit_wait, @open_wait, @quiet, @poll = sync_wait, quit_wait, open_wait, quiet, poll
    end

    def status
      pending = @system.sync_state["pending"]
      {"running" => @system.running?, "synced" => pending.empty?, "pending" => pending}
    end

    def close
      return "not running" unless @system.running?
      wait_synced(@sync_wait)
      @system.osascript(QUIT)
      wait(@quit_wait, "ProPresenter still running #{@quit_wait}s after quit") do
        next true unless @system.running?
        answer_dialog
        false
      end
      "closed"
    end

    def open
      launched = !@system.running?
      if launched
        @system.launch
        wait(@open_wait, "ProPresenter didn't start") { @system.running? }
      end
      wait_synced(@open_wait)
      @system.osascript(HIDE) if launched
      "open, synced"
    end

    def cycle(command)
      open
      close
      ok = @system.run(command)
      open
      raise Failed, "#{command.join(" ")} failed" unless ok
      "done"
    end

    private

    def answer_dialog
      text = @system.osascript(DIALOG)
      return if text.empty?
      raise Failed.new("ProPresenter asks: #{text}", 2) unless text.include?(QUIT_PROMPT)
      @system.osascript(CLICK_OK)
    end

    def wait_synced(timeout)
      seen, changed_at = nil, nil
      wait(timeout, -> { "not synced after #{timeout}s: #{describe(seen["pending"])}" }) do
        state = @system.sync_state
        changed_at = @system.now if seen.nil? || state["updated_at_ms"] != seen["updated_at_ms"]
        seen = state
        state["pending"].empty? && @system.now - changed_at >= @quiet
      end
    end

    def describe(pending)
      return "store still changing" if pending.empty?
      pending.map { |row| "#{row["kind"]} #{row["path"]}".rstrip }.join(", ")
    end

    def wait(timeout, message)
      deadline = @system.now + timeout
      loop do
        return if yield
        raise Failed, message.respond_to?(:call) ? message.call : message if @system.now >= deadline
        @system.sleep(@poll)
      end
    end
  end
end
