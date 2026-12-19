import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {dotAgents} from '../src/chat/dots.ts';

const agent=(slot:number)=>({id:String(slot).repeat(48),slot,generation:slot,title:`Agent ${slot}`,state:'working'});

test('agent picker includes each valid active seat in stable slot order, without stale duplicates',()=>{
  const data={agents:[{...agent(4),id:'invalid'},agent(4),agent(2),agent(1),agent(2),agent(5),agent(3)]};
  assert.deepEqual(dotAgents(data).map(a=>a.slot),[1,2,3,4,5]);
  assert.equal(dotAgents({agents:[]}).length,0);
  assert.deepEqual(dotAgents({agents:[{...agent(2),slot:6},agent(1)]}).map(a=>a.slot),[1]);
});

test('Chat destination is an interactive selector at the bottom center of both composers',()=>{
  const source=readFileSync('src/chat/ChatScreen.tsx','utf8');
  const actions=source.indexOf('<View style={styles.actions}>');
  const editor=source.indexOf('testID="neoChatComposer"');
  const selector=source.indexOf('testID="neoChatDestination"');
  assert.ok(editor>=0&&actions>editor&&selector>actions);
  assert.match(source,/pointerEvents="box-none" style=\{\[styles.destinationOverlay, compactAgent && styles.agentDestinationOverlay\]\}/);
  assert.match(source,/destinationOverlay: \{position:'absolute',left:0,right:0,top:0,bottom:0,alignItems:'center'/);
  assert.match(source,/testID="neoChatDestination" onPress=\{destination.choose\}/);
  const destStyle=source.match(/destination: \{([^}]+)\}/)?.[1]??'';
  assert.ok(destStyle.includes('minHeight:30'));
  assert.doesNotMatch(destStyle,/border|backgroundColor|shadow|elevation/);
  assert.match(source,/\{destination \? <View pointerEvents="box-none"/);
  assert.match(source,/testID="neoChatSend"/);
  assert.match(source,/agentDestinationOverlay: \{left:76,right:114\}/);
  assert.match(source,/!textOnly \? <>/);
});

test('picker fetch resets previous agents before loading a new list',()=>{
  const source=readFileSync('src/chat/useDotsChat.ts','utf8');
  assert.match(source,/setPicker\(true\);setAgents\(\[\]\);setLoading\(true\);/);
  assert.match(source,/route:'\/dots-agents'/);
});
