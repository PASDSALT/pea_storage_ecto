import Config

# The two hosts `Pea.Storage.Ecto`'s suites borrow a repo from. The adapter takes
# the host's repo and ships none, so these live in `test/support`.
#
# No `:username` or `:hostname`: Postgrex already defaults them to `$PGUSER` or the
# OS user, and `$PGHOST` or localhost, which is what a Homebrew install gives.
# Naming them here would be a second, worse copy of that logic. The database is
# created by `Pea.Test.Database.reset_database!/1` rather than assumed.
config :pea_storage_ecto, Pea.Test.PgRepo,
  port: String.to_integer(System.get_env("PGPORT", "5432")),
  pool_size: 10,
  # Every log line of the conformance suite is noise; a failure names the query.
  log: false

# One file for the whole suite rather than one per test, cleaned up by
# `Pea.Test.Database`. `pool_size: 1` is load-bearing: a SQLite write transaction is
# exclusive, so a larger pool turns the conformance suite's 32 concurrent appends
# into `database is locked` instead of a queue.
config :pea_storage_ecto, Pea.Test.SqliteRepo,
  database: "tmp/pea_test.sqlite3",
  pool_size: 1,
  log: false

config :pea_storage_ecto, ecto_repos: [Pea.Test.PgRepo, Pea.Test.SqliteRepo]
