import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {
  isConnectorActionAllowed,
  masterStatus,
  masterCommand,
  transactionBannerVisible,
  transactionPresentation,
  type ConnectorScreenProps,
  type ServerTransactionSnapshot,
} from '../src/connector/model.ts';

const props: ConnectorScreenProps = {
  transaction: null,
  preferredMaster: {name: 'Studio Mac'},
  nearbyBridges: [{name: 'Studio Mac'}, {name: 'Travel Mac'}],
  credentialState: {hasCredential: true, checked: false, authenticated: false},
  hasTemporaryFiles: false,
  captureTour: {state: 'none'},
  onAction: () => {},
};

test('Master status only reports Online after authenticated connection', () => {
  assert.equal(masterStatus(true, {hasCredential: false, checked: false, authenticated: false}), 'Pair needed');
  assert.equal(masterStatus(true, {hasCredential: true, checked: false, authenticated: false}), 'Nearby');
  assert.equal(masterStatus(false, {hasCredential: true, checked: true, authenticated: false}), 'Connection issue');
  assert.equal(masterStatus(false, {hasCredential: false, checked: false, authenticated: true}), 'Online');
  assert.equal(masterStatus(false, {hasCredential: true, checked: false, authenticated: false}), 'Remote');
});

test('Connector retains Master, Actions, conditional Capture Tour and Settings last', () => {
  const screen = readFileSync('src/connector/ConnectorScreen.tsx', 'utf8');
  const bridge = readFileSync('src/nativeScreens.tsx', 'utf8');
  const sections = [...screen.matchAll(/<Section[^>]*testID="([^"]+)"/g)].map(match => match[1]);
  assert.deepEqual(sections, ['connector-section-neo-master', 'connector-section-actions', 'connector-section-capture-tour', 'connectorSettingsMenu']);
  assert.doesNotMatch(screen, /connectorRequestsDisclosure|connectorToolsDisclosure|connectorShortcutsDisclosure|requestsLog|registeredTools|Siri \/ Shortcuts/);
  assert.doesNotMatch(bridge, /requestsLog=|registeredTools=/);
  assert.match(readFileSync('src/connector/actions.ts', 'utf8'), /connectorCreateVlog/);
  assert.match(screen, /captureTour\.state !== 'none'/);
});

test('action gate rejects unavailable and unknown mutations', () => {
  assert.equal(isConnectorActionAllowed('clearTemp', props), false);
  assert.equal(isConnectorActionAllowed('captureTourCancel', props), false);
  assert.equal(isConnectorActionAllowed('openRemoteSetup', {...props, preferredMaster: null}), false);
  assert.equal(isConnectorActionAllowed('selectMaster', props, {masterName: 'Unknown Mac'}), false);
  assert.equal(isConnectorActionAllowed('selectMaster', props, {masterName: 'Travel Mac'}), true);
  assert.equal(isConnectorActionAllowed('pairMaster', props, {masterName: 'Unknown Mac'}), false);
  assert.equal(isConnectorActionAllowed('pairMaster', props, {masterName: 'Travel Mac'}), true);
  assert.equal(isConnectorActionAllowed('deleteEverything', props), false);
  assert.equal(isConnectorActionAllowed('createVlog', props), true);
  assert.equal(isConnectorActionAllowed('dismissTransaction', props), false);
  assert.equal(isConnectorActionAllowed('dismissTransaction', {...props, transaction: {
    id: 'finished', state: 'completed', label: 'Export', startedAt: 0, expiresAt: 10, endedAt: 5,
  }}), true);
});

test('selected nearby Master can be paired without treating discovery as authentication', () => {
  const nearbyWithoutCredential = {...props, credentialState: {hasCredential: false, checked: false, authenticated: false}};
  assert.equal(masterStatus(true, nearbyWithoutCredential.credentialState), 'Pair needed');
  assert.equal(isConnectorActionAllowed('pairMaster', nearbyWithoutCredential, {masterName: 'Studio Mac'}), true);
  assert.equal(masterStatus(true, {...nearbyWithoutCredential.credentialState, authenticated: false}), 'Pair needed');
});

test('temporary files and tour state enable only their matching actions', () => {
  assert.equal(isConnectorActionAllowed('clearTemp', {...props, hasTemporaryFiles: true}), true);
  assert.equal(isConnectorActionAllowed('captureTourStart', {...props, captureTour: {state: 'pending'}}), true);
  assert.equal(isConnectorActionAllowed('captureTourResume', {...props, captureTour: {state: 'ready'}}), true);
  assert.equal(isConnectorActionAllowed('captureTourResume', {...props, captureTour: {state: 'completed'}}), false);
});

test('transaction banner follows the native active and release lifetimes', () => {
  const active: ServerTransactionSnapshot = {id: 'a', state: 'active', label: 'Review', startedAt: 0, expiresAt: 60_000};
  const done: ServerTransactionSnapshot = {id: 'b', state: 'completed', label: 'Export', startedAt: 0, expiresAt: 60_000, endedAt: 10_000};
  assert.equal(transactionBannerVisible(active, 100_000), true);
  assert.equal(transactionBannerVisible(done, 14_999), true);
  assert.equal(transactionBannerVisible(done, 15_000), false);
  assert.equal(transactionPresentation('failed').tint, 'red');
});


