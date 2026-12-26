require 'minitest/autorun'
require_relative '../propres'

class PropresTest < Minitest::Test
  UNSYNCED = {"kind" => "Presentation", "path" => "Songs/A", "ours" => false}
  OURS = {"kind" => "Presentation", "path" => "Service Elements/_SERMON - SUNDAY", "ours" => true}

  class FakeSystem
    attr_reader :calls, :now, :checks
    attr_accessor :running, :states, :dialog

    def initialize(running:, states:, dialog: Propres::QUIT_PROMPT, role: "AXDialog", quits: true, dies_on: %w[TERM KILL],
                   locked: true, frontmost: "Safari", written: nil, wall_ms: 10**13, passes: true)
      @running, @states, @dialog, @role, @quits, @dies_on = running, states, dialog, role, quits, dies_on
      @locked, @frontmost, @written, @wall_ms, @passes = locked, frontmost, written, wall_ms, passes
      @calls = []
      @checks = 0
      @now = 0
    end

    def kill(signal)
      @calls << [:kill, signal]
      @running = false if @dies_on.include?(signal)
    end

    def screen_locked?
      @locked
    end

    def running?
      @running
    end

    def sync_state
      @states.size > 1 ? @states.shift : @states.first
    end

    def osascript(script)
      case script
      when Propres::QUIT then @calls << :quit; @asked = true; ""
      when Propres::DIALOG then @asked ? "#{@role}\t\t#{@dialog}" : ""
      when Propres::HIDE then @calls << :hide; ""
      when Propres::FRONTMOST then @running ? @frontmost : "Finder"
      when Propres::CLICK_OK then @calls << :ok; @running = !@quits; ""
      else raise "unexpected script #{script}"
      end
    end

    def launch
      @calls << :launch
      @running = true
    end

    def run(command)
      @calls << command
      @states = @written if @written
      command != ["false"]
    end

    def check
      @checks += 1
      @passes
    end

    def sleep(seconds)
      @now += seconds
    end

    def wall_ms
      @wall_ms + @now * 1000
    end
  end

  def state(updated_at_ms, *pending)
    {"updated_at_ms" => updated_at_ms, "pending" => pending}
  end

  def app(system)
    Propres::App.new(system, sync_wait: 60, quit_wait: 30, open_wait: 300, quiet: 10, poll: 5)
  end

  def test_status_reports_running_and_unsynced_rows
    system = FakeSystem.new(running: true, states: [state(1, UNSYNCED)])
    assert_equal({"running" => true, "synced" => false, "pending" => [UNSYNCED]}, app(system).status)
  end

  def test_close_waits_for_sync_then_answers_the_quit_prompt
    system = FakeSystem.new(running: true, states: [state(1, UNSYNCED), state(2, UNSYNCED), state(3)])
    app(system).close
    assert_equal [:quit, :ok], system.calls
    assert_operator system.now, :>=, 10
    refute system.running
  end

  def test_close_does_nothing_when_not_running
    system = FakeSystem.new(running: false, states: [state(1, UNSYNCED)])
    assert_equal "not running", app(system).close
    assert_empty system.calls
  end

  def test_close_refuses_to_quit_while_unsynced
    system = FakeSystem.new(running: true, states: [state(1, UNSYNCED)])
    error = assert_raises(Propres::Failed) { app(system).close }
    assert_equal 1, error.code
    assert_includes error.message, "Presentation Songs/A"
    assert_empty system.calls
  end

  def test_close_stops_on_any_other_dialog
    system = FakeSystem.new(running: true, states: [state(1)], dialog: "Save changes to \"_SERMON - SUNDAY\"?")
    error = assert_raises(Propres::Failed) { app(system).close }
    assert_equal 2, error.code
    assert_includes error.message, "Save changes"
    assert_equal [:quit], system.calls
    assert system.running
  end

  def test_close_clicks_ok_on_a_quit_prompt_that_isnt_an_ax_dialog
    system = FakeSystem.new(running: true, states: [state(1)], role: "AXStandardWindow")
    assert_equal "closed", app(system).close
    assert_equal [:quit, :ok], system.calls
  end

  def test_close_terminates_a_synced_app_stuck_after_quit
    system = FakeSystem.new(running: true, states: [state(1)], dialog: "", quits: false)
    message = app(system).close
    assert_equal [:quit, [:kill, "TERM"]], system.calls
    assert_includes message, "SIGTERM"
    assert_includes message, "screen locked"
    refute system.running
  end

  def test_close_kills_when_terminate_is_ignored
    system = FakeSystem.new(running: true, states: [state(1)], dialog: "", quits: false, dies_on: %w[KILL])
    assert_includes app(system).close, "SIGKILL"
    assert_equal [:quit, [:kill, "TERM"], [:kill, "KILL"]], system.calls
  end

  def test_close_never_kills_with_rows_unsynced
    system = FakeSystem.new(running: true, states: [state(1), state(1), state(1), state(2, UNSYNCED)], dialog: "", quits: false)
    error = assert_raises(Propres::Failed) { app(system).close }
    assert_equal 1, error.code
    assert_includes error.message, "Presentation Songs/A"
    assert_includes error.message, "AXDialog"
    assert_equal [:quit], system.calls
    assert system.running
  end

  def test_open_launches_and_waits_for_written_rows_to_sync
    system = FakeSystem.new(running: false, states: [state(1, OURS), state(1, OURS), state(2), state(2)])
    app(system).open
    assert_equal [:launch, :hide], system.calls
    assert_empty system.sync_state["pending"]
    assert_operator system.now, :>=, 20
  end

  def test_open_waits_until_the_store_stops_changing
    system = FakeSystem.new(running: true, states: [state(1), state(2), state(3), state(4), state(4)])
    app(system).open
    assert_operator system.now, :>=, 25
    assert_empty system.calls
  end

  def test_cycle_syncs_down_closes_runs_reopens_and_closes_again
    system = FakeSystem.new(running: false, states: [state(1)])
    assert_equal "done, ProPresenter closed", app(system).cycle(["bin/build", "spec.json"])
    assert_equal [:launch, :hide, :quit, :ok, ["bin/build", "spec.json"], :launch, :hide, :quit, :ok], system.calls
    assert_equal 1, system.checks
    refute system.running
  end

  def test_cycle_fails_naming_the_command_when_the_service_check_fails_and_still_closes
    system = FakeSystem.new(running: false, states: [state(1)], passes: false)
    error = assert_raises(Propres::Failed) { app(system).cycle(["bin/build", "spec.json"]) }
    assert_equal "FAILED: bin/build spec.json ran, but the service check above failed. ProPresenter closed", error.message
    assert_equal [:quit, :ok], system.calls.last(2)
    refute system.running
  end

  def test_cycle_closes_only_once_the_write_has_synced
    written = [state(5, OURS), state(5, OURS), state(5, OURS), state(6), state(6)]
    system = FakeSystem.new(running: false, states: [state(1)], written: written)
    app(system).cycle(["bin/build"])
    assert_equal [:quit, :ok], system.calls.last(2)
    assert_empty system.sync_state["pending"]
    refute system.running
  end

  def test_cycle_stays_open_when_the_write_never_syncs
    system = FakeSystem.new(running: false, states: [state(1)], written: [state(5, OURS)])
    error = assert_raises(Propres::Failed) { app(system).cycle(["bin/build"]) }
    assert_includes error.message, "Service Elements/_SERMON - SUNDAY"
    assert_equal [["bin/build"], :launch], system.calls.last(2)
    assert system.running
  end

  def test_cycle_closes_an_app_left_open_in_the_background
    system = FakeSystem.new(running: true, states: [state(1)], locked: false, frontmost: "Safari")
    assert_equal "done, ProPresenter closed", app(system).cycle(["bin/build"])
    refute system.running
  end

  def test_cycle_never_quits_an_app_austin_is_using
    system = FakeSystem.new(running: true, states: [state(1)], locked: false, frontmost: "ProPresenter")
    error = assert_raises(Propres::Failed) { app(system).cycle(["bin/build"]) }
    assert_equal 3, error.code
    assert_includes error.message, "frontmost"
    assert_empty system.calls
    assert system.running
  end

  def test_cycle_never_quits_an_app_edited_in_the_last_ten_minutes
    system = FakeSystem.new(running: true, states: [state(1_000_000)], locked: false, frontmost: "Safari", wall_ms: 1_000_000 + 9 * 60_000)
    error = assert_raises(Propres::Failed) { app(system).cycle(["bin/build"]) }
    assert_includes error.message, "edited 9 min ago"
    assert_empty system.calls
  end

  def test_cycle_closes_an_app_last_edited_over_ten_minutes_ago
    system = FakeSystem.new(running: true, states: [state(1_000_000)], locked: false, frontmost: "Safari", wall_ms: 1_000_000 + 11 * 60_000)
    assert_equal "done, ProPresenter closed", app(system).cycle(["bin/build"])
  end

  def test_cycle_in_use_ok_quits_for_the_write_then_leaves_it_open
    system = FakeSystem.new(running: true, states: [state(1)], locked: false, frontmost: "ProPresenter")
    assert_includes app(system).cycle(["bin/build"], in_use_ok: true), "left open, it was in use (frontmost)"
    assert_equal [:quit, :ok, ["bin/build"], :launch], system.calls
    assert system.running
  end

  def test_cycle_leave_open_reopens_in_front_for_austin_to_check
    system = FakeSystem.new(running: true, states: [state(1)], locked: true, frontmost: "Safari")
    assert_equal "done, ProPresenter left open for you to check", app(system).cycle(["bin/build"], leave_open: true)
    assert_equal [:quit, :ok, ["bin/build"], :launch], system.calls
    assert system.running
  end

  def test_cycle_closes_an_app_frontmost_behind_a_locked_screen
    system = FakeSystem.new(running: true, states: [state(1)], locked: true, frontmost: "ProPresenter")
    assert_equal "done, ProPresenter closed", app(system).cycle(["bin/build"])
    refute system.running
  end

  def test_cycle_reopens_to_sync_then_closes_when_the_command_fails
    system = FakeSystem.new(running: true, states: [state(1)])
    error = assert_raises(Propres::Failed) { app(system).cycle(["false"]) }
    assert_equal "FAILED: false exited non-zero, see its output above. ProPresenter reopened and closed", error.message
    assert_equal 1, error.code
    assert_equal [:quit, :ok, ["false"], :launch, :hide, :quit, :ok], system.calls
    assert_equal 0, system.checks
    refute system.running
  end

  def test_cycle_leave_open_failure_reopens_without_reading_like_success
    system = FakeSystem.new(running: true, states: [state(1)], locked: false, frontmost: "ProPresenter")
    error = assert_raises(Propres::Failed) { app(system).cycle(["false"], leave_open: true, in_use_ok: true) }
    assert_equal "FAILED: false exited non-zero, see its output above. ProPresenter reopened and left open, it was in use (frontmost)", error.message
    refute_match(/done|for you to check/, error.message)
    assert_equal [:quit, :ok, ["false"], :launch], system.calls
    assert system.running
  end

  def test_cycle_reports_the_failed_command_when_reopening_fails_too
    system = FakeSystem.new(running: false, states: [state(1)], written: [state(5, OURS)])
    error = assert_raises(Propres::Failed) { app(system).cycle(["false"]) }
    assert_match(/\AFAILED: false exited non-zero, then reopening ProPresenter failed too: not synced/, error.message)
    assert_equal [["false"], :launch], system.calls.last(2)
    assert system.running
  end

  def test_cycle_never_runs_after_a_dialog_it_cannot_answer
    system = FakeSystem.new(running: true, states: [state(1)], dialog: "Update available")
    assert_raises(Propres::Failed) { app(system).cycle(["bin/build"]) }
    assert_equal [:quit], system.calls
  end
end
