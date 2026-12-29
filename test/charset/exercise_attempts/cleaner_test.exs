defmodule Charset.ExerciseAttempts.CleanerTest do
  use App.DataCase, async: false

  import ExUnit.CaptureLog

  alias Charset.Exercise
  alias Charset.Exercise.Step
  alias Charset.ExerciseAttempts
  alias Charset.ExerciseAttempts.Cleaner
  alias Charset.Schema

  describe "run_now/1" do
    test "purges stale unfinalized attempts synchronously and emits telemetry" do
      parent = self()
      handler_id = {__MODULE__, make_ref()}

      :telemetry.attach(
        handler_id,
        [:charset, :exercise_attempts, :cleanup],
        fn _event, measurements, _meta, _config ->
          send(parent, {:cleanup_telemetry, measurements})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      stale = ExerciseAttempts.create("tok-stale", :utf8_encode, simple_exercise())
      backdate!(stale.id, 48 * 3600)

      fresh = ExerciseAttempts.create("tok-fresh", :utf8_encode, simple_exercise())

      pid =
        start_supervised!(
          {Cleaner, name: nil, initial_delay_ms: :infinity, checkpoint_wal: false}
        )

      assert {:ok, %{untouched: 1, in_progress: 0}} = Cleaner.run_now(pid)

      assert_receive {:cleanup_telemetry, %{untouched: 1, in_progress: 0, total: 1}}
      assert ExerciseAttempts.get(stale.id) == nil
      assert ExerciseAttempts.get(fresh.id) != nil
    end

    test "survives a WAL checkpoint error without failing the cleanup pass" do
      pid =
        start_supervised!({Cleaner, name: nil, initial_delay_ms: :infinity, checkpoint_wal: true})

      log =
        capture_log(fn ->
          assert {:ok, %{untouched: 0, in_progress: 0}} = Cleaner.run_now(pid)
        end)

      assert log =~ "SQLite WAL checkpoint failed"
      assert %Cleaner{checkpoint_wal: true} = :sys.get_state(pid)
    end
  end

  describe "periodic scheduling" do
    test "runs automatically after initial_delay_ms" do
      parent = self()
      handler_id = {__MODULE__, make_ref()}

      :telemetry.attach(
        handler_id,
        [:charset, :exercise_attempts, :cleanup],
        fn _event, measurements, _meta, _config ->
          send(parent, {:cleanup_telemetry, measurements})
        end,
        nil
      )

      on_exit(fn -> :telemetry.detach(handler_id) end)

      stale = ExerciseAttempts.create("tok-scheduled", :utf8_encode, simple_exercise())
      backdate!(stale.id, 48 * 3600)

      _pid =
        start_supervised!(
          {Cleaner,
           name: nil, initial_delay_ms: 10, interval_ms: :infinity, checkpoint_wal: false}
        )

      assert_receive {:cleanup_telemetry, %{untouched: 1, in_progress: 0, total: 1}}, 1_000
      assert ExerciseAttempts.get(stale.id) == nil
    end
  end

  defp backdate!(attempt_id, seconds_ago) do
    past = DateTime.add(DateTime.utc_now(:second), -seconds_ago, :second)

    {1, _} =
      from(a in Schema.ExerciseAttempt, where: a.id == ^attempt_id)
      |> Repo.update_all(set: [inserted_at: past])
  end

  defp simple_exercise do
    Exercise.encode(0x41, :utf8, 1, [
      Step.Format.new!(["format-choice.byte-count.1"], "format-choice.byte-count.1"),
      Step.HexBytes.new!([0x41])
    ])
  end
end
