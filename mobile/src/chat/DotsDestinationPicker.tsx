import React from 'react';
import {Modal,PlatformColor,Pressable,ScrollView,StyleSheet,Text,View} from 'react-native';
import {dotAgentStateLabel,type DotAgent} from './dots';

export function DotsDestinationPicker({visible,agents,loading,error,connecting=false,onClose,onChoose}:{
 visible:boolean;agents:DotAgent[];loading:boolean;error:string;connecting?:boolean;onClose:()=>void;onChoose:(agent:DotAgent|null)=>void;
}){
 // A saved list shows at once; the fresh one replaces it when the Master answers.
 const status=connecting?'Connecting to Neo Master…':loading?(agents.length?'Updating…':'Loading agents…'):'';
 return <Modal transparent visible={visible} animationType="none" onRequestClose={onClose}>
  <View style={styles.scrim}><View style={styles.panel} accessibilityViewIsModal>
    <View style={styles.heading}><Text style={styles.title} accessibilityRole="header">Chat destination</Text>
      <Pressable accessibilityRole="button" onPress={onClose}><Text style={styles.link}>Done</Text></Pressable></View>
    <ScrollView keyboardShouldPersistTaps="handled">
      <Pressable accessibilityRole="button" testID="neoChatChooseDefault" style={styles.row} onPress={()=>onChoose(null)}>
        <Text style={styles.link}>Neo Chat</Text></Pressable>
      {status?<Text style={styles.state} testID="neoChatAgentsStatus">{status}</Text>:null}
      {error?<Text style={styles.state} accessibilityLiveRegion="polite">{error}</Text>:null}
      {!loading&&!connecting&&!error&&!agents.length?<Text style={styles.state}>No active agents.</Text>:null}
      {agents.map(agent=><Pressable key={agent.id} accessibilityRole="button" accessibilityLabel={agent.title}
        accessibilityState={{disabled:connecting}} disabled={connecting}
        testID={`neoChatChooseDot-${agent.slot}`} style={[styles.row,connecting&&styles.dim]} onPress={()=>onChoose(agent)}>
        <Text style={styles.link} numberOfLines={1}>{agent.title}</Text>
        <Text style={styles.state}>{dotAgentStateLabel(agent)}</Text>
      </Pressable>)}
    </ScrollView>
  </View></View>
 </Modal>;
}
const styles=StyleSheet.create({
 scrim:{flex:1,justifyContent:'center',padding:24,backgroundColor:'#0006'},
 panel:{maxHeight:'75%',borderRadius:18,paddingHorizontal:18,paddingVertical:12,backgroundColor:PlatformColor('secondarySystemGroupedBackground')},
 heading:{flexDirection:'row',alignItems:'center',justifyContent:'space-between',paddingVertical:8,gap:8},
 title:{color:PlatformColor('label'),fontSize:18,fontWeight:'600'},
 row:{minHeight:48,flexDirection:'row',alignItems:'center',justifyContent:'space-between',gap:12,borderTopWidth:StyleSheet.hairlineWidth,borderTopColor:PlatformColor('separator')},
 link:{color:PlatformColor('systemBlue'),fontSize:16,flexShrink:1},
 state:{color:PlatformColor('secondaryLabel'),fontSize:13,paddingVertical:6},
 dim:{opacity:0.5},
});
