import React, {useState} from 'react';
import {SymbolView, type SymbolViewProps} from 'expo-symbols';
import * as Updates from 'expo-updates';
import {Linking, PlatformColor, Pressable, ScrollView, StyleSheet, Text, View} from 'react-native';
import {useSignedUpdate} from './useSignedUpdate';
import {runningVersion} from './updateModel';
import {neoPublicServices} from '../config/services';

export type ConnectorSettingsPage = 'updates' | 'privacy' | 'storage' | 'about';

export const connectorSettingsPages = [
  {key: 'updates', title: 'Updates', hint: 'Check for updates', icon: 'arrow.down.circle'},
  {key: 'privacy', title: 'Privacy & Permissions', hint: 'Privacy controls and access', icon: 'hand.raised'},
  {key: 'storage', title: 'Storage', hint: 'Temporary exported files', icon: 'externaldrive'},
  {key: 'about', title: 'About', hint: 'About Neo Mobile', icon: 'info.circle'},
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

function UpdatePage({currentVersion}: {currentVersion:string}) {
  const update=useSignedUpdate();
  const version=runningVersion(Updates);
  return <>
    <Section title="Current Version">
      <Detail label="App version" value={currentVersion} id="connectorAppVersion"/>
      <View style={styles.divider}/>
      <Detail label="Native runtime" value={version.native} id="connectorNativeVersion"/>
      <View style={styles.divider}/>
      <Detail label="UI version" value={version.ui} id="connectorUIVersion"/>
      {version.release?<><View style={styles.divider}/>
        <Detail label="Release ID" value={version.release} id="connectorReleaseID"/></>:null}
    </Section>
    <Section title="Software Update">
      <Action id="connectorCheckUpdates" icon="arrow.down.circle"
        label={update.busy?'Checking…':'Check for Updates'} disabled={!update.canCheck}
        onPress={()=>{void update.check();}}/>
      {update.ready?<Action id="connectorApplyUpdate" icon="arrow.clockwise"
        label="Restart to Apply" disabled={update.busy} onPress={()=>{void update.restart();}}/>:null}
    </Section>
    {update.message?<Text testID="connectorUpdateStatus" accessibilityLiveRegion="polite" style={styles.note}>{update.message}</Text>:null}
    {Updates.isEmergencyLaunch?<Text testID="connectorRecovery" style={styles.note}>
      An update could not start. Neo Mobile opened its built-in version for recovery.
    </Text>:null}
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
      Your Mac must approve the first connection. You’ll be asked to confirm before sending review feedback.</Text>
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
  const [error,setError]=useState(false);
  const openWebsite=async()=>{
    try {await Linking.openURL(neoPublicServices.website);}
    catch {setError(true);}
  };
  return <Section title="Neo Mobile">
    <Text style={styles.aboutText}>Connect to your Mac, follow jobs, review previews, and chat from your iPhone.</Text>
    <Action id="connectorNeoWebsite" icon="safari" label="Neo website" onPress={()=>{void openWebsite();}}/>
    {error?<Text style={styles.note}>Unable to open Neo website.</Text>:null}
  </Section>;
}

export function ConnectorSettingsScreen({page,onBack,master,authenticated,hasTemporaryFiles,onClearTemp,currentVersion}: {
  page:ConnectorSettingsPage;
  currentVersion:string;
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
    {page==='updates'?<UpdatePage currentVersion={currentVersion}/>:null}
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
  aboutText:{color:c.label,fontSize:15,lineHeight:22,padding:16},
  note:{color:c.secondary,fontSize:13,lineHeight:19,marginHorizontal:11,marginBottom:14},
  disabled:{opacity:.5},
  confirm:{color:c.label,padding:16},
});
