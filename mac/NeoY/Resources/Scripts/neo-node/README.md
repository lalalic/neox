# Node.js neo-node on existing hosts

This is the source for the Node.js neo-node runtime still installed on
Worknode. The native cluster bootstrap defaults to Rust; changing this file
does not rebuild or replace Neo.app. Deploy this script explicitly to an
authorized Node.js host and restart that host's neo-node session.

`stop` checks the configured local MCP port with lsof, then verifies the
listener's UID, Node executable and exact `neo-node.mjs run` command before
signalling it. This recovers from stale PID files and Node version path changes.
Unrelated listeners remain untouched. Run the isolated lifecycle checks with:

    node --test mac/NeoY/Resources/Scripts/neo-node/test/*.test.mjs
