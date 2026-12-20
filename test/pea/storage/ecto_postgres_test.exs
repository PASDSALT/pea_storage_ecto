defmodule Pea.Storage.EctoPostgresTest do
  # Tagged, and excluded by default in `test/test_helper.exs`: this needs a server
  # `mix deps.get` cannot install. `Pea.Test.Database` raises with the command to start
  # one rather than skipping, because a skipped suite reports as a pass.
  #
  #     mix test --include postgres
  use ExUnit.Case, async: false

  @moduletag :postgres

  alias Ecto.Adapters.SQL
  alias Pea.Storage.Ecto, as: Store
  alias Pea.Test.PgRepo, as: Repo

  use Pea.Storage.ConformanceTest, storage: fn -> {Store, Store.new(Repo)} end

  use Pea.Test.EctoCases, repo: Repo

  describe "the data column" do
    # `add :data, :map` is one line of the migration and two different columns; the
    # SQLite suite asserts the other one. A future Ecto resolving `:map` to `json`
    # rather than `jsonb` would keep every other test in this file passing while
    # losing the indexability the column was chosen for.
    test "is jsonb, which is how Postgres spells :map" do
      %{rows: rows} =
        SQL.query!(
          Repo,
          """
          select column_name, data_type
          from information_schema.columns
          where table_name = 'pea_entries'
          """,
          []
        )

      assert Enum.sort(rows) == [
               ["data", "jsonb"],
               ["seq", "bigint"],
               ["session_id", "text"]
             ]
    end

    # The exact query the moduledoc prints, run. It is the argument for `:map` over
    # an opaque column: the log answers questions without Elixir in the loop.
    test "is JSON a query can reach into" do
      store = new_store()
      :ok = Storage.append(store, entry("s1"))

      %{rows: rows} =
        SQL.query!(
          Repo,
          "select data->>'type' from pea_entries where session_id = $1",
          ["s1"]
        )

      assert rows == [["user_message"]]
    end
  end

  describe "a NUL byte Postgres will not hold" do
    # The limitation, asserted rather than described, so that a codec change making
    # it go away also makes this test fail and get deleted on purpose. The codec
    # writes a text block as a JSON string; `jsonb` rejects the escape for U+0000
    # with `22P05`. The same entry round-trips on SQLite — see the twin of this test
    # in `Pea.Storage.EctoSqliteTest`.
    test "a text block carrying one is a storage failure" do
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

      assert {:error, {:storage_failure, _error}} = Storage.append(store, entry)
      assert Storage.read_session(store, "s1") == {:error, {:unknown_session, "s1"}}
    end

    # Why `Pea.Storage.ConformanceTest` files nothing under such an id, and why
    # `t:Pea.Storage.session_id/0` says so: a `text` value cannot contain a NUL,
    # so no adapter over Postgres could pass an assertion that one works.
    test "a session id containing one is a storage failure" do
      store = new_store()

      assert {:error, {:storage_failure, _error}} =
               Storage.append(store, entry("a" <> <<0>> <> "b"))
    end
  end
end
