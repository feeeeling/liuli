import assert from "node:assert/strict";
import test from "node:test";
import { LiuliAgent } from "./agent.ts";
import { parseTask } from "./types.ts";

const old = { id: "old", provider: "local", input: ["text", "image"] };
const next = { ...old, id: "new" };

test("failed model switching leaves health, catalog and session in sync", async () => {
  const agent = new LiuliAgent();
  const usedModels: string[] = [];
  const session = {
    model: old,
    agent: { state: { messages: [] } },
    sessionManager: { newSession() {} },
    setActiveToolsByName() {},
    subscribe: () => () => {},
    async prompt() { usedModels.push(this.model.id); },
    async setModel() { throw new Error("auth unavailable"); },
  };
  Object.assign(agent, {
    session, model: old, preferredModel: "local/old",
    runtime: { getAvailable: async () => [old, next] },
  });
  await assert.rejects(agent.setModel("local/new"), /auth unavailable/);
  assert.equal(agent.health().model, session.model.id);
  assert.equal((await agent.listModels()).current, "local/old");
  assert.equal(agent["preferredModel"], "local/old");
  const run = () => agent.run({ mode: "translate", text: "test", targetLang: "zh" }, { onDelta() {} });
  await run();
  session.setModel = async () => { session.model = next; return Promise.reject(new Error("late failure")); };
  await assert.rejects(agent.setModel("local/new"), /late failure/);
  assert.equal(agent.health().model, session.model.id);
  assert.equal((await agent.listModels()).current, "local/new");
  await run();
  assert.deepEqual(usedModels, ["old", "new"]);
});

for (const method of ["api_key", "oauth"] as const) {
  test(method + " isolates the API key from other prompts", async () => {
    const agent = new LiuliAgent();
    const answers = [] as string[];
    Object.assign(agent, { model: old, runtime: {
      getAvailable: async () => [old],
      async login(_provider: string, _kind: string, ui: { prompt(p: { type: string; message: string }): Promise<string> }) {
        for (const type of ["secret", "text", "secret"]) {
          answers.push(await ui.prompt({ type, message: "test" }));
        }
      },
    } });
    await agent.login("mock", method, {
      onEvent() {},
      onPrompt({ id }) { queueMicrotask(() => agent.answerPrompt(id, "manual")); },
    }, "test-key");
    assert.deepEqual(answers, [method === "api_key" ? "test-key" : "manual", "manual", "manual"]);
  });
}

test("after silent OCR, explaining the old panel restores only its own context", async () => {
  const agent = new LiuliAgent();
  const state = { messages: [] as string[] };
  Object.assign(agent, {
    model: old, runtime: {}, session: {
      agent: { state }, sessionManager: { newSession() {} }, setActiveToolsByName() {},
      subscribe: () => () => {}, async prompt(p: string) { state.messages.push(p); },
    },
  });
  const run = (body: object) => agent.run(parseTask(JSON.stringify({
    mode: "translate", conversationId: "panel", ...body,
  })), { onDelta() {} });
  await run({ text: "original" });
  await run({ mode: "ocr", conversationId: "silent", text: "background", imageBase64: "sample" });
  await run({ action: "explain", context: "original", keepSession: true });
  assert.match(state.messages.join(" "), /original/);
  assert.doesNotMatch(state.messages.join(" "), /background/);
  await run({ action: "followup", text: "next", context: "already seeded", keepSession: true });
  assert.equal(state.messages.length, 2);
  assert.doesNotMatch(state.messages.join(" "), /already seeded/);
  await run({ conversationId: undefined, text: "unowned" });
  await run({ conversationId: undefined, action: "explain", context: "original", keepSession: true });
  assert.doesNotMatch(state.messages.join(" "), /unowned/);
});
