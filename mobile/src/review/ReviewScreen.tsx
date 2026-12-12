import {SymbolView, type SymbolViewProps} from 'expo-symbols';
import React, {useMemo, useState} from 'react';
import {ActivityIndicator, FlatList, Modal, PanResponder, PlatformColor, Pressable, RefreshControl, ScrollView, StyleSheet, Text, TextInput, View} from 'react-native';
import {canDecide, groupHasQueuedFeedback, normalizedComments, revisionIdentity, revisionStatus, type PlaybackContext, type ReviewComment, type ReviewDraft, type ReviewGroup, type ReviewQuestion, type ReviewRevision} from './model';

export type ReviewScreenProps = {
  groups: ReviewGroup[]; syncStatus: {syncing: boolean; error?: string}; selectedRevisionId?: string;
  videoState: {loading?: boolean; error?: string; stage?: string; landscape?: boolean; editorDecisionViewActive?: boolean};
  previewState: {available: boolean; placeholder?: string; retryCount?: number};
  questions: ReviewQuestion[]; draft: ReviewDraft; playbackContext?: PlaybackContext;
  canDeliver: boolean; queuedFeedbackIds: string[]; refreshing?: boolean; nativeDetail?: boolean;
  onAction: (action:string, payload?:Record<string,unknown>)=>void;
};
const C={bg:PlatformColor('systemBackground'),text:PlatformColor('label'),secondary:PlatformColor('secondaryLabel'),line:PlatformColor('separator'),blue:PlatformColor('systemBlue'),green:PlatformColor('systemGreen'),red:PlatformColor('systemRed'),orange:PlatformColor('systemOrange'),soft:PlatformColor('secondarySystemBackground')};
const button=(label:string,onPress:()=>void,id:string,disabled=false,color=C.blue)=><Pressable testID={id} accessibilityRole="button" accessibilityState={{disabled}} disabled={disabled} onPress={onPress} style={[s.button,{backgroundColor:disabled?'#aeb4bb':color}]}><Text style={s.buttonText}>{label}</Text></Pressable>;

