/**
 * OTA-owned, public configuration. A signed JS bundle can update these values
 * without rebuilding the iOS host. Never put credentials or trusted OAuth/OTA
 * bootstrap policy here; those are native-owned security anchors.
 */
export const neoPublicServices = Object.freeze({
  website: 'https://neo.qili2.com/',
  setupHelp: 'https://neo.qili2.com/setup',
});

export const servicePolicy = Object.freeze({
  publicHealthTimeoutMs: 6000 as number,
});

export function personalServiceURLs(origin: string) {
  if (!/^https:\/\/(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/i.test(origin)) {
    throw new Error('Neo Personal requires a root HTTPS service hostname');
  }
  return Object.freeze({
    origin,
    // Display/service discovery only: OAuth issuer/resource trust stays native.
    personalOAuthIssuer: 'https://neo.qili2.com',
    personalMCP: origin + '/mcp',
    mobileOTAManifest: origin + '/ota/v1/apps/neo-mobile/manifest',
    mobileOTAHealth: origin + '/ota/v1/health',
  });
}

export const neoPersonalURLs = personalServiceURLs('https://my.neo.qili2.com');
