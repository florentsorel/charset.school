defmodule Charset.ExerciseAttempts.Cleaner do
  @moduledoc """
  Periodic OTP worker that purges abandoned unfinalized exercise attempts and
  checkpoints the SQLite WAL so the database volume stays bounded.

  Configuration (under `:app, Charset.ExerciseAttempts.Cleaner`):

    * `:enabled` - whether `App.Application` starts the worker (default `true`,
      disabled in `:test` so background ticks do not race the SQL sandbox)
    * `:initial_delay_ms` - delay before the first pass after boot (default 5 min)
    * `:interval_ms` - interval between subsequent passes (default 24h)
    * `:untouched_ttl_seconds` - retention for zero-progress attempts (default 24h)
    * `:in_progress_ttl_seconds` - retention for partially-completed attempts (default 30d)
    * `:checkpoint_wal` - whether to run `PRAGMA wal_checkpoint(TRUNCATE)` after
      each pass (default `true`)
  """

  use GenServer

  require Logger

  alias App.Repo
  alias Charset.ExerciseAttempts

  @default_initial_delay_ms :timer.minutes(5)
  @default_interval_ms :timer.hours(24)
  @default_untouched_ttl_seconds 24 * 60 * 60
  @default_in_progress_ttl_seconds 30 * 24 * 60 * 60

  @enforce_keys [
    :interval_ms,
    :untouched_ttl_seconds,
    :in_progress_ttl_seconds,
    :checkpoint_wal
  ]
  defstruct [
    :interval_ms,
    :untouched_ttl_seconds,
    :in_progress_ttl_seconds,
    :checkpoint_wal
  ]

  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) when is_list(opts) do
    merged = Keyword.merge(Application.get_env(:app, __MODULE__, []), opts)
    name = Keyword.get(merged, :name, __MODULE__)
    gen_opts = if name, do: [name: name], else: []
    GenServer.start_link(__MODULE__, merged, gen_opts)
  end

  @doc """
  Triggers a cleanup pass synchronously on the running cleaner.
  """
  @spec run_now(GenServer.server()) :: {:ok, ExerciseAttempts.purge_result()} | {:error, term()}
  def run_now(server \\ __MODULE__) do
    GenServer.call(server, :run_now)
  end

  @impl true
  def init(opts) do
    state = %__MODULE__{
      interval_ms: Keyword.get(opts, :interval_ms, @default_interval_ms),
      untouched_ttl_seconds:
        Keyword.get(opts, :untouched_ttl_seconds, @default_untouched_ttl_seconds),
      in_progress_ttl_seconds:
        Keyword.get(opts, :in_progress_ttl_seconds, @default_in_progress_ttl_seconds),
      checkpoint_wal: Keyword.get(opts, :checkpoint_wal, true)
    }

    initial_delay = Keyword.get(opts, :initial_delay_ms, @default_initial_delay_ms)
    schedule_cleanup(initial_delay)
    {:ok, state}
  end

  @impl true
  def handle_call(:run_now, _from, %__MODULE__{} = state) do
    {:reply, run_cleanup(state), state}
  end

  @impl true
  def handle_info(:cleanup, %__MODULE__{} = state) do
    run_cleanup(state)
    schedule_cleanup(state.interval_ms)
    {:noreply, state}
  end

  defp schedule_cleanup(:infinity), do: :ok

  defp schedule_cleanup(delay_ms) when is_integer(delay_ms) and delay_ms >= 0 do
    Process.send_after(self(), :cleanup, delay_ms)
    :ok
  end

  defp run_cleanup(%__MODULE__{} = state) do
    result =
      ExerciseAttempts.purge_stale_unfinalized(
        untouched_ttl_seconds: state.untouched_ttl_seconds,
        in_progress_ttl_seconds: state.in_progress_ttl_seconds
      )

    if state.checkpoint_wal do
      case Repo.checkpoint_wal() do
        :ok -> :ok
        {:error, reason} -> Logger.warning("SQLite WAL checkpoint failed: #{inspect(reason)}")
      end
    end

    :telemetry.execute(
      [:charset, :exercise_attempts, :cleanup],
      %{
        untouched: result.untouched,
        in_progress: result.in_progress,
        total: result.untouched + result.in_progress
      },
      %{}
    )

    if result.untouched + result.in_progress > 0 do
      Logger.info(
        "Purged stale unfinalized attempts: untouched=#{result.untouched}, in_progress=#{result.in_progress}"
      )
    else
      Logger.debug("Attempt cleanup completed: nothing to purge")
    end

    {:ok, result}
  rescue
    error ->
      Logger.warning("Attempt cleanup failed: #{Exception.format(:error, error, __STACKTRACE__)}")

      {:error, error}
  end
end
