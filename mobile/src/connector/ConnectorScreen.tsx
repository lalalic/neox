import React, {useEffect, useState} from 'react';
import * as Updates from 'expo-updates';
import {runningVersion} from './updateModel';
import {connectorActions} from './actions';
import {ConnectorSettingsScreen,connectorSettingsPages,type ConnectorSettingsPage} from './ConnectorSettingsScreen';
import {SymbolView, type SymbolViewProps} from 'expo-symbols';
import {ActivityIndicator, PlatformColor, Pressable, ScrollView, StyleSheet, Text, View} from 'react-native';
import {
  isConnectorActionAllowed,
  masterStatus,
  transactionBannerVisible,
  transactionPresentation,
  type ConnectorScreenProps,
} from './model';

const color = {
  background: PlatformColor('systemGroupedBackground'),
  group: PlatformColor('secondarySystemGroupedBackground'),
  label: PlatformColor('label'),
  secondary: PlatformColor('secondaryLabel'),
  separator: PlatformColor('separator'),
  blue: PlatformColor('systemBlue'),
  green: PlatformColor('systemGreen'),
  orange: PlatformColor('systemOrange'),
  red: PlatformColor('systemRed'),
  gray: PlatformColor('systemGray'),
};

function Icon({name, tint = color.secondary, size = 20}: {name: string; tint?: unknown; size?: number}) {
  return <SymbolView name={name as SymbolViewProps['name']} size={size} tintColor={tint as SymbolViewProps['tintColor']} accessible={false} />;
}

function Section({title, children, testID}: {title?: string; children: React.ReactNode; testID: string}) {
  return <View testID={testID} style={styles.section}>
    {title ? <Text accessibilityRole="header" style={styles.sectionTitle}>{title}</Text> : null}
    <View style={styles.group}>{children}</View>
  </View>;
}

