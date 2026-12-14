// Backward-compatible JS import surface for older OTA callers. The service
// registry and network clients are separately owned for easier OTA changes.
export {neoPersonalURLs,personalServiceURLs,neoPublicServices,servicePolicy} from './services.ts';
export {probeUpdateService} from '../services/updateService.ts';
