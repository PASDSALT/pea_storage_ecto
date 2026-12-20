defmodule Pea.Storage.Ecto.Migration do
  @moduledoc """
  Creates and drops the table `Pea.Storage.Ecto` reads and writes.

      defmodule MyApp.Repo.Migrations.AddPeaEntries do
        use Ecto.Migration

        def up, do: Pea.Storage.Ecto.Migration.up()
        def down, do: Pea.Storage.Ecto.Migration.down()
      end

  ## Columns

      session_id  text    ┐ composite primary key
      seq         bigint  ┘
      data        map     the entry, as `Pea.Session.Codec.encode/1` returned it

  `:map` is `jsonb` on Postgres and `TEXT` on SQLite. There are no indexes beyond
  the primary key.

  ## Options

  `up/1` and `down/1` take the same options as `Pea.Storage.Ecto.new/2`. Both
  match the store.

    * `:table` - the entries table name. Default `"pea_entries"`.
    * `:prefix` - the schema prefix. Default `nil`, the connection's own schema.
  """

  import Ecto.Migration

  @default_table "pea_entries"

  @doc """
  Returns the default entries table name, `"pea_entries"`.

  ## Examples

      iex> Pea.Storage.Ecto.Migration.default_table()
      "pea_entries"
  """
  @spec default_table() :: String.t()
  def default_table, do: @default_table

  @doc """
  Creates the table.

  ## Options

    * `:table` - the entries table name. Default `#{inspect(@default_table)}`.
    * `:prefix` - the schema prefix. Default `nil`, the connection's own schema.
  """
  @spec up(keyword()) :: :ok
  def up(opts \\ []) do
    {table, prefix} = target(opts)

    # `primary_key: false` on the table with `primary_key: true` on two columns is
    # how Ecto spells a composite key.
    # Bound to a variable so Dialyzer's unmatched-return check stays on elsewhere.
    _created =
      create table(table, primary_key: false, prefix: prefix) do
        add :session_id, :text, null: false, primary_key: true
        add :seq, :bigint, null: false, primary_key: true
        add :data, :map, null: false
      end

    :ok
  end

  @doc """
  Drops the table.

  > #### Warning {: .warning}
  >
  > Dropping the table deletes every session stored in it.

  ## Options

    * `:table` - the entries table name. Default `#{inspect(@default_table)}`.
    * `:prefix` - the schema prefix. Default `nil`.
  """
  @spec down(keyword()) :: :ok
  def down(opts \\ []) do
    {table, prefix} = target(opts)

    _dropped = drop table(table, prefix: prefix)

    :ok
  end

  defp target(opts) do
    {Keyword.get(opts, :table, @default_table), Keyword.get(opts, :prefix)}
  end
end
