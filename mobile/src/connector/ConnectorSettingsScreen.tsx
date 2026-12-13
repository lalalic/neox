import React, {useState} from 'react';
import {SymbolView, type SymbolViewProps} from 'expo-symbols';
import * as Updates from 'expo-updates';
import {Linking, PlatformColor, Pressable, ScrollView, StyleSheet, Text, View} from 'react-native';
import {neoPersonalURLs} from '../config/endpoints';
import {revision} from '../revision';

export type ConnectorSettingsPage = 'updates' | 'privacy' | 'storage' | 'about';

export const connectorSettingsPages = [
  {key: 'updates', title: 'Updates', hint: 'Signed JS updates — no App Store rebuild', icon: 'arrow.down.circle'},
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

function Detail({label,value}: {label:string;value:string}) {
  return <View style={styles.detailRow}>
    <Text style={styles.text}>{label}</Text>
    <Text style={styles.detailValue} numberOfLines={3}>{value}</Text>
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
  const [busy,setBusy] = useState(false);
  const [ready,setReady] = useState(false);
  const [status,setStatus] = useState('');
  const check = async () => {
    if(busy) return;
    if(!Updates.isEnabled) {setStatus('OTA is not enabled in this native build.');return;}
    setBusy(true);setStatus('Checking Neo Personal for a signed update…');
    try {
      const response=await Updates.checkForUpdateAsync();
      if(!response.isAvailable){setStatus('Already up to date.');return;}
      setStatus('Downloading and verifying signed update…');
      const download=await Updates.fetchUpdateAsync();
      if(download.isNew){setReady(true);setStatus('Update downloaded. Restart to apply.');}
      else setStatus('Update was not available. Current version is retained.');
    }catch(e){
      const error=e instanceof Error?e.message:'';
      setStatus(/signature|certificate|signing/i.test(error)?
        'Update signature verification failed. Existing version retained.' :
        'Update check failed. Existing version retained.');
    }finally{setBusy(false);}
  };
  const restart=()=>{void Updates.reloadAsync().catch(()=>setStatus('Restart failed. Reopen Neo Mobile to apply the update.'));};
  return <>
    <Section title="UI Update">
      <Detail label="Current JS" value={revision}/>
      <Detail label="Launch" value={Updates.isEmbeddedLaunch?'Embedded':'Downloaded OTA'}/>
      <Detail label="Runtime" value={Updates.runtimeVersion??'Not configured'}/>
      <Detail label="Channel" value={Updates.channel??'Embedded'}/>
      <View style={styles.divider}/>
      <Action id="connectorCheckUpdates" icon="arrow.down.circle"
        label={busy?'Checking…':'Check for UI Updates'} disabled={busy||!Updates.isEnabled}
        onPress={()=>{void check();}}/>
      {ready?<Action id="connectorApplyUpdate" icon="arrow.clockwise"
        label="Restart to Apply" onPress={restart}/>:null}
    </Section>
    {status?<Text testID="connectorUpdateStatus" accessibilityLiveRegion="polite" style={styles.note}>{status}</Text>:null}
    <Text style={styles.note}>Signed JS and React Native UI updates require no App Store rebuild.
      Native Swift modules, permissions and native bridges still require an app release.</Text>
    <Text style={styles.note}>Update service: Neo Personal. The native bootstrap URL and code-signing
      certificate remain pinned for recovery; JS-managed service URLs can change by OTA.</Text>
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
      <Detail label="Microphone" value="Controlled by iOS"/>
      <Detail label="Notifications" value="Controlled by iOS"/>
      <View style={styles.divider}/>
      <Action id="connectorOpenPrivacySettings" label="Manage App Permissions"
        icon="gearshape" onPress={()=>{void openSettings();}}/>
    </Section>
    <Section title="Connection Privacy">
      <Detail label="Current Master" value={master||'None'}/>
      <Detail label="Access" value={authenticated?'Authorized':'Not connected'}/>
    </Section>
    <Text style={styles.note}>Mac approval is required for first-time pairing.
      Access credentials remain in the iOS Keychain and are not copied to JS.
      Video-review approvals use protected native confirmation.</Text>
    {error?<Text testID="connectorPrivacyError" style={styles.note}>{error}</Text>:null}
  </>;
}

function StoragePage({hasTemporaryFiles,onClearTemp}: {hasTemporaryFiles:boolean;onClearTemp:()=>void}) {
  const [confirm,setConfirm]=useState(false);
  return <>
    <Section title="Temporary Exports">
      <Detail label="Status" value={hasTemporaryFiles?'Exports available':'No temporary exports'}/>
      <View style={styles.divider}/>
      {!confirm?
        <Action id="connectorClearTemp" icon="trash" label="Clear Temporary Exports"
          disabled={!hasTemporaryFiles} onPress={()=>setConfirm(true)}/>:
        <>
          <Text style={styles.confirm}>Clear only staged exported files?</Text>
          <Action id="connectorConfirmClearTemp" icon="trash" label="Confirm Clear"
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
  return <>
    <Section title="Neo Mobile">
      <Detail label="JavaScript UI" value={revision}/>
      <Detail label="Native runtime" value={Updates.runtimeVersion??'Not configured'}/>
      <Detail label="OTA channel" value={Updates.channel??'Embedded'}/>
      <Detail label="Update status" value={Updates.isEnabled?'Enabled':'Not enabled'}/>
    </Section>
    <Section title="Neo Personal Services">
      <Detail label="Personal API" value={neoPersonalURLs.origin}/>
      <Detail label="OTA manifest" value={neoPersonalURLs.mobileOTAManifest}/>
    </Section>
    <Text style={styles.note}>Service endpoints displayed here are defined in the React Native
      JavaScript bundle and can be edited by a signed OTA release. Expo's initial
      update location remains a stable native trust anchor.</Text>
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
  text:{color:c.label,fontSize:15},
  detailValue:{color:c.secondary,fontSize:13,flex:1,textAlign:'right'},
  divider:{backgroundColor:c.divider,height:StyleSheet.hairlineWidth,marginLeft:16},
  note:{color:c.secondary,fontSize:13,lineHeight:19,marginHorizontal:11,marginBottom:14},
  disabled:{opacity:.5},
  confirm:{color:c.label,padding:16},
});