export function ConnectorScreen(props: ConnectorScreenProps) {
  const [settingsPage, setSettingsPage] = useState<ConnectorSettingsPage|null>(null);
  const {preferredMaster, nearbyBridges, credentialState, captureTour} = props;
  const [now, setNow] = useState(Date.now());
  const [dismissedID,setDismissedID] = useState<string|null>(null);
  const selectedIsNearby = preferredMaster && nearbyBridges.some(bridge => bridge.name === preferredMaster.name);

  useEffect(() => {
    const transaction = props.transaction;
    if (!transaction) return;
    if (transaction.state === 'active') {
      setDismissedID(null);
      const timer = setInterval(() => setNow(Date.now()), 1000);
      return () => clearInterval(timer);
    }
    if (transaction.endedAt == null) return;
    const lifetime = transaction.state === 'completed' ? 5000 : 10000;
    const remaining = new Date(transaction.endedAt).getTime() + lifetime - Date.now();
    if (remaining <= 0) {setNow(Date.now());return;}
    const timer = setTimeout(() => setNow(Date.now()), remaining);
    return () => clearTimeout(timer);
  }, [props.transaction?.id, props.transaction?.state, props.transaction?.endedAt]);

  function dispatch(action: string, payload?: Record<string, unknown>) {
    if (!isConnectorActionAllowed(action, props, payload)) return;
    if (action==='dismissTransaction') {
      // Local presentation only: never cancel the underlying phone task.
      if (props.transaction && payload?.id===props.transaction.id) setDismissedID(props.transaction.id);
      return;
    }
    props.onAction(action, payload);
  }

  function openMaster(name: string) {
    if (preferredMaster?.name === name) dispatch('openRemoteSetup', {masterName: name});
    else dispatch('selectMaster', {masterName: name});
  }

  const running=runningVersion(Updates);
  const currentVersion=props.appVersion ? `${props.appVersion}${props.appBuild ? ` (${props.appBuild})` : ''}` : running.native;
  if (settingsPage) return <ConnectorSettingsScreen page={settingsPage}
    currentVersion={currentVersion}
    onBack={()=>setSettingsPage(null)}
    master={preferredMaster?.name??''}
    authenticated={credentialState.authenticated}
    hasTemporaryFiles={props.hasTemporaryFiles}
    onClearTemp={()=>dispatch('clearTemp')}/>;

  return <ScrollView style={styles.screen} contentContainerStyle={styles.content}>
    {props.transaction && props.transaction.id!==dismissedID && transactionBannerVisible(props.transaction, now) ? <TransactionBanner snapshot={props.transaction} now={now}
      onDismiss={props.transaction.state === 'active' ? undefined : () => dispatch('dismissTransaction', {id: props.transaction?.id})}/> : null}

    <Section title="Neo Master" testID="connector-section-neo-master">
      {preferredMaster ? <View style={styles.row}>
        <Pressable accessibilityRole="button"
          accessibilityLabel={`${preferredMaster.name}, ${masterStatus(Boolean(selectedIsNearby), credentialState)}. Open remote setup`}
          testID="connectorPreferredMaster" onPress={() => dispatch('openRemoteSetup', {masterName: preferredMaster.name})}
          style={[styles.masterRow, styles.flex]}>
          <Icon name="checkmark.circle.fill" tint={color.blue}/>
          <Icon name="desktopcomputer"/>
          <Text numberOfLines={1} style={[styles.rowTitle, styles.flex]}>{preferredMaster.name}</Text>
          <Text style={statusStyle(masterStatus(Boolean(selectedIsNearby), credentialState))}>{masterStatus(Boolean(selectedIsNearby), credentialState)}</Text>
        </Pressable>
        <Icon name="chevron.right" size={14}/>
      </View> : nearbyBridges.length === 0 ? <View style={styles.row}>
        <Icon name="desktopcomputer"/><Text style={styles.muted}>Looking for your Mac…</Text>
      </View> : null}
      {nearbyBridges.filter(bridge => bridge.name !== preferredMaster?.name).map(bridge => <View key={bridge.name} style={styles.row}>
        <Pressable accessibilityRole="button" accessibilityLabel={`${bridge.displayName ?? bridge.name}, Nearby. Select this Master`}
          testID={`connectorNearbyMaster-${bridge.name}`} onPress={() => openMaster(bridge.name)} style={[styles.masterRow, styles.flex]}>
          <Icon name="circle"/><Icon name="desktopcomputer"/>
          <Text numberOfLines={1} style={[styles.rowTitle, styles.flex]}>{bridge.displayName ?? bridge.name}</Text>
          <Text style={styles.nearby}>Nearby</Text><Icon name="chevron.right" size={14}/>
        </Pressable>
      </View>)}
    </Section>

    <Section title="Actions" testID="connector-section-actions">
      {connectorActions.map((item,index)=>{
        const feedback=item.kind==='rest'?props.personalSignInCode:undefined;
        if(item.kind==='rest'&&!feedback)return null;
        return <React.Fragment key={item.id}>
          {index>0?<View style={styles.separator}/>:null}
          <ActionRow title={item.title} symbol={item.symbol}
            onPress={()=>dispatch(feedback?.trailing==='Pair again' ? 'reauthorizePersonalCode' : item.id)}
            disabled={feedback?(!feedback.available||feedback.busy):false} trailing={feedback?.trailing} busy={feedback?.busy}
            testID={item.testID} accessibilityLabel={item.kind==='native'?item.accessibilityLabel:item.title}/>
        </React.Fragment>;
      })}
    </Section>

    {captureTour.state !== 'none' && captureTour.state !== 'completed' && captureTour.state !== 'cancelled' ? <>
    <Section title="Capture Tour" testID="connector-section-capture-tour">
      <>
          <View style={styles.tourInfo}>
            <Text style={styles.rowTitle}>{captureTour.title || 'Capture Tour'}</Text>
            {captureTour.shotCount != null ? <Text style={styles.muted}>
              Shot {Math.min((captureTour.currentIndex ?? 0) + 1, captureTour.shotCount)} / {captureTour.shotCount}
            </Text> : null}
          </View>
          <View style={styles.buttonRow}>
            {captureTour.state === 'pending' ? <SmallAction title="Start" onPress={() => dispatch('captureTourStart')} /> : null}
            {captureTour.state === 'ready' ? <SmallAction title="Resume" onPress={() => dispatch('captureTourResume')} /> : null}
            {captureTour.state === 'recording' ? <Text accessibilityLabel="Tour recording is active" style={styles.muted}>Recording</Text> : null}
            <SmallAction title="Cancel" destructive onPress={() => dispatch('captureTourCancel')} />
          </View>
      </>
    </Section>

    </> : null}

    <Section title="Settings" testID="connectorSettingsMenu">
      {connectorSettingsPages.map((item,index)=><React.Fragment key={item.key}>
        {index?<View style={styles.separator}/>:null}
        <Pressable accessibilityRole="button" accessibilityLabel={item.title} accessibilityHint={item.hint}
          testID={`connectorMenu-${item.key}`} onPress={()=>setSettingsPage(item.key)}
          style={styles.settingsRow}>
          <Icon name={item.icon} tint={color.blue}/>
          <View style={styles.flex}>
            <Text style={styles.rowTitle}>{item.title}</Text>
            <Text style={styles.muted}>{item.key==='updates'?`Current: ${currentVersion}`:item.hint}</Text>
          </View>
          <Icon name="chevron.right" size={14}/>
        </Pressable>
      </React.Fragment>)}
    </Section>

  </ScrollView>;
}

