# Public AshBatch demo

The public web app runs both demos against AshBatch, Oban, and PostgreSQL:
`/react-demo` is the interactive React and AshTypescript example; `/try-ashbatch`
is the original one-click example. The app never starts or exposes the Livebook
editor. Each React sample starts with twelve synthetic to-dos and can issue up to 60
with its **Add random to-dos** button. Each sample is scoped to
a signed browser cookie, valid for up to two hours on the current server.
Both demos share a cap of 24 new samples or one-click runs per UTC day and
160 over the life of the database. Never point it at a real application's database.

## Run locally

From the repository root, with Docker Compose:

    docker compose -f examples/railway/compose.yaml up --build -d --wait

Open <http://localhost:4080/try-ashbatch> and click **Run the demo**. Use
localhost, not 127.0.0.1, so the browser matches the configured origin.
The result should list two deleted to-dos and one untouched to-do. For the
interactive version, open <http://localhost:4080/react-demo>.
Stop the services with:

    docker compose -f examples/railway/compose.yaml down

The demo database is disposable, uses temporary storage, and is not exposed
on a host port. Its development-only credentials never leave this setup.

## Deploy to Railway

Use a dedicated trial/demo project with a private Postgres service and a separate
web service. The root directory must be the repository root. Configure the web
service's Railway config file as /examples/railway/railway.toml, and use an HTTPS
service domain, with port 8080 or Railway's injected PORT. Set:

- ASHBATCH_DATABASE_URL: the private Postgres reference, for example
  ${{Postgres.DATABASE_URL}}. Use only the dedicated demo database.
- ASHBATCH_RAILWAY_PROJECT_ID: the ID of your dedicated Railway project. The
  demo requires it to match Railway's injected RAILWAY_PROJECT_ID.
- ASHBATCH_DEMO_ORIGIN: the web service's full HTTPS origin, with no path
  or trailing slash. Do not set ASHBATCH_DEMO_LOCAL in Railway.

The health check is /public/health. Share /react-demo or /try-ashbatch, not an editor URL.
Livebook Desktop remains available separately via [the notebook example](../livebook/).