export function ReviewScreen(p:ReviewScreenProps) {
  const [groupId,setGroupId]=useState<string>(); const [revisionId,setRevisionId]=useState(p.selectedRevisionId); const [swipedGroup,setSwipedGroup]=useState<string>();
  const [picker,setPicker]=useState(false); const [mode,setMode]=useState<'overall'|'scene'>('overall');
  const [overall,setOverall]=useState(p.draft.overall); const [scenes,setScenes]=useState(p.draft.scenes); const [answers,setAnswers]=useState<Record<string,string>>({});
  const group=p.groups.find(item=>item.id===groupId); const revision=group?.revisions.find(item=>revisionIdentity(item)===revisionId) || group?.revisions[0];
  const queued=group ? groupHasQueuedFeedback(group,p.queuedFeedbackIds) : false;
  const deliver=revision ? canDecide(revision,p.canDeliver,queued) : false;
  const comments=useMemo(()=>normalizedComments({overall,scenes}),[overall,scenes]);
  const chooseRevision=(item:ReviewRevision)=>{setRevisionId(item.id);setOverall('');setScenes({});setAnswers({});setMode('overall');p.onAction('selectRevision',{revisionId:item.id});setPicker(false);};
  const decide=(decision:'approved'|'changes_requested')=>{
    if (!revision || !deliver) return;
    if (decision==='changes_requested' && !comments.length) {p.onAction('validationError',{message:'Add an Overall or Scene comment before requesting changes.'});return;}
    p.onAction(decision==='approved'?'approve':'requestChanges',{revisionId:revision.id,comments,feedback:comments.map(c=>c.text).join('\n')});
  };
  const refresh=<RefreshControl refreshing={!!p.refreshing} onRefresh={()=>p.onAction('refresh')}/>;
  return <View style={s.screen}>
    {!!p.syncStatus.error && <View style={s.error}>
      <View style={s.syncErrorLine}><SymbolView name="info.circle" tintColor={C.secondary} size={14}/>
        <Text testID="markcutReviewSyncError" style={s.secondary}>{p.syncStatus.error}</Text></View>
      <Pressable testID="markcutReviewSyncRetry" accessibilityRole="button" onPress={()=>p.onAction('retrySync')}>
        <Text style={s.syncRetry}>Retry review sync</Text>
      </Pressable>
    </View>}
    <FlatList data={p.groups} keyExtractor={g=>g.id} refreshControl={refresh} renderItem={({item})=>{
      const newest=item.revisions[0]; const queuedGroup=groupHasQueuedFeedback(item,p.queuedFeedbackIds); const status=newest?revisionStatus(newest):'No revisions';
      const icon=newest?.decision?.decision==='approved'?'checkmark.circle.fill':newest?.decision?'arrow.uturn.backward.circle.fill':
        newest?.status==='superseded'?'clock.arrow.circlepath':(item.pendingCount??0)>0?'circle.dotted':'eye';
      const tint=newest?.decision?.decision==='approved'?C.green:newest?.decision?C.orange:(item.pendingCount??0)>0?C.blue:C.secondary;
      const pan=PanResponder.create({onMoveShouldSetPanResponder:(_,g)=>Math.abs(g.dx)>12&&Math.abs(g.dx)>Math.abs(g.dy)*1.5,onPanResponderRelease:(_,g)=>{if(g.dx< -35)setSwipedGroup(item.id);else if(g.dx>35)setSwipedGroup(undefined);}});
      return <View {...pan.panHandlers} style={s.rowWrap}><Pressable testID="markcutReviewGroup" accessibilityRole="button" onPress={()=>{if (!p.nativeDetail){setGroupId(item.id);setRevisionId(newest?.id);}p.onAction('open',{groupId:item.id,revisionId:newest?.id});}} style={s.row}>
        <View testID="markcutReviewStatusIcon" style={s.icon}><SymbolView name={icon as SymbolViewProps['name']} tintColor={tint} size={17}/></View><View style={s.flex}><Text numberOfLines={1} style={s.title}>{item.title}</Text><Text numberOfLines={1} style={s.secondary}>{item.subtitle || newest?.subtitle || status}</Text></View>{!p.nativeDetail && <Text style={s.secondary}>{queuedGroup?'Queued':item.revisions.length>1?`${item.revisions.length} revisions`:''}</Text>}
        {swipedGroup===item.id?<Pressable testID="markcutReviewRemoveGroup" accessibilityRole="button" accessibilityLabel="Remove review" disabled={queuedGroup} onPress={()=>{if(!queuedGroup)p.onAction('removeGroup',{groupId:item.id});setSwipedGroup(undefined);}} style={s.remove}><Text style={{color:queuedGroup?'#aaa':C.red}}>Remove</Text></Pressable>:null}
      </Pressable></View>;
    }} ListEmptyComponent={p.nativeDetail?undefined:<View style={s.empty}><Text style={s.title}>{p.syncStatus.syncing?'Loading reviews…':'No reviews'}</Text></View>}/>
    <Modal visible={!!group} animationType="slide" onRequestClose={()=>{setGroupId(undefined);p.onAction('previewClose');}}>
      <View style={s.screen}>
        <View style={s.toolbar}>{button('Close',()=>{setGroupId(undefined);p.onAction('previewClose');},'markcutReviewPreviewClose',false,C.secondary)}<Pressable testID="markcutReviewVersionMenu" accessibilityRole="button" onPress={()=>setPicker(true)} style={s.flex}><Text numberOfLines={1} style={s.title}>{group?.title}{group && group.revisions.length>1?' ⌄':''}</Text></Pressable>{p.videoState.landscape?button('Collapse',()=>p.onAction('collapsePreview'),'markcutReviewCollapseVideo'):button('Expand',()=>p.onAction('expandPreview',{revisionId:revision?.id}),'markcutReviewExpandVideo',!p.previewState.available)}</View>
        <View style={s.preview} testID="markcutReviewPreview"><Text style={s.previewText}>{p.videoState.error?'Preview failed':p.videoState.loading?(p.videoState.stage||'Loading preview…'):revision?.preview? 'Video preview':(p.previewState.placeholder||'Video preview will appear here')}</Text>{p.videoState.error?button('Retry preview',()=>p.onAction('retryPreview',{revisionId:revision?.id}), 'markcutReviewPreviewRetry'):null}{p.videoState.loading?<ActivityIndicator/>:null}</View>
        {revision?.decision?<View style={s.history}><Text testID="markcutReviewDecision" style={s.title}>{revisionStatus(revision)}</Text>{revision.decision.submittedAt?<Text style={s.secondary}>Sent {revision.decision.submittedAt}</Text>:null}{revision.decision.feedback?<Text>{revision.decision.feedback}</Text>:null}</View>:revision?.status==='superseded'?<Text style={s.history}>Historical revision · review disabled</Text>:null}
        {revision && revision.status==='ready' && !revision.decision ? <ScrollView keyboardShouldPersistTaps="handled" contentContainerStyle={s.controls}>
          {!deliver?<Text style={s.secondary}>{queued?'Feedback queued':revision.reviewActionable===false||revision.canDeliver===false||!p.canDeliver?'Preview only · no approval requested':'Review unavailable'}</Text>:null}
          {revision.mode==='questions'?<>{p.questions.map((q,i)=><View key={q.id} style={s.question}><Text style={s.secondary}>Q{i+1}</Text><Text>{q.markdown}</Text><TextInput testID={`markcutQuestionAnswer-${i+1}`} value={answers[q.name]||''} onChangeText={text=>setAnswers(prev=>({...prev,[q.name]:text}))} placeholder="Your answer…" multiline style={s.input}/></View>)}{button('Submit',()=>p.onAction('questionsSubmit',{revisionId:revision.id,answers}), 'markcutQuestionsSubmit',!deliver||!p.questions.length)}</>:<>
            <View testID="markcutReviewCommentMode" style={s.segment}>{(['overall','scene'] as const).map(value=><Pressable key={value} testID={value==='overall'?'markcutReviewCommentOverall':'markcutReviewCommentScene'} accessibilityRole="button" accessibilityState={{selected:mode===value}} onPress={()=>{setMode(value);p.onAction('commentMode',{mode:value});}} style={[s.segmentItem,mode===value&&s.selected]}><Text style={mode===value?s.selectedText:undefined}>{value==='overall'?'Overall':'Scene'}</Text></Pressable>)}</View>
            {mode==='overall'?<TextInput testID="markcutReviewFeedback" value={overall} onChangeText={setOverall} placeholder="Overall comment…" multiline style={s.input}/>:<><Text style={s.secondary}>{p.playbackContext?.sceneName||'Choose a scene in the video'} · {Object.keys(scenes).length} scene comments</Text><TextInput testID="markcutReviewSceneComment" value={p.playbackContext?.sceneId ? (scenes[p.playbackContext.sceneId]?.text || '') : ''} onChangeText={text=>{const ctx=p.playbackContext;if(!ctx?.sceneId)return;setScenes(prev=>({...prev,[ctx.sceneId!]:{sceneId:ctx.sceneId,sceneName:ctx.sceneName,timeSeconds:ctx.sceneStart,text,scope:'scene'}}));}} editable={!!p.playbackContext?.sceneId} placeholder="Comment on this scene…" multiline style={s.input}/></>}
            <View style={s.actions}>{button('Request changes',()=>decide('changes_requested'),'markcutReviewRequestChanges',!deliver,C.red)}{button('Approve',()=>decide('approved'),'markcutReviewApprove',!deliver,C.green)}</View>
          </>}
        </ScrollView>:null}
      </View>
      <Modal visible={picker} transparent animationType="fade" onRequestClose={()=>setPicker(false)}><Pressable style={s.scrim} onPress={()=>setPicker(false)}><View style={s.picker}><Text style={s.title}>Choose revision</Text>{group?.revisions.map(item=><Pressable key={item.id} testID={`markcutReviewRevision-${item.id}`} accessibilityRole="button" onPress={()=>chooseRevision(item)} style={s.revision}><Text numberOfLines={1}>{item.title} · {revisionStatus(item)}</Text></Pressable>)}</View></Pressable></Modal>
    </Modal>
  </View>;
}
const s=StyleSheet.create({screen:{flex:1,backgroundColor:C.bg},rowWrap:{backgroundColor:C.bg},row:{minHeight:66,flexDirection:'row',alignItems:'center',gap:10,paddingHorizontal:8,paddingVertical:16,borderBottomWidth:StyleSheet.hairlineWidth,borderColor:C.line},icon:{width:24,alignItems:'center',justifyContent:'center'},title:{fontSize:13,fontWeight:'500',color:C.text},secondary:{fontSize:12,color:C.secondary},flex:{flex:1},remove:{paddingHorizontal:8,paddingVertical:6},empty:{flex:1,justifyContent:'center',alignItems:'center'},error:{paddingHorizontal:12,paddingVertical:8,backgroundColor:C.bg,borderBottomWidth:StyleSheet.hairlineWidth,borderBottomColor:C.line,gap:8},syncErrorLine:{flexDirection:'row',alignItems:'flex-start',gap:8},syncRetry:{fontSize:14,color:C.text},toolbar:{height:52,flexDirection:'row',alignItems:'center',gap:8,paddingHorizontal:8,borderBottomWidth:StyleSheet.hairlineWidth,borderColor:C.line},button:{borderRadius:8,paddingVertical:10,paddingHorizontal:14,alignItems:'center',justifyContent:'center'},buttonText:{color:'#fff',fontWeight:'600'},preview:{margin:12,minHeight:190,backgroundColor:'#15171a',alignItems:'center',justifyContent:'center',gap:12,borderRadius:8},previewText:{color:'#fff'},history:{padding:12,gap:5},controls:{padding:12,gap:10},input:{borderWidth:1,borderColor:C.line,borderRadius:8,padding:10,minHeight:64,color:C.text,textAlignVertical:'top'},segment:{flexDirection:'row',borderRadius:8,backgroundColor:C.soft,padding:3},segmentItem:{flex:1,alignItems:'center',padding:9,borderRadius:6},selected:{backgroundColor:C.blue},selectedText:{color:'#fff',fontWeight:'600'},actions:{flexDirection:'row',gap:8},question:{gap:8},scrim:{flex:1,backgroundColor:'#0006',justifyContent:'center',padding:24},picker:{backgroundColor:C.bg,borderRadius:12,padding:16,gap:12},revision:{paddingVertical:12,borderTopWidth:StyleSheet.hairlineWidth,borderColor:C.line}});
