import React, {useState} from 'react';
import {SymbolView, type SymbolViewProps} from 'expo-symbols';
import * as Updates from 'expo-updates';
import {Linking, PlatformColor, Pressable, ScrollView, StyleSheet, Text, View} from 'react-native';
import {neoPersonalURLs,probeUpdateService} from '../config/endpoints';
import {useSignedUpdate} from './useSignedUpdate';
import {revision} from '../revision';

export type ConnectorSettingsPage = 'updates' | 'privacy' | 'storage' | 'about';

export const connectorSettingsPages = [
  {key: 'updates', title: 'Updates', hint: 'Signed UI updates — verified OTA', icon: 'arrow.down.circle'},
  {key: 'privacy', title: 'Privacy & Permissions', hint: 'Privacy controls and access', icon: 'hand.raised'},
  {key: 'storage', title: 'Storage', hint: 'Temporary exported files', icon: 'externaldrive'},
  {key: 'about', title: 'About', hint: 'Versions and service information', icon: 'info.circle'},
] as const;

const c = {
  bg: PlatformColor('systemGroupedBackground'),
  group: PlatformColor('secondarySystemGroupedBackground'),
  label: PlatformColor('label'),
  secondary: PlatformColor('secondaryLabel'),
  divider: PlatformColor('separator'),
  blue: PlatformColor('systemBlue'),
};

function Icon({name,size=20}: {name:string;size?:number}) {
  return <SymbolView name={name as SymbolViewProps['name']} tintColor={c.blue} size={size} accessible={false}/>;
}

function Detail({label,value,id}: {label:string;value:string;id?:string}) {
  return <View style={styles.detailRow}>
    <Text style={styles.text}>{label}</Text>
    <Text testID={id} style={styles.detailValue} selectable>{value}</Text>
  </View>;
}

function Section({title,children}: {title:string;children:React.ReactNode}) {
  return <View style={styles.section}>
    <Text accessibilityRole="header" style={styles.sectionTitle}>{title}</Text>
    <View style={styles.group}>{children}</View>
  </View>;
}

function Action({label,icon,id,onPress,disabled}: {
  label:string;icon:string;id:string;onPress:()=>void;disabled?:boolean;
}) {
  return <Pressable testID={id} accessibilityRole="button" accessibilityLabel={label}
    accessibilityState={{disabled:Boolean(disabled)}} disabled={disabled} onPress={onPress}
    style={[styles.detailRow,disabled&&styles.disabled]}>
    <Icon name={icon}/>
    <Text style={styles.action}>{label}</Text>
  </Pressable>;
}

function UpdatePage() {
  const update=useSignedUpdate();
  const source=!Updates.isEnabled?'Bundled · updates disabled':
    Updates.isEmergencyLaunch?'Bundled · recovery':Updates.isEmbeddedLaunch?'Embedded':'Downloaded OTA';
  return <>
    <Section title="UI Update">
      <Detail label="Current JS" id="connectorActiveRevision" value={revision}/>
      <Detail label="Launch" id="connectorActiveSource" value={source}/>
      <Detail label="Runtime" id="connectorActiveRuntime" value={Updates.runtimeVersion??'Not configured'}/>
      <Detail label="Channel" value={Updates.channel??'Not configured'}/>
      {Updates.isEnabled&&Updates.updateId&&!Updates.isEmbeddedLaunch&&!Updates.isEmergencyLaunch?
        <Detail label="Running update" id="connectorActiveUpdateID" value={Updates.updateId}/>:null}
      <View style={styles.divider}/>
      <Action id="connectorCheckUpdates" icon="arrow.down.circle"
        label={update.busy?'Checking…':'Check for UI Updates'} disabled={!update.canCheck}
        onPress={()=>{void update.check();}}/>
      {update.ready?<Action id="connectorApplyUpdate" icon="arrow.clockwise"
        label="Restart to Apply" disabled={update.busy} onPress={()=>{void update.restart();}}/>:null}
    </Section>
    {update.message?<Text testID="connectorUpdateStatus" accessibilityLiveRegion="polite" style={styles.note}>{update.message}</Text>:null}
    {Updates.isEmergencyLaunch?<Text testID="connectorRecovery" style={styles.note}>
      An update could not start. Neo Mobile opened its built-in version for recovery.
    </Text>:null}
    <Text style={styles.note}>Signed React Native updates change the UI without reinstalling.
      Swift modules, permissions and native bridges still require an app release.</Text>
    <Text style={styles.note}>Updates come from Neo Personal. The app keeps a pinned bootstrap URL
      and signing certificate so it can recover safely.</Text>
  </>;
}

function PrivacyPage({master,authenticated}: {master:string;authenticated:boolean}) {
  const [error,setError]=useState('');
  const openSettings=async()=>{
    try {await Linking.openSettings();}
    catch {setError('Unable to open iOS Settings. Open Settings → Apps → Neo Mobile manually.');}
  };
  return <>
    <Section title="iOS Permissions">
      <Detail label="Photos" value="Controlled by iOS"/>
      <Detail label="Camera" value="Controlled by iOS"/>
      <Detail label="Microphone" value="Controlled by iOS"/>
      <Detail label="Speech Recognition" value="Controlled by iOS"/>
      <Detail label="Local Network" value="Controlled by iOS"/>
      <Detail label="Notifications" value="Controlled by iOS"/>
      <View style={styles.divider}/>
      <Action id="connectorOpenPrivacySettings" label="Manage App Permissions"
        icon="gearshape" onPress={()=>{void openSettings();}}/>
    </Section>
    <Section title="Connection Privacy">
      <Detail label="Current Master" value={master||'None'}/>
      <Detail label="Access" value={authenticated?'Authorized':'Not connected'}/>
    </Section>
    <Text style={styles.note}>iOS shows permissions after the app first requests them.
      Mac approval is required for first-time pairing.
      Access credentials remain in the iOS Keychain and are not copied to JS.
      Video-review approvals use protected native confirmation.</Text>
    {error?<Text testID="connectorPrivacyError" style={styles.note}>{error}</Text>:null}
  </>;
}

