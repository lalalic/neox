import { Type } from "typebox";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { executeSessionJS, allowedReadPath } from "./neo-setup-evidence.mjs";

export default function(pi: ExtensionAPI) {
  // Session identity is supplied by the runtime, never by the model.
  const sid = process.env.WEBHELM_HEALAGENT_SESSION_ID;
  const cli = process.env.WEBHELM_HEALAGENT_CLI;
  if (!sid || !cli) throw Error("Missing borrowed setup Session");
  const skillRoot = process.env.NEO_SETUP_SKILL_ROOT;
  const contextFile = process.env.NEO_SETUP_CONTEXT_FILE;
  if (!skillRoot || !contextFile) throw Error("Missing setup read scope");
  // Reuse Pi's native read implementation; intercept and canonicalize its path
  // before execution. No write, edit, bash, or unrestricted read is registered.
  pi.on("tool_call", async (event) => {
    if (event.toolName === "read") {
      try {
        event.input.path = await allowedReadPath(skillRoot, contextFile, event.input.path);
      } catch {
        return {block:true,reason:"Read is restricted to WebHelm Skill Markdown and the current setup context."};
      }
    } else if (event.toolName !== "webhelm_exec") {
      return {block:true,reason:"Tool is outside the setup recovery scope."};
    }
  });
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
