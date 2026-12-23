import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {cachedDotAgents,dotAgentStateLabel,dotAgents,dotAgentsCacheValue,dotComposerPlaceholder,dotThread} from '../src/chat/dots.ts';

const hexOf=(n:number)=>n.toString(16).padStart(48,'0');
const agent=(slot:number,extra:Record<string,unknown>={})=>({id:hexOf(slot),slot,generation:slot,title:`Agent ${slot}`,state:'working',...extra});

test('agent picker includes each valid active seat in stable slot order, without stale duplicates',()=>{
  const data={agents:[{...agent(4),id:'invalid'},agent(4),agent(2),agent(1),agent(2),agent(5),agent(3)]};
  assert.deepEqual(dotAgents(data).map(a=>a.slot),[1,2,3,4,5]);
  assert.equal(dotAgents({agents:[]}).length,0);
  assert.deepEqual(dotAgents({agents:[{...agent(2),slot:0},{...agent(3),slot:100000},agent(1)]}).map(a=>a.slot),[1]);
});

test('agent picker lists every Neos seat: more than five, API mode and other hosts such as muse.1',()=>{
  const data={agents:[agent(1),agent(2),agent(3),agent(4),agent(5,{mode:'api'}),agent(6),
    agent(1001,{title:'muse.1',mode:'api',state:'waiting'}),agent(1002,{title:'muse.2 deploying',state:'disconnected'})]};
  const list=dotAgents(data);
  assert.deepEqual(list.map(a=>a.slot),[1,2,3,4,5,6,1001,1002]);
  assert.deepEqual(list.map(a=>a.mode),['chat','chat','chat','chat','api','chat','api','chat']);
  assert.equal(dotAgentStateLabel(list[4]),'API mode');
  assert.equal(dotAgentStateLabel(list[7]),'Offline');
  assert.equal(dotAgentStateLabel(list[0]),'Working');
});

test('cached agent list round-trips display fields only and ignores damaged values',()=>{
  const list=dotAgents({agents:[agent(1),agent(1001,{title:'muse.1',mode:'api'})]});
  const value=dotAgentsCacheValue(list);
  assert.deepEqual(cachedDotAgents(value),list);
  assert.deepEqual(Object.keys(JSON.parse(value)[0]).sort(),['generation','id','mode','slot','state','title']);
  assert.deepEqual(cachedDotAgents(''),[]);
  assert.deepEqual(cachedDotAgents('{not json'),[]);
  assert.deepEqual(cachedDotAgents(JSON.stringify({agents:[agent(1)]})),[]);
  assert.deepEqual(cachedDotAgents('x'.repeat(40000)),[]);
});

test('an API-mode agent opens read-only with a clear placeholder',()=>{
  const requested=dotAgents({agents:[agent(5,{mode:'api'})]})[0];
  const view=dotThread({agent:agent(5,{mode:'api'}),pending:null,canSteer:false,messages:[]},requested);
  assert.ok(view);
  assert.equal(view.canSteer,false);
  assert.equal(dotComposerPlaceholder(view,false,''),'In API mode, switch it to chat on Neos');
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

test('picker shows the cached list at once and refreshes it in the background',()=>{
  const source=readFileSync('src/chat/useDotsChat.ts','utf8');
  assert.match(source,/useState<DotAgent\[\]>\(\(\)=>cachedDotAgents\(cachedAgents\)\)/);
  assert.match(source,/setPicker\(true\);setError\(''\);\n  await refreshAgents\(\);/);
  assert.doesNotMatch(source,/setAgents\(\[\]\)/);
  assert.match(source,/route:'\/dots-agents'/);
  // The list loads when the paired Master becomes usable, not only on picker open.
  assert.match(source,/if\(!canUse\)return;\n  void refreshAgents\(\);/);
  const screens=readFileSync('src/nativeScreens.tsx','utf8');
  assert.match(screens,/cacheAgents:value=>sendNative\('cacheDotsAgents',\{agents:value\}\)/);
  assert.match(screens,/dots.canUse\|\|dots.agents.length\?/);
});