function TransactionBanner({snapshot, now, onDismiss}: {
  snapshot: NonNullable<ConnectorScreenProps['transaction']>; now: number; onDismiss?: () => void;
}) {
  const presentation = transactionPresentation(snapshot.state);
  return <View accessibilityRole="summary" accessibilityLabel={`${presentation.title}. ${presentation.message}`}
    testID="connectorTransactionBanner" style={[styles.banner, {backgroundColor: color[presentation.tint]}]}>
    <View style={styles.bannerTitle}><Icon name={presentation.symbol} tint="#111" size={19}/>
      <Text style={styles.bannerHeading}>{presentation.title}</Text>
      {onDismiss ? <Pressable accessibilityRole="button" accessibilityLabel="Dismiss phone work status" onPress={onDismiss} hitSlop={10}>
        <Icon name="xmark.circle.fill" tint="#111" size={20}/>
      </Pressable> : null}</View>
    <Text style={styles.bannerText}>{presentation.message}</Text>
    <Text numberOfLines={1} style={styles.bannerText}>{snapshot.label}</Text>
    {snapshot.reason ? <Text numberOfLines={2} style={styles.bannerReason}>{snapshot.reason}</Text> : null}
    {snapshot.state === 'active' ? <Text style={styles.bannerReason}>
      Elapsed {formatDuration(now - new Date(snapshot.startedAt).getTime())} · time left {formatDuration(Math.max(0, new Date(snapshot.expiresAt).getTime() - now))}
    </Text> : snapshot.endedAt != null ? <Text style={styles.bannerReason}>
      Released at {new Date(snapshot.endedAt).toLocaleTimeString([], {hour: 'numeric', minute: '2-digit'})}
    </Text> : null}
  </View>;
}

function formatDuration(milliseconds: number): string {
  const seconds = Math.max(0, Math.round(milliseconds / 1000));
  return `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, '0')}`;
}

