export const restMethods = ['GET','POST','PUT','PATCH','DELETE'] as const;
export type RESTMethod = typeof restMethods[number];
export type RESTAction = {method: RESTMethod; route: string};
export type RESTTransport = (session: string, method: RESTMethod, route: string, body: string) => Promise<string>;

export class PairedRESTError extends Error {
  readonly status:number;
  constructor(status:number) { super('Neo action could not complete'); this.status=status; }
}

/** Paired origin and Authorization are injected in Swift, never returned to JS. */
export async function pairedREST(
  transport: RESTTransport, session: string, action: RESTAction,
  input: Record<string,unknown> = {},
): Promise<Record<string,unknown>> {
  if (!/^[0-9a-f-]{36}$/i.test(session) || !restMethods.includes(action.method) ||
      !/^\/[a-z][a-z0-9-]{0,47}$/.test(action.route) || action.route.trim()!==action.route ||
      !input || typeof input!=='object' || Array.isArray(input) ||
      (action.method==='GET' && Object.keys(input).length>0)) throw new PairedRESTError(400);
  const body=JSON.stringify(input);
  if (body.length>8192) throw new PairedRESTError(413);
  let raw: string;
  try {
    raw=await transport(session,action.method,action.route,body);
  } catch(error) {
    const code=typeof error==='object'&&error!==null&&'code' in error ? Number(error.code) : 502;
    throw new PairedRESTError(Number.isInteger(code)&&code>=400&&code<=599?code:502);
  }
  if(typeof raw!=='string'||raw.length>65536)throw new PairedRESTError(502);
  let value: unknown;
  try{value=JSON.parse(raw);}catch{throw new PairedRESTError(502);}
  if(!value||typeof value!=='object'||Array.isArray(value))throw new PairedRESTError(502);
  return value as Record<string,unknown>;
}
