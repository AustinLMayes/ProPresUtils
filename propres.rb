require 'open3'
require 'rbconfig'
require_relative 'pro_store'

module Propres
  APP = "/Applications/ProPresenter.app"
  MAIN_BINARY = "ProPresenter.app/Contents/MacOS/ProPresenter$"
  RECENT_MS = 10 * 60_000
  QUIT_PROMPT = "Are you sure you want to quit ProPresenter?"
  QUIT = <<~APPLESCRIPT
    ignoring application responses
      tell application "ProPresenter" to quit
    end ignoring
  APPLESCRIPT
  DIALOG = <<~APPLESCRIPT
    tell application "System Events"
      if not (exists process "ProPresenter") then return ""
      set winLines to {}
      tell process "ProPresenter"
        repeat with w in windows
          set end of winLines to my describeWindow(w)
          repeat with s in sheets of w
            set end of winLines to my describeWindow(s)
          end repeat
        end repeat
      end tell
    end tell
    set AppleScript's text item delimiters to linefeed
    return winLines as text

    on describeWindow(w)
      set winRole to "?"
      set winName to ""
      set winTexts to {}
      tell application "System Events"
        try
          set winRole to (subrole of w) as text
        end try
        try
          set winName to (name of w) as text
        end try
        try
          set winTexts to value of every static text of w
        end try
      end tell
      set AppleScript's text item delimiters to " / "
      return winRole & tab & winName & tab & (winTexts as text)
    end describeWindow
  APPLESCRIPT
  CLICK_OK = <<~APPLESCRIPT
    tell application "System Events" to tell process "ProPresenter"
      repeat with w in windows
        repeat with candidate in ({w} & (sheets of w))
          if (value of every static text of candidate) contains "#{QUIT_PROMPT}" then
            click button "OK" of candidate
            return
          end if
        end repeat
      end repeat
    end tell
  APPLESCRIPT

  HIDE = 'tell application "System Events" to set visible of process "ProPresenter" to false'
  FRONTMOST = 'tell application "System Events" to get name of first process whose frontmost is true'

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

    def kill(signal)
      system("pkill", "-#{signal}", "-f", MAIN_BINARY)
    end

    def screen_locked?
      out, = Open3.capture2("ioreg", "-n", "Root", "-d1", "-a")
      out[%r{<key>CGSSessionScreenIsLocked</key>\s*<true/>}] != nil
    end

    def launch
      system("open", APP) or raise Failed, "open #{APP} failed"
    end

    def run(command)
      system(*command)
    end

    def check
      system(RbConfig.ruby, "-W0", File.join(__dir__, "bin/presentation"), "check", "--if-built")
    end

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def wall_ms
      (Time.now.to_f * 1000).to_i
    end

    def sleep(seconds)
      Kernel.sleep(seconds)
    end
  end

  class App
    def initialize(system = System.new, sync_wait: 120, quit_wait: 60, kill_wait: 10, open_wait: 600, quiet: 30, poll: 2)
      @system = system
      @sync_wait, @quit_wait, @kill_wait, @open_wait, @quiet, @poll = sync_wait, quit_wait, kill_wait, open_wait, quiet, poll
    end

    def status
      pending = @system.sync_state["pending"]
      {"running" => @system.running?, "synced" => pending.empty?, "pending" => pending}
    end

    def close
      return "not running" unless @system.running?
      wait_synced(@sync_wait)
      @system.osascript(QUIT)
      return "closed" if gone_within(@quit_wait) { answer_dialog }
      force_quit
    end

    def open(hide: true)
      launched = !@system.running?
      if launched
        @system.launch
        wait(@open_wait, "ProPresenter didn't start") { @system.running? }
      end
      wait_synced(@open_wait)
      @system.osascript(HIDE) if launched && hide
      "open, synced"
    end

    def cycle(command, leave_open: false, in_use_ok: false)
      busy = in_use
      if busy && !in_use_ok
        raise Failed.new("ProPresenter is in use (#{busy}), so not quitting it: ask Austin, and rerun with --in-use-ok once he says to", 3)
      end
      open
      close
      ran = command.join(" ")
      if @system.run(command)
        finish = reopen(busy, leave_open)
        done = "ProPresenter #{finish}#{" for you to check" if finish == "left open"}"
        return "done, #{done}" if @system.check
        raise Failed, "FAILED: #{ran} ran, but the service check above failed. #{done}"
      end
      begin
        finish = reopen(busy, leave_open)
      rescue StandardError => e
        raise Failed, "FAILED: #{ran} exited non-zero, then reopening ProPresenter failed too: #{e.message}"
      end
      raise Failed, "FAILED: #{ran} exited non-zero, see its output above. ProPresenter reopened and #{finish}"
    end

    private

    def reopen(busy, leave_open)
      open(hide: !(leave_open || busy))
      if busy then "left open, it was in use (#{busy})"
      elsif leave_open then "left open"
      else close
      end
    end

    def in_use
      return unless @system.running? && !@system.screen_locked?
      return "frontmost" if @system.osascript(FRONTMOST) == "ProPresenter"
      idle = @system.wall_ms - @system.sync_state["updated_at_ms"]
      "edited #{idle / 60_000} min ago" if idle < RECENT_MS
    end

    def force_quit
      screen = describe_screen
      pending = @system.sync_state["pending"]
      unless pending.empty?
        raise Failed, "ProPresenter still running #{@quit_wait}s after quit, not killing it with #{describe(pending)} unsynced. On screen: #{screen}"
      end
      %w[TERM KILL].each do |signal|
        @system.kill(signal)
        return "killed with SIG#{signal} #{@quit_wait}s after quit. On screen: #{screen}" if gone_within(@kill_wait)
      end
      raise Failed, "ProPresenter survived SIGKILL. On screen: #{screen}"
    end

    def gone_within(timeout)
      deadline = @system.now + timeout
      loop do
        return true unless @system.running?
        yield if block_given?
        return false if @system.now >= deadline
        @system.sleep(@poll)
      end
    end

    def answer_dialog
      windows = dialog_windows
      return @system.osascript(CLICK_OK) if windows.any? { |w| w[:text].include?(QUIT_PROMPT) }
      asking = windows.find { |w| w[:role] == "AXDialog" && !w[:text].empty? }
      raise Failed.new("ProPresenter asks: #{asking[:text]}", 2) if asking
    end

    def dialog_windows
      @system.osascript(DIALOG).lines(chomp: true).map do |line|
        role, name, text = line.split("\t", 3)
        {role: role, name: name, text: text.to_s}
      end
    end

    def describe_screen
      windows = dialog_windows.map { |w| "#{w[:role]} \"#{w[:name]}\" #{w[:text]}".rstrip }
      shown = windows.empty? ? "no windows System Events can see" : windows.join("; ")
      @system.screen_locked? ? "#{shown} (screen locked)" : shown
    rescue Failed => e
      e.message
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
