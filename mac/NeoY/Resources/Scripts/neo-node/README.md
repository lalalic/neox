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


## Optional private Screen Sharing

On a node with an authorized outbound SSH reverse tunnel, stop the node
before editing its private node.env configuration. Set
`NODE_SCREEN_SHARING_PORT=15900` (choose an unused local port distinct from
LOCAL_MCP_PORT), then start it again. On the client Mac, use
`open vnc://127.0.0.1:15900`. Both the reverse MCP forwarding and the new
local forwarding use the existing SSH connection. The VNC endpoint is fixed
to the hub's loopback TCP 5900; normal macOS login authorization still applies.
No public VNC listener or new MCP tool is created. An empty or absent setting
disables the feature. Direct-mode nodes cannot enable it. The status command
reports the configured endpoint and tunnel state, not VNC login success.
SSH must permit local forwarding; an occupied client port prevents the
configured SSH tunnel from starting. Only enable on networks and devices
where such forwarding is authorized.
