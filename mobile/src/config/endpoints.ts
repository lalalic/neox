/**
 * Public routes for *signed JS* service checks. Do not forward Master credentials
 * here. Expo's initial download location and signing certificate remain native;
 * URL changes behind that stable entry route belong to Neo Personal.
 */
export function personalServiceURLs(origin: string) {
  if (!/^https:\/\/(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$/i.test(origin)) {
    throw new Error('Neo Personal requires a root HTTPS service hostname');
  }
  return Object.freeze({
    origin,
    personalOAuthIssuer: 'https://neo.qili2.com',
    personalMCP: origin + '/mcp',
    mobileOTAManifest: origin + '/ota/v1/apps/neo-mobile/manifest',
    mobileOTAHealth: origin + '/ota/v1/health',
  });
}

export const neoPersonalURLs = personalServiceURLs('https://my.neo.qili2.com');

type HealthResponse = Pick<Response, 'ok'|'url'|'json'>;
type RequestHealth = (url:string, options:RequestInit)=>Promise<HealthResponse>;

/** A reachable public service is not evidence of pairing, trust or installation. */
export async function probeUpdateService(
  request: RequestHealth = fetch,
  endpoints = neoPersonalURLs,
  timeoutMs = 6000,
): Promise<'reachable'|'unexpected'|'unavailable'> {
  const controller=new AbortController();
  const timer=setTimeout(()=>controller.abort(),timeoutMs);
  try {
    const response=await request(endpoints.mobileOTAHealth,{
      method:'GET', headers:{Accept:'application/json'}, credentials:'omit',
      redirect:'error', cache:'no-store', signal:controller.signal,
    });
    if (!response.ok) return 'unavailable';
    if (response.url && response.url!==endpoints.mobileOTAHealth) return 'unexpected';
    const data:unknown=await response.json();
    return data && typeof data==='object' && 'status' in data && data.status==='ok' &&
      'owner' in data && data.owner==='neo-personal' ? 'reachable' : 'unexpected';
  } catch {return 'unavailable';}
  finally {clearTimeout(timer);}
}
