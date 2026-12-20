defmodule Pea.Test.Database do
  @moduledoc """
  What the `Pea.Storage.Ecto` suites need before they are allowed to run.

  Modelled on `Pea.Test.Live`, and for the same reason: a suite that needs
  something the machine may not have has one place to say so. The rule that module
  states applies here too — **a skipped suite reports as a pass**, so a missing
  Postgres server raises with the command to start it rather than quietly
  vanishing from the run.

  SQLite needs nothing but a writable directory, which is why its suite carries no
  tag and runs in the default gate.

  Named `Database` and not `SQL` on purpose: every module that uses this one also
  wants `Ecto.Adapters.SQL`, and two aliases spelled `SQL` in one file is a trap
  where the later one silently wins.

  ## The table is created by the shipped migration

  `migrate!/1` runs `Pea.Storage.Ecto.Migration` through `Ecto.Migrator`, so the
  DDL under test is the DDL a host would run — not a second copy of it written for
  the tests, which is the copy that stays right while the real one rots.

  One migration module rather than one per table: `Ecto.Migrator` gives a migration
  no arguments, so the tables have to be baked in, but a single migration may create
  as many as it likes. Keeping it to one version is what keeps `migrate!/1` from
  having to reason about rollback order.
  """

  alias Ecto.Adapters.Postgres
  alias Ecto.Adapters.SQL
  alias Ecto.Adapters.SQLite3
  alias Pea.Storage.Ecto.Migration

  @custom_table "agent_entries"

  defmodule Tables do
    @moduledoc false
    use Ecto.Migration

    # Both tables the suites read: the default, and a second to prove a store can
    # name its own. Down in reverse, as a migration should be.
    @custom_table "agent_entries"

    @spec up() :: :ok
    def up do
      :ok = Migration.up()
      :ok = Migration.up(table: @custom_table)
    end

    @spec down() :: :ok
    def down do
      :ok = Migration.down(table: @custom_table)
      :ok = Migration.down()
    end
  end

  @doc """
  The non-default entries table name `Tables` creates, `"agent_entries"`.
  """
  @spec custom_table() :: String.t()
  def custom_table, do: @custom_table

  @doc """
  Gives `repo` an empty database, whatever that takes for its dialect.

  The only dialect-specific step in either suite's setup, which is why it is a
  function rather than something each test file spells out: Postgres has a database
  on a server that may not be running, SQLite has a file.

  Empty rather than merely present, and that is what keeps `migrate!/1` to one line.
  `Ecto.Migrator` records applied versions in `schema_migrations`, so a suite that
  reused last run's database would have to roll back before migrating — and would
  have to know which versions a previous *revision* of this module had applied, since
  a row nobody claims any more makes the migrator warn about rolling back the wrong
  one. Throwing the database away instead makes the bookkeeping unable to go stale.
  Safe because nothing in it outlives a run: `clear!/1` empties both tables between
  tests anyway.

  Dispatched on `repo.__adapter__/0` and not on the repo module, so this scales with
  dialects rather than with repos — a second repo of either dialect needs no clause.
  """
  @spec prepare!(module()) :: :ok
  def prepare!(repo) do
    case repo.__adapter__() do
      Postgres -> reset_database!(repo)
      SQLite3 -> drop_database!(repo)
    end
  end

  @doc """
  Creates a per-suite Postgres database and removes it after the suite exits.
  """
  @spec reset_database!(module()) :: :ok
  def reset_database!(repo) do
    original = config(repo)
    suffix = Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)
    opts = Keyword.put(original, :database, "pea_test_" <> suffix)

    case Postgres.storage_up(opts) do
      :ok ->
        ExUnit.Callbacks.on_exit(fn ->
          Application.put_env(:pea_storage_ecto, repo, original)
          :ok = Postgres.storage_down(opts)
        end)

        Application.put_env(:pea_storage_ecto, repo, opts)

      {:error, reason} ->
        raise unreachable(reason)
    end
  end

  @doc """
  Creates all four tables by running `Pea.Storage.Ecto.Migration` through `Ecto.Migrator`.

  One version, and no rollback: `prepare!/1` has already guaranteed an empty
  database, so there is never a previous run's `schema_migrations` to reconcile.
  """
  @spec migrate!(module()) :: :ok
  def migrate!(repo) do
    :ok = Ecto.Migrator.up(repo, 1, Tables, log: false)

    :ok
  end

  @doc """
  Empties both tables, so each test gets the fresh store the conformance suite
  asks for.

  `delete from` rather than `truncate`: SQLite has no `TRUNCATE`, and at test sizes
  the difference is unmeasurable. This is the reason both suites are `async: false`
  — one table per test would need one migration module per test, and a shared table
  emptied between tests buys the same isolation for the price of running the two
  files serially. The concurrency the suite cares about is *inside* each test,
  where 32 tasks still append at once.
  """
  @spec clear!(module()) :: :ok
  def clear!(repo) do
    [Migration.default_table(), @custom_table]
    |> Enum.each(fn table -> SQL.query!(repo, "delete from #{table}", []) end)

    :ok
  end

  @doc """
  Removes `repo`'s SQLite database, write-ahead sidecars and all.

  `Ecto.Adapters.SQLite3.storage_down/1` rather than a hand-rolled `File.rm`, so the
  list of sidecars to delete stays the adapter's business — the `-wal` and `-shm`
  files are the ones easy to forget, and a stale `-wal` beside a deleted database is
  a file the next run has to reconcile. `{:error, :already_down}` is the ordinary
  first-run case.
  """
  @spec drop_database!(module()) :: :ok
  def drop_database!(repo) do
    case SQLite3.storage_down(config(repo)) do
      :ok -> :ok
      {:error, :already_down} -> :ok
    end
  end

  @doc """
  Reads `session_id` over and over, returning every entry count it saw.

  How the isolation test watches an append happen. It polls until it has seen
  `expected` entries or `timeout` milliseconds have passed, rather than reading a
  fixed number of times, because a reader that finishes before the writer starts
  would report `[0, 0, 0]` and pass an assertion that proves nothing — the caller
  checks that `expected` is among the counts for exactly that reason.

  An unknown session counts as zero: before the group lands there is no session at
  all, which is the same observation as an empty one for this purpose.
  """
  @spec observe(Pea.Storage.t(), String.t(), pos_integer(), pos_integer()) ::
          [non_neg_integer()]
  def observe(storage, session_id, expected, timeout \\ 2_000) do
    deadline = System.monotonic_time(:millisecond) + timeout

    Stream.repeatedly(fn -> count(storage, session_id) end)
    |> Enum.reduce_while([], fn count, seen ->
      seen = [count | seen]
      done? = count == expected or System.monotonic_time(:millisecond) >= deadline

      if done?, do: {:halt, seen}, else: {:cont, seen}
    end)
    |> Enum.reverse()
  end

  # The sleep is not a politeness. SQLite's pool is one connection, so a read loop
  # with no gap in it holds the only connection the writer is waiting for, and
  # `DBConnection` starts dropping queued callers once its queue target is missed.
  defp count(storage, session_id) do
    Process.sleep(1)

    case Pea.Storage.read_session(storage, session_id) do
      {:ok, entries} -> length(entries)
      {:error, {:unknown_session, _id}} -> 0
    end
  end

  defp unreachable(reason) do
    """
    The Pea.Storage.Ecto Postgres suite needs a server on #{host()}.

    Could not create the temporary test database: #{inspect(reason)}

    Start one:

        brew services start postgresql@16

    Then:

        mix test --include postgres
    """
  end

  defp config(repo), do: Application.fetch_env!(:pea_storage_ecto, repo)

  defp host, do: System.get_env("PGHOST") || "localhost"
end
