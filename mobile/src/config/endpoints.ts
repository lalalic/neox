/**
 * OTA-updatable, JS-owned application endpoints.
 *
 * The signed Expo Updates *bootstrap* URL is different: it is deliberately
 * pinned in the installed native binary so the SDK can recover from bad
 * updates. Neo Personal may move the backing service via the stable tunnel
 * route without another iOS build; JS service URLs can change via OTA.
 *
 * Do not put OAuth secrets, signing private keys or publisher tokens here.
 */
export const neoPersonalURLs = Object.freeze({
  origin: 'https://my.neo.qili2.com',
  personalOAuthIssuer: 'https://neo.qili2.com',
  personalMCP: 'https://my.neo.qili2.com/mcp',
  mobileOTAManifest: 'https://my.neo.qili2.com/ota/v1/apps/neo-mobile/manifest',
  mobileOTAHealth: 'https://my.neo.qili2.com/ota/v1/health',
});
