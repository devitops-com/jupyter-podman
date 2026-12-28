// What this container adds to Pi, as an extension of it: agents.sh links this folder into ~/.pi/agent/extensions. So the
// user's own files there (settings.json, models.json, mcp.json, AGENTS.md) are never written to, and go before this.
import { readFileSync } from "node:fs";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const INSTRUCTIONS = "/opt/config/AGENTS.md";
const SERVER = process.env.MODEL_SERVER_URL; // without /v1 and without a slash at the end (install.sh)
const KEY_FILE = "/tmp/agents/model-key"; // agents.sh
const TIMEOUT_MS = 4000;
const UNKNOWN_CONTEXT = 32768;
const MOST_OUTPUT = 16384;

type ServedModel = {
	id: string;
	context_length?: number;
	max_model_len?: number;
	architecture?: { input_modalities?: string[] };
	reasoning?: { supported_efforts?: string[] };
};

// Pi's thinking levels, as far as the server says that the model has them. null hides a level.
function thinking({ reasoning }: ServedModel) {
	const efforts = reasoning?.supported_efforts;
	if (!efforts?.length) return { reasoning: false };
	const level = (effort: string) => (efforts.includes(effort) ? effort : null);
	return {
		reasoning: true,
		compat: { supportsReasoningEffort: true },
		thinkingLevelMap: {
			off: level("none"), minimal: level("minimal"), low: level("low"), medium: level("medium"),
			high: level("high"), xhigh: level("xhigh"), max: level("max"),
		},
	};
}

async function servedModels(): Promise<ServedModel[]> {
	const response = await fetch(`${SERVER}/v1/models`, {
		headers: { Authorization: `Bearer ${readFileSync(KEY_FILE, "utf8").trim()}` },
		signal: AbortSignal.timeout(TIMEOUT_MS),
	});
	if (!response.ok) throw new Error(`HTTP ${response.status}`);
	return ((await response.json()) as { data: ServedModel[] }).data;
}

function modelEntry(model: ServedModel) {
	const contextWindow = model.context_length ?? model.max_model_len ?? UNKNOWN_CONTEXT;
	return {
		id: model.id,
		name: model.id,
		...thinking(model),
		input: model.architecture?.input_modalities?.includes("image") ? ["text", "image"] : ["text"],
		cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0 },
		contextWindow,
		maxTokens: Math.min(MOST_OUTPUT, Math.floor(contextWindow / 4)),
	};
}

export default async function (pi: ExtensionAPI) {
	// With --no-mcp Pi reports a registered server as an error.
	if (!process.argv.includes("--no-mcp")) {
		pi.registerMcpServer("jupyter", {
			command: "/opt/venv/bin/jupyter-server-mcp-proxy",
			env: { JUPYTER_RUNTIME_DIR: "/tmp/jupyter-runtime" },
			exposure: "direct", // as tools of their own; else the model has to write JavaScript to reach them
			description: "The notebooks of this JupyterLab: create, read, edit and run them.",
		});
	}
	pi.on("before_agent_start", (event) => {
		const files = (event.systemPromptOptions.contextFiles ??= []);
		if (files.some((file) => file.path === INSTRUCTIONS)) return;
		files.unshift({ path: INSTRUCTIONS, content: readFileSync(INSTRUCTIONS, "utf8") });
	});
	if (!SERVER) return;
	try {
		const models = await servedModels();
		pi.registerProvider("local", {
			name: "Local model server",
			baseUrl: `${SERVER}/v1`,
			api: "openai-completions",
			apiKey: `!cat ${KEY_FILE}`,
			models: models.map(modelEntry),
		});
	} catch (error) {
		const reason = error instanceof Error ? error.message : String(error);
		pi.on("session_start", (_event, ctx) => {
			ctx.ui.notify(`The model server ${SERVER} does not answer (${reason}). /reload asks it again, and /model then takes its model.`, "warning");
		});
	}
}
