import {SymbolView, type SymbolViewProps} from 'expo-symbols';
import React, {useEffect, useState} from 'react';
import {FlatList, PanResponder, PlatformColor, Pressable, RefreshControl, ScrollView, StyleSheet, Text, View} from 'react-native';
import {groupHasQueuedFeedback, revisionHasQueuedFeedback, revisionStatus, revisionNumber, selectedReviewRevision, type ReviewGroup, type ReviewRevision} from './model';

export type ReviewScreenProps = {
  groups: ReviewGroup[]; syncStatus: {syncing: boolean; error?: string}; selectedRevisionId?: string;
  queuedFeedbackIds: string[]; refreshing?: boolean;
  onAction: (action:string, payload?:Record<string,unknown>)=>void;
};
const C={bg:PlatformColor('systemBackground'),text:PlatformColor('label'),secondary:PlatformColor('secondaryLabel'),line:PlatformColor('separator'),blue:PlatformColor('systemBlue'),green:PlatformColor('systemGreen'),orange:PlatformColor('systemOrange'),red:PlatformColor('systemRed'),soft:PlatformColor('secondarySystemBackground')};
const button=(label:string,onPress:()=>void,id:string,disabled=false,color=C.blue)=><Pressable testID={id} accessibilityRole="button" accessibilityState={{disabled}} disabled={disabled} onPress={onPress} style={[s.button,{backgroundColor:disabled?'#aeb4bb':color}]}><Text style={s.buttonText}>{label}</Text></Pressable>;
const metadataDate=(value?:string)=>{
  if (!value) return 'Date unavailable';
  const date=new Date(value);
  return Number.isNaN(date.getTime())?'Date unavailable':date.toLocaleString();
};

