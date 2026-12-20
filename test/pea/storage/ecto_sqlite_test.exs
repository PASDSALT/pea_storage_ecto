defmodule Pea.Storage.EctoSqliteTest do
  # Deliberately untagged, unlike its Postgres twin: SQLite needs a writable
  # directory and nothing else, so `mix test` covers this adapter against a real
  # database with nobody installing a server first. The whole point of paying for
  # two dialects is that the cheap one can be the default gate.
  #
  # `async: false` because the suite shares one table per dialect; see
  # `Pea.Test.Database.clear!/1` for why that is the trade and what it does not cost.
  use ExUnit.Case, async: false

  alias Ecto.Adapters.SQL
  alias Pea.Storage.Ecto, as: Store
  alias Pea.Test.SqliteRepo, as: Repo

  use Pea.Storage.ConformanceTest, storage: fn -> {Store, Store.new(Repo)} end

  use Pea.Test.EctoCases, repo: Repo

  doctest Pea.Storage.Ecto
  doctest Pea.Storage.Ecto.Migration

  describe "the data column" do
    # `add :data, :map` is one line of the migration and two different columns.
    # Asserted because the moduledoc makes a promise about each of them, and a
    # future Ecto that resolved `:map` to a BLOB here would keep every other test
    # in this file passing.
    test "is TEXT, which is how SQLite spells :map" do
      %{rows: rows} =
        SQL.query!(
          Repo,
          "select name, type from pragma_table_info('pea_entries')",
          []
        )

      assert Enum.sort(rows) == [
               ["data", "TEXT"],
               ["seq", "INTEGER"],
               ["session_id", "TEXT"]
             ]
    end

    # The payoff the moduledoc claims for `:map` over an opaque column: the log is
    # queryable without Elixir in the loop. SQLite reaches into TEXT with
    # `json_extract` where Postgres uses `->>`, which is a difference in the *query*
    # a human writes and not in anything this adapter does.
    test "is JSON a query can reach into" do
      store = new_store()
      :ok = Storage.append(store, entry("s1"))

      %{rows: rows} =
        SQL.query!(
          Repo,
          "select json_extract(data, '$.type') from pea_entries where session_id = ?",
          ["s1"]
        )

      assert rows == [["user_message"]]
    end
  end

  describe "a NUL byte where Postgres would refuse one" do
    # The divergence, from the side that tolerates it. The codec writes a text
    # block as a JSON string, so a NUL in it stores and reads back here while
    # the same append is a `{:storage_failure, _}` on Postgres — see the twin of
    # this test in `Pea.Storage.EctoPostgresTest`. Documented rather than fixed;
    # the reasoning is in `Pea.Storage.Ecto`.
    test "a text block carrying one round-trips" do
      store = new_store()

      entry =
        Entry.assistant_message(
          session_id: "s1",
          message:
            Pea.Message.assistant(
              [Pea.Content.text("before" <> <<0>> <> "after")],
              timestamp: nil
            )
        )

      assert Storage.append(store, entry) == :ok
      assert Storage.read_session(store, "s1") == {:ok, [entry]}
    end

    test "a session id containing one round-trips" do
      store = new_store()
      session_id = "a" <> <<0>> <> "b"

      assert Storage.append(store, entry(session_id)) == :ok
      assert {:ok, [_entry]} = Storage.read_session(store, session_id)
      assert Storage.list_sessions(store) == {:ok, [session_id]}
    end
  end
end
