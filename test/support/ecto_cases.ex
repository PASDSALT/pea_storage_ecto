defmodule Pea.Test.EctoCases do
  @moduledoc """
  The `Pea.Storage.Ecto` assertions that must hold on both dialects, as a macro.

  `Pea.Storage.ConformanceTest` asserts the interface; this asserts the things
  this adapter promises *beyond* the interface and the things it had to get right
  to keep one code path over two databases. Both suites run it —
  `Pea.Storage.EctoPostgresTest` and `Pea.Storage.EctoSqliteTest` — because a case
  that only ever ran against one of them is exactly where the two would quietly
  diverge.

  Each suite keeps for itself the two things that genuinely differ: how its
  database comes into existence, and what it does with a NUL byte.

  ## The repo starts per test, not per module

  `setup` starts it and the test's exit stops it, which is what makes
  "a session survives the repo restarting" an ordinary test rather than a fight
  with `ExUnit`'s supervisors: a child started in `setup_all` cannot be stopped
  from inside a test.

  It is not free, and the number is worth knowing before anyone adds tests here: a
  start-plus-stop of the Postgres pool measures ~13 ms at `pool_size: 10` and scales
  at roughly a millisecond per connection, against ~0.1 ms for the read it wraps. So
  the fixture, not the database, is most of this suite's wall clock. Paid because it
  buys the stop/start the durability test needs; if the suite ever grows enough for
  the seconds to matter, hoisting the start to `setup_all` and dropping connections
  with `Ecto.Adapters.SQL.disconnect_all/3` proves the same thing.
  """

  @doc false
  defmacro __using__(opts) do
    repo = Keyword.fetch!(opts, :repo)

    quote do
      import Pea.Storage.ConformanceTest, only: [entry: 1, entry: 2]

      alias Pea.Session.Entry
      alias Pea.Storage
      # `Store` and not `Ecto`, which both suites need for `Ecto.Adapters.SQL`.
      alias Pea.Storage.Ecto, as: Store
      alias Pea.Test.Database

      @repo unquote(repo)

      setup_all do
        Database.prepare!(@repo)

        start_supervised!(@repo)
        Database.migrate!(@repo)
        stop_supervised!(@repo)

        :ok
      end

      setup do
        start_supervised!(@repo)
        Database.clear!(@repo)

        :ok
      end

      # A `t:Pea.Storage.t/0` and not a bare store: every assertion below goes
      # through `Pea.Storage` rather than through `Pea.Storage.Ecto`, for the same
      # reason `Pea.Storage.ConformanceTest` does — it is the interface a caller
      # has, so it is the interface the tests should be able to see a break in.
      defp new_store(opts \\ []) do
        {Store, Store.new(@repo, opts)}
      end

      describe "durability" do
        # The whole reason this adapter exists, and the one property
        # `Pea.Storage.Memory` cannot have: the log outlives the processes that
        # wrote it. Stopping the repo takes the connection pool down with it, so
        # what the second read finds came from the database and not from anything
        # left in memory.
        test "a session survives the repo restarting" do
          store = new_store()
          entry = entry("s1")

          assert Storage.append(store, entry) == :ok

          stop_supervised!(@repo)
          start_supervised!(@repo)

          assert Storage.read_session(store, "s1") == {:ok, [entry]}
        end
      end

      describe "isolation" do
        # Stronger than `Pea.Storage` promises, which is why it is asserted here
        # rather than in the conformance suite: a reader may see the group or not
        # see it, but never part of it. On Postgres that comes from the
        # transaction; on SQLite from the exclusive write lock, where a single
        # connection serialises the two outright.
        test "a concurrent reader never sees a group in pieces" do
          store = new_store()
          group = Enum.map(0..19, &entry("s1", seq: &1))

          reader = Task.async(fn -> Database.observe(store, "s1", 20) end)
          assert Storage.append(store, group) == :ok

          counts = Task.await(reader, 5_000)

          assert 20 in counts, "the reader never saw the group; it observed #{inspect(counts)}"
          assert Enum.all?(counts, &(&1 in [0, 20])), "saw a partial group: #{inspect(counts)}"
        end
      end

      describe "append/2 is all or nothing" do
        # `ON CONFLICT DO NOTHING` does not raise for a key repeated inside its own
        # statement — it stores one row and reports one inserted key, on both
        # dialects. Without the pre-insert check this returns `:ok` with an entry
        # missing, which for a model turn means a turn that called fewer tools than
        # it did.
        test "a group containing a duplicate of itself stores nothing" do
          store = new_store()
          entry = entry("s1")

          assert Storage.append(store, [entry, entry]) == {:error, {:seq_taken, {"s1", 0}}}

          assert Storage.read_session(store, "s1") == {:error, {:unknown_session, "s1"}}
        end

        # The transaction, pinned. `DO NOTHING` is partial success by design: this
        # statement inserts the two fresh entries and skips the stored one, so
        # without the rollback the group lands half-stored and reports an error —
        # the one thing `Pea.Storage.append/2` says cannot happen.
        test "a group colliding with a stored entry leaves the store as it was" do
          store = new_store()
          stored = entry("s1", seq: 1)
          assert Storage.append(store, stored) == :ok

          group = [entry("s1"), stored, entry("s1", seq: 2)]

          assert Storage.append(store, group) == {:error, {:seq_taken, {"s1", 1}}}
          assert Storage.read_session(store, "s1") == {:ok, [stored]}
        end
      end

      describe "the table names travel with the store" do
        test "two stores over one repo read different tables" do
          default = new_store()

          custom = new_store(table: Database.custom_table())

          entry = entry("s1")

          assert Storage.append(custom, entry) == :ok

          assert Storage.read_session(custom, "s1") == {:ok, [entry]}
          assert Storage.read_session(default, "s1") == {:error, {:unknown_session, "s1"}}
          assert Storage.list_sessions(default) == {:ok, []}
        end
      end

      describe "a missing table" do
        # The deploy that forgot the migration. Every callback has to say so rather
        # than report an empty log, and the driver's own message has to survive:
        # `42P01` on its own sends nobody anywhere.
        test "is a storage failure on every callback, not an empty log" do
          store = new_store(table: "pea_entries_that_are_not_there")

          assert {:error, {:storage_failure, _}} = Storage.append(store, entry("s1"))
          assert {:error, {:storage_failure, _}} = Storage.read_session(store, "s1")
          assert {:error, {:storage_failure, _}} = Storage.list_sessions(store)
          assert {:error, {:storage_failure, _}} = Storage.delete_session(store, "s1")
        end

        test "names the table in the message" do
          store = new_store(table: "pea_entries_that_are_not_there")

          assert {:error, {:storage_failure, error}} = Storage.list_sessions(store)
          assert Exception.message(error) =~ "pea_entries_that_are_not_there"
        end
      end

      describe "a NUL byte in tool output" do
        # The bug this work found. `String.valid?(<<0>>)` is `true`, so a bash tool
        # whose output carried one was stored as text and made the whole session
        # unappendable on Postgres. `Pea.Session.Entry.tool_result/1` now replaces
        # it with U+FFFD, so the entry round-trips on both dialects rather than on
        # the forgiving one.
        test "round-trips through the store" do
          store = new_store()

          entry =
            Entry.tool_result(
              session_id: "s1",
              tool_call_id: "call-1",
              name: "bash",
              content: "before" <> <<0>> <> "after"
            )

          assert entry.content == [Pea.Content.text("before\uFFFDafter")]

          assert Storage.append(store, entry) == :ok
          assert Storage.read_session(store, "s1") == {:ok, [entry]}
        end
      end
    end
  end
end
