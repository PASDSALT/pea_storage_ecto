defmodule Demo.Repo do
  use Ecto.Repo, otp_app: :pea_storage_ecto, adapter: Ecto.Adapters.SQLite3
end

defmodule Demo.Migration do
  use Ecto.Migration
  def up, do: Pea.Storage.Ecto.Migration.up()
  def down, do: Pea.Storage.Ecto.Migration.down()
end

db =
  Path.join(System.tmp_dir!(), "pea-#{System.pid()}-#{System.system_time(:microsecond)}.sqlite3")

start = fn -> Demo.Repo.start_link(database: db, pool_size: 1, log: false) end
{:ok, repo} = start.()
:ok = Ecto.Migrator.up(Demo.Repo, 1, Demo.Migration, log: false)
storage = {Pea.Storage.Ecto, Pea.Storage.Ecto.new(Demo.Repo)}

body =
  File.read!(
    Path.join(Mix.Project.deps_paths()[:pea], "test/fixtures/llama_cpp_messages_haiku.sse")
  )

{:ok, server} = Pea.API.LoopbackServer.start(body: body)
model = Pea.Model.new(Pea.API.LlamaCpp, "pea-probe-2", base_url: server.base_url)

turn = fn prompt ->
  {:ok, session} = Pea.start_session(session_id: "demo", model: model, storage: storage)
  :ok = Pea.send(session, prompt)

  receive do
    {:pea_session, ^session, {:turn_end, :stop}} -> :ok
    {:pea_session, ^session, {:turn_end, reason}} -> raise inspect(reason)
  after
    5_000 -> raise "no turn end"
  end

  :ok = Pea.stop_session(session)
end

turn.("First")
{:ok, [first, reply]} = Pea.Storage.read_session(storage, "demo")
:ok = Supervisor.stop(repo)
{:ok, restarted} = start.()
turn.("Second")
{:ok, [^first, ^reply, third, fourth]} = Pea.Storage.read_session(storage, "demo")
[0, 1, 2, 3] = Enum.map([first, reply, third, fourth], & &1.seq)
:ok = Ecto.Migrator.down(Demo.Repo, 1, Demo.Migration, log: false)
:ok = Supervisor.stop(restarted)
File.rm!(db)
IO.puts("Migration, two turns across a repo restart, and rollback passed")
