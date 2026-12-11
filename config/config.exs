import Config

if config_env() == :test do
  config :ash_batch_spike,
    repo: AshBatch.Demo.Repo,
    ash_domains: [AshBatch.Domain, AshBatch.Demo.Domain]

  config :ash, default_string_length_count: :codepoints

  config :ash_typescript,
    manifest: AshBatch.Demo.Manifest,
    output_file: "examples/todos/ash_rpc.ts",
    types_output_file: "examples/todos/ash_types.ts",
    run_endpoint: "/rpc/run",
    validate_endpoint: "/rpc/validate",
    input_field_formatter: :camel_case,
    output_field_formatter: :camel_case
end
