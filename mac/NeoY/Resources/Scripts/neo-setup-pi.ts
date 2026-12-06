import { Type } from "typebox";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { executeSessionJS } from "./neo-setup-evidence.mjs";

export default function(pi: ExtensionAPI) {
  // Session identity is supplied by the runtime, never by the model.
  const sid = process.env.WEBHELM_HEALAGENT_SESSION_ID;
  const cli = process.env.WEBHELM_HEALAGENT_CLI;
  if (!sid || !cli) throw Error("Missing borrowed setup Session");
  let calls = 0;
  pi.registerTool({
    name: "webhelm_exec",
    label: "WebHelm Session JavaScript",
    description: "Execute JavaScript with the WebHelm Session helpers on the borrowed setup tab. Use console.log for results. Inspect before changing anything; never read credentials, submit authorization, access unrelated pages, or create/switch/close tabs or sessions.",
    parameters: Type.Object({code: Type.String({minLength:1,maxLength:12000})}, {additionalProperties:false}),
    async execute(_id, params, signal) {
      if (++calls > 12) throw Error("Setup tool call budget exhausted");
      const result = await executeSessionJS(cli, sid, params.code, signal);
      return {content:[{type:"text",text:JSON.stringify(result)}],details:{}};
    }
  });
}
