require 'minitest/autorun'
require_relative '../propres'

class PropresTest < Minitest::Test
  UNSYNCED = {"kind" => "Presentation", "path" => "Songs/A", "ours" => false}
  OURS = {"kind" => "Presentation", "path" => "Service Elements/_SERMON - SUNDAY", "ours" => true}

  class FakeSystem
    attr_reader :calls, :now
    attr_accessor :running, :states, :dialog

    def initialize(running:, states:, dialog: Propres::QUIT_PROMPT, quits: true)
      @running, @states, @dialog, @quits = running, states, dialog, quits
      @calls = []
      @now = 0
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
      when Propres::DIALOG then @asked ? @dialog : ""
      when Propres::HIDE then @calls << :hide; ""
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
      command != ["false"]
    end

    def sleep(seconds)
      @now += seconds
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

  def test_close_times_out_when_the_app_stays_up
    system = FakeSystem.new(running: true, states: [state(1)], quits: false)
    error = assert_raises(Propres::Failed) { app(system).close }
    assert_equal 1, error.code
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

  def test_cycle_syncs_down_closes_runs_and_reopens
    system = FakeSystem.new(running: false, states: [state(1)])
    app(system).cycle(["bin/build", "spec.json"])
    assert_equal [:launch, :hide, :quit, :ok, ["bin/build", "spec.json"], :launch, :hide], system.calls
  end

  def test_cycle_reopens_when_the_command_fails
    system = FakeSystem.new(running: true, states: [state(1)])
    error = assert_raises(Propres::Failed) { app(system).cycle(["false"]) }
    assert_includes error.message, "false"
    assert_equal [:quit, :ok, ["false"], :launch, :hide], system.calls
    assert system.running
  end

  def test_cycle_never_runs_after_a_dialog_it_cannot_answer
    system = FakeSystem.new(running: true, states: [state(1)], dialog: "Update available")
    assert_raises(Propres::Failed) { app(system).cycle(["bin/build"]) }
    assert_equal [:quit], system.calls
  end
end
