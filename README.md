# Pea.Storage.Ecto

**Pea.Storage.Ecto** is a SQL storage adapter for [Pea](https://github.com/PASDSALT/pea) (Pat's Elixir Agent). It implements `Pea.Storage` so Pea's append-only session logs are stored in PostgreSQL or SQLite through the `Ecto.Repo` your application already supervises.

Because Pea projects conversation context directly from its stored session log, persisting entries in your existing SQL database lets agent sessions survive process restarts, deployments, and multi-node handoffs without introducing a separate storage service.

> **Note:** `Pea.Storage.Ecto` does not ship a database driver or start its own `Ecto.Repo`—your host application brings its own `postgrex` or `ecto_sqlite3` dependency, configures a JSON codec for that driver, runs the shipped migration, and supervises its own repo. (Postgrex and Ecto SQLite3 are dev/test-only dependencies of this repository so its test suite can verify both dialects.)

## Why this exists

Pea's built-in storage adapters—in-memory ETS (`Pea.Storage.Memory`), buffered ETS (`Pea.Storage.Buffer`), and local JSONL files (`Pea.Storage.Jsonl`)—are great for tests, CLI tools, and single-node experiments. Once you embed Pea inside a Phoenix or OTP application that already runs PostgreSQL or SQLite, managing separate `.jsonl` files on disk creates operational friction:

- **Separate durability and backups.** Session logs sit outside your database backups, replicas, and inspection tooling.
- **Multi-node access.** Local files on one machine's disk cannot be read seamlessly when another node resumes a session.
- **Keeping Pea core lightweight.** Pulling Ecto and SQL drivers into Pea's core package would force database dependencies on scripts and lightweight apps that do not need them.

`Pea.Storage.Ecto` bridges that gap as a small, focused companion library: one table (`pea_entries` by default), one migration module (`Pea.Storage.Ecto.Migration`), and full conformance to `Pea.Storage`—usable directly or behind `Pea.Storage.Buffer` for batched asynchronous writes.

## How it works

- **One table, composite primary key (`Pea.Storage.Ecto.Migration`).** Entries live in a single table (default `"pea_entries"`) with three columns: `session_id` (`text`) and `seq` (`bigint`) as the composite primary key, plus `data` (`:map`—stored as `jsonb` in PostgreSQL and `TEXT` in SQLite) holding each entry encoded by `Pea.Session.Codec`. Pass `:table` or `:prefix` to both the migration and `Pea.Storage.Ecto.new/2` to customize the table name or schema/attached database.
- **Atomic, duplicate-safe appends (`Pea.Storage.Ecto`).** `Pea.Storage.Ecto.append/2` encodes entries before opening the transaction, rejects duplicates within the batch, and runs one `insert_all` inside a transaction with conflict detection. If any `{session_id, seq}` key already exists, the transaction rolls back and returns `{:error, {:seq_taken, {session_id, seq}}}` so every batch is all-or-nothing (a taken `seq` also rolls back an enclosing host transaction).
- **No extra JSON library required.** Both Postgrex and Ecto SQLite3 accept Elixir's built-in `JSON` module via `:json_library`, so the adapter stores and queries `:map` columns without adding a third-party JSON dependency.
- **Dialect notes.** Both PostgreSQL and SQLite pass `Pea.Storage.ConformanceTest`. Keep two dialect behaviors in mind:
  - **PostgreSQL** rejects NUL (`\0`) bytes in stored text and session IDs (returning `{:error, {:storage_failure, exception}}`).
  - **SQLite** serializes write transactions exclusively, so use `pool_size: 1` (or front the repo with `Pea.Storage.Buffer`) when multiple sessions append concurrently.

## Try it

Requires Elixir 1.20 or later (tested on Elixir 1.20.4 and Erlang/OTP 29).

### Install

Add `:pea`, `:pea_storage_ecto`, and your database driver to `mix.exs`:

```elixir
def deps do
  [
    {:pea, github: "PASDSALT/pea", tag: "v0.1.0"},
    {:pea_storage_ecto, github: "PASDSALT/pea_storage_ecto", tag: "v0.1.0"},
    # For PostgreSQL, use {:postgrex, "~> 0.23.1"} instead of ecto_sqlite3.
    {:ecto_sqlite3, "~> 0.27.0"}
  ]
end
```

### Set up in your application

In a host application, `Pea.Storage.Ecto` uses the `Ecto.Repo` your application already configures and supervises:

1. **Add a migration** that delegates to `Pea.Storage.Ecto.Migration`:

   ```elixir
   defmodule MyApp.Repo.Migrations.AddPeaEntries do
     use Ecto.Migration

     def up, do: Pea.Storage.Ecto.Migration.up()
     def down, do: Pea.Storage.Ecto.Migration.down()
   end
   ```

2. **Configure a JSON codec for your driver** (using built-in `JSON`, or Jason if your app already uses it):

   ```elixir
   config :postgrex, :json_library, JSON
   # or
   config :ecto_sqlite3, :json_library, JSON
   ```

3. **Pass your supervised repo to Pea:**

   ```elixir
   storage = {Pea.Storage.Ecto, Pea.Storage.Ecto.new(MyApp.Repo)}

   {:ok, session} =
     Pea.start_session(
       model: Pea.Model.new(Pea.API.LlamaCpp, "qwen3-8b"),
       storage: storage,
       session_id: "s1"
     )
   ```

`Pea.Storage.Ecto.new/2` accepts `:table` (default `"pea_entries"`) and `:prefix` (default `nil`, using the connection's schema). Pass the same options to `Pea.Storage.Ecto.Migration.up/1` and `Pea.Storage.Ecto.Migration.down/1`.

See Pea's [Persist and resume a session](https://github.com/PASDSALT/pea/blob/v0.1.0/guides/howtos/how-to-run-an-agent-session.md#persist-and-resume-a-session) and [How to buffer storage writes](https://github.com/PASDSALT/pea/blob/v0.1.0/guides/howtos/how-to-buffer-storage-writes.md) guides for resuming sessions and buffering SQL writes through `Pea.Storage.Buffer`.

### Run the standalone offline SQLite example (no `llama-server` or database server needed)

Separate from integrating into a host application's supervised repo, [examples/sqlite.exs](examples/sqlite.exs) is a self-contained script in this repository that starts a temporary SQLite repo in your OS temp directory, runs the migration, completes two Pea turns across a repo restart by replaying an SSE fixture from the pinned `pea` dependency through `Pea.API.LoopbackServer`, verifies all four ordered entries, rolls back the migration, and removes the temporary database file. It makes no live model calls and requires no external server:

```sh
mix deps.get --check-locked
mix run examples/sqlite.exs
```

### Run the test suite

From a checkout of this repository, run the default SQLite suite or full quality gate:

```sh
mix test
mix check
```

- `mix test` runs the SQLite suite by default (47 tests and 3 doctests) and recreates `tmp/pea_test.sqlite3` on each run—requiring only a writable `tmp/` directory and no external server.
- `mix check` runs formatting (`format --check-formatted`), strict compilation (`compile --warnings-as-errors`), `credo --strict`, ExDoc (`docs --warnings-as-errors`), `mix test`, and Dialyzer.
- To also run the PostgreSQL suite (47 additional tests, 97 total checks), point `PGHOST`, `PGPORT`, and `PGUSER` at a running PostgreSQL server whose role has permission to create databases, then run:

```sh
mix test --include postgres
```

The PostgreSQL suite creates a uniquely named temporary database per run and drops it on exit (a hard interruption can leave a temporary `pea_test_*` database behind).

## License and dependencies

The MIT License covers Pea.Storage.Ecto's original code, tests, examples, and documentation in this repository.

Mix fetches dependencies separately, each under its own license:

- **Runtime:** [pea](https://github.com/PASDSALT/pea) (MIT, pinned at `v0.1.0`) and [ecto_sql](https://hex.pm/packages/ecto_sql) (Apache 2.0), along with their transitive Hex dependencies. Your host application supplies its own SQL driver (`postgrex` or `ecto_sqlite3`).
- **Development and test:** [postgrex](https://hex.pm/packages/postgrex) (Apache 2.0), [ecto_sqlite3](https://hex.pm/packages/ecto_sqlite3) (MIT), [credo](https://hex.pm/packages/credo) (MIT), [dialyxir](https://hex.pm/packages/dialyxir) (Apache 2.0), and [ex_doc](https://hex.pm/packages/ex_doc) (Apache 2.0).
