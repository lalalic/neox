# Neo Personal multi-app OTA

Owner: Neo Personal (neox), not Qili Infrastructure. This Node service binds only 127.0.0.1:8778 on Neo Master. The existing Neo Personal Cloudflare Tunnel routes /ota/* of https://my.neo.qili2.com to this local server. No Qili Worker, R2 bucket or Qili secrets.

Run services/personal-ota/register-app.sh <app-id> to register any Expo-compatible app. Each App ID has its own RSA signing key, public X509 certificate and publisher token under ~/.neo/secrets/personal-ota/apps/<app-id>/ (mode 0600), plus isolated release history and assets under ~/.neo/data/personal-ota/apps/<app-id>/. Apps receive only their certificate, never the publisher token or private key.

GET /ota/v1/health is a minimal health check. GET /ota/v1/apps/<app-id>/manifest serves signed Expo Updates protocol v1 manifests with runtime and channel checking. GET/HEAD /ota/v1/apps/<app-id>/assets/<hash> serves immutable, hash-checked assets. POST /ota/v1/apps/<app-id>/admin/publish and /admin/rollback require each app's own publisher Bearer token, verify the pinned RSA signature, and publish atomically. Staging, preview and production channels are separate.

Run services/personal-ota/install-local.sh on Neo Master to install the launchd KeepAlive service. Add the following exact path-scoped rule immediately BEFORE the existing Neo.app ingress in ~/.neo/data/app/cloudflared.yml without disturbing other Neo routes:

    - hostname: my.neo.qili2.com
      path: ^/ota/.*
      service: http://127.0.0.1:8778

Neo.app watches the owner-managed ingress and reloads on valid edits.

For Neo Mobile, cd mobile && npm run ota:publish:staging exports the JS/Hermes bundle, signs locally, posts via HTTPS and verifies the signed manifest plus asset hashes. npm run ota:prepare:staging prepares but does not publish. For any other Expo app use mobile/ota/publish-personal.mjs with that App ID, runtime, channel, exported Expo metadata and its own signing certificate/token. Native Swift, entitlements and bridge changes still require a native App release.


Certificate registration uses Expo's official code-signing generator, not a bare
self-signed TLS certificate. Every app's X.509 certificate must have Key Usage
Digital Signature and Extended Key Usage Code Signing. Do not rotate a
production key in place: native clients pin the certificate; use a distinct
runtimeVersion, publish a compatible release and install an updated native
build for a certificate rotation. Never commit private keys.

## Validated physical iPhone OTA

On 2026-12-13, Expo SDK 58 iOS Release native7 with an Expo-generated RSA certificate containing digitalSignature and codeSigning usages downloaded and applied a Neo Personal staging JS release (v3 embedded to v4 downloaded) without Xcode or app reinstall. The RN Connector update action, menu text, cold-start persistence and 11 real Jobs were checked via iPhoneHelm. The original plain OpenSSL certificate failed actual iOS Expo validation despite server-side RSA verification: never use it for new app signing.

The native OTA bootstrap URL and pinned signing certificate are the recovery trust root. Do not enable disableAntiBrickingMeasures for JS endpoint override. Keep the stable Neo Personal URL and reroute its backend via the personal tunnel; regular JS service URLs remain OTA-updatable. Preserve signed integrity checks, per-App isolation and history for rollback.

## Rolling back or retiring a runtime

Run a single launchd listener for the store. Publish and rollback share an
app lock; overlapping writes return HTTP 409 and must be retried explicitly.
Release IDs are immutable. Rollback preserves the publication high-water mark:
new publications must be newer than the latest prior publish, not just the
currently selected version. The rollback endpoint checks the selected release,
signature, app URLs and every stored asset before changing the server pointer.
**Changing the pointer does not downgrade phones already running a newer build.**
The iOS Expo loader compares commit times. To restore older behavior on those
phones, export the known-good JS again and sign it with a fresh UUID and a
`createdAt` later than the latest affected update, on the same compatible
runtime/channel. Check the installed revision after a cold launch.

If a staging signer was retired and the old native runtime cannot use the new
certificate, leave the old binary on its embedded or cached update. Preserve the
public certificate under `~/.neo/secrets/personal-ota/retired/NAME/cert.pem`.
From the repository root, verify the **exact** active release without writing:

    node services/personal-ota/retire-release.mjs APP RUNTIME CHANNEL ACTIVE_ID NAME

Only after confirming the scope, add `--apply` to create a local, exclusive
retirement marker. This neither deletes a release nor serves old signing keys or
unsigned JavaScript. The marked manifest alone returns Expo v1 HTTP 204 while
its archived signature, pointer, scope and asset digests still verify. A missing
marker or corrupt record continues to fail closed. A newer valid release is
unaffected. No public API can create the marker.
