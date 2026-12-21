defmodule Pea.Storage.Ecto do
  @moduledoc """
  Implements `Pea.Storage` in a SQL table through an Ecto repo the host application runs.

  Postgres and SQLite are supported. The host runs the migration in
  `Pea.Storage.Ecto.Migration` and names a JSON codec for its driver.

      # in a migration
      def up, do: Pea.Storage.Ecto.Migration.up()
      def down, do: Pea.Storage.Ecto.Migration.down()

      # in config
      config :postgrex, :json_library, JSON
      config :ecto_sqlite3, :json_library, JSON

      storage = {Pea.Storage.Ecto, Pea.Storage.Ecto.new(MyApp.Repo)}

      {:ok, session} =
        Pea.start_session(
          storage: storage,
          session_id: "s1",
          model: Pea.Model.new(Pea.API.LocalMessages, "qwen3-8b")
        )

  See [Persist and resume a session](https://github.com/PASDSALT/pea/blob/v0.2.0/guides/howtos/how-to-run-an-agent-session.md#persist-and-resume-a-session).

  ## Table

  Entries go in one table, keyed by session id and seq.

  ## Errors

  Every callback returns `{:error, {:storage_failure, exception}}` for a database or
  codec failure. Postgres rejects a NUL byte in stored text.

  ## Transactions

  `append/2` inserts the entries in a transaction. A taken seq rolls back the
  host's enclosing transaction too.
  """

  @behaviour Pea.Storage

  import Ecto.Query, only: [from: 2]

  alias Pea.Session.Codec
  alias Pea.Session.Entry
  alias Pea.Storage
  alias Pea.Storage.Ecto.Migration
  alias Pea.Storage.Ecto.Row

  # The table name has no default here, so `new/2` is the only place the default
  # is stated.
  @enforce_keys [:repo, :table]
  defstruct [:repo, :table, :prefix]

  @typedoc """
  The repo, the table, and an optional schema prefix.

  Safe to share across processes.
  """
  @type t :: %__MODULE__{
          repo: module(),
          table: String.t(),
          prefix: String.t() | nil
        }

  @doc """
  Builds a store over `repo`.

  Every option matches what `Pea.Storage.Ecto.Migration` created. A store
  pointing at a missing table returns `{:error, {:storage_failure, _}}` from every
  callback.

  ## Options

    * `:table` - the entries table. Default `"pea_entries"`.
    * `:prefix` - the schema (Postgres) or attached database (SQLite) the tables
      live in. Default `nil`, the connection's own.

  ## Examples

      iex> store = Pea.Storage.Ecto.new(MyApp.Repo)
      iex> {store.repo, store.table, store.prefix}
      {MyApp.Repo, "pea_entries", nil}

      iex> Pea.Storage.Ecto.new(MyApp.Repo, table: "agent_entries").table
      "agent_entries"
  """
  @spec new(module(), keyword()) :: t()
  def new(repo, opts \\ []) when is_atom(repo) do
    %__MODULE__{
      repo: repo,
      table: Keyword.get(opts, :table, Migration.default_table()),
      prefix: Keyword.get(opts, :prefix)
    }
  end

  @doc """
  Stores every entry, or none.

  Runs one `insert_all` inside a transaction. Returns
  `{:error, {:seq_taken, {session_id, seq}}}` for a seq already stored under its
  session.
  """
  @impl Storage
  @spec append(t(), [Entry.t()]) :: :ok | {:error, Storage.error()}
  def append(store, entries) do
    # `ON CONFLICT DO NOTHING` reports on the table and not on its own argument: the
    # same key twice in one statement stores one row and returns one key, on both
    # dialects. Checked before anything is sent.
    with :ok <- Storage.no_duplicates_within(entries) do
      insert_group(store, entries)
    end
  end

  # An empty group never reaches the database.
  defp insert_group(_store, []), do: :ok

  defp insert_group(store, entries) do
    # Encoded before `BEGIN`: `Pea.Session.Codec.encode/1` base64s image
    # blocks, which is CPU time better spent outside the
    # transaction and, on SQLite, outside the exclusive write lock.
    rows = Enum.map(entries, &row/1)

    with {:ok, :ok} <- store.repo.transaction(fn -> insert_all(store, entries, rows) end),
         do: :ok
  rescue
    error -> {:error, {:storage_failure, error}}
  end

  defp insert_all(store, entries, rows) do
    {_count, inserted} =
      store.repo.insert_all(entries_source(store), rows,
        on_conflict: :nothing,
        conflict_target: [:session_id, :seq],
        returning: [:session_id, :seq],
        prefix: store.prefix
      )

    case first_conflict(entries, inserted) do
      nil -> :ok
      key -> store.repo.rollback({:seq_taken, key})
    end
  end

  defp row(entry) do
    %{session_id: entry.session_id, seq: entry.seq, data: Codec.encode(entry)}
  end

  # The keys that came back are the rows that were really inserted, so the first
  # input entry absent from them is the collision.
  #
  # Compared as `{session_id, seq}` pairs and not as seqs: one call may span
  # sessions, and the same seq under two sessions is legal.
  defp first_conflict(entries, inserted) do
    stored = MapSet.new(inserted, &{&1.session_id, &1.seq})

    Enum.find_value(entries, fn entry ->
      key = {entry.session_id, entry.seq}

      if not MapSet.member?(stored, key), do: key
    end)
  end

  @doc """
  Returns every entry stored under `session_id`, in seq order.

  Returns `{:error, {:unknown_session, session_id}}` when none are stored. A row that
  does not decode fails the whole read.
  """
  @impl Storage
  @spec read_session(t(), Storage.session_id()) ::
          {:ok, [Entry.t()]} | {:error, Storage.error()}
  def read_session(store, session_id) do
    query =
      from r in entries_source(store),
        where: r.session_id == ^session_id,
        order_by: r.seq,
        select: r.data

    case store.repo.all(query, prefix: store.prefix) do
      [] -> {:error, {:unknown_session, session_id}}
      maps -> decode_all(maps)
    end
  rescue
    error -> {:error, {:storage_failure, error}}
  end

  # Reversed so the entries come back in the order the database yielded them.
  defp decode_all(maps), do: decode_all(maps, [])

  defp decode_all([], entries), do: {:ok, Enum.reverse(entries)}

  defp decode_all([map | maps], entries) do
    case Codec.decode(map) do
      {:ok, entry} -> decode_all(maps, [entry | entries])
      {:error, error} -> {:error, {:storage_failure, error}}
    end
  end

  @doc """
  Returns the ids of every session with entries stored.

  Runs `select distinct session_id`. On Postgres the cost is linear in rows.
  """
  # A recursive-CTE loose index scan was measured against the plain distinct. It
  # wins on Postgres with long sessions and loses with short ones, crossing over
  # around forty entries per session. SQLite's planner already does the loose scan.
  # Distinct stays: one code path, never worse than ~10 ms anywhere measured.
  @impl Storage
  @spec list_sessions(t()) :: {:ok, [Storage.session_id()]} | {:error, Storage.error()}
  def list_sessions(store) do
    query = from r in entries_source(store), distinct: true, select: r.session_id

    {:ok, store.repo.all(query, prefix: store.prefix)}
  rescue
    error -> {:error, {:storage_failure, error}}
  end

  @doc """
  Removes every entry stored under `session_id`.

  Returns `{:error, {:unknown_session, session_id}}` when none are stored.
  """
  @impl Storage
  @spec delete_session(t(), Storage.session_id()) :: :ok | {:error, Storage.error()}
  def delete_session(store, session_id) do
    query = from r in entries_source(store), where: r.session_id == ^session_id

    case store.repo.delete_all(query, prefix: store.prefix) do
      {0, _returning} -> {:error, {:unknown_session, session_id}}
      {_deleted, _returning} -> :ok
    end
  rescue
    error -> {:error, {:storage_failure, error}}
  end

  # The source tuple is what lets the table name live in the store while the field
  # types stay known; see `Pea.Storage.Ecto.Row`.
  defp entries_source(store), do: {store.table, Row}
end
