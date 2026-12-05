# Node.js Neo Node

This is the optional dependency-free Node.js 18+ implementation of the remote
Neo Node runtime. Rust remains the default. Both runtimes expose the same
seven HTTP MCP tools and configuration, with authenticated direct mode or
loopback reverse-SSH mode. No native app or new public MCP tool is needed.

The master selects the runtime when bootstrapping an authorized host:

    cluster add <name> --ssh <user>@<host>[#port=<port>] --runtime nodejs

The selected runtime is persisted in NODE_RUNTIME. Existing nodes retain their
runtime by default; use an explicit selector to change it. The remote host
must already have an approved Node.js installation. The installer does not
install or modify the operating system's interpreter or security settings.

Version changes must match ClusterRust/Cargo.toml. Run the original PID test
and the shared acceptance tests before release:

    node --test mac/NeoY/Resources/Scripts/neo-node/test/*.test.mjs
    python3 mac/NeoY/ClusterTests/contract.py /path/to/neo-cluster-rust

The shared test runs isolated HTTP servers, lifecycle, authorization, filesystem,
shell process cleanup and simulated SSH reconnection. Actual authenticated
cross-host pairing, persistence, and rollback require target-host acceptance.
