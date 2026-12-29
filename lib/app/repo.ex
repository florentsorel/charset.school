defmodule App.Repo do
  use Ecto.Repo,
    otp_app: :app,
    adapter: Ecto.Adapters.SQLite3

  @doc """
  Triggers a SQLite WAL checkpoint in TRUNCATE mode so the `-wal` file shrinks
  back to zero bytes once no readers hold older frames.
  """
  @spec checkpoint_wal() :: :ok | {:error, term()}
  def checkpoint_wal do
    case query("PRAGMA wal_checkpoint(TRUNCATE)") do
      {:ok, _result} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end
