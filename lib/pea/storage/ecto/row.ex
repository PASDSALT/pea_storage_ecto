defmodule Pea.Storage.Ecto.Row do
  @moduledoc false

  # The three columns `Pea.Storage.Ecto` reads and writes, as an abstract schema.
  #
  # Abstract — `@primary_key false` and a `schema` name Ecto never uses — because
  # the table name lives in the store, so every query names its source as
  # `{table, Row}`. A schemaless `from(r in "pea_entries")` would work too, but
  # then Ecto knows no field types and every parameter needs `type/2`: `^data`
  # would go to the driver as an untyped term rather than as a `:map` to encode,
  # and the `select: r.data` would come back a raw string on SQLite. Naming the
  # types once here is what keeps the adapter free of casts.
  #
  # `session_id` and `seq` are marked `primary_key: true` so `insert_all`'s
  # `conflict_target` and `returning` have fields to name; the actual constraint is
  # the composite key `Pea.Storage.Ecto.Migration` creates.

  use Ecto.Schema

  @primary_key false
  schema "abstract table: pea entries" do
    field :session_id, :string, primary_key: true
    field :seq, :integer, primary_key: true
    field :data, :map
  end
end
