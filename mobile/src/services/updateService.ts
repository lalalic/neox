import {neoPersonalURLs, servicePolicy} from '../config/services.ts';

type HealthResponse = Pick<Response, 'ok'|'url'|'json'>;
type RequestHealth = (url:string, options:RequestInit)=>Promise<HealthResponse>;

/** Network reachability ONLY. Never equate a health response with a valid
 * signed update, authenticated Master or successful install. Expo Updates
 * verifies the actual signed manifest and downloaded content independently. */
export async function probeUpdateService(
  request: RequestHealth = fetch,
  endpoints = neoPersonalURLs,
  timeoutMs = servicePolicy.publicHealthTimeoutMs,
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
