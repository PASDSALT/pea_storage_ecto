import Config

# Why this package depends on no JSON library. Both drivers resolve their codec as
# `Application.get_env(:driver, :json_library, Jason)` and call exactly the four
# functions OTP's `JSON` exports, so naming `JSON` here means `Pea.Storage.Ecto`
# can use a `:map` column — and write no JSON code of its own — without adding a
# dependency. These are the *drivers'* app env rather than this package's, so a
# host persisting sessions has to set them too; `Pea.Storage.Ecto` says so.
config :postgrex, :json_library, JSON
config :ecto_sqlite3, :json_library, JSON

if config_env() == :test, do: import_config("test.exs")
