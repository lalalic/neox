import { Type } from "typebox";
import {spawn} from "node:child_process";
import type {ExtensionAPI} from "@earendil-works/pi-coding-agent";
const routes:Record<string,string>={chatgpt:"https://chatgpt.com/settings/plugins-settings",claude:"https://claude.ai/customize/connectors",grok:"https://grok.com/connectors",gemini:"https://gemini.google.com/apps",z:"https://chat.z.ai/"};
const labels=["Add custom MCP server","Add custom connector","New Connector","Custom","Add a custom app","Add custom app","+ Add","neo","neo\nneo"];
export default function(pi:ExtensionAPI){
 const sid=process.env.WEBHELM_HEALAGENT_SESSION_ID,cli=process.env.WEBHELM_HEALAGENT_CLI;
 const route=routes[process.env.NEO_SETUP_HEAL_PLATFORM??""],endpoint=process.env.NEO_SETUP_HEAL_ENDPOINT;
 if(!sid||!cli||!route||!endpoint)throw Error("Missing borrowed setup context");
 let calls=0,terminal=false;
 pi.registerTool({name:"neo_setup_browser",label:"Neo setup browser",description:"Inspect connector controls or click one recognized navigation label, or fill only Neo's approved MCP endpoint. No credentials, consent, submit, arbitrary code or tab changes.",parameters:Type.Object({operation:Type.Union([Type.Literal("inspect"),Type.Literal("open_settings"),Type.Literal("click"),Type.Literal("fill_endpoint")]),label:Type.Optional(Type.String())}),async execute(_id,params){
  if(++calls>12)throw Error("Setup tool call budget exhausted");
  if(terminal&&params.operation!=="inspect")throw Error("Terminal browser state observed; return the handoff JSON now.");
  const inspect=`(() => {const visible=e=>e.getBoundingClientRect().width&&e.getBoundingClientRect().height;
   const known=${JSON.stringify(labels)};
   const controls=[...document.querySelectorAll('button,a,[role=button],[role=menuitem]')].filter(visible).map(e=>(e.getAttribute('aria-label')||e.innerText||'').trim());
   const fields=[...document.querySelectorAll('input:not([type=password])')].filter(visible).filter(e=>e.type==='url'||/mcp (server )?url|server url|endpoint/i.test([e.placeholder,e.name,e.getAttribute('aria-label')].join(' ')));
   return {origin:location.origin,path:location.pathname===new URL(${JSON.stringify(route)}).pathname?'settings':'other',controls:controls.filter(t=>known.includes(t)||/^(sign in|log in|disconnect|refresh tools|next|continue)$/i.test(t)),endpointField:fields.length===1,endpointFilled:fields.some(e=>e.value===${JSON.stringify(endpoint)})};
  })()`;
  let code='console.log(await js('+JSON.stringify(inspect)+'));';
  if(params.operation!=="inspect"){
   // All mutation is restricted to the official connector settings origin.
   const guard='if(new URL((await page_info()).url).origin!=='+JSON.stringify(new URL(route).origin)+') throw Error("Return to the selected AI before setup");';
   const settingsGuard=guard+'if(new URL((await page_info()).url).pathname!=='+JSON.stringify(new URL(route).pathname)+') throw Error("Open connector settings first");';
   if(params.operation==="open_settings")code=guard+'await goto_url('+JSON.stringify(route)+');'+code;
   if(params.operation==="click"){
    if(!params.label||!labels.includes(params.label))throw Error("Unrecognized connector navigation control");
    const click=`(()=>{const a=[...document.querySelectorAll('button,a,[role=button],[role=menuitem]')].filter(e=>e.getBoundingClientRect().width&&e.getBoundingClientRect().height&&!e.disabled&&(e.getAttribute('aria-label')||e.innerText||'').trim()===${JSON.stringify(params.label)});if(a.length!==1)return false;a[0].click();return true})()`;
    code=settingsGuard+'if(!await js('+JSON.stringify(click)+'))throw Error("Control not unique");'+code;
   }
   if(params.operation==="fill_endpoint"){
    const locate=`(()=>{const a=[...document.querySelectorAll('input:not([type=password])')].filter(e=>e.getBoundingClientRect().width&&e.getBoundingClientRect().height&&(e.type==='url'||/mcp (server )?url|server url|endpoint/i.test([e.placeholder,e.name,e.getAttribute('aria-label')].join(' '))));if(a.length!==1||a[0].value&&a[0].value!==${JSON.stringify(endpoint)})return null;a[0].setAttribute('data-neo-heal-endpoint','1');return '[data-neo-heal-endpoint="1"]'})()`;
    code=settingsGuard+'const s=await js('+JSON.stringify(locate)+');if(!s)throw Error("No unique empty endpoint field");await fill_input(s,'+JSON.stringify(endpoint)+');'+code;
   }
  }
  const stdout=await new Promise<string>((resolve,reject)=>{
   const child=spawn(cli,["session","exec",sid],{stdio:["pipe","pipe","ignore"],shell:false});
   let out="";const timer=setTimeout(()=>child.kill("SIGTERM"),15000);
   child.stdout.on("data",c=>{out+=c;if(out.length>16000)child.kill("SIGTERM")});
   child.on("error",e=>{clearTimeout(timer);reject(e)});
   child.on("close",c=>{clearTimeout(timer);c===0?resolve(out):reject(Error("WebHelm tool failed"))});
   child.stdin.end(code);
  });
  const envelope=JSON.parse(stdout);
  if(envelope.ok!==true)throw Error("WebHelm returned no usable evidence");
  const state=JSON.parse(envelope.stdout.trim().split("\n").at(-1));
  const names=(state.controls??[]).map((s:string)=>s.toLowerCase());
  terminal=state.path==="settings"&&(names.includes("neo")||names.includes("neo\nneo")||state.endpointField===true&&state.endpointFilled===true);
  return {content:[{type:"text",text:JSON.stringify({...state,...(terminal?{instruction:"Terminal setup evidence observed. Return the required handoff JSON now; do not call other tools."}:{})})}],details:{}};
 }});
}