export function ReviewScreen(p:ReviewScreenProps) {
  const [groupId,setGroupId]=useState<string>();
  const [revisionId,setRevisionId]=useState(p.selectedRevisionId);
  const [swipedGroup,setSwipedGroup]=useState<string>();
  const group=p.groups.find(item=>item.id===groupId);
  const revision=group?selectedReviewRevision(group,revisionId):undefined;

  // A sync can replace a whole group or remove its selected revision. Keep the
  // detail bound to the exact current group and repair stale revision choices.
  useEffect(()=>{
    if (groupId && !group) { setGroupId(undefined); setRevisionId(undefined); return; }
    if (group && !group.revisions.some(item=>item.id===revisionId)) setRevisionId(group.revisions[0]?.id);
  },[groupId,group,revisionId]);

  const selectGroup=(item:ReviewGroup)=>{
    const newest=selectedReviewRevision(item);
    if (!newest) return;
    setSwipedGroup(undefined);
    // The row is the actual review action, not an intermediate details page.
    // JS can only request this exact protected native revision; approval stays native.
    p.onAction('openNativeReview',{groupId:item.id,revisionId:newest.id});
  };
  const selectHistory=(item:ReviewGroup)=>{
    setGroupId(item.id);
    setRevisionId(item.revisions[0]?.id);
    setSwipedGroup(undefined);
  };
  const returnToInbox=()=>{setGroupId(undefined);setRevisionId(undefined);};
  const selectRevision=(item:ReviewRevision)=>setRevisionId(item.id);
  const refresh=<RefreshControl refreshing={!!p.refreshing} onRefresh={()=>p.onAction('refresh')}/>;

  const syncError=p.syncStatus.error?<View style={s.error}>
    <Text testID="markcutReviewSyncError" style={s.secondary}>{p.syncStatus.error}</Text>
    <Pressable testID="markcutReviewSyncRetry" accessibilityRole="button" onPress={()=>p.onAction('retrySync')}><Text style={s.syncRetry}>Retry review sync</Text></Pressable>
  </View>:null;

  if (group && revision) {
    const queued=revisionHasQueuedFeedback(revision,p.queuedFeedbackIds);
    const number=revisionNumber(group,revision);
    return <View style={s.screen}>
      <View style={s.toolbar}>
        <Pressable testID="markcutReviewReturn" accessibilityRole="button" accessibilityLabel="Return to reviews" onPress={returnToInbox} style={s.returnButton}>
          <SymbolView name="chevron.left" tintColor={C.blue} size={18}/><Text style={s.returnText}>Reviews</Text>
        </Pressable>
        <Text numberOfLines={1} style={s.toolbarTitle}>{group.title}</Text>
      </View>
      <ScrollView testID="markcutReviewDetails" refreshControl={refresh} contentContainerStyle={s.detailContent}>
        {syncError}
        <View testID="markcutReviewRenderState" accessibilityLiveRegion="polite" style={s.stateCard}>
          <Text style={s.eyebrow}>REVISION {number?`${number} OF ${group.revisions.length}`:''}</Text>
          <Text style={s.detailTitle}>{revision.title}</Text>
          <Text style={s.status}>{revisionStatus(revision,queued)}</Text>
          <Text style={s.secondary}>{revision.subtitle || group.subtitle || 'Review revision'}</Text>
          <Text style={s.secondary}>Created {metadataDate(revision.createdAt)}</Text>
        </View>
        {queued?<View testID="markcutReviewQueueState" style={s.queue}><SymbolView name="clock.fill" tintColor={C.orange} size={16}/><Text style={s.queueText}>Feedback queued · awaiting native delivery</Text></View>:null}
        <Text style={s.sectionTitle}>Revision history</Text>
        {group.revisions.map((item,index)=>{
          const selected=item.id===revision.id;
          const itemQueued=revisionHasQueuedFeedback(item,p.queuedFeedbackIds);
          return <Pressable key={item.id} testID={`markcutReviewVersion-${item.id}`} accessibilityRole="button" accessibilityState={{selected}} onPress={()=>selectRevision(item)} style={[s.versionRow,selected&&s.versionSelected]}>
            <View style={s.versionIndex}><Text style={selected?s.selectedText:s.secondary}>{group.revisions.length-index}</Text></View>
            <View style={s.flex}><Text numberOfLines={1} style={s.title}>{item.title}</Text><Text style={s.secondary}>{revisionStatus(item,itemQueued)} · {metadataDate(item.createdAt)}</Text></View>
            {itemQueued?<Text style={s.queueShort}>Queued</Text>:null}
            {selected?<SymbolView name="checkmark" tintColor={C.blue} size={17}/>:null}
          </Pressable>;
        })}
        <Text style={s.nativeNote}>Video playback and review submission are handled in the protected native review flow.</Text>
        {button('Open video & review',()=>p.onAction('openNativeReview',{groupId:group.id,revisionId:revision.id}),'markcutReviewOpenNative',false,C.blue)}
      </ScrollView>
    </View>;
  }

  return <View style={s.screen}>
    {syncError}
    <FlatList testID="markcutReviewInbox" data={p.groups} keyExtractor={g=>g.id} refreshControl={refresh} renderItem={({item})=>{
      const newest=item.revisions[0];
      const queuedGroup=groupHasQueuedFeedback(item,p.queuedFeedbackIds);
      const status=newest?revisionStatus(newest,revisionHasQueuedFeedback(newest,p.queuedFeedbackIds)):'No revisions';
      const icon=newest?.decision?.decision==='approved'?'checkmark.circle.fill':newest?.decision?'arrow.uturn.backward.circle.fill':newest?.status==='superseded'?'clock.arrow.circlepath':(item.pendingCount??0)>0?'circle.dotted':'eye';
      const tint=newest?.decision?.decision==='approved'?C.green:newest?.decision?C.orange:(item.pendingCount??0)>0?C.blue:C.secondary;
      const pan=PanResponder.create({onMoveShouldSetPanResponder:(_,g)=>Math.abs(g.dx)>12&&Math.abs(g.dx)>Math.abs(g.dy)*1.5,onPanResponderRelease:(_,g)=>{if(g.dx< -35)setSwipedGroup(item.id);else if(g.dx>35)setSwipedGroup(undefined);}});
      return <View {...pan.panHandlers} style={s.rowWrap}>
        <Pressable testID="markcutReviewGroup" disabled={!newest} accessibilityState={{disabled:!newest}} accessibilityRole="button" accessibilityLabel={`Open ${item.title}, ${status}`} onPress={()=>selectGroup(item)} style={s.row}>
          <View style={s.icon}><SymbolView name={icon as SymbolViewProps['name']} tintColor={tint} size={17}/></View><View style={s.flex}><Text numberOfLines={1} style={s.title}>{item.title}</Text><Text numberOfLines={1} style={s.secondary}>{item.subtitle || status}</Text></View><Text style={s.secondary}>{queuedGroup?'Queued':item.revisions.length>1?`${item.revisions.length} revisions`:''}</Text>
        </Pressable>
        {item.revisions.length>1?<Pressable testID={`markcutReviewVersions-${item.id}`}
          accessibilityRole="button" accessibilityLabel={`Revision history for ${item.title}`}
          onPress={()=>selectHistory(item)} style={s.versionLink}>
          <Text style={s.versionLinkText}>History</Text>
        </Pressable>:null}
        {swipedGroup===item.id?<Pressable testID="markcutReviewRemoveGroup" accessibilityRole="button" accessibilityLabel="Remove review" disabled={queuedGroup} onPress={()=>{if(!queuedGroup)p.onAction('removeGroup',{groupId:item.id});setSwipedGroup(undefined);}} style={s.remove}><Text style={{color:queuedGroup?'#aaa':C.red}}>Remove</Text></Pressable>:null}
      </View>;
    }} ListEmptyComponent={<View style={s.empty}><Text style={s.title}>{p.syncStatus.syncing?'Loading reviews…':'No reviews'}</Text></View>}/>
  </View>;
}
const s=StyleSheet.create({screen:{flex:1,backgroundColor:C.bg},rowWrap:{backgroundColor:C.bg},versionLink:{alignSelf:'flex-end',minHeight:44,justifyContent:'center',paddingHorizontal:14},versionLinkText:{color:C.blue,fontSize:12,fontWeight:'500'},row:{minHeight:66,flexDirection:'row',alignItems:'center',gap:10,paddingHorizontal:12,paddingVertical:16,borderBottomWidth:StyleSheet.hairlineWidth,borderColor:C.line},icon:{width:24,alignItems:'center',justifyContent:'center'},title:{fontSize:13,fontWeight:'500',color:C.text},secondary:{fontSize:12,color:C.secondary},flex:{flex:1},remove:{paddingHorizontal:8,paddingVertical:6},empty:{flex:1,justifyContent:'center',alignItems:'center'},error:{paddingHorizontal:12,paddingVertical:8,borderBottomWidth:StyleSheet.hairlineWidth,borderBottomColor:C.line,gap:8},syncRetry:{fontSize:14,color:C.blue},toolbar:{minHeight:52,flexDirection:'row',alignItems:'center',gap:8,paddingHorizontal:8,borderBottomWidth:StyleSheet.hairlineWidth,borderColor:C.line},returnButton:{minHeight:44,flexDirection:'row',alignItems:'center',gap:2},returnText:{fontSize:14,color:C.blue},toolbarTitle:{flex:1,fontSize:15,fontWeight:'600',color:C.text},detailContent:{padding:14,gap:12},stateCard:{padding:14,gap:7,backgroundColor:C.soft,borderRadius:12},eyebrow:{fontSize:10,fontWeight:'700',letterSpacing:0.7,color:C.secondary},detailTitle:{fontSize:20,fontWeight:'600',color:C.text},status:{fontSize:14,fontWeight:'600',color:C.text},queue:{flexDirection:'row',alignItems:'center',gap:8,padding:12,borderRadius:10,backgroundColor:C.soft},queueText:{fontSize:13,color:C.text},sectionTitle:{marginTop:4,fontSize:16,fontWeight:'600',color:C.text},versionRow:{minHeight:62,flexDirection:'row',alignItems:'center',gap:10,padding:10,borderBottomWidth:StyleSheet.hairlineWidth,borderColor:C.line},versionSelected:{backgroundColor:C.soft,borderRadius:8},versionIndex:{width:26,height:26,alignItems:'center',justifyContent:'center',borderRadius:13,backgroundColor:C.soft},selectedText:{fontSize:12,fontWeight:'600',color:C.blue},queueShort:{fontSize:11,color:C.orange},nativeNote:{fontSize:12,color:C.secondary,paddingVertical:4},button:{borderRadius:8,paddingVertical:12,paddingHorizontal:14,alignItems:'center',justifyContent:'center'},buttonText:{color:'#fff',fontWeight:'600'}});