function ActionRow({title, symbol, disabled = false, onPress, testID, accessibilityLabel, trailing, busy}: {
  title: string; symbol: string; disabled?: boolean; onPress: () => void; testID: string; accessibilityLabel: string; trailing?: string; busy?: boolean;
}) {
  return <Pressable accessibilityRole="button" accessibilityLabel={trailing ? `${accessibilityLabel}, ${trailing}` : accessibilityLabel} accessibilityState={{disabled, busy}}
    disabled={disabled} testID={testID} onPress={onPress} style={({pressed}) => [styles.row, disabled && styles.disabled, pressed && !disabled && styles.pressed]}>
    <Icon name={symbol} tint={disabled ? color.gray : color.blue}/><Text style={[styles.actionText, styles.flex, disabled && styles.disabledText]}>{title}</Text>
    {trailing ?
      <Text testID="connectorPersonalSignInCodeValue" style={styles.actionValue}>{trailing}</Text> :
      busy ? <ActivityIndicator size="small"/> : null}
  </Pressable>;
}

function SmallAction({title, onPress, destructive = false}: {title: string; onPress: () => void; destructive?: boolean}) {
  return <Pressable accessibilityRole="button" accessibilityLabel={`${title} capture tour`} onPress={onPress}
    style={[styles.smallButton, destructive && styles.destructiveButton]}>
    <Text style={[styles.smallButtonText, destructive && styles.destructiveText]}>{title}</Text>
  </Pressable>;
}

function statusStyle(status: ReturnType<typeof masterStatus>) {
  if (status === 'Online') return styles.online;
  if (status === 'Connection issue' || status === 'Pair needed') return styles.issue;
  return styles.muted;
}

const styles = StyleSheet.create({
  screen: {flex: 1, backgroundColor: color.background},
  content: {paddingHorizontal: 16, paddingTop: 8, paddingBottom: 32},
  section: {marginBottom: 24},
  sectionTitle: {color: color.secondary, fontSize: 13, fontWeight: '400', marginLeft: 16, marginBottom: 8},
  group: {backgroundColor: color.group, borderRadius: 11, overflow: 'hidden'},
  row: {minHeight: 50, paddingHorizontal: 16, paddingVertical: 10, flexDirection: 'row', alignItems: 'center', gap: 10},
  masterRow: {minHeight: 44, flexDirection: 'row', alignItems: 'center', gap: 8},
  settingsRow: {minHeight: 62, paddingHorizontal: 16, paddingVertical: 10,
    flexDirection: 'row', alignItems: 'center', gap: 11},
  rowTitle: {color: color.label, fontSize: 16},
  actionText: {color: color.blue, fontSize: 16},
  actionValue: {color: color.secondary, fontSize: 15, fontVariant: ["tabular-nums"]},
  flex: {flex: 1, minWidth: 0},
  muted: {color: color.secondary, fontSize: 14},
  nearby: {color: color.secondary, fontSize: 13},
  online: {color: color.green, fontSize: 13},
  issue: {color: color.orange, fontSize: 13},
  separator: {height: StyleSheet.hairlineWidth, backgroundColor: color.separator, marginLeft: 46},
  disabled: {opacity: 0.55},
  disabledText: {color: color.secondary},
  pressed: {backgroundColor: color.separator},
  tourInfo: {paddingHorizontal: 16, paddingTop: 14, gap: 6},
  buttonRow: {flexDirection: 'row', alignItems: 'center', gap: 10, padding: 14, paddingTop: 10},
  smallButton: {backgroundColor: color.blue, borderRadius: 8, paddingHorizontal: 14, paddingVertical: 9},
  destructiveButton: {backgroundColor: 'transparent', borderWidth: StyleSheet.hairlineWidth, borderColor: color.red},
  smallButtonText: {color: 'white', fontSize: 14, fontWeight: '600'},
  destructiveText: {color: color.red},
  banner: {borderRadius: 10, padding: 14, marginBottom: 18, gap: 5},
  bannerTitle: {flexDirection: 'row', alignItems: 'center', gap: 8},
  bannerHeading: {color: '#111', fontSize: 17, fontWeight: '700'},
  bannerText: {color: '#111', fontSize: 14, fontWeight: '600'},
  bannerReason: {color: '#111', fontSize: 12},
});
