import React, {useMemo, useRef, useState, useEffect} from 'react';
import {AppRegistry} from 'react-native';
import {ReactChatRoot,ReactReviewRoot,ReactConnectorRoot} from './src/nativeScreens';
import {registerRootComponent} from 'expo';
import * as Updates from 'expo-updates';
import {SymbolView, type SymbolViewProps} from 'expo-symbols';
import {ActivityIndicator, Animated, FlatList, NativeModules, PanResponder, PlatformColor, Pressable, RefreshControl, ScrollView, StyleSheet, Text, View} from 'react-native';
import {identity, selectedJob as findSelectedJob, visibleJobs, rowActions, statusPresentation, activityView, jobBridgePayload, type JobRow, type JobBridgeAction, type Job, type JobActivityEvent, type JobActivitySnapshot} from './src/jobs';
import {revision} from './src/revision';

const colors = {
  bg: PlatformColor('systemBackground'), text: PlatformColor('label'),
  secondary: PlatformColor('secondaryLabel'), line: PlatformColor('separator'),
  accent: PlatformColor('systemBlue'), green: PlatformColor('systemGreen'), red: PlatformColor('systemRed'),
  orange: PlatformColor('systemOrange'), chevron: PlatformColor('tertiaryLabel'),
};
const actionConfig = {
  jel:{title:'JEL',symbol:'point.3.connected.trianglepath.dotted',tint:colors.accent},
  cancel:{title:'Cancel',symbol:'xmark.circle',tint:colors.red},
  pause:{title:'Pause',symbol:'pause.circle',tint:colors.orange},
  recover:{title:'Recover',symbol:'play.circle',tint:colors.green},
} as const;
type Props = {session:string; jobs:JobRow[]; selectedJob?:JobActivitySnapshot|null; total:number; hasMore:boolean; loading:boolean; loadingMore:boolean; loadError:string; reduceMotion:boolean; qa:boolean};
type Dispatch = (action:JobBridgeAction, job?:Job) => void;

function Icon({name,size=20,tint=colors.secondary}: {name:string;size?:number;tint?:typeof colors.secondary}) {
  return <SymbolView name={name as SymbolViewProps['name']} size={size} tintColor={tint} accessible={false} />;
}

