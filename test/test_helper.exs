# The Postgres suite is excluded by default because it needs a server `mix deps.get`
# cannot install; `Pea.Test.Database` raises with the command to start one rather
# than skipping, because a skipped suite reports as a pass.
#
#     mix test --include postgres
#
# The SQLite suite is not tagged: it needs a writable directory and nothing else, so
# `mix test` covers the adapter against one real database with nothing installed.
ExUnit.start(exclude: [:postgres])