function StoragePage({hasTemporaryFiles,onClearTemp}: {hasTemporaryFiles:boolean;onClearTemp:()=>void}) {
  const [confirm,setConfirm]=useState(false);
  React.useEffect(()=>{if(!hasTemporaryFiles)setConfirm(false);},[hasTemporaryFiles]);
  return <>
    <Section title="Temporary Exports">
      <Detail label="Status" value={hasTemporaryFiles?'Exports available':'No temporary exports'}/>
      <View style={styles.divider}/>
      {!confirm?
        <Action id="connectorClearTemp" icon="trash" label="Clear Temporary Exports"
          disabled={!hasTemporaryFiles} onPress={()=>setConfirm(true)}/>:
        <>
          <Text style={styles.confirm}>Clear only staged exported files?</Text>
          <Action id="connectorConfirmClearTemp" icon="trash" label="Confirm Clear" disabled={!hasTemporaryFiles}
            onPress={()=>{onClearTemp();setConfirm(false);}}/>
          <Action id="connectorCancelClearTemp" icon="xmark" label="Cancel" onPress={()=>setConfirm(false)}/>
        </>
      }
    </Section>
    <Text style={styles.note}>Your Photos library, saved Jobs, Review history and
      Master pairing remain unchanged.</Text>
  </>;
}

function AboutPage() {
  const [checking,setChecking]=useState(false);
  const [status,setStatus]=useState('');
  const checkService=async()=>{
    if (checking) return;
    setChecking(true);
    setStatus('Checking the public update service…');
    const result=await probeUpdateService();
    setStatus(result==='reachable'?'Neo Personal is reachable. Use Updates to check a signed release.':
      result==='unexpected'?'Unexpected response from the update service.':
      'Could not reach the update service. Check your connection and try again.');
    setChecking(false);
  };
  return <>
    <Section title="Neo Mobile">
      <Detail label="JavaScript UI" value={revision}/>
      <Detail label="Native runtime" value={Updates.runtimeVersion??'Not configured'}/>
      <Detail label="OTA channel" value={Updates.channel??'Embedded'}/>
      <Detail label="Update status" value={Updates.isEnabled?'Enabled':'Not enabled'}/>
    </Section>
    <Section title="Neo Personal Services">
      <Detail label="Personal API" value={neoPersonalURLs.origin}/>
      <Detail label="JS service route" value={neoPersonalURLs.mobileOTAManifest}/>
      <View style={styles.divider}/>
      <Action id="connectorProbeUpdateService" label="Test Update Service" icon="network"
        disabled={checking} onPress={()=>{void checkService();}}/>
    </Section>
    {status?<Text testID="connectorServiceStatus" accessibilityLiveRegion="polite" style={styles.note}>{status}</Text>:null}
    <Text style={styles.note}>This public check uses the address in this JS release.
      It does not send Master credentials, change pairing or install updates.</Text>
  </>;
}

export function ConnectorSettingsScreen({page,onBack,master,authenticated,hasTemporaryFiles,onClearTemp}: {
  page:ConnectorSettingsPage;
  onBack:()=>void;
  master:string;
  authenticated:boolean;
  hasTemporaryFiles:boolean;
  onClearTemp:()=>void;
}) {
  const title=connectorSettingsPages.find(item=>item.key===page)?.title??'Settings';
  return <ScrollView style={styles.screen} contentContainerStyle={styles.content}
    testID="connectorSettingsPage">
    <Pressable accessibilityRole="button" accessibilityLabel="Back to Connector"
      testID="connectorSettingsBack" onPress={onBack} style={styles.back}>
      <Icon name="chevron.left" size={18}/>
      <Text style={styles.action}>Connector</Text>
    </Pressable>
    <Text accessibilityRole="header" style={styles.title}>{title}</Text>
    {page==='updates'?<UpdatePage/>:null}
    {page==='privacy'?<PrivacyPage master={master} authenticated={authenticated}/>:null}
    {page==='storage'?<StoragePage hasTemporaryFiles={hasTemporaryFiles} onClearTemp={onClearTemp}/>:null}
    {page==='about'?<AboutPage/>:null}
  </ScrollView>;
}

const styles=StyleSheet.create({
  screen:{flex:1,backgroundColor:c.bg},
  content:{paddingHorizontal:16,paddingTop:10,paddingBottom:34},
  back:{minHeight:44,flexDirection:'row',alignItems:'center',gap:6},
  action:{color:c.blue,fontSize:16,flex:1},
  title:{fontSize:29,fontWeight:'700',color:c.label,marginBottom:19},
  section:{marginBottom:24},
  sectionTitle:{fontSize:13,color:c.secondary,marginLeft:15,marginBottom:8},
  group:{borderRadius:11,overflow:'hidden',backgroundColor:c.group},
  detailRow:{minHeight:50,paddingHorizontal:16,paddingVertical:11,
    flexDirection:'row',alignItems:'center',gap:12},
  text:{color:c.label,fontSize:15,flexShrink:1,maxWidth:'45%'},
  detailValue:{color:c.secondary,fontSize:13,flex:1,textAlign:'right'},
  divider:{backgroundColor:c.divider,height:StyleSheet.hairlineWidth,marginLeft:16},
  note:{color:c.secondary,fontSize:13,lineHeight:19,marginHorizontal:11,marginBottom:14},
  disabled:{opacity:.5},
  confirm:{color:c.label,padding:16},
});