test('Connector shows 获取 only inside the pairing popup, never next to Master rows', () => {
  const screen = readFileSync('src/connector/ConnectorScreen.tsx', 'utf8');
  const pairing = readFileSync('../Neox/App/NeoxApp.swift', 'utf8');
  const reactBridge = readFileSync('../Neox/App/ReactConnectorTab.swift', 'utf8');
  const staged = readFileSync('../Neox/App/StagedMasterPresentation.swift', 'utf8');
  const remotePopup = readFileSync('../Neox/App/RemoteControlView.swift', 'utf8');
  assert.doesNotMatch(screen, /connectorPairPreferredMaster|connectorPairMaster-/);
  assert.match(screen, /onPress=\{\(\) => dispatch\('openRemoteSetup'/);
  assert.match(screen, /onPress=\{\(\) => openMaster\(bridge\.name\)/);
  assert.match(pairing, /Label\(isPairing \? "等待 Mac 批准…" : "获取"/);
  assert.match(reactBridge, /case "openRemoteSetup" where/);
  assert.match(reactBridge, /showingMasterPairing = false/);
  assert.match(reactBridge, /pendingMaster = nil/);
  assert.match(staged, /if candidate\.hasCredential/);
  assert.match(staged, /NeoMobileMasterReauthorization\(master: candidate, onConnected:/);
  const obtainCallback = remotePopup.split('private func beginMacApprovedPairing()')[1]?.split('private func prepareConnection(')[0] ?? '';
  assert.match(obtainCallback, /onAuthenticated\?\(\)/);
  assert.match(obtainCallback, /dismiss\(\)/);
  assert.doesNotMatch(obtainCallback, /await prepareConnection\(/,
    'successful 获取 must close the existing popup instead of entering Desktop setup');
});

test('sign-in code 403 offers explicit Mac-approved re-pairing rather than bypassing authorization',()=>{
  const eligible={...props,personalSignInCode:{available:true,busy:false,trailing:'Pair again'}};
  assert.equal(isConnectorActionAllowed('reauthorizePersonalCode',eligible),true);
  assert.equal(isConnectorActionAllowed('reauthorizePersonalCode',props),false);
  const screen=readFileSync('src/connector/ConnectorScreen.tsx','utf8');
  assert.match(screen,/feedback\?\.trailing==='Pair again' \? 'reauthorizePersonalCode'/);
  const bridge=readFileSync('../Neox/App/ReactConnectorTab.swift','utf8');
  assert.match(bridge,/case "reauthorizePersonalCode"/);
  assert.match(bridge,/showingMasterPairing = true/);
});

test('active Master tap preserves the native pairing guard and exact current name',()=>{
  const preferred=props.preferredMaster;
  const nearby=props.nearbyBridges;
  const payload={masterName:'Studio Mac',arbitrary:'stripped'};
  assert.equal(isConnectorActionAllowed('openRemoteSetup',props,payload),true);
  assert.equal(isConnectorActionAllowed('openRemoteSetup',props,{masterName:'Travel Mac'}),false);
  assert.deepEqual(masterCommand('openRemoteSetup',payload,preferred,[]),
    {action:'openRemoteSetup',payload:{masterName:'Studio Mac'}});
  assert.equal(masterCommand('openRemoteSetup',{masterName:'Travel Mac'},preferred,nearby),undefined);
  assert.equal(masterCommand('showRemote',payload,preferred,nearby),undefined);
  assert.equal(masterCommand('openRemoteSetup',{},preferred,nearby),undefined);
  assert.deepEqual(masterCommand('selectMaster',{masterName:'Travel Mac'},preferred,nearby),
    {action:'selectMaster',payload:{masterName:'Travel Mac'}});
  assert.equal(masterCommand('selectMaster',{masterName:'Travel Mac'},preferred,[]),undefined);
  const bridge=readFileSync('src/nativeScreens.tsx','utf8');
  assert.match(bridge,/connectorIntent\(action,payload,preferred,nearby\)/);
  const intents=readFileSync('src/services/nativeIntents.ts','utf8');
  assert.match(intents,/masterCommand\(action,payload,preferred,nearby\)/);
  assert.doesNotMatch(bridge,/'showRemote'/);
});

test('personal sign-in is available only with a ready native connector', () => {
  assert.equal(isConnectorActionAllowed('getPersonalSignInCode', props), false);
  assert.equal(isConnectorActionAllowed('getPersonalSignInCode', {...props,
    personalSignInCode: {available: true, busy: true, trailing: ''}}), false);
  assert.equal(isConnectorActionAllowed('getPersonalSignInCode', {...props,
    personalSignInCode: {available: true, busy: false, trailing: ''}}), true);
  const screen = readFileSync('src/connector/ConnectorScreen.tsx', 'utf8');
  assert.match(readFileSync('src/connector/actions.ts', 'utf8'), /title:'Get A Sign-In Code'/);
  assert.match(screen, /connectorPersonalSignInCodeValue/);
});

test('sign-in permission uses the existing connection and shows a comparison number, never a pairing credential',()=>{
  const hook=readFileSync('src/connector/usePersonalCode.ts','utf8');
  assert.match(hook,/bindExisting:'true'/);
  assert.match(hook,/approval_required/);
  assert.match(hook,/Confirm on Mac: /);
  assert.match(hook,/Confirmation expired/);
  assert.doesNotMatch(hook,/Pair again|reauthorizePersonalCode|refreshToken|accessToken/);
});

test('confirmation number takes precedence over a spinner while the Mac decision is pending',()=>{
  const screen=readFileSync('src/connector/ConnectorScreen.tsx','utf8');
  const row=screen.split('function ActionRow(')[1]?.split('function SmallAction(')[0]??'';
  assert.match(row,/\{trailing \?\s*<Text testID="connectorPersonalSignInCodeValue"[^>]*>\{trailing\}<\/Text>\s*:\s*busy \? <ActivityIndicator/);
  assert.match(row,/accessibilityState=\{\{disabled, busy\}\}/);
});