function Row({job, opened, open, close, dispatch, reduceMotion}: {job:JobRow; opened:boolean; open:()=>void; close:()=>void; dispatch:Dispatch; reduceMotion:boolean}) {
  const actions = rowActions(job).filter((a):a is keyof typeof actionConfig => a!=='open');
  const width = actions.length*74;
  const pos = useRef(new Animated.Value(0)).current;
  const start = useRef(0);
  const state = useRef({opened,width,open,close});
  state.current = {opened,width,open,close};
  useEffect(() => {
    if (reduceMotion) pos.setValue(opened?-width:0);
    else Animated.timing(pos,{toValue:opened?-width:0,duration:180,useNativeDriver:true}).start();
  },[opened,width,reduceMotion,pos]);
  const pan = useMemo(()=>PanResponder.create({
    onMoveShouldSetPanResponder:(_,g)=>state.current.width>0 && Math.abs(g.dx)>12 && Math.abs(g.dx)>Math.abs(g.dy)*1.6,
    onPanResponderGrant:()=>{pos.stopAnimation();start.current=state.current.opened?-state.current.width:0;},
    onPanResponderMove:(_,g)=>pos.setValue(Math.max(-state.current.width,Math.min(0,start.current+g.dx))),
    onPanResponderRelease:(_,g)=>{
      const next=state.current.opened ? g.dx<30 : g.dx < -Math.min(40,state.current.width/3);
      if (next) state.current.open(); else state.current.close();
      Animated.timing(pos,{toValue:next?-state.current.width:0,duration:160,useNativeDriver:true}).start();
    },
    onPanResponderTerminate:()=>Animated.timing(pos,{toValue:state.current.opened?-state.current.width:0,duration:160,useNativeDriver:true}).start(),
  }),[pos]);
  const status=statusPresentation(job);
  const spin = useRef(new Animated.Value(0)).current;
  useEffect(()=>{
    if (status.title !== 'Running' || reduceMotion) {spin.setValue(0);return;}
    const loop=Animated.loop(Animated.timing(spin,{toValue:1,duration:1400,useNativeDriver:true,isInteraction:false}));
    loop.start();
    return ()=>{loop.stop();spin.setValue(0);};
  },[spin,status.title,reduceMotion]);
  const title=job.title||'Job '+job.id;
  const jobID=job.repository?job.repository+'/'+job.id:job.id;
  const rowID='neoRelayJobRow-'+job.id;
  const choose=(a:JobBridgeAction)=>{close();dispatch(a,job);};
  return <View style={styles.rowContainer}>
    <View style={styles.swipe} accessibilityElementsHidden={!opened}>
      {actions.map(a=><Pressable key={a} accessibilityRole="button" accessibilityLabel={actionConfig[a].title}
        testID={a==='jel'?'neoRelayJobJEL-'+job.id:'neoRelayJobAction-'+a+'-'+job.id}
        disabled={job.busy} onPress={()=>choose(a)} style={[styles.swipeButton,{backgroundColor:actionConfig[a].tint,opacity:job.busy?.5:1}]}>
        <SymbolView name={actionConfig[a].symbol as SymbolViewProps['name']} size={19} tintColor="white" accessible={false}/>
        <Text style={styles.actionText}>{actionConfig[a].title}</Text>
      </Pressable>)}
    </View>
    <Animated.View style={[styles.front,{transform:[{translateX:pos}]}]} {...pan.panHandlers}>
      <Pressable testID={rowID} accessibilityRole="button" accessibilityLabel={title+', '+status.title}
        accessibilityValue={{text:jobID+', '+job.creationDisplay}}
        accessibilityActions={actions.map(a=>({name:a,label:actionConfig[a].title}))}
        onAccessibilityAction={event=>{const a=actions.find(a=>a===event.nativeEvent.actionName);if(a&&!job.busy)choose(a);}}
        onPress={()=>opened?close():choose('open')}
        style={({pressed})=>[styles.row,{opacity:pressed?.65:1}]}>
        <View style={styles.symbol}><Animated.View style={{transform:[{rotate:spin.interpolate({inputRange:[0,1],outputRange:['0deg','360deg']})}]}}><Icon name={status.symbol} tint={colors[status.tint]}/></Animated.View></View>
        <View style={styles.rowText}>
          <Text numberOfLines={1} style={styles.title}>{title}</Text>
          <View style={styles.metadata}>
            <Text numberOfLines={1} ellipsizeMode="middle" style={[styles.caption,{flexShrink:1}]}>{jobID}</Text>
            <Text numberOfLines={1} style={styles.caption}>{status.title}</Text>
            <Text numberOfLines={1} style={[styles.caption,{flexShrink:1}]}>{job.creationDisplay}</Text>
          </View>
        </View>
        <View style={styles.chevron}><Icon name="chevron.right" size={12} tint={colors.chevron}/></View>
      </Pressable>
      <View style={styles.separator}/>
    </Animated.View>
  </View>;
}
function JobDetail({job,snapshot,dispatch,onBack}: {job:Job;snapshot?:JobActivitySnapshot;dispatch:Dispatch;onBack:()=>void}) {
  const [expanded,setExpanded]=useState(false);
  const [refreshing,setRefreshing]=useState(false);
  const view=snapshot?activityView(snapshot):'loading';
  const events=(snapshot?.events??[]) as JobActivityEvent[];
  const refresh=()=>{setRefreshing(true);dispatch('activityRefresh',job);setTimeout(()=>setRefreshing(false),1200);};
  const failure=snapshot?.error||'Unable to load Activity from Neo Master. Retry.';
  return <View style={styles.screen}>
    <Pressable testID="neoRelayJobBack" accessibilityRole="button" accessibilityLabel={job.title||'Job '+job.id} accessibilityHint="Back to Jobs"
      onPress={onBack} style={styles.detailHeader}>
      <View style={styles.backIcon}><Icon name="chevron.left" size={17} tint={colors.text}/></View>
      <Text style={styles.detailTitle}>{job.title||'Job '+job.id}</Text>
    </Pressable>
    <ScrollView style={styles.detailScroll} contentContainerStyle={styles.detailContent}
      refreshControl={<RefreshControl refreshing={refreshing} onRefresh={refresh}/>}
      testID="neoRelayJobDetailScroll">
      <Pressable testID="neoRelayJobMetadataToggle" accessibilityRole="button"
        accessibilityLabel={expanded?'Hide job details':'Show job details'} onPress={()=>setExpanded(value=>!value)} style={styles.metadataToggle}>
        <Text style={styles.detailSectionTitle}>Job details</Text>
        <Icon name={expanded?'chevron.up':'chevron.down'} size={13}/>
      </Pressable>
      {expanded?<View style={styles.metadataPanel}>
        <Meta label="Job" value={'#'+job.id}/>
        {!!job.repository&&<Meta label="Repository" value={job.repository}/>}
        <Meta label="Status" value={statusPresentation(job).title}/>
        <Meta label="Created" value={job.creationDisplay||job.createdAt||'Date unavailable'}/>
        {!!job.updatedAt&&<Meta label="Last updated" value={job.updatedAt}/>}
      </View>:null}
      <View style={styles.activityHeading}>
        <Text style={styles.detailSectionTitle}>Activity</Text>
        <Pressable accessibilityRole="button" accessibilityLabel="Refresh Activity" onPress={refresh} style={styles.refreshButton}>
          <Icon name="arrow.clockwise" size={15} tint={colors.accent}/><Text style={styles.link}>Refresh</Text>
        </Pressable>
      </View>
      {snapshot?.events!==undefined&&snapshot.state==='error'?<View style={styles.inlineError}>
        <Text style={styles.caption}>{failure}</Text>
        <RetryActivity dispatch={dispatch} job={job}/>
      </View>:null}
      {view==='loading'?<View testID="neoRelayActivityLoading" style={styles.activityState}><ActivityIndicator/><Text style={styles.caption}>Loading Activity</Text></View>:null}
      {view==='error'?<View style={styles.activityState}>
        <Icon name="wifi.exclamationmark" size={34}/><Text style={styles.emptyTitle}>Activity unavailable</Text>
        <Text style={[styles.caption,{textAlign:'center'}]}>{failure}</Text><RetryActivity dispatch={dispatch} job={job}/>
      </View>:null}
      {view==='empty'?<View testID="neoRelayActivityEmpty" style={styles.activityState}>
        <Icon name="clock.arrow.circlepath" size={34}/><Text style={styles.emptyTitle}>No activity yet</Text>
      </View>:null}
      {view==='events'?events.map(event=><View key={event.id} style={styles.eventRow}>
        <View style={styles.eventIcon}><Icon name={event.symbol} size={17} tint={event.tint==='red'?colors.red:event.tint==='green'?colors.green:colors.secondary}/></View>
        <View style={styles.eventText}>
          <Text style={styles.eventDescription}>{event.content||event.title}</Text>
          <View style={styles.eventMetadata}>{event.taskCaption?<Text numberOfLines={1} style={styles.caption}>{event.taskCaption}</Text>:<View style={styles.eventSpacer}/>}<Text style={styles.caption}>{event.timestamp}</Text></View>
        </View>
      </View>):null}
    </ScrollView>
  </View>;
}
function RetryActivity({dispatch,job}:{dispatch:Dispatch;job:Job}) {
  return <Pressable accessibilityRole="button" testID="neoRelayActivityRetry" onPress={()=>dispatch('activityRefresh',job)} style={styles.retryButton}><Text style={styles.link}>Retry Activity</Text></Pressable>;
}
function Meta({label,value}:{label:string;value:string}) {
  return <View style={styles.metaRow}><Text style={styles.caption}>{label}</Text><Text style={styles.metaValue}>{value}</Text></View>;
}
function App({session='',jobs=[],selectedJob:bridgeSnapshot=null,total=0,hasMore=false,loading=false,loadingMore=false,loadError='',reduceMotion=false,qa=false}:Partial<Props>) {
  const [opened,setOpened]=useState<string|null>(null);
  const [selectedKey,setSelectedKey]=useState<string|null>(null);
  const [refreshing,setRefreshing]=useState(false);
  const [refreshRequest,setRefreshRequest]=useState(0);
  const [bridgeMissing,setBridgeMissing]=useState(false);
  const [updateStatus,setUpdateStatus]=useState('');
  const [checking,setChecking]=useState(false);
  const rows=useMemo(()=>visibleJobs(jobs,'all','') as JobRow[],[jobs]);
  useEffect(()=>{setSelectedKey(null);},[session]);
  const bridge=NativeModules.NeoJobsBridge;
  useEffect(()=>{if (!bridge?.dispatch) setBridgeMissing(true);},[bridge]);
  const dispatch:Dispatch=(action,job)=>{
    if (!bridge?.dispatch) {setBridgeMissing(true);return;}
    if (action==='open'&&job) setSelectedKey(identity(job));
    if (action==='close') setSelectedKey(null);
    const payload=jobBridgePayload(session,action,job);
    bridge.dispatch(payload.session,payload.action,payload.repository,payload.jobID);
  };
  const selectedFromProps=bridgeSnapshot&&'job' in bridgeSnapshot?bridgeSnapshot:undefined;
  const selected=selectedKey?findSelectedJob(rows, ...(JSON.parse(selectedKey) as [string,string])):undefined;
  useEffect(()=>{if(selectedKey&&!selected&&!selectedFromProps)setSelectedKey(null);},[selectedKey,selected,selectedFromProps]);
  useEffect(()=>{
    if (!refreshing) return;
    // Native store retains loaded rows while refreshing. Reset spinner after
    // new props or a bounded delay; never invent a network success receipt.
    const timer=setTimeout(()=>setRefreshing(false),1200);
    return ()=>clearTimeout(timer);
  },[refreshing,refreshRequest]);
  function refresh(){setRefreshing(true);setRefreshRequest(x=>x+1);dispatch('refresh');}
  async function update(){
    if (!Updates.isEnabled || checking) return;
    setChecking(true);
    try {
      const result=await Updates.checkForUpdateAsync();
      if (result.isAvailable) {await Updates.fetchUpdateAsync();setUpdateStatus('Update downloaded. Restart Neo to apply.');}
      else setUpdateStatus('No update available');
    } catch {setUpdateStatus('Update unavailable. Current version retained.');}
    finally {setChecking(false);}
  }
  const empty=loading ? <View style={styles.empty}><ActivityIndicator/><Text style={styles.caption}>Loading Jobs</Text></View> :
    <View style={styles.empty}>
      <Icon name={loadError?'wifi.exclamationmark':'tray'} size={36}/>
      <Text style={styles.emptyTitle}>{loadError?'Jobs unavailable':'No recent Jobs'}</Text>
      <Text style={[styles.caption,{textAlign:'center'}]}>{loadError||'Jobs from your selected Master will appear here.'}</Text>
      {!!loadError&&<Pressable accessibilityRole="button" testID="neoRelayJobsRetry" onPress={refresh}><Text style={styles.link}>Retry Jobs</Text></Pressable>}
    </View>;
  if(selectedKey&&selected) {
    const snapshot=selectedFromProps&&identity(selectedFromProps.job)===selectedKey?selectedFromProps:undefined;
    return <JobDetail job={snapshot?.job??selected} snapshot={snapshot} dispatch={dispatch} onBack={()=>{dispatch('close',selected);setSelectedKey(null);}}/>;
  }
  return <View style={styles.screen}>
    {bridgeMissing?<View style={styles.empty}><Text style={styles.emptyTitle}>Jobs temporarily unavailable</Text></View>:undefined}
    <FlatList data={rows} keyExtractor={identity} contentContainerStyle={rows.length?undefined:styles.fill}
      keyboardShouldPersistTaps="handled"
      refreshControl={<RefreshControl refreshing={refreshing} onRefresh={refresh}/>}
      onEndReached={()=>{if(hasMore&&!loadingMore&&!loading)dispatch('more');}} onEndReachedThreshold={0.15}
      ListEmptyComponent={empty}
      ListFooterComponent={hasMore||loadingMore?<View style={styles.footer} testID="neoRelayJobsLoadMore">
        {loadingMore?<ActivityIndicator/>:null}
        <Text style={styles.caption}>{loadingMore?'Loading 20 more Jobs':rows.length+' / '+total+' · Swipe up for 20 more'}</Text>
      </View>:undefined}
      renderItem={({item})=><Row job={item} opened={opened===identity(item)} open={()=>setOpened(identity(item))} close={()=>setOpened(null)} dispatch={dispatch} reduceMotion={reduceMotion}/>}/>
    {qa?<View style={styles.qa}><Text testID="neoReactRevision" style={styles.caption}>UI {revision} · {Updates.isEmbeddedLaunch?'embedded':'downloaded'} · {Updates.runtimeVersion??'disabled'}</Text>
      <Pressable testID="neoReactCheckUpdate" accessibilityRole="button" onPress={update}><Text style={styles.link}>{checking?'Checking…':'Check for UI update'}</Text></Pressable>
      {!!updateStatus&&<Text testID="neoReactUpdateStatus">{updateStatus}</Text>}
      <Pressable testID="neoReactNativeFallback" accessibilityRole="button" onPress={()=>dispatch('fallback')}><Text style={styles.link}>Native comparison</Text></Pressable>
    </View>:undefined}
  </View>;
}
const styles=StyleSheet.create({
  screen:{flex:1,backgroundColor:colors.bg},fill:{flexGrow:1},rowContainer:{overflow:'hidden',backgroundColor:colors.bg},
  swipe:{position:'absolute',right:0,top:0,bottom:0,flexDirection:'row'},swipeButton:{width:74,alignItems:'center',justifyContent:'center',gap:4},
  actionText:{color:'white',fontSize:12,fontWeight:'500'},front:{backgroundColor:colors.bg},
  row:{flexDirection:'row',alignItems:'flex-start',gap:12,paddingHorizontal:16,paddingVertical:12,minHeight:56},
  symbol:{width:20,alignItems:'center',paddingTop:1},rowText:{flex:1,gap:5},title:{fontSize:17,fontWeight:'500',color:colors.text},
  metadata:{flexDirection:'row',alignItems:'center',gap:8},caption:{fontSize:12,color:colors.secondary},
  separator:{height:StyleSheet.hairlineWidth,backgroundColor:colors.line,marginLeft:48,marginRight:16},
  chevron:{alignSelf:'center'},
  empty:{flex:1,alignItems:'center',justifyContent:'center',paddingHorizontal:28,gap:12},
  emptyTitle:{fontSize:17,fontWeight:'600',color:colors.text,textAlign:'center'},link:{color:colors.accent,fontSize:16,paddingVertical:8},
  footer:{flexDirection:'row',alignItems:'center',justifyContent:'center',gap:8,paddingVertical:16},
  detailHeader:{minHeight:52,flexDirection:'row',alignItems:'center',gap:6,paddingHorizontal:8,paddingVertical:5,borderBottomWidth:StyleSheet.hairlineWidth,borderBottomColor:colors.line,backgroundColor:colors.bg},
  backIcon:{width:36,height:36,borderRadius:18,alignItems:'center',justifyContent:'center',backgroundColor:PlatformColor('tertiarySystemFill')},
  detailTitle:{flex:1,fontSize:17,fontWeight:'600',color:colors.text},detailScroll:{flex:1},detailContent:{paddingBottom:24},
  metadataToggle:{minHeight:44,flexDirection:'row',alignItems:'center',justifyContent:'space-between',paddingHorizontal:16,borderBottomWidth:StyleSheet.hairlineWidth,borderBottomColor:colors.line},
  detailSectionTitle:{fontSize:15,fontWeight:'600',color:colors.text},metadataPanel:{paddingHorizontal:16,paddingVertical:8,gap:9,backgroundColor:PlatformColor('secondarySystemBackground')},
  metaRow:{flexDirection:'row',justifyContent:'space-between',gap:12},metaValue:{flexShrink:1,textAlign:'right',fontSize:13,color:colors.text},
  activityHeading:{minHeight:48,flexDirection:'row',alignItems:'center',justifyContent:'space-between',paddingHorizontal:16,borderBottomWidth:StyleSheet.hairlineWidth,borderBottomColor:colors.line},
  refreshButton:{flexDirection:'row',alignItems:'center',gap:5,paddingHorizontal:4,paddingVertical:8},
  activityState:{minHeight:180,alignItems:'center',justifyContent:'center',paddingHorizontal:28,gap:10},
  retryButton:{paddingVertical:7,paddingHorizontal:10},inlineError:{paddingHorizontal:16,paddingVertical:8,gap:2,backgroundColor:PlatformColor('secondarySystemBackground')},
  eventRow:{flexDirection:'row',alignItems:'flex-start',gap:10,paddingHorizontal:16,paddingVertical:10,borderBottomWidth:StyleSheet.hairlineWidth,borderBottomColor:colors.line},
  eventIcon:{width:18,paddingTop:2,alignItems:'center'},eventText:{flex:1,gap:5},eventDescription:{fontSize:15,color:colors.text,lineHeight:20},
  eventMetadata:{flexDirection:'row',alignItems:'center',justifyContent:'space-between',gap:8},eventSpacer:{flex:1},
  qa:{padding:8,borderTopWidth:StyleSheet.hairlineWidth,borderTopColor:colors.line}
});
registerRootComponent(App);

AppRegistry.registerComponent('NeoChat', () => ReactChatRoot);
AppRegistry.registerComponent('NeoReview', () => ReactReviewRoot);
AppRegistry.registerComponent('NeoConnector', () => ReactConnectorRoot);
