export type TransactionState = 'active' | 'completed' | 'failed' | 'cancelled' | 'timeout';

export type ServerTransactionSnapshot = {
  id: string;
  state: TransactionState;
  label: string;
  reason?: string | null;
  startedAt: string | number;
  expiresAt: string | number;
  endedAt?: string | number | null;
};

export type PreferredMaster = {name: string} | null;
export type NearbyBridge = {name: string; displayName?: string};
export type MasterCredentialState = {
  hasCredential: boolean;
  checked: boolean;
  authenticated: boolean;
};
export type CaptureTourStatus = {
  state: 'none' | 'pending' | 'ready' | 'recording' | 'completed' | 'cancelled';
  title?: string;
  currentIndex?: number;
  shotCount?: number;
};
export type ConnectorAction =
  | 'dismissTransaction'
  | 'selectMaster'
  | 'pairMaster'
  | 'openRemoteSetup'
  | 'createVlog'
  | 'getPersonalSignInCode'
  | 'openPractice'
  | 'reauthorizePersonalCode'
  | 'clearTemp'
  | 'captureTourStart'
  | 'captureTourResume'
  | 'captureTourCancel';
export type ConnectorActionPayload = Record<string, unknown>;

export type ConnectorScreenProps = {
  appVersion?: string;
  appBuild?: string;
  transaction: ServerTransactionSnapshot | null;
  preferredMaster: PreferredMaster;
  nearbyBridges: NearbyBridge[];
  credentialState: MasterCredentialState;
  hasTemporaryFiles: boolean;
  personalSignInCode?: {available: boolean; busy: boolean; trailing: string};
  captureTour: CaptureTourStatus;
  onAction: (action: string, payload?: ConnectorActionPayload) => void;
};

export type MasterStatus = 'Online' | 'Connection issue' | 'Pair needed' | 'Nearby' | 'Remote';

export function masterStatus(
  nearby: boolean,
  credentials: MasterCredentialState,
): MasterStatus {
  if (credentials.authenticated) return 'Online';
  if (credentials.checked && credentials.hasCredential) return 'Connection issue';
  if (nearby && !credentials.hasCredential) return 'Pair needed';
  if (nearby) return 'Nearby';
  return 'Remote';
}

export function isConnectorActionAllowed(
  action: string,
  props: Pick<ConnectorScreenProps, 'transaction' | 'preferredMaster' | 'nearbyBridges' | 'hasTemporaryFiles' | 'captureTour' | 'personalSignInCode'>,
  payload?: ConnectorActionPayload,
): action is ConnectorAction {
  switch (action) {
    case 'dismissTransaction':
      return props.transaction !== null && props.transaction.state !== 'active';
    case 'selectMaster':
      return typeof payload?.masterName === 'string' && props.nearbyBridges.some(bridge => bridge.name === payload.masterName);
    case 'pairMaster':
      return typeof payload?.masterName === 'string' && props.nearbyBridges.some(bridge => bridge.name === payload.masterName);
    case 'openRemoteSetup':
      return props.preferredMaster !== null && !!props.preferredMaster.name &&
        payload?.masterName === props.preferredMaster.name;
    case 'createVlog':
    case 'openPractice':
      return true;
    case 'getPersonalSignInCode':
      return props.personalSignInCode?.available === true && !props.personalSignInCode.busy;
    case 'reauthorizePersonalCode':
      return props.personalSignInCode?.trailing === 'Pair again' && !!props.preferredMaster?.name;
    case 'clearTemp':
      return props.hasTemporaryFiles;
    case 'captureTourStart':
      return props.captureTour.state === 'pending';
    case 'captureTourResume':
      return props.captureTour.state === 'ready';
    case 'captureTourCancel':
      return ['pending', 'ready', 'recording'].includes(props.captureTour.state);
    default:
      return false;
  }
}

export function transactionBannerVisible(
  snapshot: ServerTransactionSnapshot,
  now = Date.now(),
): boolean {
  if (snapshot.state === 'active') return true;
  if (snapshot.endedAt == null) return false;
  const lifetime = snapshot.state === 'completed' ? 5_000 : 10_000;
  return now < toTimestamp(snapshot.endedAt) + lifetime;
}

export function transactionPresentation(state: TransactionState): {
  title: string;
  message: string;
  symbol: string;
  tint: 'orange' | 'green' | 'red' | 'gray';
} {
  switch (state) {
    case 'active': return {title: 'NeoX phone work active', message: 'Keep NeoX in the foreground while phone work is active.', symbol: 'iphone.radiowaves.left.and.right', tint: 'orange'};
    case 'completed': return {title: 'Phone work complete', message: 'NeoX is released. Desktop processing may continue.', symbol: 'checkmark.circle.fill', tint: 'green'};
    case 'failed': return {title: 'Phone work failed', message: 'NeoX is released. Desktop processing status is unchanged.', symbol: 'exclamationmark.triangle.fill', tint: 'red'};
    case 'cancelled': return {title: 'Phone work cancelled', message: 'NeoX is released. Desktop processing status is unchanged.', symbol: 'minus.circle.fill', tint: 'gray'};
    case 'timeout': return {title: 'Phone work timed out', message: 'NeoX is released. Desktop processing status is unchanged.', symbol: 'clock.badge.exclamationmark', tint: 'orange'};
  }
}

function toTimestamp(value: string | number): number {
  return typeof value === 'number' ? value : Date.parse(value);
}

/** Match the native preferred-Master dispatch exactly. The legacy showRemote
 * action skips the guarded pairing sheet when the current grant has expired. */
export function masterCommand(
  action:string,payload:ConnectorActionPayload,preferred:PreferredMaster,nearby:NearbyBridge[],
) {
  const name=payload.masterName;
  if (typeof name!=='string'||!name.trim()) return undefined;
  if (action==='openRemoteSetup' && preferred?.name===name)
    return {action,payload:{masterName:name}};
  if ((action==='selectMaster'||action==='pairMaster')&&nearby.some(item=>item.name===name))
    return {action,payload:{masterName:name}};
  return undefined;
}
