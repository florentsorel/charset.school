defmodule App.Repo.Migrations.AddExerciseAttemptsFinalizedInsertedAtIndex do
  @moduledoc """
  Supports periodic cleanup of stale unfinalized attempts by indexing
  `(finalized, inserted_at)` on `exercise_attempts`.
  """

  use Ecto.Migration

  def change do
    create index(:exercise_attempts, [:finalized, :inserted_at])
  end
end
