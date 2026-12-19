// A production update endpoint and certificate must be provisioned explicitly.
// Local QA can use a signed development manifest; no unsigned remote bundles.
const fs = require('node:fs');
module.exports = () => {
  const url = process.env.NEO_MOBILE_UPDATE_URL;
  const certificate = process.env.NEO_MOBILE_UPDATE_CERTIFICATE;
  const channel = process.env.NEO_MOBILE_UPDATE_CHANNEL || 'production';
  if (!['production', 'staging'].includes(channel)) throw Error('Unknown OTA channel');
  if (Boolean(url) !== Boolean(certificate)) throw Error('OTA URL and signing certificate must be supplied together');
  if (url) {
    const endpoint = new URL(url);
    if (endpoint.protocol !== 'https:' && !(process.env.NEO_MOBILE_LAN_QA === '1' && endpoint.protocol === 'http:' && endpoint.hostname.endsWith('.local'))) {
      throw Error('OTA requires HTTPS (local .local HTTP is development QA only)');
    }
    if (!fs.existsSync(certificate)) throw Error('Signing certificate is missing');
  }
  return {
    name: 'Neo Mobile',
    slug: 'neo-mobile',
    version: '0.1.0',
    runtimeVersion: 'neo-mobile-native-11',
    platforms: ['ios'],
    ios: {bundleIdentifier: 'com.neox.app', supportsTablet: false},
    updates: url ? {
      enabled: true, url, checkAutomatically: 'ON_LOAD',
      requestHeaders: {'expo-channel-name':channel},
      fallbackToCacheTimeout: 0, codeSigningCertificate: certificate,
      codeSigningMetadata: {keyid:'main', alg:'rsa-v1_5-sha256'}
    } : {enabled: false},
  };
};
