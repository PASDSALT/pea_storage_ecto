defmodule Pea.Test.PgRepo do
  @moduledoc """
  The Postgres repo the `:postgres` suite runs against. Configured in
  `config/test.exs`.

  A repo defined in `test/support` rather than in `lib`, because `Pea.Storage.Ecto`
  borrows a *host's* repo and Pea ships none. This is the test's host.
  """

  use Ecto.Repo, otp_app: :pea_storage_ecto, adapter: Ecto.Adapters.Postgres
end

defmodule Pea.Test.SqliteRepo do
  @moduledoc """
  The SQLite repo the default suite runs against. Configured in `config/test.exs`.

  `pool_size: 1` in that config is load-bearing rather than a throttle; the reason
  is written down with the setting.
  """

  use Ecto.Repo, otp_app: :pea_storage_ecto, adapter: Ecto.Adapters.SQLite3
end
