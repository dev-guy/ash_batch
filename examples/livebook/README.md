# Run AshBatch in Livebook

The notebook goes through the real POC without running the test HTTP server.
It uses synthetic to-dos and a throwaway PostgreSQL 17 database. **Don't point
it at an existing app database or expose Erlang distribution publicly.**

## Local setup

Install [Livebook Desktop](https://livebook.dev/) or run the [CLI version](https://livebook.hexdocs.pm/).
You also need Docker Compose and a C compiler for the POC test policy solver.
For the attached runtime, match **both** the Elixir major/minor and the
Erlang/OTP major used by Livebook. For example, the official Livebook 0.19.12
Linux image uses Elixir 1.19 and OTP 28. If your Desktop build uses a different
OTP, use that OTP for the demo or run the Livebook CLI using the same Elixir
and Erlang installation as the demo. Check the demo installation with
`elixir --version` before starting.

From the POC repository root:

```sh
docker compose -f examples/livebook/compose.yaml up -d --wait
mix local.hex --force
mix local.rebar --force
MIX_ENV=test mix deps.get
export ASHBATCH_DEMO_COOKIE="$(openssl rand -hex 24)"
printf 'Cookie to paste into your local Livebook: %s\n' "$ASHBATCH_DEMO_COOKIE"
ERL_AFLAGS='-kernel inet_dist_use_interface {127,0,0,1}' MIX_ENV=test \
  iex --name ashbatch_demo@127.0.0.1 --cookie "$ASHBATCH_DEMO_COOKIE" \
  -S mix run examples/livebook/boot.exs
```

Leave that terminal open. Wait for **AshBatch demo ready**. In Livebook,
open `examples/livebook/ashbatch.livemd`. Under **Runtime → Configure** choose
**Attached node**, enter `ashbatch_demo@127.0.0.1` and the cookie printed in the
terminal, and connect. Run the cells from top to bottom. Do not save the
ephemeral cookie in the repository or share it.

The final cell should show two deleted titles and `Keep this one` as untouched.
Re-evaluate from cell 1 to get a fresh fixture. Stop the IEx process when
finished, then run:

```sh
docker compose -f examples/livebook/compose.yaml down
```

The database uses temporary storage; stopping the container discards all demo
data.

## Sharing later

Once the source and notebook are in a public repository, link this setup guide
from the article. An official [Run in Livebook badge](https://livebook.dev/badge/)
imports the notebook; it does **not** host the runtime or provide PostgreSQL.
For a no-install public demo, consider a deployed Livebook app on an isolated
database with synthetic data only. Never expose a shared authoring instance
or this local attached node as the public demo.
