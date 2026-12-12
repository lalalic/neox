import React, {useState} from 'react';
import {Platform, requireNativeComponent, StyleSheet, Text, useColorScheme, View, type NativeSyntheticEvent, type ViewProps} from 'react-native';

type Props=ViewProps & {source:string;dark:boolean;onHeight:(event:NativeSyntheticEvent<{height:number}>)=>void};
const Native=Platform.OS==='ios' ? requireNativeComponent<Props>('NeoMermaidView') : null;
export function MermaidView({source}:{source:string}) {
  const dark=useColorScheme()==='dark';
  const [height,setHeight]=useState(100);
  if (!source || source.length>16000) return <Text>Diagram unavailable</Text>;
  return <View style={[styles.box,{height}]} testID="neoChatMermaid">
    {Native ? <Native source={source} dark={dark} style={styles.fill} onHeight={e=>{
      const next=e.nativeEvent.height;
      if(Number.isFinite(next)&&next>=80&&next<=1200)setHeight(prev=>Math.abs(prev-next)>2?next:prev);
    }}/> : <Text>Diagram preview available on iPhone</Text>}
  </View>;
}
const styles=StyleSheet.create({box:{width:'100%',overflow:'hidden',borderRadius:10},fill:{flex:1}});
