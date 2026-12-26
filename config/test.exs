import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :ohdio, Ohdio.Repo,
  database: Path.expand("../ohdio_test.db", __DIR__),
  pool_size: 5,
  pool: Ecto.Adapters.SQL.Sandbox

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :ohdio, OhdioWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "I2qhDOQtzcDCJOWdQsDoWWMszhrYklpMrtM1ICZWFP1CF/KdTxFp65vkwvZx1l61",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Configure Oban for testing (disable queues, use manual testing)
config :ohdio, Oban, testing: :manual, queues: false, plugins: false

# Startup recovery would write to the database outside the SQL sandbox
config :ohdio, recover_on_start: false
